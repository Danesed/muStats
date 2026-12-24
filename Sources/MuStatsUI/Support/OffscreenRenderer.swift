import AppKit
import SwiftUI
import MuStatsKit

/// Renders μStats's surfaces to PNG files without a screen.
///
/// Screen capture needs a TCC grant and produces whatever the machine happened to
/// look like at that instant. Rendering offscreen instead is deterministic — same
/// fixture data, same output, every time — and lets a reviewer force combinations
/// that are awkward to stage by hand: light and dark, 1x and 2x, the failure states,
/// and the moment a value is at its widest.
@MainActor
public enum OffscreenRenderer {

    public enum Surface: String, CaseIterable, Sendable {
        case menuBar, panel, settings

        public var label: String {
            switch self {
            case .menuBar: return "menu-bar"
            case .panel: return "panel"
            case .settings: return "settings"
            }
        }
    }

    public enum Scenario: String, CaseIterable, Sendable {
        case nominal, underLoad, charging, charged, degraded, pending

        public var snapshot: SystemSnapshot {
            switch self {
            case .nominal: return SnapshotFixtures.nominal
            case .underLoad: return SnapshotFixtures.underLoad
            case .charging: return SnapshotFixtures.charging
            case .charged: return SnapshotFixtures.charged
            case .degraded: return SnapshotFixtures.degraded
            case .pending: return SnapshotFixtures.pending
            }
        }

        /// The pending state has no history by definition; everything else gets a
        /// realistic waveform so charts are exercised.
        public var history: MetricHistory {
            self == .pending ? MetricHistory() : SnapshotFixtures.history()
        }

        public func dayHistory(collectedMinutes: Int? = nil) -> MinuteHistory {
            self == .pending ? MinuteHistory()
                             : SnapshotFixtures.dayHistory(collectedMinutes: collectedMinutes)
        }
    }

    public struct Request: Sendable {
        public var surface: Surface
        public var scenario: Scenario
        public var isDark: Bool
        public var scale: CGFloat
        public var settings: MuStatsKit.Settings
        /// Minutes of the 24 hour tier to fill, newest first; nil for the whole day.
        public var collectedMinutes: Int?
        /// Live readings with no history behind them: the first seconds after launch,
        /// when every chart is still collecting.
        public var withoutHistory: Bool

        public init(surface: Surface, scenario: Scenario = .nominal, isDark: Bool = false,
                    scale: CGFloat = 2, settings: MuStatsKit.Settings = MuStatsKit.Settings(),
                    collectedMinutes: Int? = nil, withoutHistory: Bool = false) {
            self.surface = surface
            self.scenario = scenario
            self.isDark = isDark
            self.scale = scale
            self.settings = settings
            self.collectedMinutes = collectedMinutes
            self.withoutHistory = withoutHistory
        }

        public var fileName: String {
            "\(surface.label)-\(scenario.rawValue)-\(isDark ? "dark" : "light")@\(Int(scale))x.png"
        }
    }

