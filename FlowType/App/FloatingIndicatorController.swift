import AppKit
import Combine
import SwiftUI

@MainActor
final class FloatingIndicatorController {
    private var panel: NSPanel?
    private let model = FloatingIndicatorModel()
    /// The last words while recording, in a panel of its own next to the
    /// indicator; a child of its panel, so it moves along when dragged.
    private var previewPanel: NSPanel?
    private let preview = LivePreviewModel()
    private var hideTask: Task<Void, Never>?
    /// Keeps the words next to the indicator while it is dragged into place.
    private var panelMoves: NSObjectProtocol?
    /// Words beyond these are past the line's start.
    private static let previewWordLimit = 40
    /// The pasted confirmation hides itself once it has been seen, so the
    /// ready status that follows a paste must not cut it short.
    private var isShowingPasted = false
    /// Speaks into the indicator while the user places it, so it shows
    /// moving.
    private var demoVoice: Task<Void, Never>?
    private var dragHandle: NSView?
    /// A short note where the indicator appears, as when a word is learned.
    private var notePanel: NSPanel?
    private let note = NoteModel()
    private var noteHide: Task<Void, Never>?
    /// A note that came while the indicator was up, shown once it's gone.
    private var waitingNote: String?
    /// Where the indicator was when placing began, to tell a drag from none.
    private var frameBeforePositioning: NSRect?
    /// The centre the user placed the indicator at, in global screen
    /// coordinates; nil above the Dock.
    var placement: CGPoint?

    var isPositioning: Bool {
        model.isPositioning
    }

    func update(for status: AppStatus, isModelLoading: Bool, appearance: IndicatorAppearance) {
        // Placing the indicator keeps it up until the user is done; a new
        // style or colour shows on it right away, where it was dragged.
        if isPositioning, let panel {
            let centre = CGPoint(x: panel.frame.midX, y: panel.frame.midY)
            model.show(.status(.recording), appearance: appearance, startsNewPresentation: false)
            let size = appearance.style.indicatorSize
            panel.setFrame(NSRect(x: centre.x - size.width / 2, y: centre.y - size.height / 2, width: size.width, height: size.height), display: true)
            positionPreview()
            return
        }
        if status != .recording || isModelLoading {
            setPreviewText("")
        }
        if isModelLoading {
            cancelPendingHide()
            present(.loading, appearance: appearance)
            return
        }

        switch status {
        case .recording, .transcribing:
            cancelPendingHide()
            present(.status(status), appearance: appearance)
        case .ready:
            guard !isShowingPasted else { return }
            cancelPendingHide()
            beginDismissal()
        case .error:
            guard panel?.isVisible == true else { return }
            cancelPendingHide()
            present(.status(status), appearance: appearance)
            scheduleHide(after: .milliseconds(850))
        }
    }

    func showPasted() {
        cancelPendingHide()
        present(.pasted, appearance: model.appearance)
        scheduleHide(after: model.style.pastedHoldDuration)
    }

    /// Separate from `update`: the level changes at buffer rate and only the
    /// running animations need it.
    /// `bands` is the spectrum's shape; the indicator scales it by `level`.
    func setAudioLevel(_ level: Double, bands: SpectrumBands) {
        model.audioLevel = level
        model.audioBands = bands
    }

    /// Shows `text` next to the indicator while it records, or while it is
    /// placed; empty hides it. Words arriving after recording stopped are
    /// dropped: they clear when the status leaves recording.
    func setPreviewText(_ text: String) {
        // Only the end shows; the rest would only be laid out and clipped.
        let text = TranscriptText.words(in: text).suffix(Self.previewWordLimit).joined(separator: " ")
        guard text != preview.text else { return }
        guard !text.isEmpty else {
            preview.text = ""
            return
        }
        guard let panel, panel.isVisible, isPositioning || model.content == .status(.recording) else { return }
        let previewPanel = previewPanel ?? makePanel(size: LivePreviewView.size, content: LivePreviewView(model: preview))
        self.previewPanel = previewPanel
        if previewPanel.parent == nil {
            positionPreview()
            panel.addChildWindow(previewPanel, ordered: .above)
        }
        preview.text = text
    }

