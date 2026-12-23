import AppKit
import MuStatsKit

/// What the menu bar is currently made of.
///
/// Either one item drawing every readout, one item per enabled readout in the user's
/// order, or no item at all. Derived from settings and compared as a whole, so flipping
/// the combine switch or enabling a readout is a single value change the controller
/// can act on without inspecting anything else.
enum MenuBarItemLayout: Equatable {
    case combined
    case separate([UUID])
    /// The user has taken the app out of the menu bar. Nothing is installed, and the
    /// controller reports that explicit absence to its visibility callback.
    case hidden

    init(settings: MenuBarSettings) {
        guard settings.isVisible else {
            self = .hidden
            return
        }
        // The rings are one drawing, which is one item whatever the readouts are set to.
        if settings.showsRings {
            self = .combined
            return
        }
        let enabled = settings.enabledItems.map(\.id)
        // Separate items with nothing enabled would put no item on the bar at all, and
        // with it no way back into the app short of a hot key. The combined item draws
        // an empty readout at a clickable minimum width, so it stands in.
        guard !settings.usesCombinedItem, !enabled.isEmpty else {
            self = .combined
            return
        }
        self = .separate(enabled)
    }
}

/// Owns the app's `NSStatusItem`s and the custom views drawn inside them.
///
/// The menu bar is the most scrutinised surface in the app: it sits two pixels from
/// Apple's own glyphs, redraws constantly, and must never jitter, blur, or push its
/// neighbours around. Everything here exists to serve that.
///
/// There is one item per enabled readout when the user has turned the combine switch
/// off, and one item for all of them when it is on. Separate items are what let the
/// user drag a readout to sit beside Wi-Fi rather than beside our other numbers, and
/// what lets macOS drop them one at a time instead of losing the whole bar at once.
@MainActor
public final class StatusItemController {

    public var onPrimaryAction: (() -> Void)?
    public var onSecondaryAction: (() -> Void)?
    /// An Option-click, with the metric of the readout that was clicked.
    public var onAlternateAction: ((MenuBarMetric?) -> Void)?
    public var onVisibilityChange: ((Bool) -> Void)?

    private let engine: MetricsEngine
    private let settings: SettingsStore
    /// The tools whose state the pills report. Nil where nothing owns them, and the
    /// pills are then drawn from the settings alone.
    private let powerTools: PowerTools?
    private var hosted: [Hosted] = []
    private var layout: MenuBarItemLayout?
    /// The item the user last clicked. Everything anchored to "the status item" means
    /// this one, because with several of them the only sensible answer is the one the
    /// user just touched.
    private var activeItem: NSStatusItem?
    private var renderTask: Task<Void, Never>?
    private var lastReportedVisibility: Bool?

    /// One status item and the view drawing into it. `readout` is the id of the single
    /// readout it draws, or nil for the combined item, which draws them all.
    private struct Hosted {
        let readout: UUID?
        let item: NSStatusItem
        let content: MenuBarContentView
    }

    public init(engine: MetricsEngine, settings: SettingsStore, powerTools: PowerTools? = nil) {
        self.engine = engine
        self.settings = settings
        self.powerTools = powerTools
    }

    // MARK: Installation

    public func install() {
        syncLayout()
        beginRendering()
        render()
    }

    public func remove() {
        renderTask?.cancel()
        renderTask = nil
        scheduleCountdownRefresh(at: nil)
        tearDownItems()
        layout = nil
    }

    /// The combined item keeps the name it has always had, so an install that predates
    /// separate items does not lose the position the user dragged it to.
    static let combinedAutosaveName = "MuStatsStatusItem"

    /// Per-readout items are keyed by the readout's own id rather than by its metric.
    /// Two readouts of the same metric are allowed, and keyed by metric they would
    /// share one saved position and fight over it. The consequence is that turning a
    /// readout off and back on returns it to where the user dragged it, since that
    /// keeps the config and its id, while deleting one and adding it again mints a new
    /// id and starts from the default position, which is what a new readout should do.
    static func autosaveName(for readout: UUID) -> String {
        "\(combinedAutosaveName)-\(readout.uuidString)"
    }