    public static func render(_ request: Request, to directory: URL) throws -> URL {
        let appearance = NSAppearance(named: request.isDark ? .darkAqua : .aqua)!
        var image: NSImage?

        // Drawing appearance must be current for the whole render, or SwiftUI's
        // semantic colours resolve against the process default instead of the
        // appearance under test — which silently makes every dark render look light.
        appearance.performAsCurrentDrawingAppearance {
            image = renderImage(request, appearance: appearance)
        }

        guard let image, let data = pngData(image, scale: request.scale) else {
            throw RenderError.renderFailed(request.surface)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(request.fileName)
        try data.write(to: url)
        return url
    }

    private static func renderImage(_ request: Request, appearance: NSAppearance) -> NSImage? {
        switch request.surface {
        case .menuBar:
            return renderMenuBar(request, appearance: appearance)
        case .panel:
            return renderHosted(PanelPreviewHost(request: request), appearance: appearance,
                                width: PanelSettings.width, scale: request.scale)
        case .settings:
            return renderHosted(SettingsPreviewHost(request: request), appearance: appearance,
                                width: 620, scale: request.scale)
        }
    }

    /// `MUSTATS_RENDER_LOOKS=battery` or `wifi`: every drawing of that indicator in one bar.
    private static func everyLook(of metric: MenuBarMetric) -> [MenuBarItemRender] {
        var menuBar = MenuBarSettings(items: [MenuBarItemConfig(metric: metric, style: metric.supportedStyles[0])])
        menuBar.showsBatteryPercentage = false
        var snapshot = SystemSnapshot()
        snapshot.power = .value(PowerSnapshot(hasBattery: true, percentage: 65, isCharging: false, isPluggedIn: false))
        snapshot.network = .value(NetworkSnapshot(connectionType: .wifi, wifi: WiFiInfo(rssi: -68)))
        func item() -> [MenuBarItemRender] {
            MenuBarRenderModel(snapshot: snapshot, history: MetricHistory(),
                               settings: MuStatsKit.Settings(menuBar: menuBar), isStale: false).items
        }
        return metric == .battery
            ? BatteryLook.allCases.flatMap { menuBar.batteryLook = $0; return item() }
            : WiFiLook.allCases.flatMap { menuBar.wifiLook = $0; return item() }
    }

    /// The status item is a hand-drawn AppKit view, so it is captured through the
    /// view's own display path rather than SwiftUI's renderer — this is the exact
    /// code that runs in the real menu bar.
    private static func renderMenuBar(_ request: Request, appearance: NSAppearance) -> NSImage? {
        var settings = request.settings
        // `MUSTATS_RINGS=1` renders the rings; `MUSTATS_RINGS=cpuUsage,battery` those rings.
        if let rings = ProcessInfo.processInfo.environment["MUSTATS_RINGS"] {
            settings.menuBar.showsRings = true
            let metrics = rings.split(separator: ",").compactMap { MenuBarMetric(rawValue: String($0)) }
            if !metrics.isEmpty { settings.menuBar.ringMetrics = MenuBarSettings.sanitizedRings(metrics) }
        }
        if let raw = ProcessInfo.processInfo.environment["MUSTATS_RING_COLORS"],
           let colors = RingColors(rawValue: raw) {
            settings.menuBar.ringColors = colors
        }
        // `MUSTATS_RENDER_BATTERY=ring` renders another battery; `ring:plain` without digits.
        if let raw = ProcessInfo.processInfo.environment["MUSTATS_RENDER_BATTERY"]?.split(separator: ":"),
           let look = raw.first.flatMap({ BatteryLook(rawValue: String($0)) }) {
            settings.menuBar.batteryLook = look
            settings.menuBar.showsBatteryPercentage = raw.count == 1
        }
        if ProcessInfo.processInfo.environment["MUSTATS_RENDER_TOOLS_LEAD"] != nil { settings.menuBar.toolsLead = true }
        PreviewEngine.applyToolEnvironment(to: &settings)
        // `MUSTATS_RENDER_NO_TOOL_ICONS=1` renders the tool pills as text alone.
        if ProcessInfo.processInfo.environment["MUSTATS_RENDER_NO_TOOL_ICONS"] != nil {
            settings.menuBar.showsToolIcons = false
        }
        // `MUSTATS_RENDER_LID=1` renders keep awake as held with the lid closed, which
        // only the helper can report and no setting stands in for.
        let lidHeld = ProcessInfo.processInfo.environment["MUSTATS_RENDER_LID"] != nil
        var model = MenuBarRenderModel(snapshot: request.scenario.snapshot,
                                       history: request.scenario.history,
                                       settings: settings,
                                       isStale: false,
                                       toolState: lidHeld
                                           ? .init(keepAwakeActive: settings.general.keepAwake,
                                                   lidClosedActive: true)
                                           : nil)
        if let metric = ProcessInfo.processInfo.environment["MUSTATS_RENDER_LOOKS"].flatMap(MenuBarMetric.init(rawValue:)) {
            model.items = everyLook(of: metric)
        }
        let view = MenuBarContentView(frame: .zero)
        view.appearance = appearance
        view.update(with: model)

        let size = view.intrinsicContentSize
        guard size.width > 0, size.height > 0 else { return nil }
        view.frame = NSRect(origin: .zero, size: size)
        view.layoutSubtreeIfNeeded()

        guard let rep = scaledRep(size: size, scale: request.scale) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)

        // Composite onto the menu bar's own backdrop so contrast can be judged
        // honestly; a status item drawn on transparency tells you nothing.
        //
        // Done through an explicit bitmap context rather than NSImage.lockFocus():
        // this process runs with activation policy .prohibited and has no window
        // server focus stack, so lockFocus silently produces a transparent image.
        let backdrop = request.isDark
            ? NSColor(calibratedWhite: 0.13, alpha: 1)
            : NSColor(calibratedWhite: 0.96, alpha: 1)

        guard let canvas = scaledRep(size: size, scale: request.scale) else { return nil }

        NSGraphicsContext.saveGraphicsState()
        let context = NSGraphicsContext(bitmapImageRep: canvas)
        NSGraphicsContext.current = context
        // Fill through CGContext rather than NSColor.setFill/NSRect.fill: the AppKit
        // fill path depends on graphics state this windowless process does not have,
        // and silently no-ops, leaving a transparent backdrop.
        if let cg = context?.cgContext {
            cg.setFillColor(backdrop.cgColor)
            cg.fill(CGRect(origin: .zero, size: size))
            // Composited via CGContext with an explicit normal blend mode.
            // `NSImageRep.draw(in:)` inherits the context's compositing operation,
            // which defaults to .copy here and replaced the backdrop with the view's
            // own transparent pixels — producing an image that looked entirely empty.
            if let cgImage = rep.cgImage {
                cg.setBlendMode(.normal)
                cg.draw(cgImage, in: CGRect(origin: .zero, size: size))
            }
        }
        NSGraphicsContext.restoreGraphicsState()

        let image = NSImage(size: size)
        image.addRepresentation(canvas)
        return image
    }

