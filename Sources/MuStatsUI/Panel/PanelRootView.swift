import SwiftUI
import AppKit
import Observation
import MuStatsKit

/// Ephemeral presentation state shared by the panel's SwiftUI tree and its AppKit
/// controller. Settings remain the durable truth; the override exists only long enough
/// to measure and animate one disclosure as a coordinated transaction.
@MainActor
@Observable
final class PanelLayoutState {
    var collapsedModulesOverride: Set<PanelModule>?
    /// The collapsed set a disclosure started from, held until it has finished.
    var disclosureOrigin: Set<PanelModule>?
    var isDisclosureTransitionActive = false
    var focusedModule: PanelModule?
    var isPanelVisible = false
    var selectedTab: PanelTab?
    var requestedModule: PanelModule?
    /// What the reader missed since the panel was last closed, worked out once as it
    /// opens and held for as long as it stays open.
    var recap: PanelRecap?
    var navigationRevision: UInt = 0
    @ObservationIgnored var toggleModule: ((PanelModule) -> Void)?

    func request(_ module: PanelModule) {
        selectedTab = .now
        requestedModule = module
        navigationRevision &+= 1
    }
}

/// Root of the click-down panel.
///
/// A stack of modules in the user's order, each carrying its own headline value, over
/// a footer. The panel sizes to its content and has no chrome of its own; it scrolls
/// only in the one case where it would otherwise run off the screen.
public struct PanelRootView: View {

    private let engine: MetricsEngine
    private let settings: SettingsStore
    /// Absent in the offscreen renderer, which has no Sparkle to ask.
    private let updates: SoftwareUpdater?
    /// Absent in renderers and previews, where disclosure writes settings directly.
    private let layout: PanelLayoutState?
    /// Absent in the offscreen renderer: no assertions, no fan helper.
    private let powerTools: PowerTools?

    public init(engine: MetricsEngine, settings: SettingsStore, updates: SoftwareUpdater? = nil) {
        self.engine = engine
        self.settings = settings
        self.updates = updates
        self.layout = nil
        self.powerTools = nil
    }

    init(engine: MetricsEngine, settings: SettingsStore, updates: SoftwareUpdater?,
         layout: PanelLayoutState, powerTools: PowerTools? = nil) {
        self.engine = engine
        self.settings = settings
        self.updates = updates
        self.powerTools = powerTools
        self.layout = layout
    }

