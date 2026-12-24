import SwiftUI
import AppKit
import MuStatsKit

/// The Tools tab: the things μStats *does* rather than the things it measures.
///
/// A tile for each tool the user keeps, in the order and at the size they gave it, as in
/// Control Center. One press on a tile is the whole job; keeping awake and the fans, which
/// can also be set to so much, have an arrow for their lever. A tool that acts on something, a monitor, a disk, a cable, is there only while that
/// something is. Nothing here costs anything while it is off.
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

    /// The stop under the finger while a lever is dragged, shown in the tool's header.
    @State private var awakePreview: Int?
    @State private var fanPreview: Int?
    /// The lid switch was turned on with no helper to carry it out: the setting
    /// waits, and the card asks for the set up instead.
    @State private var lidAsked = false
    @State private var working = false
    @State private var installError: String?
    /// The half-width tile whose lever is out, until the panel closes.
    @State private var opened: PanelTool? = ToolSamples.opened

    private var panel: PanelSettings { settings.settings.panel }
    private var general: GeneralSettings { settings.settings.general }
    private var monitors: MonitorControls { powerTools?.monitors ?? ToolSamples.monitors }
    private var cables: USBCables { powerTools?.cables ?? ToolSamples.cables }
    private var disks: DiskEjector { powerTools?.disks ?? ToolSamples.disks }
    private var secureInput: SecureInput { powerTools?.secureInput ?? ToolSamples.secureInput }

    var body: some View {
        let chosen = panel.visibleTools
        VStack(alignment: .leading, spacing: ToolGrid.gap) {
            if chosen.isEmpty { NoTools() }
            ForEach(ToolGrid.rows(chosen.filter(hasSomethingToActOn), size: size), id: \.self) { row in
                let spans = ToolGrid.spans(row, size: size)
                HStack(spacing: ToolGrid.gap) {
                    ForEach(Array(zip(row, spans)), id: \.0) { tool, span in
                        Group {
                            if size(tool) == .small {
                                small(tool)
                            } else {
                                let isCompact = span < CGFloat(ToolGrid.columns)
                                card(tool)
                                    .environment(\.toolIsCompact, isCompact)
                                    .environment(\.toolExpansion, isCompact ? expansion(of: tool) : nil)
                            }
                        }
                        .frame(width: ToolGrid.width(columns: span))
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .transition(Self.arrival)
                if row.count > 1, let tool = opened, row.contains(tool), expansion(of: tool) != nil {
                    card(tool)
                        .environment(\.toolHeaderIsAbove, true)
                        .transition(Self.arrival)
                }
            }
        }
        .onChange(of: live) { if !live { opened = nil } }
        .padding(.horizontal, Design.Space.s)
        .frame(maxWidth: .infinity, alignment: .leading)
        // Each is followed only while its card can be on screen, and ends with the panel.
        .task(id: live) {
            guard live else { return }
            // The lid switch needs to know about the helper on an Intel Mac too.
            powerTools?.checkFanHelper()
        }
        .task(id: follows(.fans)) {
            if follows(.fans) { await powerTools?.watchFans() }
        }
        .task(id: follows(.monitors)) {
            if follows(.monitors), monitors.isSupported { await powerTools?.monitors.watch() }
        }
        .task(id: follows(.cable)) {
            if follows(.cable) { await powerTools?.cables.watch() }
        }
        .task(id: follows(.disks)) {
            if follows(.disks) { await powerTools?.disks.watch() }
        }
        .task(id: follows(.microphone)) {
            if follows(.microphone) { await powerTools?.microphoneLevel.watch() }
        }
        .task(id: follows(.microphone)) {
            if follows(.microphone) { await powerTools?.appMicrophones.watchApps() }
        }
        .task(id: follows(.secureInput)) {
            if follows(.secureInput) { await powerTools?.secureInput.watch() }
        }
    }

    // MARK: Which, and in what order

    /// A small tile has no room for words, so it grows while its tool has something to say.
    private func size(_ tool: PanelTool) -> ToolSize {
        let chosen = panel.size(of: tool)
        guard chosen == .small else { return chosen }
        let speaks = switch tool {
        case .keepAwake: powerTools?.lidClosedNotice != nil
        case .fans: !fansReady || powerTools?.fanError != nil
        case .microphone: powerTools?.microphone.open.isEmpty == false
        case .disks: disks.entries.contains {
            switch $0.phase {
            case .held, .refused: true
            default: false
            }
        }
        default: false
        }
        return speaks ? .large : .small
    }

    /// The tools with a lever that a half-width tile has no room for.
    private func expansion(of tool: PanelTool) -> ToolExpansion? {
        guard tool == .keepAwake || (tool == .fans && fansReady) || (tool == .microphone && hasMore), size(tool) == .medium else { return nil }
        return ToolExpansion(isOpen: opened == tool) {
            withAnimation(Design.Motion.respectingAccessibility(Design.Motion.disclosure)) {
                opened = opened == tool ? nil : tool
            }
        }
    }

    private var microphoneLevel: Double? {
        powerTools == nil ? ToolSamples.microphoneLevel : powerTools?.microphoneLevel.level
    }
    /// Whether the microphone has anything its half-width tile leaves out.
    private var hasMore: Bool { microphoneLevel != nil || !microphoneApps.isEmpty }

    // MARK: Small tiles

    @ViewBuilder
    private func small(_ tool: PanelTool) -> some View {
        switch tool {
        case .keepAwake:
            SmallToolTile(tool: tool, value: KeepAwakeScale.status(general, now: Date()), lit: general.keepAwake,
                          help: awakeHelp, action: toggleAwake)
        case .fans:
            let share = sampleFans?.percent ?? general.fanPercent
            SmallToolTile(tool: tool, value: FanScale.words(share), lit: share > 0, help: fansHelp(share)) { toggleFans(share) }
                .disabled(powerTools?.fanBusy ?? false)
        case .sound:
            SmallToolTile(tool: tool, value: general.soundByAppEnabled ? SoundTool.summary(SoundTool.changed(general))
                          : String(localized: "Off"), lit: general.soundByAppEnabled) {
                settings.update { $0.general.soundByAppEnabled.toggle() }
            }
        case .microphone:
            let isMuted = general.microphoneMuted
            SmallToolTile(tool: tool, symbol: MicrophoneTool.symbol(isMuted: isMuted), value: "", lit: isMuted,
                          help: MicrophoneTool.help(isMuted: isMuted)) {
                settings.update { $0.general.microphoneMuted.toggle() }
            }
        case .disks:
            SmallToolTile(tool: tool, value: DiskTool.summary(disks.entries), lit: false) { DiskTool.eject(disks) }
        case .monitors, .cable, .secureInput: EmptyView()
        }
    }

    private var microphoneApps: [AppMicrophones.App] {
        powerTools?.appMicrophones.apps ?? ToolSamples.microphoneApps
    }

    private var fansReady: Bool {
        sampleFans != nil || (powerTools?.fanHelperInstalled == true && powerTools?.fanHelperOutdated != true)
    }

    private var isCounting: Bool {
        live && general.keepAwake && general.keepAwakeUntil != nil && awakePreview == nil
    }
    private var awakeHelp: String { general.keepAwake ? "Let the Mac sleep" : "Keep awake until you turn it off" }
    private func fansHelp(_ share: Int) -> String {
        share > 0 ? "Back to Auto" : "Fans at full speed"
    }
    private func toggleFans(_ share: Int) { setFans(share > 0 ? 0 : 100) }
    private func toggleAwake() {
        KeepAwakeScale.apply(general.keepAwake ? 0 : KeepAwakeScale.count - 1, to: settings)
    }

    private func hasSomethingToActOn(_ tool: PanelTool) -> Bool {
        switch tool {
        case .monitors: !monitors.monitors.isEmpty
        case .cable: cables.connections?.isEmpty == false
        case .disks: !disks.entries.isEmpty
        case .secureInput: secureInput.holder != nil
        default: true
        }
    }

    private func follows(_ tool: PanelTool) -> Bool {
        live && settings.settings.panel.visibleTools.contains(tool)
    }

    private static let arrival = AnyTransition.asymmetric(
        insertion: .opacity.combined(with: .scale(scale: 0.98, anchor: .top)), removal: .identity)

    @ViewBuilder
    private func card(_ tool: PanelTool) -> some View {
        ToolCard {
            switch tool {
            case .keepAwake: keepAwake
            case .fans: fans
            case .monitors:
                ForEach(monitors.monitors) { MonitorTool(controls: monitors, monitor: $0) }
            case .sound:
                SoundTool(settings: settings, sound: powerTools?.sound,
                          sample: powerTools == nil ? SoundTool.renderSample : nil, live: live)
            case .microphone:
                MicrophoneTool(settings: settings, microphone: powerTools?.microphone,
                               level: microphoneLevel,
                               levelControl: powerTools?.microphoneLevel,
                               apps: microphoneApps,
                               choices: powerTools?.appMicrophones.microphones ?? ToolSamples.allMicrophones,
                               use: { powerTools?.appMicrophones.use($0) },
                               choose: { powerTools?.appMicrophones.choose($0, for: $1) })
            case .disks: DiskTool(ejector: disks)
            case .cable: CableTool(connections: cables.connections ?? [])
            case .secureInput: if let holder = secureInput.holder { SecureInputTool(holder: holder) }
            }
        }
    }

    // MARK: Keep awake

    /// Redrawn once a second only while a timed session runs, so the lever walks back
    /// as the time goes; Off and Always draw once and stay.
    private var keepAwake: some View {
        // One TimelineView in every state, its period long when nothing counts down:
        // two branches would rebuild the lever, and lose the drag, the moment a
        // preview starts.
        TimelineView(.periodic(from: .now, by: isCounting ? 1 : 3600)) { context in
            keepAwakeTool(now: context.date)
        }
    }

    private func keepAwakeTool(now: Date) -> some View {
        // While the lever is held, the clock time the session would run to: people
        // pick "until six" as often as "for three hours".
        let end = awakePreview.map { KeepAwakeScale.end(ofStop: $0, from: Date()) }
            ?? (general.keepAwake ? general.keepAwakeUntil : nil)
        return VStack(alignment: .leading, spacing: Design.Space.m) {
            ToolHeader(symbol: PanelTool.keepAwake.symbolName, title: PanelTool.keepAwake.label,
                       value: awakePreview.map(KeepAwakeScale.name) ?? KeepAwakeScale.status(general, now: now),
                       lit: awakePreview.map { $0 > 0 } ?? general.keepAwake,
                       help: awakeHelp, action: toggleAwake) {
                if let end {
                    Text("until \(end.formatted(date: .omitted, time: .shortened))")
                        .font(Design.Text.label.monospacedDigit())
                        .foregroundStyle(Design.Palette.secondaryText)
                        .fixedSize()
                }
            }
            Uncompact {
            StopSlider(count: KeepAwakeScale.count,
                       position: KeepAwakeScale.position(general, now: now),
                       label: PanelTool.keepAwake.label,
                       marks: KeepAwakeScale.marks,
                       pocket: .trailing,
                       decides: general.keepAwakeWhile == nil,
                       valueText: KeepAwakeScale.name,
                       onPreview: { awakePreview = $0 },
                       onCommit: { KeepAwakeScale.apply($0, to: settings) })
            HStack(spacing: Design.Space.s) {
                AwaitedAppMenu(settings: settings)
                LidChip(isOn: lidIsOn, note: Self.lidNote) {
                    let wanted = !lidIsOn
                    lidAsked = wanted && lidNeedsHelper
                    if !lidAsked { settings.update { $0.general.keepAwakeLidClosed = wanted } }
                }
            }
            }
            lidNotes
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Lid closed

    private var lidNeedsHelper: Bool { powerTools?.lidClosedNeedsHelper ?? false }
    private var lidIsOn: Bool { general.keepAwakeLidClosed || (lidNeedsHelper && lidAsked) }

    private static var lidNote: String {
        String(localized: "The Mac stays on, also in a closed bag. This stops at \(PowerTools.lidClosedBatteryFloor)% battery or if the Mac gets hot.")
    }

    @ViewBuilder
    private var lidNotes: some View {
        if lidIsOn { ToolNote(Self.lidNote) }
        if lidIsOn, lidNeedsHelper {
            ToolNote(String(localized: "This needs a helper. You install it once, with your password."))
            if let installError, !PanelTool.fans.isAvailable { WarningLine(text: installError) }
            helperAction(outdated: powerTools?.fanHelperOutdated ?? false)
        }
        if let notice = powerTools?.lidClosedNotice { WarningLine(text: notice) }
    }

    // MARK: Fans

    @ViewBuilder
    private var fans: some View {
        let status = sampleFans ?? powerTools?.fanStatus
        let outdated = powerTools?.fanHelperOutdated ?? false
        let busy = powerTools?.fanBusy ?? false
        let share = sampleFans?.percent ?? general.fanPercent
        let shown = fanPreview.map(FanScale.share) ?? share
        if fansReady {
            ToolHeader(symbol: PanelTool.fans.symbolName, title: PanelTool.fans.label,
                       value: FanScale.words(shown),
                       // The speed a share asks for, while it is being chosen.
                       detail: fanPreview == nil ? nil : FanScale.speed(shown, status: status),
                       lit: shown > 0,
                       help: fansHelp(share), action: { toggleFans(share) }) {
                // What the hardware says: the lever is the intention, this is the truth.
                if let speeds = Self.speeds(status) {
                    Text(verbatim: speeds)
                        .font(Design.Text.label.monospacedDigit())
                        .foregroundStyle(Design.Palette.secondaryText)
                        .contentTransition(.numericText())
                        .fixedSize()
                        .help("The fans' speed now")
                }
            }
            .disabled(busy)
            Uncompact {
            StopSlider(count: FanScale.count,
                       position: FanScale.position(share),
                       label: "Fan speed",
                       marks: FanScale.marks,
                       pocket: .leading,
                       valueText: { FanScale.name(FanScale.share($0), status: status) },
                       onPreview: { fanPreview = $0 },
                       onCommit: { setFans(FanScale.share($0)) })
                .disabled(busy)
                .help("The fans go back to Auto when you quit μStats or if the Mac gets hot.")
            }
            if busy {
                ToolNote(String(localized: "Starting the fan control. This can take 10 seconds."))
            }
        } else {
            // No lever until there is a helper to carry it out.
            ToolHeader(symbol: PanelTool.fans.symbolName, title: PanelTool.fans.label,
                       value: outdated ? String(localized: "Helper out of date") : String(localized: "Needs a helper"),
                       lit: false)
            helperAction(outdated: outdated)
            if !outdated { ToolNote(String(localized: "You install it once, with your password.")) }
        }
        if let error = powerTools?.fanError { WarningLine(text: error) }
        if let installError { WarningLine(text: installError) }
    }

    private func setFans(_ share: Int) {
        settings.update { $0.general.fanPercent = share }
    }

    /// "2,604 · 2,742 rpm": what each fan does now.
    static func speeds(_ status: FanStatus?) -> String? {
        let speeds = (status?.fans ?? []).filter { $0.rpm >= 0 }.map { $0.rpm.formatted() }
        return speeds.isEmpty ? nil : speeds.joined(separator: " · ") + " rpm"
    }

    // MARK: Helper

    /// Set Up when there is no helper, Update when it is an older one. The way out of it
    /// is in Settings > Tools.
    @ViewBuilder
    private func helperAction(outdated: Bool) -> some View {
        if working {
            ProgressView().controlSize(.small)
        } else {
            SmallButton(outdated ? "Update…" : "Set Up…", action: install)
                .disabled(powerTools == nil)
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
            // The chip that asked for the helper gets what it asked for.
            if lidAsked {
                lidAsked = false
                settings.update { $0.general.keepAwakeLidClosed = true }
            }
        }
    }
}

/// What only a tile of the whole width has room for.
private struct Uncompact<Content: View>: View {
    @ViewBuilder var content: Content
    @Environment(\.toolIsCompact) private var isCompact

    var body: some View {
        if !isCompact { content }
    }
}

// MARK: - Choosing the tools

/// Every tool is hidden: where to bring one back.
private struct NoTools: View {
    @Environment(\.panelActions) private var actions

    var body: some View {
        ToolCard {
            HStack {
                ToolNote(String(localized: "No tools shown."))
                Spacer(minLength: Design.Space.m)
                SmallButton("Open Settings") { actions.openSettings(.tools) }
            }
        }
    }
}

// MARK: - Monitor

/// The brightness and the volume of one external monitor.
struct MonitorTool: View {
    let controls: MonitorControls
    let monitor: MonitorControls.Monitor

    @Environment(\.toolIsCompact) private var isCompact

    static let stops = 21
    static func percent(_ stop: Int) -> Int { min(max(stop, 0), stops - 1) * 5 }
    static func position(_ percent: Int) -> Double { Double(percent) / 5 }

    var body: some View {
        VStack(alignment: .leading, spacing: Design.Space.m) {
            ToolHeader(symbol: PanelTool.monitors.symbolName, title: PanelTool.monitors.label,
                       value: monitor.name, lit: false)
            if let brightness = monitor.brightness {
                VStack(spacing: Design.Space.m) {
                    lever(.brightness, brightness, label: "Brightness") { Image(systemName: "sun.max.fill") }
                    if let volume = monitor.volume {
                        lever(.volume, volume, label: "Volume") {
                            Button {
                                controls.toggleSound(of: monitor.id)
                            } label: {
                                Image(systemName: volume > 0 ? "speaker.wave.2.fill" : "speaker.slash.fill")
                                    .contentTransition(.symbolEffect(.replace))
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(PressableButtonStyle())
                            .help(volume > 0 ? "Mute" : "Unmute")
                            .accessibilityLabel(volume > 0 ? "Mute" : "Unmute")
                        }
                    }
                }
                if controls.failed == monitor.id {
                    WarningLine(text: String(localized: "\(monitor.name) did not accept the change."))
                }
            } else {
                ToolNote(String(localized: "No answer. Turn on DDC/CI in the monitor's menu. Some docks and adapters block it."))
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func lever(_ control: MonitorControls.Control, _ value: Int, label: String,
                       @ViewBuilder icon: () -> some View) -> some View {
        HStack(spacing: Design.Space.m) {
            icon()
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Design.Palette.secondaryText)
                // As wide as the badge above, so the two share a centre line.
                .frame(width: ToolBadge.side)
            StopSlider(count: Self.stops,
                       position: Self.position(value),
                       label: label,
                       pocket: .none,
                       showsTicks: false,
                       valueText: { "\(Self.percent($0))%" },
                       // The monitor follows the lever: these are chosen by eye and ear.
                       onPreview: { stop in
                           if let stop { controls.set(control, to: Self.percent(stop), for: monitor.id) }
                       },
                       onCommit: { controls.set(control, to: Self.percent($0), for: monitor.id) })
            if !isCompact {
                Text(verbatim: "\(value)%")
                    .font(Design.Text.value)
                    .foregroundStyle(Design.Palette.primaryText)
                    .frame(width: 34, alignment: .trailing)
            }
        }
    }
}

// MARK: - Microphone

/// Mute, with the keys that do it from anywhere, and who is listening.
struct MicrophoneTool: View {
    let settings: SettingsStore
    var microphone: MicrophoneMute?
    /// Nil for a microphone the Mac cannot turn up or down.
    var level: Double?
    var levelControl: MicrophoneLevel?
    var apps: [AppMicrophones.App] = []
    var choices: [Microphone] = []
    var use: (String) -> Void = { _ in }
    var choose: (ChosenMicrophone?, String) -> Void = { _, _ in }

    @Environment(\.toolHeaderIsAbove) private var isBelow
    @Environment(\.toolIsCompact) private var isCompact

    static func help(isMuted: Bool) -> String {
        isMuted ? "Unmute every microphone" : "Mute every microphone, for every app"
    }
    static func symbol(isMuted: Bool) -> String { isMuted ? "mic.slash.fill" : PanelTool.microphone.symbolName }

    private var general: GeneralSettings { settings.settings.general }

    var body: some View {
        let isMuted = general.microphoneMuted
        let user = apps.first(where: \.isRecording)
        ToolHeader(symbol: Self.symbol(isMuted: isMuted), title: PanelTool.microphone.label,
                   value: isMuted ? String(localized: "Muted") : user?.name ?? String(localized: "On"),
                   lit: isMuted, help: Self.help(isMuted: isMuted),
                   action: { settings.update { $0.general.microphoneMuted.toggle() } }) { keys }
        if isCompact {
            HStack(spacing: Design.Space.s) {
                keys
                if choices.count > 1 { MicrophonePicker(microphones: choices, isIcon: true, choose: use) }
                Spacer(minLength: 0)
            }
        } else {
            // Under its own tile the picker is in the tile already.
            if choices.count > 1, !isBelow { MicrophonePicker(microphones: choices, choose: use) }
            if let level { MicrophoneLevelRow(settings: settings, level: level, control: levelControl) }
            if !apps.isEmpty {
                MicrophoneAppList(apps: apps, microphones: choices, chosen: general.appMicrophones, choose: choose)
            }
        }
        if let open = microphone?.open, !open.isEmpty {
            WarningLine(text: String(localized: "Still on: \(open.joined(separator: ", "))"))
        }
    }

    private var keys: some View { ShortcutRecorderField(action: .muteMicrophone, settings: settings, isChip: true) }
}

// MARK: - Disks

struct DiskTool: View {
    let ejector: DiskEjector

    @Environment(\.processActions) private var actions

    @Environment(\.toolIsCompact) private var isCompact

    /// Every disk that has not gone yet, also one that was refused before.
    @MainActor
    static func eject(_ ejector: DiskEjector) {
        for entry in ejector.entries where entry.phase != .ejected && entry.phase != .ejecting {
            Task { await ejector.eject(entry.id) }
        }
    }

    static func summary(_ entries: [DiskEjector.Entry]) -> String {
        if !entries.isEmpty, entries.allSatisfy({ $0.phase == .ejected }) { return String(localized: "Safe to unplug") }
        return entries.count == 1 ? entries[0].disk.name : String(localized: "\(entries.count) disks")
    }

    var body: some View {
        let entries = ejector.entries
        let waiting = entries.filter { $0.phase != .ejected }
        ToolHeader(symbol: PanelTool.disks.symbolName, title: PanelTool.disks.label,
                   value: Self.summary(entries), lit: false,
                   help: waiting.count > 1 ? "Eject All" : "Eject", isWhole: true,
                   action: waiting.isEmpty ? nil : { Self.eject(ejector) }) {
            if waiting.count > 1 {
                SmallButton("Eject All") { Task { await ejector.ejectAll() } }
            } else if entries.count == 1 {
                control(entries[0])
            }
        }
        ForEach(entries) { entry in
            if entries.count > 1, !isCompact {
                HStack(spacing: Design.Space.m) {
                    Image(systemName: "externaldrive.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(Design.Palette.secondaryText)
                        .frame(width: ToolBadge.side)
                        .accessibilityHidden(true)
                    Text(verbatim: entry.disk.name)
                        .font(Design.Text.rowTitle)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    control(entry)
                }
            }
            detail(entry)
        }
    }

    @ViewBuilder
    private func control(_ entry: DiskEjector.Entry) -> some View {
        switch entry.phase {
        case .ready: SmallButton("Eject") { eject(entry) }
        case .held, .refused: SmallButton("Try Again") { eject(entry) }
        case .ejecting: ProgressView().controlSize(.small).frame(height: 20)
        case .ejected:
            Label("Safe to unplug", systemImage: "checkmark.circle.fill")
                .font(Design.Text.label)
                .foregroundStyle(Color(nsColor: .systemGreen))
        }
    }

    @ViewBuilder
    private func detail(_ entry: DiskEjector.Entry) -> some View {
        switch entry.phase {
        case .held(let holders) where holders.allSatisfy(\.isSystem):
            ToolNote(String(localized: "macOS is using it (\(holders.map(\.name).joined(separator: ", "))). It ejects when macOS stops using it."))
        case .held(let holders):
            ToolNote(String(localized: "In use. It ejects after these quit:"))
            ForEach(holders) { holder in
                let subject = ProcessSubject(holder: holder)
                HStack(spacing: Design.Space.m) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: holder.isApp ? holder.id : holder.process.path ?? "/"))
                        .resizable()
                        .frame(width: 16, height: 16)
                        .frame(width: ToolBadge.side)
                        .accessibilityHidden(true)
                    Text(verbatim: holder.host.map { "\(holder.name) (\($0))" } ?? holder.name)
                        .font(Design.Text.rowTitle)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if let actions, subject.block == nil {
                        SmallButton("Quit") { actions.quit(subject, in: Self.origin) }
                    }
                }
                if let actions, let note = actions.note(for: subject, in: Self.origin) {
                    PanelProcessNoteView(note: note, actions: actions)
                }
            }
        case .refused(let words): WarningLine(text: words)
        default: EmptyView()
        }
    }

    private static let origin = "disks"

    private func eject(_ entry: DiskEjector.Entry) { Task { await ejector.eject(entry.id) } }
}

// MARK: - Cable

/// What each USB-C cable now in the Mac can carry. They all look the same from outside.
struct CableTool: View {
    let connections: [USBCConnection]

    @Environment(\.toolIsCompact) private var isCompact

    var body: some View {
        ForEach(connections) { connection in
            VStack(alignment: .leading, spacing: Design.Space.s) {
                VStack(alignment: .leading, spacing: Design.Space.s) {
                    ToolHeader(symbol: PanelTool.cable.symbolName, title: PanelTool.cable.label,
                               value: Self.capacity(connection.cable), lit: false) {
                        if let name = Self.name(connection) {
                            Text(verbatim: name)
                                .font(Design.Text.label)
                                .foregroundStyle(Design.Palette.secondaryText)
                                .lineLimit(1)
                        }
                    }
                    if !isCompact { ToolNote(Self.meaning(connection)) }
                }
                .accessibilityElement(children: .combine)
                .help(Self.meaning(connection))
                if !isCompact { ForEach(connection.devices, content: row) }
            }
        }
    }

    /// The one thing plugged straight in has its name and speed above already.
    @ViewBuilder
    private func row(_ device: USBDevice) -> some View {
        if device.isBehindHub {
            ReadoutRow(device.name ?? String(localized: "USB device"), device.bitsPerSecond.map(Self.rate(bitsPerSecond:)) ?? "")
        }
        if let address = device.macAddress {
            CopyableReadoutRow("MAC", address)
        }
    }

    static func name(_ connection: USBCConnection) -> String? {
        connection.device ?? (connection.isCharger ? String(localized: "Charger") : nil)
    }

    static func capacity(_ cable: USBCable?) -> String {
        guard let cable else { return String(localized: "Unknown") }
        return ([rate(cable.megabits)] + (cable.watts.map { ["\($0) W"] } ?? [])).joined(separator: " · ")
    }

    /// What the numbers mean for the person holding the cable, and how fast USB runs over
    /// it now when that is something else.
    static func meaning(_ connection: USBCConnection) -> String {
        let meaning = switch connection.cable?.megabits {
        case nil where (connection.megabitsNow ?? 0) > 480: String(localized: "This cable has no chip.")
        case nil: String(localized: "This cable has no chip. Most cables of this type carry 480 Mbps and a maximum of 60 W.")
        case let speed? where speed >= 40_000: String(localized: "Good for all uses, Thunderbolt included.")
        case let speed? where speed >= 5_000: String(localized: "Good for disks, displays and charging.")
        default: String(localized: "Good for charging. Slow for disks and displays.")
        }
        guard let now = connection.megabitsNow, now != connection.cable?.megabits else { return meaning }
        return meaning + " " + String(localized: "USB now runs at \(rate(now)).")
    }

    static func rate(_ megabits: Int) -> String { rate(bitsPerSecond: megabits * 1_000_000) }

    /// A mouse can be as slow as 1.5 Mbps, the one speed of USB that is not a whole number.
    static func rate(bitsPerSecond bits: Int) -> String {
        if bits >= 1_000_000_000 { return "\(bits / 1_000_000_000) Gbps" }
        let megabits = Double(bits) / 1_000_000
        return "\(megabits.formatted()) Mbps"
    }
}

// MARK: - Lid closed

/// Part of keeping awake, not a tool of its own: it does nothing without a session. A
/// closed lid is forced sleep, which only root can hold off, so a Mac without the helper
/// is asked for the set up when the chip goes on.
private struct LidChip: View {
    let isOn: Bool
    let note: String
    let toggle: () -> Void

    @Environment(\.toolIsCompact) private var isCompact

    var body: some View {
        Button(action: toggle) {
            ToolChip(isOn: isOn) {
                Image(systemName: "laptopcomputer")
                if !isCompact { Text("With the lid closed") }
            }
        }
        .buttonStyle(PressableButtonStyle())
        .help(note)
        .accessibilityLabel("With the lid closed")
        .accessibilityAddTraits(isOn ? [.isToggle, .isSelected] : .isToggle)
    }
}

// MARK: - Until an app quits

/// Chooses the app a keep-awake session waits for: the apps with a window, and whatever a
/// row's menu has already chosen. The one in use is ticked, and choosing it again ends
/// the session.
struct AwaitedAppMenu: View {
    let settings: SettingsStore
    /// In a row that already has the words beside it, the chip names the app instead.
    var namesApp = false

    @Environment(\.toolIsCompact) private var isCompact

    var body: some View {
        let awaited = settings.settings.general.keepAwakeWhile
        Menu {
            ForEach(Self.choices(besides: awaited)) { choice in
                Toggle(isOn: Binding(
                    get: { choice.identity == awaited?.identity },
                    set: { on in
                        Haptics.tap()
                        settings.update { $0.general.keepAwakeSession = on ? .whileRunning(choice) : .off }
                    })) { Text(verbatim: choice.name) }
            }
        } label: {
            ToolChip(isOn: awaited != nil) {
                if isCompact {
                    Image(systemName: "hourglass")
                } else if !namesApp {
                    Text("Until an app quits")
                } else if let awaited {
                    Text(verbatim: awaited.name)
                } else {
                    Text("Choose")
                }
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
            }
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Until an app quits")
        .accessibilityLabel("Until an app quits")
    }

    static func choices(besides awaited: AwaitedProcess?) -> [AwaitedProcess] {
        var apps = NSWorkspace.shared.runningApplications.compactMap { app -> AwaitedProcess? in
            guard app.activationPolicy == .regular, app.processIdentifier != getpid(), let name = app.localizedName,
                  !ProcessGuard.sessionProcesses.contains(name),
                  let identity = ProcessIdentity.current(of: app.processIdentifier) else { return nil }
            return AwaitedProcess(name: name, identity: identity)
        }
        apps.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        if let awaited, !apps.contains(where: { $0.identity == awaited.identity }) { apps.insert(awaited, at: 0) }
        return apps
    }
}

// MARK: - Renders

/// What the tools show in a render, which has no monitor, no disk and no helper.
@MainActor
enum ToolSamples {
    private static func asked(_ name: String) -> String? { ProcessInfo.processInfo.environment["MUSTATS_RENDER_\(name)"] }

    /// `MUSTATS_RENDER_FANS=1`: two fans as the helper reports them at 40%.
    static var fans: FanStatus? {
        guard asked("FANS") != nil else { return nil }
        return FanStatus(percent: 40, fans: [
            .init(index: 0, rpm: 2604, mode: 1, minRPM: 1200, maxRPM: 4710),
            .init(index: 1, rpm: 2742, mode: 1, minRPM: 1300, maxRPM: 4980),
        ])
    }

    /// `MUSTATS_RENDER_MONITOR=70`: a monitor at 70%; `silent` for one that does not answer.
    static let monitors: MonitorControls = {
        let controls = MonitorControls()
        if let sample = asked("MONITOR") {
            controls.show([.init(id: 1, name: "LG ULTRAWIDE", brightness: Int(sample), volume: Int(sample).map { _ in 35 })])
        }
        return controls
    }()

    /// `MUSTATS_RENDER_CABLE=1`: a monitor on a good cable, with a disk that is slow there;
    /// `two` adds a charger on a plain cable, `hub` a hub with a network socket.
    static let cables: USBCables = {
        let cables = USBCables()
        if let sample = asked("CABLE") {
            let onMonitor = [USBDevice(id: 0x0011_0000, name: "Portable SSD T7", bitsPerSecond: 480_000_000),
                             USBDevice(id: 0x0012_0000, name: "USB Receiver", bitsPerSecond: 12_000_000)]
            let monitor = USBCConnection(id: 1, device: "LG ULTRAWIDE", cable: .init(megabits: 5_000, watts: 100),
                                         megabitsNow: 480, devices: onMonitor)
            switch sample {
            case "two": cables.show([monitor, .init(id: 2, isCharger: true)])
            case "hub": cables.show([monitor, hub])
            default: cables.show([monitor])
            }
        }
        return cables
    }()

    private static let hub = USBCConnection(id: 2, device: "USB3.0 Hub", megabitsNow: 5_000, devices: [
        .init(id: 0x0222_0000, name: "Card Reader", bitsPerSecond: 5_000_000_000),
        .init(id: 0x0223_0000, name: "USB 10/100/1000 LAN", bitsPerSecond: 5_000_000_000, macAddress: "00:e0:4c:12:34:56"),
    ])

    /// `MUSTATS_RENDER_MICROPHONE=1`: two microphones, two apps and a level; `locked` for the
    /// level kept.
    static var microphoneLevel: Double? { asked("MICROPHONE") == nil ? nil : 0.7 }

    /// `MUSTATS_RENDER_SECURE=app`: a browser that blocks the shortcuts; `system` for macOS.
    static let secureInput: SecureInput = {
        let input = SecureInput()
        let nobody = ProcessFacts(identity: .init(pid: 2, startSeconds: 1, startMicroseconds: 0), uid: getuid(), name: "")
        switch asked("SECURE") {
        case "app"?: input.show(.app(.init(id: "/Applications/Safari.app", name: "Safari", process: nobody)))
        case "system"?: input.show(.system)
        default: break
        }
        return input
    }()

    static var allMicrophones: [Microphone] {
        guard asked("MICROPHONE") != nil else { return [] }
        return [.init(uid: "mac", name: "MacBook Pro Microphone", kind: .builtIn, isDefault: true),
                .init(uid: "headphones", name: "AirPods Pro", kind: .headphones, isDefault: false)]
    }

    static var microphoneApps: [AppMicrophones.App] {
        guard asked("MICROPHONE") != nil else { return [] }
        return [.init(bundleID: "com.apple.FaceTime", name: "FaceTime", isRecording: true),
                .init(bundleID: "com.apple.VoiceMemos", name: "Voice Memos", isRecording: false)]
    }

    /// `MUSTATS_RENDER_OPEN=fans`: the tile whose lever is out.
    static var opened: PanelTool? { asked("OPEN").flatMap(PanelTool.init) }

    /// `MUSTATS_RENDER_DISK=ready`, `held`, `ejected`, or `two` for a hub with two disks.
    static let disks: DiskEjector = {
        let ejector = DiskEjector()
        let nobody = ProcessFacts(identity: .init(pid: 2, startSeconds: 1, startMicroseconds: 0), uid: getuid(), name: "")
        let holders = [DiskEjector.Holder(id: "/System/Applications/Preview.app", name: "Preview", process: nobody),
                       .init(id: "/bin/zsh:2", name: "zsh", host: "Terminal", process: nobody)]
        let disk = DiskEjector.Disk(id: "disk4", volumes: [.init(path: "/Volumes/Samsung T7")])
        switch asked("DISK") {
        case "ready"?: ejector.show([.init(disk: disk)])
        case "held"?: ejector.show([.init(disk: disk, phase: .held(holders))])
        case "ejected"?: ejector.show([.init(disk: disk, phase: .ejected)])
        case "two"?: ejector.show([.init(disk: disk), .init(disk: .init(id: "disk6", volumes: [.init(path: "/Volumes/Backup")]))])
        default: break
        }
        return ejector
    }()
}
