import SwiftUI
import MuStatsKit

/// The tools, set from the settings window: the same two switches as the panel's
/// Tools tab, and the fan helper's install and removal with what it is said in full.
/// Whether the tab is in the panel at all is a Panel setting, next to Today and Chip.
struct ToolsPane: View {
    let settings: SettingsStore
    /// Absent in the offscreen renderer: the switches draw, the helper actions are off.
    var powerTools: PowerTools?

    @State private var working = false
    @State private var actionError: String?

    var body: some View {
        Form {
            Section {
                Toggle("Keep the Mac awake", isOn: settings.binding(\.general.keepAwake))
            } header: {
                Text("Keep Awake")
            } footer: {
                SettingsFootnote("The Mac and its display stay on until you turn this off, also after "
                                 + "μStats restarts. The Mac's own sleep settings apply again once it is off.")
            }

            if PanelTools.fanControlSupported {
                Section {
                    LabeledContent("Helper") {
                        if working {
                            ProgressView().controlSize(.small)
                        } else if helperInstalled {
                            HStack(spacing: Design.Space.m) {
                                Text("Installed").foregroundStyle(Design.Palette.secondaryText)
                                Button("Remove…", action: uninstall)
                                    .disabled(powerTools == nil)
                            }
                        } else {
                            HStack(spacing: Design.Space.m) {
                                Text("Not installed").foregroundStyle(Design.Palette.secondaryText)
                                Button("Set Up…", action: install)
                                    .disabled(powerTools == nil)
                            }
                        }
                    }
                    Toggle("Fans at full speed", isOn: settings.binding(\.general.fansMaximum))
                        .disabled(!helperInstalled)
                    if let message = actionError ?? powerTools?.fanError {
                        Label(message, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(Design.Palette.warning)
                            .font(.callout)
                    }
                } header: {
                    Text("Fans")
                } footer: {
                    SettingsFootnote("Only root can set fan speed, so this needs a small helper, installed "
                                     + "once with your password. It accepts four commands (max, auto, status, "
                                     + "ping) and gives the fans back to macOS when you turn this off or quit μStats.")
                }
            }
        }
        .settingsFormStyle()
        .onAppear { powerTools?.checkFanHelper() }
    }

    private var helperInstalled: Bool { powerTools?.fanHelperInstalled ?? false }

    private func install() {
        guard let powerTools else { return }
        working = true
        actionError = nil
        powerTools.installFanHelper { outcome in
            working = false
            if case .failed(let reason) = outcome {
                actionError = reason.isEmpty ? String(localized: "The helper was not installed.") : reason
            }
        }
    }

    private func uninstall() {
        guard let powerTools else { return }
        working = true
        actionError = nil
        powerTools.uninstallFanHelper { outcome in
            working = false
            if case .failed(let reason) = outcome {
                actionError = reason.isEmpty ? String(localized: "The helper was not removed.") : reason
            }
        }
    }
}