    public var body: some View {
        // Worked out once: the status line and the rows' emphasis are the same answer.
        let insight = self.insight
        VStack(alignment: .leading, spacing: 0) {
            // An update waiting is shown by a badge on the gear, and handled in
            // Settings > About: the panel is for readings.
            PanelHeaderView(tab: tab, tabs: availableTabs, isStale: engine.isStale,
                            hasUpdate: updates?.pending != nil)
            if shownTab == .now, Self.showsStatusLine(settings.settings.panel.statusLine, level: insight.level,
                                                         isNotice: insight.isNotice || insight.isPast) {
                // A stretch that is over lives in the day, so its line leads there.
                PanelInsightRow(insight: insight) { module in
                    if insight.isPast, availableTabs.contains(.today) { selectTab(.today) } else { open(module) }
                }
                    .padding(.horizontal, Design.Space.s)
                    .padding(.top, Design.Space.s)
            }
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 0) {
                        if shownTab == .chip {
                            PanelLiveChip(engine: engine, parts: settings.settings.panel.visibleChip)
                                .panelCard()
                                .padding(.top, Design.Space.s)
                        } else if shownTab == .today {
                            PanelTodayCard(engine: engine, settings: settings) { module in
                                selectTab(.now)
                                open(module)
                            }
                            .panelCard()
                            .padding(.top, Design.Space.s)
                        } else if shownTab == .extras {
                            PanelExtras(settings: settings).padding(.top, Design.Space.s)
                        } else if shownTab == .tools {
                            PanelTools(settings: settings, powerTools: powerTools,
                                       sampleFans: powerTools == nil ? ToolSamples.fans : nil,
                                       live: layout?.isPanelVisible ?? true)
                                .padding(.top, Design.Space.s)
                        } else {
                            let captionColumnWidth = captionColumnWidth
                            let nameColumnWidth = nameColumnWidth
                            let emphasis = rowEmphasis(insight)
                            ForEach(PanelGroup.arrange(modules), id: \.group) { entry in
                                PanelGroupLabel(entry.group.title)
                                VStack(alignment: .leading, spacing: 0) {
                                    ForEach(Array(entry.modules.enumerated()), id: \.element) { index, module in
                                        // A closed row with a gauge ends in its own rule; a
                                        // hairline under that would be a rule under a rule.
                                        // Kept in the layout either way, so nothing moves.
                                        if index > 0 {
                                            PanelSeparator(isVisible: !hasGauge(entry.modules[index - 1]))
                                        }
                                        moduleView(module, captionColumnWidth: captionColumnWidth,
                                                   nameColumnWidth: nameColumnWidth,
                                                   emphasis: emphasis[module] ?? .normal)
                                            .id(module)
                                    }
                                }
                                .padding(.vertical, Design.Space.xxs)
                                .panelCard()
                            }
                        }
                    }
                    .padding(.bottom, Design.Space.s)
                }
                .scrollBounceBehavior(.basedOnSize)
                // No indicator, ever.
                //
                // The window is sized to this list, so in the ordinary case there is
                // nothing to scroll and nothing for an indicator to report. What it does
                // instead is flicker: every change in content height leaves one layout pass
                // in which the list is taller than the window that has not yet grown to
                // hold it, and the scroll view spends that pass showing a scroller. Under
                // `Show scroll bars: Always` that scroller is a legacy one, so it also
                // takes real width and reflows the text beneath it on the way in and out.
                // `.never` rather than `.automatic`, because `.hidden` still defers to that
                // setting. The list stays scrollable by trackpad and wheel for the rare
                // case that it reaches the ceiling below.
                .scrollIndicators(.never)
                .defaultScrollAnchor(.top)
                .onChange(of: layout?.navigationRevision, initial: true) { _, _ in
                    guard let module = layout?.requestedModule else { return }
                    DispatchQueue.main.async { proxy.scrollTo(module, anchor: .top) }
                }
            }
        }
        // The list takes whatever height the window has, and the rows sit at its top.
        //
        // The window's frame and this hierarchy's height animate as two systems, and
        // for the frames where they disagree something has to give. It used to be the
        // list: sized to its content and capped by a `frame(maxHeight:)`, it was
        // centred in the room the window offered, so every row slid down by half the
        // difference while the window led and back up as the content caught up. The
        // header being clicked moved under the pointer. Letting the scroll view fill
        // the window instead keeps every row where it is; the disagreement lands on
        // the footer, which rides the window's bottom edge, and on a few points of
        // list clipped behind it while the content leads.
        //
        // Sizing: the window is measured from this hierarchy's ideal height, which for
        // a scroll view is its content, so below the screen's ceiling nothing scrolls.
        // Past it the controller caps the window and the list scrolls under a footer
        // that stays on screen.
        .frame(maxHeight: .infinity, alignment: .top)
        .frame(width: PanelSettings.width)
        .environment(\.metricFormatter, MetricFormatter(settings: settings.settings.general))
        .onChange(of: activeDetailSources, initial: true) { _, _ in updateDetails() }
        .onChange(of: showsProcessCount, initial: true) { _, _ in updateDetails() }
        .onDisappear { engine.setPanelDetails([], processCount: false) }
    }

    @Environment(\.panelActions) private var actions
    @State private var pickedTab: PanelTab?
    @Environment(\.panelInitialTab) private var initialTab
    @Environment(\.panelRecap) private var renderedRecap

    private var tab: Binding<PanelTab> {
        Binding(get: { layout?.selectedTab ?? pickedTab ?? initialTab }, set: selectTab)
    }

    private func selectTab(_ tab: PanelTab) {
        if let layout { layout.selectedTab = tab } else { pickedTab = tab }
    }

    /// Now, then the extras the user has switched on.
    private var availableTabs: [PanelTab] {
        var tabs: [PanelTab] = [.now]
        if settings.settings.panel.showsToday { tabs.append(.today) }
        if settings.settings.panel.showsLiveChip { tabs.append(.chip) }
        if settings.settings.panel.showsTools { tabs.append(.tools) }
        if settings.settings.panel.offersExtras { tabs.append(.extras) }
        return tabs
    }

    /// A tab switched off is Now, whatever was picked before it went off.
    private var shownTab: PanelTab {
        let wanted = layout?.selectedTab ?? pickedTab ?? initialTab
        return availableTabs.contains(wanted) ? wanted : .now
    }

    private var showsNow: Bool {
        (layout?.isPanelVisible ?? true) && shownTab == .now
    }

    private var showsProcessCount: Bool {
        showsNow && modules.contains(.processes)
    }

    private var activeDetailSources: Set<CollectorID> {
        guard showsNow else { return [] }
        let expanded = modules.filter { !settings.settings.panel.collapsedModules.contains($0) }
        return Self.detailSources(for: expanded, panel: settings.settings.panel)
    }

    /// What the open modules read. The process list is the costly one, so it is asked
    /// for only by a module that still shows its processes.
    static func detailSources(for expanded: [PanelModule],
                              panel: PanelSettings = PanelSettings()) -> Set<CollectorID> {
        var sources = Set(expanded.map(\.requiredSource))
        let listsProcesses = expanded.contains { module in
            if module == .processes { return true }
            return PanelElement.processes(in: module).map(panel.shows) ?? false
        }
        if listsProcesses { sources.insert(.processes) }
        return sources
    }

    /// Whether the status line is drawn, for the user's choice and the loudest level.
    static func showsStatusLine(_ mode: PanelStatusLine, level: PanelAlertLevel,
                                isNotice: Bool = false) -> Bool {
        switch mode {
        case .always: return true
        case .whenNotable: return level != .none || isNotice
        case .never: return false
        }
    }

    private func hasGauge(_ module: PanelModule) -> Bool {
        let collapsed = layout?.collapsedModulesOverride ?? settings.settings.panel.collapsedModules
        return PanelModuleView.gauge(for: module, engine: engine, panel: settings.settings.panel,
                                     isExpanded: !collapsed.contains(module)) != nil
    }

    private func updateDetails() {
        engine.setPanelDetails(activeDetailSources, processCount: showsProcessCount)
    }

    /// Which rows stand out and which step back, from the same alert test and the
    /// same notice the status line uses, so the rows and the line cannot disagree.
    private func rowEmphasis(_ insight: PanelInsight) -> [PanelModule: PanelRowEmphasis] {
        let panel = settings.settings.panel
        let alerting = panel.showsAlertColors
            ? Set(modules.filter { PanelAlert.level(for: $0, engine: engine) != .none }) : []
        let collapsed = layout?.collapsedModulesOverride ?? panel.collapsedModules
        return PanelRowEmphasis.assign(modules, alerting: alerting,
                                       noticed: insight.isNotice ? insight.module : nil,
                                       expanded: Set(modules.filter { !collapsed.contains($0) }),
                                       dims: panel.shows(.moduleCalm))
    }

    private func moduleView(_ module: PanelModule, captionColumnWidth: CGFloat,
                            nameColumnWidth: CGFloat,
                            emphasis: PanelRowEmphasis = .normal) -> some View {
        PanelModuleView(module: module, engine: engine, settings: settings,
                        layout: layout, captionColumnWidth: captionColumnWidth,
                        nameColumnWidth: nameColumnWidth, emphasis: emphasis)
            .draggable(module.rawValue) {
                Label(module.label, systemImage: module.symbolName)
                    .font(Design.Text.rowTitle)
                    .padding(Design.Space.s)
            }
            .dropDestination(for: String.self) { items, _ in
                guard let raw = items.first, let dragged = PanelModule(rawValue: raw),
                      dragged != module else { return false }
                Haptics.tap()
                withAnimation(Design.Motion.respectingAccessibility(Design.Motion.disclosure)) {
                    settings.update { s in
                        s.panel.moduleOrder = s.panel.moduleOrder(moving: dragged, before: module)
                    }
                }
                return true
            }
    }

    private var modules: [PanelModule] { settings.settings.panel.visibleModules }

    /// The module open now, which decides the tab Activity Monitor opens on.
    private var openModule: PanelModule? {
        let collapsed = layout?.collapsedModulesOverride ?? settings.settings.panel.collapsedModules
        return modules.first { !collapsed.contains($0) }
    }

    private var insight: PanelInsight {
        PanelInsight.make(modules: modules, engine: engine,
                          formatter: MetricFormatter(settings: settings.settings.general),
                          recap: layout?.recap ?? renderedRecap)
    }

    /// Opens the module the insight is about, unless it already is.
    private func open(_ module: PanelModule) {
        let collapsed = layout?.collapsedModulesOverride ?? settings.settings.panel.collapsedModules
        guard collapsed.contains(module) else { return }
        if let toggle = layout?.toggleModule {
            toggle(module)
        } else {
            settings.update { s in s.panel.collapsedModules = s.panel.collapsedModules(toggling: module) }
        }
    }

    /// Wide enough for the longest module name, so every sparkline starts at one x.
    private var nameColumnWidth: CGFloat {
        ceil(modules.map { PanelTextWidth.name($0.label) }.max() ?? 0)
    }

    /// One fixed width for every row's qualifier column across the visible modules.
    private var captionColumnWidth: CGFloat {
        // Zero is what the rows read as "no caption column".
        guard settings.settings.panel.shows(.moduleCaptions) else { return 0 }
        let formatter = MetricFormatter(settings: settings.settings.general)
        let summaries = modules.map {
            PanelSummary.make(for: $0, engine: engine, formatter: formatter)
        }
        return PanelSummary.captionColumnWidth(for: modules, summaries: summaries, formatter: formatter)
    }

}

