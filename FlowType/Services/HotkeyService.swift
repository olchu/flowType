import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation
import IOKit.hidsystem

private extension DictationKey {
    /// Whether `flags` of a modifier change have the key down. The right
    /// and left keys differ only in the flags' device-dependent bits.
    func isDown(in flags: CGEventFlags) -> Bool {
        switch self {
        case .fn: flags.contains(.maskSecondaryFn)
        case .rightOption: flags.rawValue & UInt64(NX_DEVICERALTKEYMASK) != 0
        case .rightCommand: flags.rawValue & UInt64(NX_DEVICERCMDKEYMASK) != 0
        case .rightControl: flags.rawValue & UInt64(NX_DEVICERCTLKEYMASK) != 0
        }
    }

    /// Whether the key is down right now, without an event to tell.
    var isDown: Bool {
        switch self {
        case .fn: CGEventSource.flagsState(.combinedSessionState).contains(.maskSecondaryFn)
        case .rightOption: CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(kVK_RightOption))
        case .rightCommand: CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(kVK_RightCommand))
        case .rightControl: CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(kVK_RightControl))
        }
    }
}

/// The ⌃⌥ shortcuts that work from any app.
enum GlobalHotKey: UInt32, CaseIterable {
    /// Pastes the last dictation again.
    case pasteLast = 1
    /// Shows or hides the history.
    case history = 2

    var label: String {
        switch self {
        case .pasteLast: "⌃⌥V"
        case .history: "⌃⌥H"
        }
    }

    fileprivate var keyCode: Int {
        switch self {
        case .pasteLast: kVK_ANSI_V
        case .history: kVK_ANSI_H
        }
    }
}

@MainActor
final class HotkeyService {
    enum HotkeyError: LocalizedError {
        case eventTapCreationFailed

        var errorDescription: String? {
            switch self {
            case .eventTapCreationFailed:
                "Could not start the global hotkey listener. Grant Accessibility permission and restart Flow Type."
            }
        }
    }

    private struct EventTap {
        let port: CFMachPort
        let source: CFRunLoopSource

        func setEnabled(_ isEnabled: Bool) {
            CGEvent.tapEnable(tap: port, enable: isEnabled)
        }

        func remove() {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            CGEvent.tapEnable(tap: port, enable: false)
            CFMachPortInvalidate(port)
        }
    }

    var dictationKey = DictationKey.fn {
        didSet {
            // Settings are assigned on every change, some of them mid-press.
            if dictationKey != oldValue && isPressed {
                isPressed = false
                onKeyUp?(ProcessInfo.processInfo.systemUptime)
            }
        }
    }
    /// With the time of the event, in seconds of system uptime. It can be
    /// well before the call: this runs on the main thread, which starting
    /// the recording can hold up for a slow microphone.
    var onKeyDown: ((TimeInterval) -> Void)?
    var onKeyUp: ((TimeInterval) -> Void)?
    var onEscape: (() -> Void)?
    var onHotKey: ((GlobalHotKey) -> Void)?
    /// A key or a mouse button the user pressed, not one Flow Type posted:
    /// the cursor may have moved away from the last dictation.
    var onUserInput: (() -> Void)?

    /// Without the ones another app already holds.
    var registeredHotKeys: Set<GlobalHotKey> {
        Set(hotKeys.keys)
    }

    /// While true, Escape is taken away from the frontmost app and reported
    /// through `onEscape`. Meant for the length of a dictation only: taking
    /// keys away needs an active tap, and while it is enabled it holds every
    /// key press in the system until this app's main thread has looked at it.
    var interceptsEscape = false {
        didSet {
            updateEscapeTap()
        }
    }

    private static let escapeKeyCode = Int64(kVK_Escape)

    private var keyTap: EventTap?
    /// Created on the first dictation and enabled only while Escape is
    /// intercepted.
    private var escapeTap: EventTap?
    /// Whether the escape tap is on. Switched only when this changes:
    /// switching a tap off reports .tapDisabledByUserInput to the tap
    /// itself, and answering that by switching it off again would loop.
    private var isEscapeTapEnabled = false
    private var isPressed = false
    /// Carbon hotkeys: they take their keys away from every app without an
    /// event tap, so they cost nothing until pressed.
    private var hotKeys: [GlobalHotKey: EventHotKeyRef] = [:]
    private var hotKeyHandler: EventHandlerRef?
    /// From a swallowed Escape press until its release, so the auto-repeats
    /// and the release don't reach the app either.
    private var isSwallowingEscape = false

    func start() throws {
        guard keyTap == nil else { return }

        let userInput: [CGEventType] = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        guard let keyTap = makeTap(
            events: userInput.reduce(1 << CGEventType.flagsChanged.rawValue) { $0 | 1 << $1.rawValue },
            options: .listenOnly,
            callback: { _, type, event, userInfo in
                if let service = HotkeyService.service(from: userInfo) {
                    Task { @MainActor in
                        service.handleEvent(type: type, event: event)
                    }
                }
                return Unmanaged.passUnretained(event)
            }
        ) else {
            throw HotkeyError.eventTapCreationFailed
        }
        keyTap.setEnabled(true)
        self.keyTap = keyTap
        updateEscapeTap()
        registerHotKeys()
    }

    func stop() {
        keyTap?.remove()
        escapeTap?.remove()
        hotKeys.values.forEach { _ = UnregisterEventHotKey($0) }
        hotKeyHandler.map { _ = RemoveEventHandler($0) }

        keyTap = nil
        escapeTap = nil
        hotKeys = [:]
        hotKeyHandler = nil
        isEscapeTapEnabled = false
        isPressed = false
        isSwallowingEscape = false
        onKeyDown = nil
        onKeyUp = nil
        onEscape = nil
        onHotKey = nil
        onUserInput = nil
    }