    private static func renderHosted<Content: View>(_ content: Content,
                                                    appearance: NSAppearance,
                                                    width: CGFloat,
                                                    scale: CGFloat) -> NSImage? {
        let hosting = NSHostingView(rootView: content)
        hosting.appearance = appearance
        let fitting = hosting.fittingSize
        let size = NSSize(width: max(width, fitting.width),
                          height: max(fitting.height, 1))
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.layoutSubtreeIfNeeded()

        guard let rep = scaledRep(size: size, scale: scale) else { return nil }
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        let image = NSImage(size: size)
        image.addRepresentation(rep)
        return image
    }

    /// A representation whose pixel count is `scale` times its point size, which is what
    /// makes a view redraw at that scale instead of being resampled afterwards.
    ///
    /// `bitmapImageRepForCachingDisplay(in:)` was used here and always answered a 1x
    /// representation, because the backing scale it reads comes from the view's window
    /// and this process has none. Every surface was therefore drawn once at 1x and
    /// stretched by `pngData`, so `--scale 2` and above produced a blurred copy rather
    /// than a sharper render, and the 1x-versus-2x comparison the flag exists for
    /// compared an image against an interpolation of itself.
    private static func scaledRep(size: NSSize, scale: CGFloat) -> NSBitmapImageRep? {
        // `Int(_:)` traps on an infinite or NaN Double rather than saturating, so a
        // pixel count that is not a real number has to be caught before the cast. The
        // CLI validates its own `--scale`; this is the backstop for every other caller.
        let pixels = NSSize(width: (size.width * scale).rounded(),
                            height: (size.height * scale).rounded())
        guard pixels.width.isFinite, pixels.height.isFinite,
              pixels.width >= 1, pixels.height >= 1,
              pixels.width <= 32_768, pixels.height <= 32_768 else { return nil }
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil,
                                   pixelsWide: Int(pixels.width),
                                   pixelsHigh: Int(pixels.height),
                                   bitsPerSample: 8,
                                   samplesPerPixel: 4,
                                   hasAlpha: true,
                                   isPlanar: false,
                                   colorSpaceName: .deviceRGB,
                                   bytesPerRow: 0,
                                   bitsPerPixel: 0)
        rep?.size = size
        return rep
    }

    /// Writes at the requested backing scale so 1x and 2x rendering can be compared —
    /// hairlines and text snapping look different at each, and Retina-only review
    /// hides real 1x defects.
    private static func pngData(_ image: NSImage, scale: CGFloat) -> Data? {
        let pointSize = image.size
        let pixelWidth = Int((pointSize.width * scale).rounded())
        let pixelHeight = Int((pointSize.height * scale).rounded())
        guard pixelWidth > 0, pixelHeight > 0 else { return nil }

        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil,
                                         pixelsWide: pixelWidth,
                                         pixelsHigh: pixelHeight,
                                         bitsPerSample: 8,
                                         samplesPerPixel: 4,
                                         hasAlpha: true,
                                         isPlanar: false,
                                         colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0,
                                         bitsPerPixel: 0) else { return nil }
        rep.size = pointSize

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(origin: .zero, size: pointSize),
                   from: .zero, operation: .sourceOver, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()

        return rep.representation(using: .png, properties: [:])
    }

    public enum RenderError: Error, CustomStringConvertible {
        case renderFailed(Surface)
        public var description: String {
            switch self {
            case .renderFailed(let surface): return "failed to render \(surface.label)"
            }
        }
    }
}

