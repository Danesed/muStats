import SwiftUI
import MuStatsKit

/// The tools: which ones the panel has and in what order, then the ones that can be set
/// from here, and the helper.
struct ToolsPane: View {
    let settings: SettingsStore
    /// Absent in the offscreen renderer: the switches draw, the helper actions are off.
    var powerTools: PowerTools?

    @State private var working = false
    @State private var actionError: String?
    @State private var awakePreview: Int?
    @State private var fanPreview: Int?
    /// The lid switch was turned on with no helper: it shows on while the install
    /// it started runs, and the setting is written only if that succeeds.
    @State private var lidAsked = false

    /// The lever and the time left, redrawn each second only while a timed session runs.
    @ViewBuilder
    private var keepAwake: some View {
        let general = settings.settings.general
        // One TimelineView in every state, its period long when nothing counts down:
        // two branches would rebuild the lever, and lose the drag, mid-drag.
        let counting = general.keepAwake && general.keepAwakeUntil != nil && awakePreview == nil
        TimelineView(.periodic(from: .now, by: counting ? 1 : 3600)) { context in
            keepAwakeRows(now: context.date)
        }
    }

    @ViewBuilder
    private func keepAwakeRows(now: Date) -> some View {
        let general = settings.settings.general
        VStack(alignment: .leading, spacing: Design.Space.m) {
            LabeledContent("Keep the Mac awake") {
                Text(verbatim: awakePreview.map(KeepAwakeScale.name) ?? KeepAwakeScale.status(general, now: now))
                    .monospacedDigit()
                    .foregroundStyle(Design.Palette.secondaryText)
            }
            StopSlider(count: KeepAwakeScale.count,
                       position: KeepAwakeScale.position(general, now: now),
                       label: "Keep the Mac awake",
                       marks: KeepAwakeScale.marks,
                       pocket: .trailing,
                       decides: general.keepAwakeWhile == nil,
                       markFont: Design.Text.caption,
                       valueText: KeepAwakeScale.name,
                       onPreview: { awakePreview = $0 },
                       onCommit: { KeepAwakeScale.apply($0, to: settings) })
        }
    }

    /// On with a helper to carry it out; without one, turning it on starts the set
    /// up, and the switch stays on only if that goes through.
    private var lidClosed: Binding<Bool> {
        let needsHelper = powerTools?.lidClosedNeedsHelper ?? false
        return Binding(
            get: { settings.settings.general.keepAwakeLidClosed || (needsHelper && lidAsked) },
            set: { wanted in
                if wanted, needsHelper {
                    lidAsked = true
                    install()
                } else {
                    lidAsked = false
                    settings.update { $0.general.keepAwakeLidClosed = wanted }
                }
            })
    }