    /// Brings the installed items in line with the settings. A no-op unless the combine
    /// switch moved or the set of enabled readouts changed, so an unrelated settings
    /// write costs one comparison and no menu bar churn.
    ///
    /// When it does change, every item is rebuilt rather than the difference applied.
    /// Placement is the reason: an item is only ever inserted at the end of our run, so
    /// keeping the survivors and appending a newly enabled readout would put it at one
    /// end of the bar instead of in the slot the user put it in. Rebuilding puts the
    /// whole run back in order, and anything the user has dragged elsewhere returns to
    /// where they dragged it from its autosaved position.
    private func syncLayout() {
        let desired = MenuBarItemLayout(settings: settings.settings.menuBar)
        guard desired != layout else { return }
        tearDownItems()
        layout = desired

        switch desired {
        case .combined:
            if let entry = makeItem(readout: nil,
                                    autosaveName: StatusItemController.combinedAutosaveName,
                                    label: "μStats system statistics") {
                hosted = [entry]
            }

        case .separate:
            // Built back to front: an item with no saved position lands to the left of
            // the ones already on the bar, so making the last readout first leaves the
            // first one leftmost and the configured order reads left to right. A
            // readout the user has since dragged somewhere else keeps that position.
            let configs = settings.settings.menuBar.enabledItems
            let built = configs.reversed().compactMap { config in
                makeItem(readout: config.id,
                         autosaveName: StatusItemController.autosaveName(for: config.id),
                         label: "μStats \(config.metric.label)")
            }
            hosted = built.reversed()

        case .hidden:
            break
        }
        reportVisibility()
    }