// MARK: - Preview hosts

/// Wraps each surface with the chrome it has in the real app, so the render shows
/// what the user sees rather than a bare content view.
private struct PanelPreviewHost: View {
    let request: OffscreenRenderer.Request

    var body: some View {
        // Stands SwiftUI's `.regularMaterial` in for the panel window's real glass,
        // which draws nothing offscreen. The sheen over it is the one the window used
        // before Liquid Glass, so the glass edge at least renders here.
        PanelRootView(engine: PreviewEngine.make(request), settings: PreviewEngine.store(request))
            // `MUSTATS_RENDER_TAB=today` renders the Today tab, `chip` the live chip.
            .environment(\.panelInitialTab, {
                switch ProcessInfo.processInfo.environment["MUSTATS_RENDER_TAB"] {
                case "today": return .today
                case "chip": return .chip
                case "tools": return .tools
                case "extras": return .extras
                default: return .now
                }
            }())
            // `MUSTATS_RENDER_RECAP=360` renders the line a panel closed for that many
            // minutes opens on.
            .environment(\.panelRecap, {
                guard let minutes = ProcessInfo.processInfo.environment["MUSTATS_RENDER_RECAP"].flatMap(Double.init)
                else { return nil }
                let now = SnapshotFixtures.referenceDate
                return PanelRecap.make(events: PanelEvents.detect(in: SnapshotFixtures.dayHistory()),
                                       since: now.addingTimeInterval(-60 * minutes), now: now)
            }())
            // `MUSTATS_RENDER_PROCESS=confirm:Xcode,demoted:Music` renders a row's note
            // or its efficiency marker; see `PanelProcessRender`.
            .environment(\.processActions,
                         PanelProcessRender.actions(apps: request.scenario.snapshot.processes.value?.apps ?? [],
                                                    settings: PreviewEngine.store(request)))
            .floatingSurface(in: RoundedRectangle(cornerRadius: Design.Radius.panel,
                                                  style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: Design.Radius.panel, style: .continuous))
            .environment(\.rendersOffscreen, true)
    }
}

