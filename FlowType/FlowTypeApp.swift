//
//  FlowTypeApp.swift
//  FlowType
//
//  Created by olchu on 25. 5. 2026..
//

import SwiftUI

@main
struct FlowTypeApp: App {
    @StateObject private var appState = AppState()
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra {
            MenuBarView()
                .environmentObject(appState)
        } label: {
            Image("statusbar")
                .accessibilityLabel("Flow Type")
                .background(WindowRouter(appState: appState))
        }
        .menuBarExtraStyle(.menu)

        Window("Flow Type Settings", id: WindowID.settings) {
            SettingsView()
                .environmentObject(appState)
        }
        // No title bar strip: each page shows its own large title, and the
        // window buttons sit over the sidebar.
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 820, height: 620)
        .windowResizability(.contentMinSize)

        Window("History", id: WindowID.history) {
            HistoryView(history: appState.history)
                .environmentObject(appState)
        }
        .defaultSize(width: 560, height: 520)

        Window("Wave Tuner", id: WindowID.waveTuner) {
            WaveTunerView()
                .environmentObject(appState)
        }
        .defaultSize(width: 860, height: 760)
        .windowResizability(.contentMinSize)
    }
}

/// The scene IDs of the app's windows.
enum WindowID {
    static let settings = "settings"
    static let history = "history"
    static let waveTuner = "wave-tuner"
}

extension OpenWindowAction {
    /// Opens the window in front of the app in use.
    func inFront(id: String) {
        self(id: id)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }
}

