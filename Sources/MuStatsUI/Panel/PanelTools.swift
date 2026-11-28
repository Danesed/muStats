import SwiftUI
import MuStatsKit

/// The Tools tab: the things μStats *does* rather than the things it measures.
///
/// One home for actions, kept out of the Now tab because a reading and a switch are
/// not the same object: the readings answer "how is the Mac", these answer "do this
/// for me". Everything here is on-demand: a tool that is off costs no sampling, no
/// helper, no redraws.
///
/// Every tool is built like the faceplate of the thing it replaces, a wind-up timer
/// or a blower control: what it is doing now, set large; under it one lever on a
/// printed scale, across the whole width of the card; then a sentence. The lever is
/// the whole control: no switch beside it saying the same.
struct PanelTools: View {
    let settings: SettingsStore
    /// Absent in the offscreen renderer, which holds no assertions and talks to no
    /// helper. The controls still draw, from the settings alone.
    var powerTools: PowerTools?
    /// Renderer only (`MUSTATS_RENDER_FANS=1`): readings to draw the installed state
    /// without a helper, so the site and the reviews can see it.
    var sampleFans: FanStatus?
    /// Whether the panel is on screen. A closed panel's views live on for up to 30
    /// seconds before the window is released, and nothing here should run for them:
    /// no fan polls, no countdown redraws.
    var live = true

    /// `MUSTATS_RENDER_FANS=1`: two fans as the helper reports them at 40%.
    static var renderSample: FanStatus? {
        guard ProcessInfo.processInfo.environment["MUSTATS_RENDER_FANS"] != nil else { return nil }
        return FanStatus(percent: 40, fans: [
            .init(index: 0, rpm: 2604, mode: 1, minRPM: 1200, maxRPM: 4710),
            .init(index: 1, rpm: 2742, mode: 1, minRPM: 1300, maxRPM: 4980),
        ])
    }

    static var fanControlSupported: Bool {
        #if arch(arm64)
        return true
        #else
        return false
        #endif
    }

    @Environment(\.processActions) private var processActions
    @State private var working = false
    @State private var installError: String?
    /// The stop under the finger while a lever is dragged, shown in the tool's readout.
    @State private var awakePreview: Int?
    @State private var fanPreview: Int?
    /// The lid switch was turned on with no helper to carry it out: the setting
    /// waits, and the row asks for the set up instead.
    @State private var lidAsked = false

    var body: some View {
        VStack(alignment: .leading, spacing: Design.Space.m) {
            keepAwake
            // Fan control writes Apple silicon's format only (see the helper), so an
            // Intel Mac is not offered a lever that cannot work.
            if Self.fanControlSupported {
                Rectangle()
                    .fill(Design.Palette.separator)
                    .frame(height: Design.Space.hairline)
                fans
            } else if helperInstalled {
                // With no fan tool to carry it, the way out of the helper sits here.
                if let installError { WarningLine(text: installError) }
                helperAction(outdated: false)
            }
            efficiencyCores
            // Process taps need macOS 14.4: before it the tool is not offered.
            if AppVolumeController.isSupported {
                Rectangle()
                    .fill(Design.Palette.separator)
                    .frame(height: Design.Space.hairline)
                SoundTool(settings: settings, sound: powerTools?.sound,
                          sample: powerTools == nil ? SoundTool.renderSample : nil,
                          live: live)
            }
        }
        .padding(.horizontal, Design.Space.l)
        .padding(.vertical, Design.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        // The fan readings are live only while someone is looking at them: the loop
        // ends when the panel closes and starts again when it opens.
        .task(id: live) {
            guard live else { return }
            // Once per opening, so the count below does not include what has exited.
            processActions?.efficiency?.prune()
            // The lid switch needs to know about the helper on an Intel Mac too.
            powerTools?.checkFanHelper()
            guard Self.fanControlSupported else { return }
            await powerTools?.watchFans()
        }
    }

    // MARK: Efficiency cores

    /// The other end of a row's "Move to Efficiency Cores": how many processes are
    /// there, and one way back for all of them. Absent until something was moved.
    @ViewBuilder
    private var efficiencyCores: some View {
        if let efficiency = processActions?.efficiency, !efficiency.entries.isEmpty {
            let count = efficiency.entries.count
            Rectangle()
                .fill(Design.Palette.separator)
                .frame(height: Design.Space.hairline)
            HStack(alignment: .firstTextBaseline, spacing: Design.Space.s) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(localizing: ProcessActionCopy.markerTitle())
                        .font(Design.Text.label)
                        .foregroundStyle(Design.Palette.secondaryText)
                    Text(count == 1 ? String(localized: "1 process") : String(localized: "\(count) processes"))
                        .font(.system(size: 15, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Design.Palette.primaryText)
                }
                Spacer(minLength: 0)
                Button("Restore All") { efficiency.restoreAll() }
                    .controlSize(.small)
                    .help("Puts every process back at its normal priority. μStats also does this when it quits.")
            }
            .accessibilityElement(children: .contain)
        }
    }

