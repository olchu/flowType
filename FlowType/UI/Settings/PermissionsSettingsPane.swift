import SwiftUI

struct PermissionsSettingsPane: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        SettingsPage(.permissions) {
            SettingsSection("Access") {
                PermissionRow(
                    systemImage: "mic",
                    title: "Microphone",
                    detail: "Records your voice while you dictate. Audio never leaves this Mac.",
                    isGranted: appState.microphonePermission.isGranted,
                    actionTitle: appState.microphonePermission.requestTitle
                ) {
                    appState.requestMicrophonePermission()
                }

                PermissionRow(
                    systemImage: "accessibility",
                    title: "Accessibility",
                    detail: "Listens for the hotkey and pastes the text into other apps.",
                    isGranted: appState.hasAccessibilityPermission,
                    actionTitle: "Open Settings…"
                ) {
                    appState.requestAccessibilityPermission()
                }

                if OtherAudioListener.isSupported {
                    PermissionRow(
                        systemImage: "speaker.wave.2",
                        title: "System Audio",
                        detail: "Optional. Lets Flow Type hear whether music or a video is playing, so it lowers the sound while you dictate only then; without it, the sound is lowered on every dictation. Nothing is recorded.",
                        isGranted: appState.systemAudioPermission.isGranted,
                        actionTitle: appState.systemAudioPermission.requestTitle
                    ) {
                        appState.requestSystemAudioPermission()
                    }
                }

                SettingsRow("Granted in System Settings?", subtitle: "Changes made there are picked up when you come back.") {
                    Button("Check Again") {
                        appState.restartHotkey()
                    }
                }
            }
        }
    }
}

struct PermissionRow: View {
    let systemImage: String
    let title: String
    let detail: String
    let isGranted: Bool
    let actionTitle: String
    let action: () -> Void

    var body: some View {
        SettingsRow(title, subtitle: detail, icon: systemImage) {
            if isGranted {
                StatusBadge("Granted", tone: .positive)
            } else {
                Button(actionTitle, action: action)
                    .buttonStyle(.settingsProminent)
            }
        }
    }
}
