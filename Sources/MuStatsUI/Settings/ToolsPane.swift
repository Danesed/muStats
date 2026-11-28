import SwiftUI
import MuStatsKit

/// The tools, set from the settings window: the same two sliders as the panel's
/// Tools tab, and the fan helper's install and removal with what it is said in full.
/// Whether the tab is in the panel at all is a Panel setting, next to Today and Chip.
struct ToolsPane: View {
    let settings: SettingsStore
    /// Absent in the offscreen renderer: the switches draw, the helper actions are off.
    var powerTools: PowerTools?

    @State private var working = false
    @State private var actionError: String?
    @State private var awakePreview: Int?
    @State private var fanPreview: Int?

    /// The slider and the time left, redrawn each second only while a timed session runs.
    @ViewBuilder
    private var keepAwake: some View {
        let general = settings.settings.general
        // One TimelineView in every state, its period long when nothing counts down:
        // two branches would rebuild the slider, and lose the drag, mid-drag.
        let counting = general.keepAwake && general.keepAwakeUntil != nil && awakePreview == nil
        TimelineView(.periodic(from: .now, by: counting ? 1 : 3600)) { context in
            keepAwakeRows(now: context.date)
        }
    }

    @ViewBuilder
    private func keepAwakeRows(now: Date) -> some View {
        let general = settings.settings.general
        LabeledContent("Keep the Mac awake") {
            Text(verbatim: awakePreview.map(KeepAwakeScale.name) ?? KeepAwakeScale.status(general, now: now))
                .monospacedDigit()
                .foregroundStyle(Design.Palette.secondaryText)
        }
        StopSlider(count: KeepAwakeScale.count,
                   position: KeepAwakeScale.position(general, now: now),
                   label: "Keep the Mac awake",
                   valueText: KeepAwakeScale.name,
                   onPreview: { awakePreview = $0 },
                   onCommit: { KeepAwakeScale.apply($0, to: settings) })
    }

    var body: some View {
        Form {
            Section {
                keepAwake
            } header: {
                Text("Keep Awake")
            } footer: {
                SettingsFootnote("Drag to choose how long the Mac and its display stay on. All the way right "
                                 + "is Always. A timed session survives a restart of μStats and ends on time.")
            }

            if PanelTools.fanControlSupported {
                Section {
                    LabeledContent("Helper") {
                        if working {
                            ProgressView().controlSize(.small)
                        } else if helperInstalled, powerTools?.fanHelperOutdated == true {
                            HStack(spacing: Design.Space.m) {
                                Text("Older version").foregroundStyle(Design.Palette.secondaryText)
                                Button("Update…", action: install)
                            }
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
                    // The speed appears once there is a helper to carry it out: before
                    // that, the Helper row above already says what is missing.
                    if helperInstalled, !(powerTools?.fanHelperOutdated ?? false) {
                        LabeledContent("Fan speed") {
                            Text(verbatim: FanScale.name(fanPreview.map(FanScale.share)
                                                         ?? settings.settings.general.fanPercent,
                                                         status: powerTools?.fanStatus))
                                .monospacedDigit()
                                .foregroundStyle(Design.Palette.secondaryText)
                        }
                        StopSlider(count: FanScale.count,
                                   position: FanScale.position(settings.settings.general.fanPercent),
                                   label: "Fan speed",
                                   valueText: { FanScale.name(FanScale.share($0), status: powerTools?.fanStatus) },
                                   onPreview: { fanPreview = $0 },
                                   onCommit: { stop in settings.update { $0.general.fanPercent = FanScale.share(stop) } })
                            .disabled(powerTools?.fanBusy ?? false)
                    }
                    if let message = actionError ?? powerTools?.fanError {
                        Label(message, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(Design.Palette.warning)
                            .font(.callout)
                    }
                } header: {
                    Text("Fans")
                } footer: {
                    SettingsFootnote("Only root can set fan speed, so this needs a small helper, installed "
                                     + "once with your password. It accepts a speed from 1 to 100% of each fan's "
                                     + "range, auto and status. The fans go back to Auto when you quit μStats, "
                                     + "or if the Mac gets hot.")
                }
            }
        }
        .settingsFormStyle()
        .task {
            // The fan speeds are asked for only while this pane is open.
            guard PanelTools.fanControlSupported else { return }
            await powerTools?.watchFans()
        }
    }

    private var helperInstalled: Bool { powerTools?.fanHelperInstalled ?? false }

    private func install() {
        guard let powerTools else { return }
        working = true
        actionError = nil
        powerTools.installFanHelper { outcome in
            working = false
            actionError = outcome.failure(String(localized: "The helper was not installed."))
        }
    }

    private func uninstall() {
        guard let powerTools else { return }
        working = true
        actionError = nil
        powerTools.uninstallFanHelper { outcome in
            working = false
            actionError = outcome.failure(String(localized: "The helper was not removed."))
        }
    }
}