    private func makeItem(readout: UUID?, autosaveName: String, label: String) -> Hosted? {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.behavior = [.removalAllowed]
        item.autosaveName = autosaveName

        guard let button = item.button else {
            NSStatusBar.system.removeStatusItem(item)
            return nil
        }
        button.target = self
        button.action = #selector(handleClick(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        button.setAccessibilityRole(.button)
        button.setAccessibilityLabel(label)

        let content = MenuBarContentView(frame: .zero)
        content.translatesAutoresizingMaskIntoConstraints = false
        button.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: button.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: button.trailingAnchor),
            content.topAnchor.constraint(equalTo: button.topAnchor),
            content.bottomAnchor.constraint(equalTo: button.bottomAnchor),
        ])

        return Hosted(readout: readout, item: item, content: content)
    }

    /// Every item goes before the replacement set is reported. This avoids exposing a
    /// transient empty set while a layout rebuild is in progress.
    private func tearDownItems() {
        for entry in hosted {
            NSStatusBar.system.removeStatusItem(entry.item)
        }
        hosted.removeAll()
        activeItem = nil
    }

    // MARK: Geometry

    /// Screen-space rect of the status item button the panel should hang from, which is
    /// the one the user last clicked. Nil when the item is not currently on screen.
    public var anchorRect: NSRect? {
        guard let button = anchorItem?.button, let window = button.window else { return nil }
        return window.convertToScreen(button.convert(button.bounds, to: nil))
    }

    public var anchorScreen: NSScreen? {
        anchorItem?.button?.window?.screen ?? NSScreen.main
    }

    /// The last item clicked, or the first one when the panel is being opened by a hot
    /// key or a menu rather than by a click.
    private var anchorItem: NSStatusItem? {
        if let activeItem, hosted.contains(where: { $0.item === activeItem }) { return activeItem }
        return hosted.first?.item
    }

    public func presentMenu(_ menu: NSMenu) {
        guard let item = anchorItem else { return }
        item.menu = menu
        item.button?.performClick(nil)
        // Detach immediately so the next left-click goes back to our action.
        item.menu = nil
    }

    // MARK: Visibility

    /// `NSStatusItem.isVisible` is not a crowding signal: AppKit documents that it can
    /// remain true while the item is temporarily hidden for lack of menu bar space.
    /// Report only whether μStats has installed status items. That is reliable for the
    /// explicit menu bar setting and avoids throttling from an unsupported inference.
    private func reportVisibility() {
        let visible = !hosted.isEmpty
        guard lastReportedVisibility != visible else { return }
        lastReportedVisibility = visible
        onVisibilityChange?(visible)
    }

    // MARK: Rendering

    /// Re-render whenever the engine publishes or settings change. Observation-driven
    /// rather than timer-driven: no snapshot, no redraw, no wakeup.
    private func beginRendering() {
        renderTask?.cancel()
        let changes = ObservedChanges { [engine, settings, powerTools] in
            _ = engine.snapshot
            _ = settings.revision
            // What the pills draw beyond the settings. Both change a handful of
            // times a session, when a tool is switched.
            _ = powerTools?.keepAwakeActive
            _ = powerTools?.lidClosedActive
        }
        renderTask = Task { @MainActor [weak self] in
            for await _ in changes {
                guard let self else { return }
                self.render()
            }
        }
    }

    private func render() {
        // Settings are read here rather than watched separately, so the combine switch
        // takes effect on the same pass that redraws the numbers under it.
        syncLayout()
        guard !hosted.isEmpty else {
            scheduleCountdownRefresh(at: nil)
            return
        }
        let now = Date()
        var model = MenuBarRenderModel(
            snapshot: steadied(engine.snapshot),
            history: engine.history,
            settings: settings.settings,
            isStale: engine.isStale,
            toolState: powerTools.map {
                .init(keepAwakeActive: $0.keepAwakeActive, lidClosedActive: $0.lidClosedActive)
            },
            now: now)
        stabilizer.apply(&model)
        // Only a timed session drawn as a pill has a text that moves on its own.
        let until = model.tools.contains { $0.kind == .keepAwake }
            ? settings.settings.general.keepAwakeUntil : nil
        scheduleCountdownRefresh(at: until.flatMap {
            MenuBarToolPill.nextCountdownChange(until: $0, now: now)
        })
        for entry in hosted {
            let slice = StatusItemController.slice(model, readout: entry.readout)
            // Read out whether or not the drawing changed: a bar's number is spoken but
            // not drawn, so it moves on ticks that leave the pixels alone.
            let spoken = slice.accessibilityDescription
            if entry.item.button?.accessibilityValue() as? String != spoken {
                entry.item.button?.setAccessibilityValue(spoken)
            }
            guard entry.content.update(with: slice) else { continue }
            let width = entry.content.intrinsicContentSize.width
            if entry.item.length != width { entry.item.length = width }
        }
    }

    /// The one sleep until the keep-awake pill's minute changes. See
    /// `scheduleCountdownRefresh(at:)`.
    private var countdownTask: Task<Void, Never>?
    private var countdownDate: Date?

    /// Arranges one more pass through `render()` at `date`, the moment the keep-awake
    /// pill's text next changes, or none for nil.
    ///
    /// The engine's samples already bring `render()` round, but the engine slows down
    /// and stops when nobody is looking at a number, and the countdown must not drift
    /// with it. So this is one sleep to the minute's edge, replaced only when that
    /// edge moves, the same shape as the session's own expiry in `PowerTools`. Nothing
    /// ticks: with no timed session on the bar there is no task at all, and with one
    /// there is a single wake-up a minute that goes through the render path the item
    /// already has.
    private func scheduleCountdownRefresh(at date: Date?) {
        guard date != countdownDate else { return }
        countdownDate = date
        countdownTask?.cancel()
        guard let date else { countdownTask = nil; return }
        countdownTask = Task { @MainActor [weak self] in
            // A second of tolerance lets the system fold the wake-up into one it was
            // making anyway; a pill a second late on its minute is not something
            // anyone can see.
            try? await Task.sleep(for: .seconds(max(0, date.timeIntervalSinceNow)),
                                  tolerance: .seconds(1))
            guard !Task.isCancelled, let self else { return }
            self.countdownDate = nil
            self.render()
        }
    }

    /// Holds sub-pixel and within-noise changes back from the bar. See its type.
    private var stabilizer = MenuBarStabilizer()

    /// The CPU temperature the menu bar last showed. See `steadied(_:)`.
    private var shownTemperature: Double?
    /// How far the reading has to move from the shown degree before the shown degree
    /// changes. Half a degree is plain rounding, which flips 52/53 on every sample of a
    /// sensor sitting at 52.5; three quarters keeps it still while staying within a
    /// degree of the truth.
    static let temperatureHysteresis = 0.75

    /// The snapshot with the CPU temperature held on the degree last shown until the
    /// reading has clearly left it.
    ///
    /// A redraw of the status item is paid once per menu bar AppKit keeps a copy in,
    /// one per display and full-screen Space, and a temperature dithering across a
    /// rounding boundary was half of all redraws. Only the menu bar sees the held value;
    /// the panel reads the engine directly.
    private func steadied(_ snapshot: SystemSnapshot) -> SystemSnapshot {
        guard var thermal = snapshot.thermal.value, let raw = thermal.cpuCelsius else {
            shownTemperature = nil
            return snapshot
        }
        let shown = Self.steadiedTemperature(raw, shown: shownTemperature)
        shownTemperature = shown
        thermal.cpuCelsius = shown
        var steadied = snapshot
        steadied.thermal = .value(thermal)
        return steadied
    }

    /// The degree to show for `raw`, given the degree on screen now.
    static func steadiedTemperature(_ raw: Double, shown: Double?) -> Double {
        if let shown, abs(raw - shown) < temperatureHysteresis { return shown }
        return raw.rounded()
    }

    /// The whole-bar model narrowed to the one readout an item draws.
    ///
    /// A slice of the finished model rather than a second, per-item build of it: the
    /// item then draws exactly what it would have drawn in the combined bar, including
    /// the joint normalisation a paired metric's graphs depend on, and each item still
    /// redraws only when its own slice changes.
    static func slice(_ model: MenuBarRenderModel, readout: UUID?) -> MenuBarRenderModel {
        guard let readout else { return model }
        var slice = model
        slice.items = model.items.filter { $0.id == readout }
        // The pills stand at one end of the run, so with separate items they ride on the
        // item at that end rather than being drawn once per item.
        if readout != (model.toolsLead ? model.items.first : model.items.last)?.id { slice.tools = [] }
        return slice
    }

    // MARK: Input

    /// Separate items each carry their readout; the combined one is asked which of its
    /// readouts lies under the pointer.
    private func metric(clickedIn button: NSStatusBarButton, event: NSEvent?) -> MenuBarMetric? {
        guard let entry = hosted.first(where: { $0.item.button === button }) else { return nil }
        var readout = entry.readout
        if readout == nil, let event {
            let point = entry.content.convert(event.locationInWindow, from: nil)
            readout = entry.content.readout(atX: point.x)
        }
        let items = settings.settings.menuBar.items
        return items.first { $0.id == readout }?.metric ?? settings.settings.menuBar.enabledItems.first?.metric
    }

    @objc private func handleClick(_ sender: NSStatusBarButton) {
        // Recorded before the action runs, because the action is what reads `anchorRect`
        // and the panel belongs under the item that was clicked.
        activeItem = hosted.first { $0.item.button === sender }?.item
        let event = NSApp.currentEvent
        let isSecondary = event?.type == .rightMouseUp
            || event?.modifierFlags.contains(.control) == true
        if !isSecondary, event?.modifierFlags.contains(.option) == true,
           let onAlternateAction {
            onAlternateAction(metric(clickedIn: sender, event: event))
        } else if isSecondary {
            onSecondaryAction?()
        } else {
            onPrimaryAction?()
        }
    }
}
