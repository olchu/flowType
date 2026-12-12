import AppKit
import Carbon.HIToolbox
import Foundation

@MainActor
final class PasteService {
    enum PasteError: LocalizedError {
        case accessibilityPermissionMissing
        case accessibilityInsertionFailed
        case eventCreationFailed

        var errorDescription: String? {
            switch self {
            case .accessibilityPermissionMissing:
                "Automatic paste needs Accessibility permission. The transcript was copied to the clipboard."
            case .accessibilityInsertionFailed:
                "Could not insert text into the focused field. The transcript was copied to the clipboard."
            case .eventCreationFailed:
                "Could not create paste keyboard events. The transcript was copied to the clipboard."
            }
        }
    }

    /// Clipboard contents a paste replaced, waiting to be put back once the
    /// paste target has read the transcript.
    private struct PendingRestore {
        let snapshot: ClipboardSnapshot
        let owner: TranscriptPasteboardOwner
        let changeCount: Int
        let pasteSentAt: ContinuousClock.Instant
        let task: Task<Void, Never>

        /// Whether the paste target has read the transcript. Reads before
        /// ⌘V come from apps reacting to the clipboard change itself.
        var isReadByTarget: Bool {
            owner.lastTextReadAt.map { $0 >= pasteSentAt } ?? false
        }
    }

    /// Restore this long after the target's last read. Apps may read more
    /// than one type per paste, and the reads don't arrive together.
    private static let quietPeriodAfterRead: Duration = .milliseconds(200)
    /// Restore anyway if the target never reads the transcript, for example
    /// when ⌘V went nowhere or a clipboard manager read it before the paste.
    private static let restoreTimeout: Duration = .seconds(5)
    /// How long ⌘C waits for the app to copy its selection.
    private static let copyTimeout: Duration = .milliseconds(400)
    /// How long a copy that came too late is watched for, to put the
    /// user's clipboard back after it.
    private static let lateCopyTimeout: Duration = .seconds(2)
    /// How long Return waits for the app to read a pasted text.
    private static let pasteReadTimeout: Duration = .milliseconds(500)
    /// Also all Return waits where the read can't be seen: with the
    /// clipboard kept, or the text put in through Accessibility.
    private static let returnDelayAfterRead: Duration = .milliseconds(100)

    /// Set on every key event Flow Type posts, so listening for the
    /// user's own typing can tell them apart.
    nonisolated static let syntheticEventMarker: Int64 = 0x464C_5459

    private let pasteboard = NSPasteboard.general
    private var pendingRestore: PendingRestore?

    func copyText(_ text: String) {
        settlePendingRestore()
        copyToClipboard(text)
    }

    func pasteText(
        _ text: String,
        restoreClipboard: Bool,
        into targetApplication: NSRunningApplication?
    ) async throws {
        guard AXIsProcessTrusted() else {
            copyText(text)
            throw PasteError.accessibilityPermissionMissing
        }

        await activate(targetApplication)
        await waitForModifierRelease()

        // A previous paste may still hold the clipboard. Its restore has to
        // run first, or the snapshot below would capture that transcript
        // instead of the user's contents.
        settlePendingRestore()

        let usesSharedClipboard = isParallelsApplication(targetApplication)
        guard restoreClipboard && !usesSharedClipboard else {
            try await pasteKeepingTranscript(
                text,
                into: targetApplication,
                usesSharedClipboard: usesSharedClipboard
            )
            return
        }

        let snapshot = ClipboardSnapshot.capture(from: pasteboard)
        let owner = TranscriptPasteboardOwner(text: text)
        let changeCount = pasteboard.declareTypes(
            [.string] + TranscriptPasteboardOwner.concealedTypes,
            owner: owner
        )

        let pasteSentAt = ContinuousClock.now
        do {
            try sendPasteCommand()
        } catch {
            guard insertTextUsingAccessibility(text) else {
                // The owner doesn't outlive this call, so the transcript the
                // error message promises has to be real data.
                copyToClipboard(text)
                throw error
            }

            // Inserted without the clipboard; nothing is going to read it.
            restoreIfStillOwned(snapshot, owner: owner, changeCount: changeCount)
            return
        }

        let task = Task { [weak self] in
            guard let self else { return }
            await restoreAfterTargetReads(
                owner: owner,
                changeCount: changeCount,
                pasteSentAt: pasteSentAt
            )
        }
        pendingRestore = PendingRestore(
            snapshot: snapshot,
            owner: owner,
            changeCount: changeCount,
            pasteSentAt: pasteSentAt,
            task: task
        )
    }

