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

    /// The flag the key sets on other keys pressed while it is held.
    var flag: CGEventFlags {
        switch self {
        case .fn: .maskSecondaryFn
        case .rightOption: .maskAlternate
        case .rightCommand: .maskCommand
        case .rightControl: .maskControl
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

/// A key taken away from the frontmost app while a dictation is on.
enum InterceptedKey {
    case escape
    /// Return, or Enter on the keypad or as Fn-Return.
    case returnKey

    init?(keyCode: Int64) {
        switch keyCode {
        case Int64(kVK_Escape): self = .escape
        case Int64(kVK_Return), Int64(kVK_ANSI_KeypadEnter): self = .returnKey
        default: return nil
        }
    }
}

/// What a held key is for: dictating, or asking the AI.
enum HeldKeyRole: CaseIterable {
    case dictation
    case ai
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
        didSet { releaseIfChanged(.dictation, from: oldValue) }
    }
    /// The key held to ask the AI; nil when it's off.
    var aiKey: DictationKey? {
        didSet { releaseIfChanged(.ai, from: oldValue) }
    }
    /// With the key's role and the time of the event, in seconds of system
    /// uptime. It can be well before the call: this runs on the main
    /// thread, which starting the recording can hold up for a slow
    /// microphone.
    var onKeyDown: ((HeldKeyRole, TimeInterval) -> Void)?
    var onKeyUp: ((HeldKeyRole, TimeInterval) -> Void)?
    var onInterceptedKey: ((InterceptedKey) -> Void)?
    var onHotKey: ((GlobalHotKey) -> Void)?
    /// A key or a mouse button the user pressed, not one Flow Type posted:
    /// the cursor may have moved away from the last dictation.
    var onUserInput: (() -> Void)?

    /// Without the ones another app already holds.
    var registeredHotKeys: Set<GlobalHotKey> {
        Set(hotKeys.keys)
    }

    /// These keys are taken away from the frontmost app and reported
    /// through `onInterceptedKey`. Meant for the length of a dictation only:
    /// taking keys away needs an active tap, and while it is enabled it holds
    /// every key press in the system until this app's main thread has looked
    /// at it.
    var interceptedKeys: Set<InterceptedKey> = [] {
        didSet {
            updateInterceptionTap()
        }
    }

    private var keyTap: EventTap?
    /// Created on the first dictation and enabled only while keys are
    /// intercepted.
    private var interceptionTap: EventTap?
    /// Whether the interception tap is on. Switched only when this changes:
    /// switching a tap off reports .tapDisabledByUserInput to the tap
    /// itself, and answering that by switching it off again would loop.
    private var isInterceptionTapEnabled = false
    /// The held keys that are down.
    private var pressed: Set<HeldKeyRole> = []
    /// Carbon hotkeys: they take their keys away from every app without an
    /// event tap, so they cost nothing until pressed.
    private var hotKeys: [GlobalHotKey: EventHotKeyRef] = [:]
    private var hotKeyHandler: EventHandlerRef?
    /// The key codes of swallowed presses, until their release, so the
    /// auto-repeats and the release don't reach the app either.
    private var swallowedKeyCodes: Set<Int64> = []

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
        updateInterceptionTap()
        registerHotKeys()
    }

    func stop() {
        keyTap?.remove()
        interceptionTap?.remove()
        hotKeys.values.forEach { _ = UnregisterEventHotKey($0) }
        hotKeyHandler.map { _ = RemoveEventHandler($0) }

        keyTap = nil
        interceptionTap = nil
        hotKeys = [:]
        hotKeyHandler = nil
        isInterceptionTapEnabled = false
        pressed = []
        swallowedKeyCodes = []
        onKeyDown = nil
        onKeyUp = nil
        onInterceptedKey = nil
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
            updateKeyStates(at: NSEvent(cgEvent: event)?.timestamp ?? ProcessInfo.processInfo.systemUptime) {
                $0.isDown(in: event.flags)
            }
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
            updateKeyStates(at: ProcessInfo.processInfo.systemUptime) { $0.isDown }
        default:
            break
        }
    }

    private func key(for role: HeldKeyRole) -> DictationKey? {
        switch role {
        case .dictation: dictationKey
        case .ai: aiKey
        }
    }

    /// Reports each held key that went down or up, by `isDown`.
    private func updateKeyStates(at time: TimeInterval, isDown: (DictationKey) -> Bool) {
        for role in HeldKeyRole.allCases {
            let isKeyPressed = key(for: role).map(isDown) ?? false
            guard isKeyPressed != pressed.contains(role) else { continue }
            if isKeyPressed {
                pressed.insert(role)
                onKeyDown?(role, time)
            } else {
                pressed.remove(role)
                onKeyUp?(role, time)
            }
        }
    }

    /// Settings are assigned on every change, some of them mid-press: a key
    /// changed while held is let go.
    private func releaseIfChanged(_ role: HeldKeyRole, from oldKey: DictationKey?) {
        guard key(for: role) != oldKey, pressed.remove(role) != nil else { return }
        onKeyUp?(role, ProcessInfo.processInfo.systemUptime)
    }

    private func updateInterceptionTap() {
        // A release lost while the tap was off would otherwise keep the tap
        // on, holding every key press, until the key is pressed again.
        swallowedKeyCodes = swallowedKeyCodes.filter {
            CGEventSource.keyState(.combinedSessionState, key: CGKeyCode($0))
        }

        let isNeeded = !interceptedKeys.isEmpty || !swallowedKeyCodes.isEmpty
        // Retried on each dictation: without this tap the keys just aren't
        // intercepted, dictation still works.
        if isNeeded && interceptionTap == nil && keyTap != nil {
            interceptionTap = makeInterceptionTap()
        }

        // A held key stays intercepted until its release is swallowed too.
        if let interceptionTap, isNeeded != isInterceptionTapEnabled {
            isInterceptionTapEnabled = isNeeded
            interceptionTap.setEnabled(isNeeded)
        }
    }

    private func makeInterceptionTap() -> EventTap? {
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
                    service.handleInterceptionTapEvent(type: type, event: event)
                }
                return swallows ? nil : Unmanaged.passUnretained(event)
            }
        )
    }

    /// Returns whether the event is swallowed.
    private func handleInterceptionTapEvent(type: CGEventType, event: CGEvent) -> Bool {
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        // Keys Flow Type posts itself, as the Return after a paste, are
        // never taken: they are its own, not the user's.
        if type == .keyDown || type == .keyUp,
           event.getIntegerValueField(.eventSourceUserData) == PasteService.syntheticEventMarker {
            return false
        }
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // Off now, whether the system or this app switched it off;
            // switched back on only if it is still needed.
            isInterceptionTapEnabled = false
            updateInterceptionTap()
            return false

        case .keyDown:
            guard let key = InterceptedKey(keyCode: keyCode), !isShortcut(key, event: event) else {
                return false
            }

            // A fresh press while still swallowing means the release was lost
            // while the tap was off; treat it as a new press.
            let isAutorepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            if swallowedKeyCodes.contains(keyCode) && isAutorepeat {
                return true
            }

            guard interceptedKeys.contains(key) else {
                swallowedKeyCodes.remove(keyCode)
                updateInterceptionTap()
                return false
            }

            swallowedKeyCodes.insert(keyCode)
            // Run after the callback returns: cancelling stops the recorder,
            // and the active tap holds every key press until it's done.
            Task {
                self.onInterceptedKey?(key)
            }
            return true

        case .keyUp:
            guard swallowedKeyCodes.remove(keyCode) != nil else {
                return false
            }
            updateInterceptionTap()
            return true

        default:
            return false
        }
    }

    /// Return with a modifier is the app's own shortcut, as Shift-Return for
    /// a new line; the held dictation key doesn't count.
    private func isShortcut(_ key: InterceptedKey, event: CGEvent) -> Bool {
        guard key == .returnKey else { return false }
        let held = pressed.compactMap { self.key(for: $0)?.flag }
        let modifiers = event.flags
            .intersection([.maskShift, .maskAlternate, .maskCommand, .maskControl])
            .subtracting(CGEventFlags(held))
        return !modifiers.isEmpty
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