    /// Shows `text` for a moment where the indicator appears, or once the
    /// indicator is gone if it's up.
    func showNote(_ text: String) {
        guard panel?.isVisible != true else {
            waitingNote = text
            return
        }
        let notePanel = notePanel ?? makePanel(size: NoteView.size, content: NoteView(model: note))
        self.notePanel = notePanel
        centre(notePanel, size: NoteView.size)
        note.text = text
        notePanel.orderFrontRegardless()
        noteHide?.cancel()
        noteHide = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled, let self else { return }
            note.text = ""
            try? await Task.sleep(for: .seconds(0.3))
            guard !Task.isCancelled else { return }
            notePanel.orderOut(nil)
        }
    }

    /// Shows the indicator where it would appear, draggable to anywhere on
    /// any screen. Returns whether placing started.
    func beginPositioning(appearance: IndicatorAppearance, showsWords: Bool) -> Bool {
        guard !isPositioning else { return true }
        cancelPendingHide()
        present(.status(.recording), appearance: appearance)
        guard let panel, let contentView = panel.contentView else { return false }

        panel.ignoresMouseEvents = false
        let handle = DragHandleView(frame: contentView.bounds)
        handle.autoresizingMask = [.width, .height]
        contentView.addSubview(handle)
        dragHandle = handle
        frameBeforePositioning = panel.frame
        model.isPositioning = true
        demoVoice = Task { [model] in
            await DemoVoice.drive(model)
        }
        // Shows where the words will be; it follows the drag, and goes
        // above or below as the indicator crosses the middle of a screen.
        if showsWords {
            setPreviewText("Your words appear here as you speak")
            panelMoves = NotificationCenter.default.addObserver(
                forName: NSWindow.didMoveNotification, object: panel, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.positionPreview() }
            }
        }
        return true
    }

    /// Ends placing the indicator; the caller then shows whatever it should
    /// show. Returns its new centre when `keeps` is true and it was moved,
    /// kept on its screen.
    func endPositioning(keeps: Bool) -> CGPoint? {
        guard isPositioning, let panel else { return nil }
        demoVoice?.cancel()
        demoVoice = nil
        dragHandle?.removeFromSuperview()
        dragHandle = nil
        panel.ignoresMouseEvents = true
        model.isPositioning = false
        setAudioLevel(0, bands: .zero)
        hidePreview()
        if let panelMoves {
            NotificationCenter.default.removeObserver(panelMoves)
        }
        panelMoves = nil

        let wasMoved = panel.frame.origin != frameBeforePositioning?.origin
        frameBeforePositioning = nil
        guard keeps, wasMoved, let bounds = (panel.screen ?? NSScreen.main)?.frame else { return nil }
        return CGPoint(
            x: min(max(panel.frame.midX, bounds.minX), bounds.maxX),
            y: min(max(panel.frame.midY, bounds.minY), bounds.maxY)
        )
    }

    private func present(_ content: FloatingIndicatorModel.Content, appearance: IndicatorAppearance) {
        let panel = panel ?? makePanel(size: appearance.style.indicatorSize, content: FloatingIndicatorView(model: model))
        self.panel = panel
        isShowingPasted = content == .pasted
        // An interrupted dismissal is taken back by `show`; only a hidden
        // panel starts over with the intro.
        let startsNewPresentation = !panel.isVisible
        hideNote()

        model.show(content, appearance: appearance, startsNewPresentation: startsNewPresentation)
        let smokeColors = appearance.style.usesAuroraPalette ? appearance.auroraPalette.swatchColors : nil
        // Published: assigning the same colours would redraw the words.
        if preview.smokeColors != smokeColors {
            preview.smokeColors = smokeColors
        }

        position(panel)
        positionPreview()
        if startsNewPresentation {
            panel.orderFrontRegardless()
        }
    }

    private func beginDismissal() {
        isShowingPasted = false
        guard panel?.isVisible == true else {
            orderOut()
            return
        }

        model.beginDismissal()
        let dismissalDuration = model.style.dismissalDuration
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(dismissalDuration))
            guard !Task.isCancelled else { return }
            self?.orderOut()
        }
    }

    private func cancelPendingHide() {
        hideTask?.cancel()
        hideTask = nil
    }

    private func scheduleHide(after delay: Duration) {
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.beginDismissal()
        }
    }

    /// Hides the indicator and the words with it.
    private func orderOut() {
        hidePreview()
        panel?.orderOut(nil)
        if let text = waitingNote {
            waitingNote = nil
            showNote(text)
        }
    }

    /// The indicator takes the note's place.
    private func hideNote() {
        noteHide?.cancel()
        noteHide = nil
        note.text = ""
        notePanel?.orderOut(nil)
    }

    private func hidePreview() {
        preview.text = ""
        guard let previewPanel else { return }
        panel?.removeChildWindow(previewPanel)
        previewPanel.orderOut(nil)
    }

    /// A click-through, transparent panel above other apps, on every Space.
    private func makePanel(size: CGSize, content: some View) -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.contentView?.wantsLayer = true
        panel.contentView?.layer?.backgroundColor = NSColor.clear.cgColor
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.ignoresMouseEvents = true

        let hostingView = NSHostingView(rootView: content)
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = NSColor.clear.cgColor
        panel.contentView = hostingView

        return panel
    }

    private func position(_ panel: NSPanel) {
        centre(panel, size: model.style.indicatorSize)
    }

    /// Where the indicator's centre goes: where the user placed it, even if
    /// the frame's transparent margin runs off the screen, which is how the
    /// drawing gets into a corner; above the Dock if that screen is gone.
    /// The edges count: the centre is kept on them when dragged past, and
    /// `contains` leaves the top and right ones out.
    private var indicatorCentre: CGPoint? {
        if let centre = placement, Self.screen(containing: centre) != nil {
            return centre
        }
        guard let visibleFrame = NSScreen.main?.visibleFrame else { return nil }
        let style = model.style
        return CGPoint(x: visibleFrame.midX, y: visibleFrame.minY + style.bottomInset + style.indicatorSize.height / 2)
    }

    /// Puts `panel`, `size` big, centred where the indicator goes.
    private func centre(_ panel: NSPanel, size: CGSize) {
        guard let centre = indicatorCentre else { return }
        panel.setFrame(NSRect(x: centre.x - size.width / 2, y: centre.y - size.height / 2, width: size.width, height: size.height), display: true)
    }
}