enum PanelTab: Hashable {
    case now, today, chip, tools, extras

    var title: String {
        switch self {
        case .now: return "Now"
        case .today: return "Today"
        case .chip: return "Chip"
        case .tools: return "Tools"
        case .extras: return "Extras"
        }
    }

    /// Where the gear leads from this tab.
    var settings: SettingsTab? {
        switch self {
        case .now: return nil
        case .today: return .today
        case .chip: return .chip
        case .tools: return .tools
        case .extras: return .extras
        }
    }
}

private struct PanelInitialTabKey: EnvironmentKey {
    static let defaultValue = PanelTab.now
}

private struct PanelRecapKey: EnvironmentKey {
    static let defaultValue: PanelRecap? = nil
}

extension EnvironmentValues {
    /// The recap a render shows; the live panel takes its own from the controller.
    var panelRecap: PanelRecap? {
        get { self[PanelRecapKey.self] }
        set { self[PanelRecapKey.self] = newValue }
    }
}

extension EnvironmentValues {
    /// The tab the panel opens on. Now, except in renders that show Today.
    var panelInitialTab: PanelTab {
        get { self[PanelInitialTabKey.self] }
        set { self[PanelInitialTabKey.self] = newValue }
    }
}

/// The panel's modules sorted into a few cards by what they measure.
///
/// Nine rows in one list read as a table; four short groups read as a dashboard, and
/// the eye finds Battery by going to the card about power. Within a card the modules
/// keep the user's order, and the cards come in the order of their first module.
enum PanelGroup: Hashable {
    case compute, io, power, system