    var body: some View {
        Form {
            PanelTabSections(isShown: settings.binding(\.panel.showsTools),
                             hint: "Drag a tool to move it, or its corner to resize it.") {
                ToolGridEditor(settings: settings)
            }

            Section {
                keepAwake
                LabeledContent("Until an app quits") { AwaitedAppMenu(settings: settings, namesApp: true) }
                Toggle("Keep awake with the lid closed", isOn: lidClosed)
                    .disabled(working)
                if let notice = powerTools?.lidClosedNotice {
                    Label(notice, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(Design.Palette.warning)
                        .font(.callout)
                }
            } header: {
                Text("Keep Awake")
            } footer: {
                SettingsFootnote("With the lid closed, the Mac stays on, also in a bag. This stops at "
                                 + "\(PowerTools.lidClosedBatteryFloor)% battery or if the Mac gets hot.")
            }

            if PanelTool.fans.isAvailable {
                Section {
                    // The lever appears once there is a helper to carry it out: before
                    // that, the Helper row below already says what is missing.
                    if helperReady {
                        VStack(alignment: .leading, spacing: Design.Space.m) {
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
                                       marks: FanScale.marks,
                                       pocket: .leading,
                                       markFont: Design.Text.caption,
                                       valueText: { FanScale.name(FanScale.share($0), status: powerTools?.fanStatus) },
                                       onPreview: { fanPreview = $0 },
                                       onCommit: { stop in settings.update { $0.general.fanPercent = FanScale.share(stop) } })
                                .disabled(powerTools?.fanBusy ?? false)
                        }
                    } else {
                        LabeledContent("Fan speed") {
                            Text("Needs the helper").foregroundStyle(Design.Palette.secondaryText)
                        }
                    }
                    if let message = powerTools?.fanError {
                        Label(message, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(Design.Palette.warning)
                            .font(.callout)
                    }
                } header: {
                    Text("Fans")
                } footer: {
                    SettingsFootnote("The fans go back to Auto when you quit μStats or if the Mac gets hot.")
                }
            }

            if AppVolumeController.isSupported {
                Section {
                    Toggle("A volume and an output for each app", isOn: settings.binding(\.general.soundByAppEnabled))
                    if settings.settings.general.soundByAppEnabled || SoundTool.renderSample != nil {
                        SoundAppList(settings: settings, sound: powerTools?.sound,
                                     apps: powerTools?.sound.apps ?? SoundTool.renderSample ?? [],
                                     denied: powerTools == nil && SoundTool.renderDenied,
                                     roomy: true)
                    }
                } header: {
                    Text("Sound by App")
                } footer: {
                    SettingsFootnote("Lists the apps playing now. A browser is one app. macOS asks for the "
                                     + "System Audio Recording permission: μStats records nothing.")
                }
            }

            Section {
                Toggle("Mute every microphone", isOn: settings.binding(\.general.microphoneMuted))
                if let level = powerTools == nil ? ToolSamples.microphoneLevel : powerTools?.microphoneLevel.level {
                    LabeledContent("Level") {
                        MicrophoneLevelRow(settings: settings, level: level, control: powerTools?.microphoneLevel, roomy: true)
                            .frame(maxWidth: 320)
                    }
                }
                if let open = powerTools?.microphone.open, !open.isEmpty {
                    SettingsCaution(String(localized: "Still on: \(open.joined(separator: ", "))"))
                }
            } header: {
                Text("Microphone")
            } footer: {
                SettingsFootnote("Mute is for every app, and can have a key combination in Shortcuts. "
                                 + "The lock keeps the level when an app changes it. To choose which microphone comes first, "
                                 + "use Microphone Order in Extras.")
            }

            // Its own section, on every Mac: the lid switch needs the helper on an
            // Intel Mac too, where there is no fan tool to keep the row.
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
                if let actionError {
                    Label(actionError, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(Design.Palette.warning)
                        .font(.callout)
                }
            } footer: {
                SettingsFootnote(PanelTool.fans.isAvailable
                                 ? "Sets the fans and keeps the Mac awake with the lid closed. You install it once, with your password."
                                 : "Keeps the Mac awake with the lid closed. You install it once, with your password.")
            }
        }
        .settingsFormStyle()
        .task {
            // The lid switch needs to know about the helper on an Intel Mac too.
            powerTools?.checkFanHelper()
            // The fan speeds are asked for only while this pane is open.
            guard PanelTool.fans.isAvailable else { return }
            await powerTools?.watchFans()
        }
        // The apps playing sound are listed only while this pane is open.
        .task { await powerTools?.sound.watchApps() }
        .task { await powerTools?.microphoneLevel.watch() }
    }

    private var helperInstalled: Bool { powerTools?.fanHelperInstalled ?? false }
    private var helperReady: Bool { helperInstalled && !(powerTools?.fanHelperOutdated ?? false) }

    private func install() {
        guard let powerTools else { lidAsked = false; return }
        working = true
        actionError = nil
        powerTools.installFanHelper { outcome in
            working = false
            actionError = outcome.failure(String(localized: "The helper was not installed."))
            // The switch that started this gets what it asked for, or goes back off.
            if lidAsked, case .installed = outcome {
                settings.update { $0.general.keepAwakeLidClosed = true }
            }
            lidAsked = false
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