    /// The text selected in `application`, copied with ⌘C, for apps that
    /// don't tell it through Accessibility; the clipboard is put back
    /// after. Nil when nothing was copied, or files were.
    func copySelection(from application: NSRunningApplication?) async -> String? {
        guard AXIsProcessTrusted() else { return nil }
        await activate(application)
        await waitForModifierRelease()
        settlePendingRestore()

        let snapshot = ClipboardSnapshot.capture(from: pasteboard)
        let changeCount = pasteboard.changeCount
        guard (try? postKey(CGKeyCode(kVK_ANSI_C), flags: .maskCommand)) != nil else { return nil }
        // An app with nothing selected copies nothing. An app copies in two
        // steps, clearing the clipboard and then writing to it, so wait for
        // the text, not just the change.
        let deadline = ContinuousClock.now + Self.copyTimeout
        while pasteboard.changeCount == changeCount || pasteboard.string(forType: .string) == nil,
              ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(15))
        }
        guard pasteboard.changeCount != changeCount else {
            restoreAfterLateCopy(snapshot, unchangedSince: changeCount)
            return nil
        }

        // Finder copies the files selected in it, with their names as text.
        let copiedFiles = pasteboard.types?.contains(.fileURL) ?? false
        let text = pasteboard.string(forType: .string)
        snapshot.restore(to: pasteboard)
        guard !copiedFiles, let text, !text.isEmpty else { return nil }
        return text
    }

    /// An app that copies after the wait would leave the selection on the
    /// clipboard; the user's contents go back if it does, soon after.
    private func restoreAfterLateCopy(_ snapshot: ClipboardSnapshot, unchangedSince changeCount: Int) {
        Task { [pasteboard] in
            let deadline = ContinuousClock.now + Self.lateCopyTimeout
            while pasteboard.changeCount == changeCount, ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard pasteboard.changeCount != changeCount else { return }
            // Let the copy finish writing before putting the contents back.
            try? await Task.sleep(for: .milliseconds(100))
            snapshot.restore(to: pasteboard)
        }
    }

    private func pasteKeepingTranscript(
        _ text: String,
        into targetApplication: NSRunningApplication?,
        usesSharedClipboard: Bool
    ) async throws {
        copyToClipboard(text)

        if usesSharedClipboard {
            // Parallels synchronizes the host pasteboard with the guest
            // asynchronously. Pasting immediately can insert stale guest
            // clipboard contents instead of the new transcript.
            try? await Task.sleep(for: .milliseconds(1_500))
        }

        do {
            if usesSharedClipboard {
                if !pasteUsingApplicationMenu(targetApplication) {
                    try sendParallelsPasteCommand()
                }
            } else {
                try sendPasteCommand()
            }
        } catch {
            guard insertTextUsingAccessibility(text) else {
                throw error
            }
        }
    }

    private func restoreAfterTargetReads(
        owner: TranscriptPasteboardOwner,
        changeCount: Int,
        pasteSentAt: ContinuousClock.Instant
    ) async {
        let deadline = pasteSentAt + Self.restoreTimeout

        while true {
            try? await Task.sleep(for: .milliseconds(25))
            // Cancelled when another paste or copy settled this restore.
            guard !Task.isCancelled else { return }

            let now = ContinuousClock.now
            // Reads before ⌘V come from apps reacting to the clipboard change
            // itself, not from the paste target.
            let targetFinishedReading = owner.lastTextReadAt.map {
                $0 >= pasteSentAt && now - $0 >= Self.quietPeriodAfterRead
            } ?? false
            // pasteboardChangedOwner may arrive late or not at all, so a
            // newer copy is detected by the change count as well.
            if owner.hasLostOwnership
                || pasteboard.changeCount != changeCount
                || now >= deadline
                || targetFinishedReading {
                break
            }
        }

        settlePendingRestore()
    }

    /// Puts the user's clipboard back now if a paste still holds it.
    func settlePendingRestore() {
        guard let pending = pendingRestore else { return }

        pendingRestore = nil
        pending.task.cancel()
        restoreIfStillOwned(pending.snapshot, owner: pending.owner, changeCount: pending.changeCount)
    }

    private func restoreIfStillOwned(
        _ snapshot: ClipboardSnapshot,
        owner: TranscriptPasteboardOwner,
        changeCount: Int
    ) {
        // If the user copied something since the paste, their copy wins.
        guard !owner.hasLostOwnership, pasteboard.changeCount == changeCount else { return }
        snapshot.restore(to: pasteboard)
    }

    /// Brings `application` to the front unless it already is.
    func activate(_ application: NSRunningApplication?) async {
        guard
            let application,
            !application.isTerminated,
            application.bundleIdentifier != Bundle.main.bundleIdentifier,
            // Usually still frontmost: Flow Type never takes focus while
            // dictating, and waiting for an activation that is not needed
            // added 150 ms to every paste.
            !application.isActive
        else {
            return
        }

        application.activate(options: [.activateIgnoringOtherApps])
        try? await Task.sleep(for: .milliseconds(150))
    }

    /// A ⌘V sent while ⌃, ⌥ or ⇧ is still held, as it is right after ⌃⌥V,
    /// would merge into another shortcut in some apps. Waits up to a second
    /// for them to be let go.
    private func waitForModifierRelease() async {
        let deadline = ContinuousClock.now + .seconds(1)
        while !CGEventSource.flagsState(.combinedSessionState).isDisjoint(with: [.maskControl, .maskAlternate, .maskShift]),
              ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    private func isParallelsApplication(_ application: NSRunningApplication?) -> Bool {
        guard let application else { return false }

        let bundleIdentifier = application.bundleIdentifier?.lowercased() ?? ""
        let executableName = application.executableURL?.lastPathComponent.lowercased() ?? ""
        return bundleIdentifier.contains("parallels") || executableName.hasPrefix("prl_")
    }

    private func pasteUsingApplicationMenu(_ application: NSRunningApplication?) -> Bool {
        guard let application else { return false }

        guard
            let menuBar = AXUIElementCreateApplication(application.processIdentifier).element(kAXMenuBarAttribute),
            let editMenuBarItem = menuBar.children.first(where: { $0.string(kAXTitleAttribute) == "Edit" }),
            let editMenu = editMenuBarItem.children.first,
            let pasteMenuItem = editMenu.children.first(where: { $0.string(kAXTitleAttribute) == "Paste" })
        else {
            return false
        }

        return AXUIElementPerformAction(pasteMenuItem, kAXPressAction as CFString) == .success
    }

    private func insertTextUsingAccessibility(_ text: String) -> Bool {
        AXUIElement.focused(in: nil)?.replaceSelection(with: text) ?? false
    }

    private func copyToClipboard(_ text: String) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    private func sendPasteCommand() throws {
        try postKey(CGKeyCode(kVK_ANSI_V), flags: .maskCommand)
    }

    /// Presses Return once the app has taken the pasted text. Electron apps
    /// paste asynchronously, and a Return before that would send the
    /// message without it.
    func pressReturnAfterPaste() async throws {
        let deadline = ContinuousClock.now + Self.pasteReadTimeout
        while let pending = pendingRestore, !pending.isReadByTarget, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        // The app reads the text before it puts it into the field.
        try? await Task.sleep(for: Self.returnDelayAfterRead)
        try postKey(CGKeyCode(kVK_Return), flags: [])
    }

    /// Presses Backspace `count` times in the focused app.
    func deleteBackward(count: Int) throws {
        for _ in 0..<count {
            try postKey(CGKeyCode(kVK_Delete), flags: [])
        }
    }

    private func postKey(_ virtualKey: CGKeyCode, flags: CGEventFlags) throws {
        let source = CGEventSource(stateID: .combinedSessionState)
        guard
            let keyDown = CGEvent(keyboardEventSource: source, virtualKey: virtualKey, keyDown: true),
            let keyUp = CGEvent(keyboardEventSource: source, virtualKey: virtualKey, keyDown: false)
        else {
            throw PasteError.eventCreationFailed
        }

        for event in [keyDown, keyUp] {
            event.flags = flags
            event.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventMarker)
            event.post(tap: .cghidEventTap)
        }
    }

    private func sendParallelsPasteCommand() throws {
        let source = CGEventSource(stateID: .hidSystemState)
        guard
            let commandDown = CGEvent(keyboardEventSource: source, virtualKey: 0x37, keyDown: true),
            let keyDown = CGEvent(keyboardEventSource: source, virtualKey: 0x09, keyDown: true),
            let keyUp = CGEvent(keyboardEventSource: source, virtualKey: 0x09, keyDown: false),
            let commandUp = CGEvent(keyboardEventSource: source, virtualKey: 0x37, keyDown: false)
        else {
            throw PasteError.eventCreationFailed
        }

        commandDown.flags = .maskCommand
        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        commandUp.flags = []
        for event in [commandDown, keyDown, keyUp, commandUp] {
            event.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventMarker)
        }

        // Parallels forwards physical key transitions to the guest. A V event
        // carrying only maskCommand loses the modifier and types a literal V.
        commandDown.post(tap: .cghidEventTap)
        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
        commandUp.post(tap: .cghidEventTap)
    }
}