    var title: String {
        switch self {
        case .compute: return "Compute"
        case .io: return "Network & storage"
        case .power: return "Power & heat"
        case .system: return "System"
        }
    }

    init(_ module: PanelModule) {
        switch module {
        case .cpu, .memory, .gpu: self = .compute
        case .network, .disk: self = .io
        case .battery, .thermal: self = .power
        case .processes, .system: self = .system
        }
    }

    struct Entry: Equatable {
        var group: PanelGroup
        var modules: [PanelModule]
    }

    static func arrange(_ modules: [PanelModule]) -> [Entry] {
        var entries: [Entry] = []
        for module in modules {
            let group = PanelGroup(module)
            if let index = entries.firstIndex(where: { $0.group == group }) {
                entries[index].modules.append(module)
            } else {
                entries.append(Entry(group: group, modules: [module]))
            }
        }
        return entries
    }
}

/// A card's heading, set in the panel's inset so it lines up with the rows below.
struct PanelGroupLabel: View {
    let title: String

    init(_ title: String) { self.title = title }

    var body: some View {
        PanelSectionLabel(title)
            .padding(.horizontal, Design.Space.panelInset)
            .padding(.top, Design.Space.m)
    }
}

extension View {
    /// A raised pane inside the panel: a faint fill, a hairline rim and a lit top
    /// edge, which is how macOS 26 sets groups apart inside glass.
    func panelCard() -> some View {
        cardSurface().padding(.horizontal, Design.Space.s)
    }