private struct SettingsPreviewHost: View {
    let request: OffscreenRenderer.Request

    var body: some View {
        // The engine must be passed here, not just the store: the panes gate metric
        // choices on whether a collector is supported on this machine, and without an
        // engine every availability check silently answers "pending" — which is why
        // all four scenario renders were byte-identical.
        SettingsRootView(settings: PreviewEngine.store(request),
                         engine: PreviewEngine.make(request))
            // The window's glass, stood in for the same way the panel's is: its real
            // glass draws nothing offscreen, so without this the whole settings render
            // is content floating on transparency.
            .floatingSurface(in: RoundedRectangle(cornerRadius: Design.Radius.panel,
                                                  style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: Design.Radius.panel, style: .continuous))
            .environment(\.rendersOffscreen, true)
    }
}

/// Builds an engine primed with fixture data instead of live samples.
@MainActor
enum PreviewEngine {
    private static var engineCache: [String: MetricsEngine] = [:]
    private static var storeCache: [String: SettingsStore] = [:]

    static func store(_ request: OffscreenRenderer.Request) -> SettingsStore {
        let key = cacheKey(request)
        if let existing = storeCache[key] { return existing }
        // A temporary directory keeps rendering from touching the user's real settings.
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MuStatsRender-\(UUID().uuidString)")
        let store = SettingsStore(directory: directory)
        store.update {
            $0 = request.settings
            // `MUSTATS_RENDER_GAUGES=1` closes every module and draws the gauges.
            if ProcessInfo.processInfo.environment["MUSTATS_RENDER_GAUGES"] != nil {
                $0.panel.showsGauges = true
                $0.panel.collapsedModules = Set(PanelModule.allCases)
            }
        }
        // `MUSTATS_RENDER_CHIP=1`, or the name of a chip, adds the Chip tab to a render
        // of another tab.
        if ProcessInfo.processInfo.environment["MUSTATS_RENDER_TAB"] == "chip"
            || ProcessInfo.processInfo.environment["MUSTATS_RENDER_CHIP"] != nil {
            store.update { $0.panel.showsLiveChip = true }
        }
        if ProcessInfo.processInfo.environment["MUSTATS_RINGS"] != nil {
            store.update { $0.menuBar.showsRings = true }
        }
        store.update { applyToolEnvironment(to: &$0) }
        storeCache[key] = store
        return store
    }

