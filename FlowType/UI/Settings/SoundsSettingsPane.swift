import SwiftUI

struct SoundsSettingsPane: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        SettingsPage(.sounds) {
            SettingsSection("Feedback") {
                SettingsToggle(
                    "Play feedback sounds",
                    subtitle: "Short cues confirm each step, so you don't need to watch the screen.",
                    isOn: $appState.settings.playsSounds
                )

                PercentSlider(title: "Volume", value: $appState.settings.soundVolume) {
                    appState.previewFeedbackSound()
                }
                .disabled(!appState.settings.playsSounds)
            }

            SettingsSection("While recording", footer: "Music, videos and calls get quieter while you dictate, so they don't play over your voice, and come back when you stop. With System Audio access, the volume is left alone when nothing plays. The volume you set yourself during a dictation stays.") {
                SettingsRow("Other sound") {
                    Picker("Other sound", selection: $appState.settings.otherAudioWhileRecording) {
                        ForEach(OtherAudioWhileRecording.allCases) { option in
                            Text(option.rawValue).tag(option)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }

                if OtherAudioListener.isSupported,
                   appState.settings.otherAudioWhileRecording != .keep,
                   [.notDetermined, .denied].contains(appState.systemAudioPermission) {
                    PermissionRow(
                        systemImage: "speaker.wave.2",
                        title: "Needs System Audio access",
                        detail: "To tell whether anything plays, Flow Type listens, without recording. Until it's allowed, the sound is lowered on every dictation, even when nothing plays.",
                        isGranted: false,
                        actionTitle: appState.systemAudioPermission.requestTitle
                    ) {
                        appState.requestSystemAudioPermission()
                    }
                }
            }

            SettingsSection("Cues", footer: "When sounds are off, the waves react to your voice right away instead of waiting for the start cue to end.") {
                ForEach(FeedbackSound.allCases, id: \.self) { sound in
                    SettingsRow(sound.title) {
                        Button {
                            appState.previewFeedbackSound(sound)
                        } label: {
                            Label("Play", systemImage: "play.fill")
                        }
                        .controlSize(.small)
                        .accessibilityLabel("Play \(sound.title)")
                    }
                }
            }
            .disabled(!appState.settings.playsSounds)
        }
    }
}
