import SwiftUI
import MuStatsKit

/// The Tools tab: the things μStats *does* rather than the things it measures.
///
/// One home for actions, kept out of the Now tab because a reading and a switch are
/// not the same object: the readings answer "how is the Mac", these answer "do this
/// for me". Everything here is on-demand: a tool that is off costs no sampling, no
/// helper, no redraws.
///
/// Every tool is one `ToolRow`: a symbol, its name and what it is doing now on the
/// first line, then its one slider across the whole width of the card, then a short
/// sentence. The slider is the whole control: no switch beside it saying the same.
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

    @State private var working = false
    @State private var installError: String?
    /// The stop under the finger while a slider is dragged, shown in the row's status.
    @State private var awakePreview: Int?
    @State private var fanPreview: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: Design.Space.l) {
            keepAwake
            // Fan control writes Apple silicon's format only (see the helper), so an
            // Intel Mac is not offered a slider that cannot work.
            if Self.fanControlSupported {
                Rectangle()
                    .fill(Design.Palette.separator)
                    .frame(height: Design.Space.hairline)
                fans
            }
        }
        .padding(.horizontal, Design.Space.m)
        .padding(.vertical, Design.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        // The fan readings are live only while someone is looking at them: the loop
        // ends when the panel closes and starts again when it opens.
        .task(id: live) {
            guard live, Self.fanControlSupported else { return }
            await powerTools?.watchFans()
        }
    }

    // MARK: Keep awake

    /// Redrawn once a second only while a timed session runs, so the thumb walks back
    /// as the time goes; Off and Always draw once and stay.
    @ViewBuilder
    private var keepAwake: some View {
        let general = settings.settings.general
        // One TimelineView in every state, its period long when nothing counts down:
        // two branches would rebuild the slider, and lose the drag, the moment a
        // preview starts.
        let counting = live && general.keepAwake && general.keepAwakeUntil != nil && awakePreview == nil
        TimelineView(.periodic(from: .now, by: counting ? 1 : 3600)) { context in
            keepAwakeRow(now: context.date)
        }
    }

    private func keepAwakeRow(now: Date) -> some View {
        let general = settings.settings.general
        let status = awakePreview.map(KeepAwakeScale.name) ?? KeepAwakeScale.status(general, now: now)
        return ToolRow(symbol: general.keepAwake ? "cup.and.saucer.fill" : "cup.and.saucer",
                       active: general.keepAwake,
                       title: "Keep the Mac awake",
                       status: status,
                       caption: general.keepAwake
                           ? String(localized: "The Mac and its display stay on.")
                           : String(localized: "Drag to choose how long. All the way right is Always.")) {
            StopSlider(count: KeepAwakeScale.count,
                       position: KeepAwakeScale.position(general, now: now),
                       label: "Keep the Mac awake",
                       valueText: KeepAwakeScale.name,
                       onPreview: { awakePreview = $0 },
                       onCommit: { KeepAwakeScale.apply($0, to: settings) })
        }
    }

    // MARK: Fans

    @ViewBuilder
    private var fans: some View {
        if let sampleFans {
            fanRow(status: sampleFans, busy: false, error: nil, tools: nil, ready: true, outdated: false)
        } else if let tools = powerTools, tools.fanHelperInstalled {
            fanRow(status: tools.fanStatus, busy: tools.fanBusy, error: tools.fanError, tools: tools,
                   ready: !tools.fanHelperOutdated, outdated: tools.fanHelperOutdated)
        } else {
            fanRow(status: nil, busy: false, error: nil, tools: powerTools, ready: false, outdated: false)
        }
    }

    private func fanRow(status: FanStatus?, busy: Bool, error: String?, tools: PowerTools?,
                        ready: Bool, outdated: Bool) -> some View {
        let share = sampleFans?.percent ?? settings.settings.general.fanPercent
        let shown = fanPreview.map(FanScale.share) ?? share
        return ToolRow(symbol: share > 0 ? "fan.fill" : "fan",
                       active: share > 0,
                       title: "Fans",
                       status: ready ? FanScale.name(shown, status: status) : String(localized: "Not set up"),
                       caption: fanCaption(share: share, busy: busy, ready: ready, outdated: outdated)) {
            // No slider until there is a helper to carry it out: a greyed one would
            // only repeat what the status and the sentence below already say.
            if ready {
                StopSlider(count: FanScale.count,
                           position: FanScale.position(share),
                           label: "Fan speed",
                           valueText: { FanScale.name(FanScale.share($0), status: status) },
                           onPreview: { fanPreview = $0 },
                           onCommit: { stop in settings.update { $0.general.fanPercent = FanScale.share(stop) } })
                    .disabled(busy)
            }

            // What the hardware says, per fan: the slider is the intention, these
            // lines are the truth. The mode is the SMC's own byte.
            if ready, let status, !status.fans.isEmpty {
                Grid(alignment: .leading, horizontalSpacing: Design.Space.l, verticalSpacing: Design.Space.xxs) {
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
        } footer: {
            if let error { WarningLine(text: error) }
            if let installError { WarningLine(text: installError) }
            helperAction(tools: tools, installed: tools?.fanHelperInstalled ?? (sampleFans != nil),
                         outdated: outdated)
        }
    }

    /// Set Up when there is no helper, Update when it is the 0.2.4 one, and the small
    /// exit door when it is current: a decision you cannot take back is not one.
    /// Every one of them asks for the password, because the files are root's.
    @ViewBuilder
    private func helperAction(tools: PowerTools?, installed: Bool, outdated: Bool) -> some View {
        if working {
            ProgressView().controlSize(.small)
        } else if !installed || outdated {
            Button(outdated ? "Update Helper…" : "Set Up…") { install(tools) }
                .controlSize(.small)
                .disabled(tools == nil)
                .help("The helper accepts a fan speed from 1 to 100%, auto and status. Nothing else.")
        } else {
            Button("Remove Helper…") { uninstall(tools) }
                .buttonStyle(.plain)
                .font(Design.Text.caption)
                .foregroundStyle(Design.Palette.accent)
                .disabled(tools == nil)
                .help("Unloads the helper and deletes it. macOS asks for your password.")
        }
    }

    private func install(_ tools: PowerTools?) {
        guard let tools else { return }
        working = true
        installError = nil
        tools.installFanHelper { outcome in
            working = false
            installError = outcome.failure(String(localized: "The helper was not installed."))
            if case .installed = outcome { tools.refreshFanStatus() }
        }
    }

    private func uninstall(_ tools: PowerTools?) {
        guard let tools else { return }
        working = true
        installError = nil
        tools.uninstallFanHelper { outcome in
            working = false
            installError = outcome.failure(String(localized: "The helper was not removed."))
        }
    }

    private func fanCaption(share: Int, busy: Bool, ready: Bool, outdated: Bool) -> String {
        if outdated { return String(localized: "This helper is from an older μStats. Update it to use the slider.") }
        if !ready { return String(localized: "Needs a small helper, installed once. Only root can set fan speed, so macOS asks for your password.") }
        if busy { return String(localized: "Taking the fans from the system. This can take up to 10 seconds.") }
        if share > 0 { return String(localized: "Back to Auto when you quit μStats, or if the Mac gets hot.") }
        return String(localized: "macOS sets the fan speed.")
    }

    private func fanModeLabel(_ mode: Int) -> String {
        switch mode {
        case 1: return String(localized: "Manual")
        case 0, 3: return String(localized: "Automatic")
        default: return ""
        }
    }
}

/// One tool: symbol, name and status on a line; then its control across the whole
/// width, a sentence, and whatever the tool needs below.
private struct ToolRow<Control: View, Footer: View>: View {
    let symbol: String
    let active: Bool
    let title: String
    let status: String
    let caption: String
    let control: Control
    let footer: Footer

    init(symbol: String, active: Bool, title: String, status: String, caption: String,
         @ViewBuilder control: () -> Control,
         @ViewBuilder footer: () -> Footer = { EmptyView() }) {
        self.symbol = symbol
        self.active = active
        self.title = title
        self.status = status
        self.caption = caption
        self.control = control()
        self.footer = footer()
    }

    /// The symbol's column, so the lines below line up with the name, not the icon.
    private static var symbolWidth: CGFloat { 18 }

    var body: some View {
        VStack(alignment: .leading, spacing: Design.Space.xs) {
            HStack(spacing: Design.Space.s) {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(active ? Design.Palette.accent : Design.Palette.secondaryText)
                    .frame(width: Self.symbolWidth)
                Text(localizing: title)
                    .font(Design.Text.rowTitle.weight(.medium))
                    .foregroundStyle(Design.Palette.primaryText)
                    .lineLimit(1)
                Spacer(minLength: Design.Space.m)
                Text(verbatim: status)
                    .font(Design.Text.value)
                    .foregroundStyle(active ? Design.Palette.primaryText : Design.Palette.secondaryText)
                    .lineLimit(1)
                    .contentTransition(.numericText())
            }
            VStack(alignment: .leading, spacing: Design.Space.xs) {
                control
                Text(verbatim: caption)
                    .font(Design.Text.caption)
                    .foregroundStyle(Design.Palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                footer
            }
            .padding(.leading, Self.symbolWidth + Design.Space.s)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }
}

/// A problem the user can act on, said once, with the sign that it is one.
private struct WarningLine: View {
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