    /// The pane alone, for cards that sit side by side.
    func cardSurface() -> some View {
        background(
            RoundedRectangle(cornerRadius: Design.Radius.card + 2, style: .continuous)
                .fill(Design.Palette.cardFill)
                .overlay(
                    RoundedRectangle(cornerRadius: Design.Radius.card + 2, style: .continuous)
                        .strokeBorder(Design.Palette.cardRim, lineWidth: Design.Space.hairline)
                )
        )
    }
}

/// Inset rule between modules. macOS insets its separators to the content margin so
/// they read as dividing the text, not as slicing the window in half.
///
/// A rule that is not wanted turns clear rather than disappearing. It reads identically
/// — a transparent hairline is nothing — but it costs the layout the same one point
/// whatever the modules around it are doing. Inserting and removing the view instead
/// meant a single toggle restructured the stack twice, because `separatorNeeded` looks
/// at both of a rule's neighbours: expanding a module flipped the rule above it and the
/// rule below it. Only the first module escaped, its leading rule being suppressed by
/// the `index > 0` test, which is exactly why every module except CPU jumped harder.
struct PanelSeparator: View {
    var isVisible = true

    var body: some View {
        Rectangle()
            .fill(isVisible ? Design.Palette.separator : .clear)
            .frame(height: Design.Space.hairline)
            .padding(.horizontal, Design.Space.panelInset)
            .accessibilityHidden(true)
    }
}


/// The top of the panel: the Now/Today switch in the middle and Settings at the
/// right. Quit and Activity Monitor live elsewhere (the status item's menu, and
/// Option-click), so the panel spends its height on readings.
struct PanelHeaderView: View {
    @Binding var tab: PanelTab
    var tabs: [PanelTab]
    /// The readings stopped arriving: the Mac just woke, or sampling is stuck. Said
    /// here rather than by greying the numbers, which reads as disabled.
    var isStale = false
    /// A release is waiting: the gear carries a small badge until it is installed or
    /// skipped.
    var hasUpdate = false

    @Environment(\.panelActions) private var actions
    @State private var isHovering = false