    /// Without them the rest of the hotkeys still work, so a key another
    /// app already holds is just left out.
    private func registerHotKeys() {
        var pressed = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userInfo in
                var hotKeyID = EventHotKeyID()
                guard
                    let event,
                    GetEventParameter(
                        event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                        nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID
                    ) == noErr,
                    let service = HotkeyService.service(from: userInfo)
                else {
                    return noErr
                }
                Task { @MainActor in
                    GlobalHotKey(rawValue: hotKeyID.id).map { service.onHotKey?($0) }
                }
                return noErr
            },
            1, &pressed,
            Unmanaged.passUnretained(self).toOpaque(),
            &hotKeyHandler
        )
        for key in GlobalHotKey.allCases {
            var hotKey: EventHotKeyRef?
            let status = RegisterEventHotKey(
                UInt32(key.keyCode), UInt32(controlKey | optionKey), EventHotKeyID(signature: 0, id: key.rawValue),
                GetApplicationEventTarget(), 0, &hotKey
            )
            if status == noErr, let hotKey {
                hotKeys[key] = hotKey
            }
        }
    }

    private func handleEvent(type: CGEventType, event: CGEvent) {
        switch type {
        case .flagsChanged:
            updateKeyState(
                isKeyPressed: dictationKey.isDown(in: event.flags),
                at: NSEvent(cgEvent: event)?.timestamp ?? ProcessInfo.processInfo.systemUptime
            )
        case .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown:
            if event.getIntegerValueField(.eventSourceUserData) != PasteService.syntheticEventMarker {
                onUserInput?()
            }
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // The system switches the tap off when the main thread stalls past
            // the tap timeout. It stays off until re-enabled, which would
            // leave the key dead until the app restarts.
            keyTap?.setEnabled(true)
            // A release that happened while the tap was off was never
            // delivered; without this the recording would never stop.
            updateKeyState(isKeyPressed: dictationKey.isDown, at: ProcessInfo.processInfo.systemUptime)
        default:
            break
        }
    }

    private func updateKeyState(isKeyPressed: Bool, at time: TimeInterval) {
        switch (isPressed, isKeyPressed) {
        case (false, true):
            isPressed = true
            onKeyDown?(time)
        case (true, false):
            isPressed = false
            onKeyUp?(time)
        default:
            break
        }
    }

    private func updateEscapeTap() {
        // A release lost while the tap was off would otherwise keep the tap
        // on, holding every key press, until Escape is pressed again.
        if isSwallowingEscape && !CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(kVK_Escape)) {
            isSwallowingEscape = false
        }

        let isNeeded = interceptsEscape || isSwallowingEscape
        // Retried on each dictation: without this tap Escape just isn't
        // intercepted, dictation still works.
        if isNeeded && escapeTap == nil && keyTap != nil {
            escapeTap = makeEscapeTap()
        }

        // A held Escape stays intercepted until its release is swallowed too.
        if let escapeTap, isNeeded != isEscapeTapEnabled {
            isEscapeTapEnabled = isNeeded
            escapeTap.setEnabled(isNeeded)
        }
    }

    private func makeEscapeTap() -> EventTap? {
        makeTap(
            events: 1 << CGEventType.keyDown.rawValue | 1 << CGEventType.keyUp.rawValue,
            options: .defaultTap,
            callback: { _, type, event, userInfo in
                guard let service = HotkeyService.service(from: userInfo) else {
                    return Unmanaged.passUnretained(event)
                }
                // The tap is on the main run loop, and whether the key is
                // dropped has to be decided before the callback returns.
                let swallows = MainActor.assumeIsolated {
                    service.handleEscapeTapEvent(type: type, event: event)
                }
                return swallows ? nil : Unmanaged.passUnretained(event)
            }
        )
    }

    /// Returns whether the event is swallowed.
    private func handleEscapeTapEvent(type: CGEventType, event: CGEvent) -> Bool {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // Off now, whether the system or this app switched it off;
            // switched back on only if it is still needed.
            isEscapeTapEnabled = false
            updateEscapeTap()
            return false

        case .keyDown:
            guard event.getIntegerValueField(.keyboardEventKeycode) == Self.escapeKeyCode else {
                return false
            }

            // A fresh press while still swallowing means the release was lost
            // while the tap was off; treat it as a new press.
            let isAutorepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            if isSwallowingEscape && isAutorepeat {
                return true
            }

            guard interceptsEscape else {
                isSwallowingEscape = false
                updateEscapeTap()
                return false
            }

            isSwallowingEscape = true
            // Run after the callback returns: cancelling stops the recorder,
            // and the active tap holds every key press until it's done.
            Task {
                self.onEscape?()
            }
            return true

        case .keyUp:
            guard
                event.getIntegerValueField(.keyboardEventKeycode) == Self.escapeKeyCode,
                isSwallowingEscape
            else {
                return false
            }

            isSwallowingEscape = false
            updateEscapeTap()
            return true

        default:
            return false
        }
    }

    nonisolated private static func service(from userInfo: UnsafeMutableRawPointer?) -> HotkeyService? {
        userInfo.map { Unmanaged<HotkeyService>.fromOpaque($0).takeUnretainedValue() }
    }

    /// The tap is created disabled; callers enable it when it should run.
    private func makeTap(
        events: CGEventMask,
        options: CGEventTapOptions,
        callback: CGEventTapCallBack
    ) -> EventTap? {
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: options,
            eventsOfInterest: events,
            callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            return nil
        }

        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0) else {
            CFMachPortInvalidate(port)
            return nil
        }
        CGEvent.tapEnable(tap: port, enable: false)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        return EventTap(port: port, source: source)
    }
}