/// Opens and closes windows for code outside views: the settings at launch
/// for `--open-settings`, and the history for ⌃⌥H. It sits in the menu bar
/// label, the one view drawn at launch: that takes SwiftUI's `openWindow`,
/// and on macOS 14 no scene can open itself.
private struct WindowRouter: View {
    /// The label can appear again, after a display change for one; the
    /// settings open only the first time.
    private static var hasOpenedSettings = false
    let appState: AppState
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        Color.clear
            .task {
                guard LaunchArguments.opensSettings, !Self.hasOpenedSettings else { return }
                Self.hasOpenedSettings = true
                openWindow.inFront(id: WindowID.settings)
            }
            .onReceive(appState.historyRequests) {
                toggleHistory()
            }
    }

    /// Shows the history in front of everything, or closes it and goes back
    /// to the app the user was in if it is already in front.
    private func toggleHistory() {
        // The confirmation for clearing it is a sheet with a window of its own.
        guard NSApp.isActive,
              let keyWindow = NSApp.keyWindow.map({ $0.sheetParent ?? $0 }),
              let identifier = keyWindow.identifier?.rawValue,
              // SwiftUI names a scene's windows "<id>-AppWindow-<n>".
              identifier == WindowID.history || identifier.hasPrefix(WindowID.history + "-")
        else {
            openWindow.inFront(id: WindowID.history)
            return
        }

        // Settings left open stay in front instead.
        let isOnlyWindow = !NSApp.windows.contains { $0 !== keyWindow && $0.isVisible && $0.canBecomeMain }
        dismissWindow(id: WindowID.history)
        if isOnlyWindow {
            appState.returnToLastApplication()
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    #if DEBUG
    private static var demoIndicator: FloatingIndicatorController?

    /// `--demo-words`: the words of `text` arrive one by one next to the
    /// Aurora, as if spoken, then the line leaves as at the end of a
    /// dictation and the app quits.
    @MainActor
    private static func playDemoWords(_ text: String) {
        let indicator = FloatingIndicatorController()
        demoIndicator = indicator
        let appearance = IndicatorAppearance(style: .aurora, waveColor: .blue, auroraPalette: .nebula)
        _ = indicator.beginPositioning(appearance: appearance, showsWords: true)
        Task {
            indicator.setPreviewText("")
            try? await Task.sleep(for: .seconds(1))
            let words = text.split(separator: " ")
            for count in words.indices.map({ $0 + 1 }) {
                indicator.setPreviewText(words.prefix(count).joined(separator: " "))
                try? await Task.sleep(for: .milliseconds(LaunchArguments.demoInterval))
            }
            try? await Task.sleep(for: .seconds(1))
            _ = indicator.endPositioning(keeps: false)
            indicator.update(for: .ready, isModelLoading: false, appearance: appearance)
            try? await Task.sleep(for: .seconds(2))
            NSApplication.shared.terminate(nil)
        }
    }
    #endif

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let appearance = LaunchArguments.appearance {
            NSApp.appearance = appearance
        }

        #if DEBUG
        if LaunchArguments.demoActions {
            let indicator = FloatingIndicatorController()
            Self.demoIndicator = indicator
            let appearance = IndicatorAppearance(style: .aurora, waveColor: .blue, auroraPalette: .nebula)
            _ = indicator.beginPositioning(appearance: appearance, showsWords: false)
            let actions: [IndicatorAction] = [.pasteLast, .takeBack, .history, .redo(.gigaAM), .redo(.balanced)]
            Task {
                try? await Task.sleep(for: .seconds(1))
                indicator.showActionsForDemo(actions, picked: .redo(.gigaAM))
                try? await Task.sleep(for: .seconds(3))
                NSApplication.shared.terminate(nil)
            }
            return
        }
        if let (dictated, edited) = LaunchArguments.checkedCorrection {
            let correction = CorrectionLearner.correction(of: dictated, into: edited)
            print(correction.map { "learns \($0.heard) -> \($0.written)" } ?? "learns nothing")
            NSApplication.shared.terminate(nil)
            return
        }
        if let path = LaunchArguments.otherAudioReport {
            Task {
                var report = "permission=\(OtherAudioListener.permission)\n"
                for _ in 1...3 {
                    let start = ContinuousClock.now
                    let listening = Task { await OtherAudioListener.waitForSound() }
                    // Silence is waited out for a second.
                    let timeout = Task {
                        try? await Task.sleep(for: .seconds(1))
                        listening.cancel()
                    }
                    let hears = await listening.value
                    timeout.cancel()
                    report += "hearsSound=\(String(describing: hears)) took=\(start.duration(to: .now))\n"
                }
                try? report.write(toFile: path, atomically: true, encoding: .utf8)
                NSApplication.shared.terminate(nil)
            }
            return
        }
        if let text = LaunchArguments.demoWords {
            Self.playDemoWords(text)
            return
        }
        #endif

        if let styleName = LaunchArguments.recordedIndicator {
            let output = URL(filePath: LaunchArguments.recordOutput)
            do {
                let count = try IndicatorRecorder.record(
                    styleName, color: LaunchArguments.indicatorColor,
                    scale: LaunchArguments.recordScale,
                    background: LaunchArguments.recordBackground, to: output
                )
                print("Wrote \(count) frames to \(output.path).")
                NSApplication.shared.terminate(nil)
            } catch {
                fputs("Could not record the indicator: \(error.localizedDescription)\n", stderr)
                exit(EXIT_FAILURE)
            }
            return
        }

        if let request = LaunchArguments.aiRequest {
            Task {
                let settings = SettingsStorageService().load()
                let service = TranscriptCleanupService()
                let external = AppState.externalLLMConfiguration(
                    settings, apiKey: AppState.externalLLMAPIKey(for: settings.externalLLM.provider)
                )
                // The AI key doesn't wait for the model on this Mac; this does.
                if !external.isConnected {
                    try? await service.prewarmLocalLLM(model: Self.cleanupModelArgument)
                }
                let start = ContinuousClock.now
                do {
                    let answer = try await service.assist(
                        AssistantPrompt.Request(instruction: request, selection: LaunchArguments.aiSelection),
                        localModel: Self.cleanupModelArgument,
                        external: external
                    )
                    print(answer)
                    print("ai=\(start.duration(to: .now).formatted(.units(allowed: [.seconds, .milliseconds])))")
                    NSApplication.shared.terminate(nil)
                } catch {
                    fputs("\(AIRequestFailure(underlying: error).localizedDescription)\n", stderr)
                    exit(EXIT_FAILURE)
                }
            }
            return
        }

        if let transcript = LaunchArguments.cleanupTranscript {
            Task {
                let service = TranscriptCleanupService()
                let settings = SettingsStorageService().load()
                let mode = LaunchArguments.cleanupMode ?? .localLLM
                if mode == .localLLM {
                    try? await service.prewarmLocalLLM(model: Self.cleanupModelArgument)
                }
                let start = ContinuousClock.now
                let result = await service.clean(
                    transcript, mode: mode, model: Self.cleanupModelArgument,
                    // The Keychain only when the key is needed.
                    external: AppState.externalLLMConfiguration(
                        settings,
                        apiKey: mode == .externalLLM ? AppState.externalLLMAPIKey(for: settings.externalLLM.provider) : ""
                    ),
                    rules: settings.textRules(snippets: [])
                )
                let elapsed = start.duration(to: .now)
                print(result.text)
                print("decision=\(result.decision)")
                print("cleanup=\(elapsed.formatted(.units(allowed: [.milliseconds])))")
                NSApplication.shared.terminate(nil)
            }
            return
        }

        guard LaunchArguments.prewarmsCleanupModel else { return }

        Task {
            do {
                try await TranscriptCleanupService().prewarmLocalLLM(model: Self.cleanupModelArgument)
                print("Cleanup model is ready.")
                NSApplication.shared.terminate(nil)
            } catch {
                fputs("Could not prewarm cleanup model: \(error.localizedDescription)\n", stderr)
                exit(EXIT_FAILURE)
            }
        }
    }

    /// The `--cleanup-model` one, or the saved setting.
    private static var cleanupModelArgument: CleanupLLMModel {
        LaunchArguments.cleanupModel ?? SettingsStorageService().load().cleanupModel
    }
}