extension FloatingIndicatorController {
    /// The screen `point` is on, its edges included: `NSRect.contains`
    /// leaves out the top and right ones, where a dragged indicator stops.
    private static func screen(containing point: CGPoint) -> NSScreen? {
        NSScreen.screens.first { screen in
            (screen.frame.minX...screen.frame.maxX).contains(point.x)
                && (screen.frame.minY...screen.frame.maxY).contains(point.y)
        }
    }

    /// Puts the words above the indicator when it is in the lower half of
    /// its screen, as above the Dock, and below it otherwise, kept on the
    /// screen sideways.
    private func positionPreview() {
        guard let panel, let previewPanel else { return }
        let size = LivePreviewView.size
        let centre = CGPoint(x: panel.frame.midX, y: panel.frame.midY)
        let screen = Self.screen(containing: centre) ?? panel.screen ?? NSScreen.main
        let reach = model.style.drawingHalfHeight + 4
        let isAbove = centre.y < screen?.frame.midY ?? .infinity
        var x = centre.x - size.width / 2
        // The line itself stays on screen; the room beside it, for the
        // words coming and going, may hang off.
        if let visible = screen?.visibleFrame {
            let room = (size.width - LivePreviewView.widestLine) / 2
            x = min(max(x, visible.minX - room), visible.maxX - size.width + room)
        }
        // The words run along the panel's bottom strip; the room above it
        // is for the Aurora's smoke.
        let y = isAbove ? centre.y + reach : centre.y - reach - LivePreviewView.lineAreaHeight
        previewPanel.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
    }
}

/// Lies over the indicator while it is placed and hands a drag to the
/// window, which moves it the way the system moves windows.
private final class DragHandleView: NSView {
    override func mouseDown(with event: NSEvent) {
        window?.performDrag(with: event)
    }

    // The panel never becomes key, so cursor rects don't apply to it; a
    // tracking area that is always active sets the open hand instead.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.cursorUpdate, .activeAlways, .inVisibleRect], owner: self))
    }

    override func cursorUpdate(with event: NSEvent) {
        NSCursor.openHand.set()
    }
}

@MainActor
private final class NoteModel: ObservableObject {
    @Published var text = ""
}

/// A short line on a dark capsule, fading in and out.
private struct NoteView: View {
    static let size = CGSize(width: 360, height: 48)

    @ObservedObject var model: NoteModel

    var body: some View {
        ZStack {
            if !model.text.isEmpty {
                Text(model.text)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white.opacity(0.95))
                    .lineLimit(1)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(.black.opacity(0.72)))
                    .overlay(Capsule().strokeBorder(.white.opacity(0.14), lineWidth: 0.5))
                    .transition(.opacity)
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .animation(.easeOut(duration: 0.25), value: model.text.isEmpty)
    }
}
