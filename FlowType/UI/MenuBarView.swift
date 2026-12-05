import AppKit
import SwiftUI

struct MenuBarView: View {
    @Environment(\.openWindow) private var openWindow
    @EnvironmentObject private var appState: AppState

    var body: some View {
        VStack(alignment: .leading) {
            Label(appState.menuStatusText, systemImage: appState.status.systemImageName)
                .font(.headline)

            if appState.isModelWarmingUp {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(appState.modelWarmupMessage)
                            .font(.caption)
                            .foregroundStyle(.orange)
                        Spacer()
                        Text("\(Int(appState.modelLoadingProgress * 100))%")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    ProgressView(value: appState.modelLoadingProgress)
                        .tint(.orange)
                }
                .padding(.top, 2)
            }

            Divider()

            Picker(selection: $appState.settings.indicatorStyle) {
                ForEach(IndicatorStyle.allCases) { style in
                    Text(style.rawValue)
                }
            } label: {
                Label(SettingsPane.indicator.title, systemImage: SettingsPane.indicator.systemImage)
            }

            Divider()

            Button {
                openWindow.inFront(id: WindowID.history)
            } label: {
                Label("History...", systemImage: "clock")
            }
            // Only a hint: the menu takes no keys while it is closed.
            .keyboardShortcut(appState.availableHotKeys.contains(.history) ? KeyboardShortcut("h", modifiers: [.control, .option]) : nil)

            Button {
                openWindow.inFront(id: WindowID.settings)
            } label: {
                Label("Settings...", systemImage: "gearshape")
            }

            Button {
                NSApplication.shared.terminate(nil)
            } label: {
                Label("Quit Flow Type", systemImage: "power")
            }
            .keyboardShortcut("q")
        }
        .frame(minWidth: 190)
        .padding(.vertical, 6)
    }
}

#Preview {
    MenuBarView()
        .environmentObject(AppState())
}