    var body: some View {
        ZStack {
            if tabs.count > 1 {
                // As wide as its words: a fixed width per tab filled the header once
                // there were four of them.
                PanelTabSelector(selection: $tab, tabs: tabs)
                    .fixedSize()
            }
            HStack(spacing: Design.Space.xs) {
                if isStale {
                    Text("Updating…")
                        .font(Design.Text.caption)
                        .foregroundStyle(Design.Palette.tertiaryText)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                // The gear leads to the settings of the tab on screen, and from Now to the
                // first pane. An update waiting comes first, being what the badge is about.
                Button { actions.openSettings(hasUpdate ? nil : tab.settings) } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 13, weight: .regular))
                        .foregroundStyle(isHovering ? Design.Palette.primaryText : Design.Palette.secondaryText)
                        .frame(width: 26, height: 22)
                        // The gear is cut away under the badge, so its teeth never show
                        // through the translucent panel behind the dot.
                        .mask {
                            ZStack(alignment: .topTrailing) {
                                Rectangle()
                                if hasUpdate {
                                    Circle()
                                        .frame(width: 14, height: 14)
                                        .offset(x: -1.5, y: -2.5)
                                        .blendMode(.destinationOut)
                                }
                            }
                            .compositingGroup()
                        }
                        .background(
                            RoundedRectangle(cornerRadius: Design.Radius.control, style: .continuous)
                                .fill(isHovering ? Design.Palette.track : .clear)
                        )
                        .overlay(alignment: .topTrailing) {
                            if hasUpdate { UpdateBadge().offset(x: -3, y: -1) }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressableButtonStyle())
                .keyboardShortcut(",", modifiers: .command)
                .help(hasUpdate ? "Settings. An update is available." : "Settings")
                .accessibilityLabel(hasUpdate ? "Settings, update available" : "Settings")
                .onHover { hovering in
                    withAnimation(Design.Motion.respectingAccessibility(Design.Motion.hover)) {
                        isHovering = hovering
                    }
                }
            }
        }
        // ⌘Q still quits from the open panel, with nothing on screen for it.
        .background {
            Button("Quit", action: actions.quit)
                .keyboardShortcut("q", modifiers: .command)
                .hidden()
        }
        .padding(.horizontal, Design.Space.m)
        .padding(.top, Design.Space.m)
    }
}

/// The blue dot with a white up arrow that marks the gear while an update is waiting.
struct UpdateBadge: View {
    var body: some View {
        Image(systemName: "arrow.up")
            .font(.system(size: 6.5, weight: .heavy))
            .foregroundStyle(.white)
            .frame(width: 11, height: 11)
            .background(Circle().fill(Color.blue))
            .accessibilityHidden(true)
    }
}

/// Now, Today and Chip, as a segmented control drawn here rather than by AppKit.
///
/// The panel opens without becoming the key window, so it does not take focus from
/// the app in front. AppKit draws a native segmented control in a window that is not
/// key in its inactive grey, so the selection turned blue only on the first click
/// inside the panel. This one takes the system accent colour as a fixed colour, the
/// same on the first frame as on every other, and its selection slides to the
/// segment picked.
struct PanelTabSelector: View {
    @Binding var selection: PanelTab
    let tabs: [PanelTab]

    @Namespace private var namespace

    var body: some View {
        HStack(spacing: 2) {
            ForEach(tabs, id: \.self) { tab in
                let selected = tab == selection
                Button {
                    withAnimation(Design.Motion.respectingAccessibility(Design.Motion.selection)) {
                        selection = tab
                    }
                } label: {
                    Text(localizing: tab.title)
                        .font(.system(size: 11, weight: selected ? .semibold : .medium))
                        .foregroundStyle(selected ? Color.white : Design.Palette.primaryText)
                        .lineLimit(1)
                        .padding(.horizontal, Design.Space.m + 2)
                        .frame(minWidth: 44, minHeight: 20)
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(Color(nsColor: .controlAccentColor))
                                    .matchedGeometryEffect(id: "selection", in: namespace)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressableButtonStyle(isFelt: !selected))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Design.Palette.track))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("View")
    }
}