    // MARK: Keep awake

    /// Redrawn once a second only while a timed session runs, so the lever walks back
    /// as the time goes; Off and Always draw once and stay.
    @ViewBuilder
    private var keepAwake: some View {
        let general = settings.settings.general
        // One TimelineView in every state, its period long when nothing counts down:
        // two branches would rebuild the lever, and lose the drag, the moment a
        // preview starts.
        let counting = live && general.keepAwake && general.keepAwakeUntil != nil && awakePreview == nil
        TimelineView(.periodic(from: .now, by: counting ? 1 : 3600)) { context in
            keepAwakeTool(now: context.date)
        }
    }

    private func keepAwakeTool(now: Date) -> some View {
        let general = settings.settings.general
        // While the lever is held, the clock time the session would run to: people
        // pick "until six" as often as "for three hours".
        let end = awakePreview.map { KeepAwakeScale.end(ofStop: $0, from: Date()) }
            ?? (general.keepAwake ? general.keepAwakeUntil : nil)
        return VStack(alignment: .leading, spacing: Design.Space.s) {
            ToolReadout(title: "Keep the Mac awake",
                        value: awakePreview.map(KeepAwakeScale.name) ?? KeepAwakeScale.status(general, now: now),
                        lit: general.keepAwake || awakePreview != nil) {
                if let end {
                    Text("until \(end.formatted(date: .omitted, time: .shortened))")
                        .font(Design.Text.label.monospacedDigit())
                        .foregroundStyle(Design.Palette.secondaryText)
                }
            }
            // No sentence under the scale: the reading above already says Off, a
            // time left or Always, and the same thing twice is what made it tall.
            StopSlider(count: KeepAwakeScale.count,
                       position: KeepAwakeScale.position(general, now: now),
                       label: "Keep the Mac awake",
                       marks: KeepAwakeScale.marks,
                       pocket: .trailing,
                       valueText: KeepAwakeScale.name,
                       onPreview: { awakePreview = $0 },
                       onCommit: { KeepAwakeScale.apply($0, to: settings) })
            lidClosed(general)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }

    // MARK: Lid closed

    /// Part of keeping awake, not a tool of its own: it does nothing without a
    /// session above it. A closed lid is forced sleep, which only root can hold off,
    /// so a Mac without the helper is asked for the set up when the switch goes on.
    private func lidClosed(_ general: GeneralSettings) -> some View {
        let needsHelper = powerTools?.lidClosedNeedsHelper ?? false
        let asking = needsHelper && (lidAsked || general.keepAwakeLidClosed)
        let isOn = Binding<Bool>(
            get: { general.keepAwakeLidClosed || (needsHelper && lidAsked) },
            set: { wanted in
                if wanted, needsHelper {
                    lidAsked = true
                } else {
                    lidAsked = false
                    settings.update { $0.general.keepAwakeLidClosed = wanted }
                }
            })
        let note = String(localized: "The Mac keeps running shut, even in a bag. It stops on its own at \(PowerTools.lidClosedBatteryFloor)% battery or when the Mac gets hot.")
        return VStack(alignment: .leading, spacing: Design.Space.xs) {
            HStack(alignment: .center, spacing: Design.Space.m) {
                Text("Also with the lid closed")
                    .font(Design.Text.rowTitle)
                    .foregroundStyle(Design.Palette.primaryText)
                Spacer(minLength: Design.Space.m)
                Toggle("Keep awake with the lid closed", isOn: isOn)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .labelsHidden()
            }
            // The warning is read when it applies, with the switch on; off, it waits
            // behind the pointer instead of taking two lines of the panel.
            .help(note)
            if isOn.wrappedValue { ToolNote(note) }
            if asking {
                ToolNote(String(localized: "A closed lid forces sleep, and only root can hold that off. This needs a small helper, installed once. macOS asks for your password."))
                if let installError, !Self.fanControlSupported { WarningLine(text: installError) }
                helperAction(outdated: powerTools?.fanHelperOutdated ?? false)
                    .padding(.top, Design.Space.xxs)
            }
            if let notice = powerTools?.lidClosedNotice { WarningLine(text: notice) }
        }
    }

    // MARK: Fans

    @ViewBuilder
    private var fans: some View {
        if let sampleFans {
            fanTool(status: sampleFans, busy: false, error: nil, ready: true, outdated: false)
        } else if let tools = powerTools, tools.fanHelperInstalled {
            fanTool(status: tools.fanStatus, busy: tools.fanBusy, error: tools.fanError,
                    ready: !tools.fanHelperOutdated, outdated: tools.fanHelperOutdated)
        } else {
            fanTool(status: nil, busy: false, error: nil, ready: false, outdated: false)
        }
    }

    private func fanTool(status: FanStatus?, busy: Bool, error: String?,
                         ready: Bool, outdated: Bool) -> some View {
        let share = sampleFans?.percent ?? settings.settings.general.fanPercent
        let shown = fanPreview.map(FanScale.share) ?? share
        return VStack(alignment: .leading, spacing: Design.Space.s) {
            if ready {
                ToolReadout(title: "Fans",
                            value: FanScale.words(shown),
                            detail: FanScale.speed(shown, status: status),
                            lit: shown > 0) {
                    // What the hardware says, per fan: the lever is the intention,
                    // these lines are the truth. The mode is the SMC's own byte.
                    if let status, !status.fans.isEmpty {
                        Grid(alignment: .leadingFirstTextBaseline,
                             horizontalSpacing: Design.Space.m, verticalSpacing: Design.Space.xxs) {
                            ForEach(status.fans) { fan in
                                GridRow {
                                    Text("Fan \(fan.index + 1)")
                                        .foregroundStyle(Design.Palette.secondaryText)
                                    Text(fan.rpm >= 0 ? "\(fan.rpm.formatted()) rpm" : "–")
                                        .font(Design.Text.caption.monospacedDigit())
                                        .foregroundStyle(Design.Palette.primaryText)
                                        .contentTransition(.numericText())
                                        .gridColumnAlignment(.trailing)
                                    Text(fanModeLabel(fan.mode))
                                        .foregroundStyle(Design.Palette.tertiaryText)
                                }
                            }
                        }
                        .font(Design.Text.caption)
                    }
                }
                StopSlider(count: FanScale.count,
                           position: FanScale.position(share),
                           label: "Fan speed",
                           marks: FanScale.marks,
                           pocket: .leading,
                           valueText: { FanScale.name(FanScale.share($0), status: status) },
                           onPreview: { fanPreview = $0 },
                           onCommit: { stop in settings.update { $0.general.fanPercent = FanScale.share(stop) } })
                    .disabled(busy)
                if let caption = fanCaption(share: share, busy: busy, ready: ready, outdated: outdated) {
                    ToolNote(caption)
                }
            } else {
                // No lever until there is a helper to carry it out: a greyed one would
                // only repeat what the sentence already says.
                VStack(alignment: .leading, spacing: Design.Space.xs) {
                    Text("Fans")
                        .font(Design.Text.label)
                        .foregroundStyle(Design.Palette.secondaryText)
                    if let caption = fanCaption(share: share, busy: busy, ready: ready, outdated: outdated) {
                        ToolNote(caption)
                    }
                }
            }
            if let error { WarningLine(text: error) }
            if let installError { WarningLine(text: installError) }
            helperAction(outdated: outdated)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }

    // MARK: Helper

    private var helperInstalled: Bool { powerTools?.fanHelperInstalled ?? (sampleFans != nil) }

    /// Set Up when there is no helper, Update when it is the 0.2.4 one, and the small
    /// exit door when it is current: a decision you cannot take back is not one.
    /// Every one of them asks for the password, because the files are root's.
    @ViewBuilder
    private func helperAction(outdated: Bool) -> some View {
        if working {
            ProgressView().controlSize(.small)
        } else if !helperInstalled || outdated {
            Button(outdated ? "Update Helper…" : "Set Up…") { install() }
                .controlSize(.small)
                .disabled(powerTools == nil)
                .help("The helper sets a fan speed from 1 to 100%, holds sleep off with the lid closed, and reports status. Nothing else.")
        } else {
            Button("Remove Helper…") { uninstall() }
                .buttonStyle(.plain)
                .font(Design.Text.caption)
                .foregroundStyle(Design.Palette.accent)
                .disabled(powerTools == nil)
                .help("Unloads the helper and deletes it. macOS asks for your password.")
        }
    }

    private func install() {
        guard let tools = powerTools else { return }
        working = true
        installError = nil
        tools.installFanHelper { outcome in
            working = false
            installError = outcome.failure(String(localized: "The helper was not installed."))
            guard case .installed = outcome else { return }
            tools.refreshFanStatus()
            // The switch that asked for the helper gets what it asked for.
            if lidAsked {
                lidAsked = false
                settings.update { $0.general.keepAwakeLidClosed = true }
            }
        }
    }

    private func uninstall() {
        guard let tools = powerTools else { return }
        working = true
        installError = nil
        tools.uninstallFanHelper { outcome in
            working = false
            installError = outcome.failure(String(localized: "The helper was not removed."))
        }
    }

    /// A sentence only when it says something the reading does not: Auto at rest
    /// needs none.
    private func fanCaption(share: Int, busy: Bool, ready: Bool, outdated: Bool) -> String? {
        if outdated { return String(localized: "This helper is from an older μStats. Update it to use the slider.") }
        if !ready { return String(localized: "Needs a small helper, installed once. Only root can set fan speed, so macOS asks for your password.") }
        if busy { return String(localized: "Taking the fans from the system. This can take up to 10 seconds.") }
        if share > 0 { return String(localized: "Back to Auto when you quit μStats, or if the Mac gets hot.") }
        return nil
    }

    private func fanModeLabel(_ mode: Int) -> String {
        switch mode {
        case 1: return String(localized: "Manual")
        case 0, 3: return String(localized: "Automatic")
        default: return ""
        }
    }
}

/// The top of a tool: its name small, as a faceplate's legend is, and under it what
/// the tool is doing now, large. To the right, on the reading's baseline, whatever
/// the tool knows that the reading does not say.
struct ToolReadout<Aside: View>: View {
    let title: String
    let value: String
    var detail: String?
    /// The tool is doing something: its reading is ink, not grey.
    let lit: Bool
    @ViewBuilder var aside: Aside

    var body: some View {
        HStack(alignment: .lastTextBaseline, spacing: Design.Space.m) {
            VStack(alignment: .leading, spacing: 0) {
                Text(localizing: title)
                    .font(Design.Text.label)
                    .foregroundStyle(Design.Palette.secondaryText)
                HStack(alignment: .firstTextBaseline, spacing: Design.Space.s) {
                    Text(verbatim: value)
                        .font(.system(size: 15, weight: .semibold).monospacedDigit())
                        .foregroundStyle(lit ? Design.Palette.primaryText : Design.Palette.secondaryText)
                        .contentTransition(.numericText())
                    if let detail {
                        Text(verbatim: detail)
                            .font(Design.Text.label.monospacedDigit())
                            .foregroundStyle(Design.Palette.secondaryText)
                            .contentTransition(.numericText())
                    }
                }
                .lineLimit(1)
            }
            Spacer(minLength: 0)
            aside
        }
    }
}

/// The sentence under a control.
struct ToolNote: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(verbatim: text)
            .font(Design.Text.caption)
            .foregroundStyle(Design.Palette.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A problem the user can act on, said once, with the sign that it is one.
struct WarningLine: View {
    let text: String

    var body: some View {
        Label {
            Text(verbatim: text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
        }
        .font(Design.Text.caption)
        .foregroundStyle(Design.Palette.warning)
    }
}