    /// The tools, as the environment asks for them. Shared by the panel's store and
    /// the menu bar render, which builds its model from settings and has no store.
    static func applyToolEnvironment(to settings: inout MuStatsKit.Settings) {
        // `MUSTATS_RENDER_AWAKE=83` renders a keep-awake session with 83 minutes left;
        // `always` renders one with no end, and `app:Xcode` one that waits for that app.
        if let awake = ProcessInfo.processInfo.environment["MUSTATS_RENDER_AWAKE"] {
            if awake.hasPrefix("app:") {
                let nobody = ProcessIdentity(pid: 2, startSeconds: 1, startMicroseconds: 0)
                settings.general.keepAwakeSession = .whileRunning(AwaitedProcess(name: String(awake.dropFirst(4)),
                                                                                 identity: nobody))
            } else {
                settings.general.keepAwakeSession = Double(awake).map { .until(Date().addingTimeInterval($0 * 60)) } ?? .always
            }
        }
        // `MUSTATS_RENDER_FANS=1` renders the fans held at 40%; a number from 1 to
        // 100 renders that share.
        if let fans = ProcessInfo.processInfo.environment["MUSTATS_RENDER_FANS"] {
            let share = Int(fans) ?? 1
            settings.general.fanPercent = share > 1 ? min(share, 100) : 40
        }
        // `MUSTATS_RENDER_SIZES=fans:small,sound:large` gives tools another size.
        for pair in ProcessInfo.processInfo.environment["MUSTATS_RENDER_SIZES"]?.split(separator: ",") ?? [] {
            let parts = pair.split(separator: ":").map(String.init)
            if parts.count == 2, let tool = PanelTool(rawValue: parts[0]) {
                settings.panel.toolSizes[tool] = ToolSize(rawValue: parts[1])
            }
        }
        if ProcessInfo.processInfo.environment["MUSTATS_RENDER_MICROPHONE"] == "locked" {
            settings.general.locksMicrophoneLevel = true
        }
        // `MUSTATS_RENDER_ORDER=1` renders the outputs and the microphones in order.
        if ProcessInfo.processInfo.environment["MUSTATS_RENDER_ORDER"] != nil {
            settings.general.keepsOutputOrder = true
            settings.general.keepsMicrophoneOrder = true
            settings.general.outputOrder = [.init(uid: "headphones", name: "AirPods Pro", kind: .headphones),
                                            .init(uid: "mac", name: "MacBook Pro Speakers", kind: .mac),
                                            .init(uid: "monitor", name: "LG ULTRAWIDE", kind: .monitor, isSkipped: true)]
            settings.general.microphoneOrder = [.init(uid: "mac", name: "MacBook Pro Microphone", kind: .mac),
                                                .init(uid: "headphones", name: "AirPods Pro", kind: .headphones)]
        }
        // `MUSTATS_RENDER_SOUND=1` renders the Sound tool open, with Safari at 60%
        // and Podcasts muted; `denied` adds the line shown without the permission.
        if ProcessInfo.processInfo.environment["MUSTATS_RENDER_SOUND"] != nil {
            settings.general.appVolumes = ["com.apple.Safari": 60, "com.apple.podcasts": 0]
            settings.general.appOutputs = ["com.apple.Music": SoundTool.renderOutputs[1]]
            // The list shows only with the tool on: draw the switch as it would be.
            settings.general.soundByAppEnabled = true
        }
    }

    static func make(_ request: OffscreenRenderer.Request) -> MetricsEngine {
        let key = cacheKey(request)
        if let existing = engineCache[key] { return existing }
        let engine = MetricsEngine(settingsStore: store(request))
        // `MUSTATS_RENDER_CHIP="M5 Max"` renders the Mac that has that chip.
        let snapshot = request.scenario.snapshot
        engine.loadFixture(snapshot: ChipFixture.rendered?.applied(to: snapshot) ?? snapshot,
                           history: request.withoutHistory ? MetricHistory() : request.scenario.history,
                           dayHistory: request.withoutHistory ? MinuteHistory()
                               : request.scenario.dayHistory(collectedMinutes: request.collectedMinutes),
                           monthHistory: request.withoutHistory
                               ? MinuteHistory(capacity: MinuteHistory.monthCapacity,
                                               bucketDuration: MinuteHistory.monthBucketDuration)
                               : SnapshotFixtures.monthHistory(
                                   collectedHours: request.collectedMinutes.map { max(1, $0 / 60) }))
        // `MUSTATS_RENDER_UPDATE=5` renders a Mac updated that many days ago.
        if let days = ProcessInfo.processInfo.environment["MUSTATS_RENDER_UPDATE"].flatMap(Double.init) {
            engine.systemUpdate = SystemUpdateRecord(
                version: "26.5.2", build: "25F80", previousVersion: "26.5.1",
                updatedAt: SnapshotFixtures.referenceDate.addingTimeInterval(-86_400 * days))
        }
        // Fixtures carry a fixed date, which would otherwise read as stale.
        engine.staleOverride = false
        engineCache[key] = engine
        return engine
    }

    private static func cacheKey(_ request: OffscreenRenderer.Request) -> String {
        "\(request.surface.rawValue)-\(request.scenario.rawValue)-\(request.isDark)-\(request.collectedMinutes ?? -1)-\(request.withoutHistory)"
    }
}
