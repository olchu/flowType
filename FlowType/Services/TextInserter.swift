import AppKit

/// Puts dictations into the app the user is typing in: fits each one to the
/// text around the cursor, pastes it, and can take the last one back out.
final class TextInserter {
    enum Fitting {
        /// Capitals, spaces and the full stop follow the text around the
        /// cursor.
        case full
        /// Exactly as written, as a snippet is: only the spaces around it.
        case spacesOnly
        case none
    }

    /// A dictation as it went into a field.
    private struct Insertion {
        let text: String
        let processID: pid_t?
        /// The field, when it told its text.
        let element: AXUIElement?
        let time: ContinuousClock.Instant
    }

    /// Typing or clicking forgets the last dictation at once; past this the
    /// cursor is unlikely to be after it even without either.
    private static let insertionLifetime: Duration = .seconds(120)

    private let pasteService = PasteService()
    private var lastInsertion: Insertion?
    /// Counts the dictations put into fields, to tell which one went in
    /// last.
    private(set) var insertionCount = 0
    /// Watches how the user corrects a dictation, to learn the dictionary.
    private let learner = CorrectionLearner()

    /// A correction learned from the user's edit of a dictation.
    var onLearn: ((CorrectionLearner.Correction) -> Void)? {
        get { learner.onLearn }
        set { learner.onLearn = newValue }
    }

    /// `keptSpellings` are the user's own: the dictionary's and the
    /// snippets', whose capitals fitting leaves alone.
    func paste(
        _ text: String,
        into application: NSRunningApplication?,
        restoreClipboard: Bool,
        fitting: Fitting,
        keptSpellings: [String] = [],
        pressesReturn: Bool = false,
        /// A dictation as said, not a snippet or an answer, whose correction
        /// may teach the dictionary.
        learnsFromCorrections: Bool = false
    ) async throws {
        // Fitted once the app is in front, so its focused field is the one
        // the text goes into.
        await pasteService.activate(application)
        // The last dictation's correction is read before this one lands.
        learner.finish()
        let focused = fitting == .none && !learnsFromCorrections ? nil : FocusedText.read(in: application)
        var fitted = text
        if fitting != .none {
            // Where the field doesn't tell its text, the cursor is most
            // likely still just after the last dictation pasted into it.
            let before = focused?.before ?? recentInsertion(in: application)?.text
            let keepsWording = fitting == .spacesOnly || keptSpellings.contains { !$0.isEmpty && text.hasPrefix($0) }
            fitted = InsertionFitting.fit(text, before: before, after: focused?.after, keepsWording: keepsWording)
        }
        try await pasteService.pasteText(fitted, restoreClipboard: restoreClipboard, into: application)
        guard !pressesReturn else {
            // Sent: the text has left the field, and the next dictation
            // starts a new message.
            lastInsertion = nil
            try await pasteService.pressReturnAfterPaste()
            return
        }
        lastInsertion = Insertion(text: fitted, processID: application?.processIdentifier, element: focused?.element, time: .now)
        insertionCount += 1
        // In a field that tells its text.
        if learnsFromCorrections, let focused {
            learner.watch(fitted, at: focused.location, in: focused.element)
        }
    }

    /// The text selected in the focused field of `application`; nil when
    /// nothing is. Where Accessibility doesn't tell the text, as in many
    /// Electron apps, or tells it empty while a range is selected, the app
    /// is asked with ⌘C. A field that tells an empty selection isn't: some
    /// editors copy the whole line when nothing is selected.
    func selectedText(in application: NSRunningApplication?) async -> String? {
        let element = AXUIElement.focused(in: application)
        if let selected = element?.string(kAXSelectedTextAttribute), !selected.isEmpty {
            return selected
        }
        if let range = element?.selectedRange, range.length <= 0 {
            return nil
        }
        return await pasteService.copySelection(from: application)
    }

    func copy(_ text: String) {
        pasteService.copyText(text)
    }

    /// Gives the clipboard back before the app quits, rather than when the
    /// paste target is done reading it.
    func restoreClipboard() {
        pasteService.settlePendingRestore()
    }

    /// The user typed or clicked: the cursor may no longer be after the last
    /// dictation, which may be being corrected.
    func userDidType() {
        forgetLastInsertion()
        learner.userTyped()
    }

    /// The cursor is no longer after the last dictation, as after an AI
    /// rewrite: it can't be taken back by voice or continued.
    func forgetLastInsertion() {
        lastInsertion = nil
    }

    /// Whether the last dictation may still be taken back out of the app in
    /// front: `undo` checks the field itself too.
    var canUndo: Bool {
        recentInsertion(in: NSWorkspace.shared.frontmostApplication) != nil
    }

    /// Takes the last dictation back out of the app in front. Only in the
    /// same app, and where the field tells its text, only from the same
    /// field while the dictation is still just before the cursor. False
    /// when it can't be sure the text is still there.
    func undo() -> Bool {
        let application = NSWorkspace.shared.frontmostApplication
        guard let insertion = recentInsertion(in: application) else { return false }

        let length = insertion.text.utf16.count
        if let focused = FocusedText.read(in: application, beforeLength: length) {
            guard focused.before.hasSuffix(insertion.text),
                  insertion.element.map({ CFEqual($0, focused.element) }) ?? true
            else {
                return false
            }
            if focused.element.select(CFRange(location: focused.location - length, length: length)) {
                // Some fields take the selection but not text set through
                // Accessibility; one Backspace clears the selection there.
                guard focused.element.replaceSelection(with: "") || (try? pasteService.deleteBackward(count: 1)) != nil else {
                    return false
                }
                lastInsertion = nil
                learner.stop()
                return true
            }
        } else if insertion.element != nil {
            // The field told its text when the dictation went in and doesn't
            // now: the focus has moved on.
            return false
        }

        do {
            try pasteService.deleteBackward(count: insertion.text.count)
        } catch {
            return false
        }
        lastInsertion = nil
        learner.stop()
        return true
    }

    private func recentInsertion(in application: NSRunningApplication?) -> Insertion? {
        guard let insertion = lastInsertion,
              insertion.processID == application?.processIdentifier,
              .now - insertion.time < Self.insertionLifetime
        else {
            return nil
        }
        return insertion
    }
}
