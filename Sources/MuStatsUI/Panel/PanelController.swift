import AppKit
import ApplicationServices
import SwiftUI
import MuStatsKit

/// Hosts the popover-style panel that opens from the status item.
///
/// An `NSPanel` rather than an `NSPopover`: a popover cannot be shown without
/// activating the app, cannot survive a Space change gracefully, and gives no
/// control over its own corner radius or material.
@MainActor
public final class PanelController: NSObject, NSWindowDelegate {

    public var onVisibilityChange: ((Bool) -> Void)?
    public var onRequestSettings: (() -> Void)?
    public var onRequestQuit: (() -> Void)?
    /// Opens Activity Monitor on the given tab (0 CPU … 4 Network), or as it was left.
    public var onRequestActivityMonitor: ((Int?) -> Void)?

    private let engine: MetricsEngine
    private let settings: SettingsStore
    private let powerTools: PowerTools?
    /// The row actions and what each row says about them. Here, not in a view: the
    /// window's views are released while the panel is shut.
    private let processActions: PanelProcessActions
    /// Absent in the offscreen renderer. The panel's update row is drawn from it.
    private let updates: SoftwareUpdater?
    /// Internal rather than private so tests can assert on the window this
    /// controller actually owns; `NSApp.windows` can briefly hold a second panel
    /// window while another show/hide cycle fades out.
    internal private(set) var window: PanelWindow?
    internal private(set) var layout: PanelLayoutState?
    private var isDisclosureTransitionActive = false
    /// Animations still running in the current disclosure: SwiftUI's reveal and
    /// AppKit's window resize. Both finishing only means the transaction *may* be
    /// done — `finishDisclosure` still waits for the frame to arrive.
    private var disclosureAnimationsPending = 0

    /// Every `NSEvent` monitor and notification observer this controller owns, in one
    /// place. Two collections, one lifetime: they are installed together when the
    /// panel appears and torn down together on every path that hides it.
    private var monitors: [Any] = []
    private var observers: [any NSObjectProtocol] = []

    /// Where the panel was last anchored, so it can re-anchor itself when its content
    /// changes height without being told again by the status item.
    private var lastAnchor: NSRect?
    private var lastScreen: NSScreen?

    /// Bumped on every show and hide so a fade-out that is still running cannot order
    /// out a panel the user has re-opened in the meantime.
    private var presentation: UInt64 = 0
    private var isPositioning = false

    /// Pending release of the hidden panel's view tree. See `scheduleWindowRelease`.
    /// When the panel was last closed, kept across launches: what the status line
    /// measures "since you last looked" from.
    private var lastHidden: Date? = (UserDefaults.standard.object(forKey: PanelController.lastHiddenKey) as? Date) {
        didSet { UserDefaults.standard.set(lastHidden, forKey: Self.lastHiddenKey) }
    }
    static let lastHiddenKey = "panel.lastHidden"

    /// The collapsed set the user left, while the panel shows one it opened for them.
    private var collapsedBeforeAutoOpen: Set<PanelModule>?
    /// The set the automatic opening produced, to tell whether the user changed it.
    private var collapsedAfterAutoOpen: Set<PanelModule>?
    private var autoOpenedModule: PanelModule?
    /// A module the user folded after it was opened for them. Left alone until its
    /// reading is calm again: one refusal is an answer.
    private var autoOpenDeclined: PanelModule?

    /// The app that was in front when the panel opened, to give the keyboard back to.
    private var appBeforePanel: NSRunningApplication?

    private var releaseTask: Task<Void, Never>?
    private var memoryPressureSource: (any DispatchSourceMemoryPressure)?

    /// How long a hidden panel keeps its window alive before the view tree is thrown
    /// away.
    ///
    /// The panel's SwiftUI graph costs 9.6 MB of dirty heap and rebuilding it costs
    /// 27 ms on the measured machine. Keep it briefly for bursts of use, and release
    /// it sooner if the system reports memory pressure.
    private static let windowReleaseDelay: Duration = .seconds(30)

    public init(engine: MetricsEngine, settings: SettingsStore, updates: SoftwareUpdater? = nil,
                powerTools: PowerTools? = nil, efficiency: EfficiencyCores? = nil,
                rules: EfficiencyRules? = nil) {
        self.engine = engine
        self.settings = settings
        self.updates = updates
        self.powerTools = powerTools
        self.processActions = PanelProcessActions(efficiency: efficiency, rules: rules, settings: settings)
        super.init()
    }

    public private(set) var isVisible = false {
        didSet {
            guard isVisible != oldValue else { return }
            onVisibilityChange?(isVisible)
        }
    }

    /// Live count of installed event monitors and observers.
    ///
    /// Monitor leaks are silent — nothing looks wrong until the app has forty stale
    /// global monitors — so the count is exposed for verification rather than left to
    /// be reasoned about.
    public var activeEventMonitorCount: Int { monitors.count + observers.count }

    // MARK: Presentation

    public func show(anchoredTo anchor: NSRect?, on screen: NSScreen?) {
        present(anchoredTo: anchor, on: screen, opensOnAlert: true)
    }

    private func present(anchoredTo anchor: NSRect?, on screen: NSScreen?, opensOnAlert: Bool) {
        if opensOnAlert, !isVisible { openOnAlert() }
        releaseTask?.cancel()
        releaseTask = nil
        memoryPressureSource?.cancel()
        memoryPressureSource = nil
        let window = existingOrNewWindow()
        // Once, as the panel opens: one walk over the day for the whole time it is up.
        layout?.recap = PanelRecap.make(events: PanelEvents.detect(in: engine.dayHistory),
                                        since: lastHidden, now: Date())
        lastAnchor = anchor
        lastScreen = screen ?? anchor.flatMap(Self.screen(containing:))
        presentation &+= 1

        position(window, anchoredTo: anchor, on: lastScreen)
        // On screen at once. The panel is opened many times a day, and an entrance
        // replayed every time is a delay between the click and the numbers. Only the
        // close fades.
        window.alphaValue = 1
        // The app in front, so the keyboard can go back to it when the panel closes.
        if !NSApp.isActive { appBeforePanel = NSWorkspace.shared.frontmostApplication }
        processActions.pidBehindPanel = appBeforePanel?.processIdentifier
        // Helpers an app started since, and the processes that have exited.
        if let rules = processActions.rules { Task { await rules.refresh() } }
        window.orderFrontRegardless()
        // Key from the first frame. A panel that is not key is drawn in its inactive
        // look, and on macOS 26 that includes the glass: the shading it takes from the
        // menu bar appeared only on the first click inside. Becoming key activates
        // μStats, so the app in front gives up the keyboard while the panel is open;
        // `hide` hands it back.
        window.makeKey()
        installDismissMonitors()
        followList(in: window)
        isVisible = true
        layout?.isPanelVisible = true
        remeasureAfterPresent()
        WindowLog.log("panel shown frame=\(window.frame) key=\(window.isKeyWindow) appActive=\(NSApp.isActive) monitors=\(activeEventMonitorCount)")
    }

    /// The module to unfold as the panel opens: the one the status line would name,
    /// when its reading is at warning or critical. Nil when the user turned this off,
    /// when it is already open, or when they folded it the last time.
    static func moduleToOpen(panel: PanelSettings, alerting: PanelModule?,
                             declined: PanelModule?) -> PanelModule? {
        guard panel.opensOnAlert, let alerting, alerting != declined,
              panel.visibleModules.contains(alerting),
              panel.collapsedModules.contains(alerting) else { return nil }
        return alerting
    }

    /// Answer before the question: a reader who opens the panel while the Mac is
    /// struggling wants to know what is doing it, and that is one click further in.
    private func openOnAlert() {
        let panel = settings.settings.panel
        let insight = PanelInsight.make(modules: panel.visibleModules, engine: engine,
                                        formatter: MetricFormatter(settings: settings.settings.general))
        let alerting = insight.level != .none ? insight.module : nil
        if let declined = autoOpenDeclined, declined != alerting { autoOpenDeclined = nil }
        guard let module = Self.moduleToOpen(panel: panel, alerting: alerting,
                                             declined: autoOpenDeclined) else { return }
        collapsedBeforeAutoOpen = panel.collapsedModules
        let opened = panel.collapsedModules(toggling: module)
        collapsedAfterAutoOpen = opened
        autoOpenedModule = module
        settings.update { $0.panel.collapsedModules = opened }
    }

    /// Put the modules back the way the user left them, unless they changed them
    /// while the panel was open: then what they chose stands.
    private func restoreAfterAutoOpen() {
        defer {
            collapsedBeforeAutoOpen = nil
            collapsedAfterAutoOpen = nil
            autoOpenedModule = nil
        }
        guard let before = collapsedBeforeAutoOpen, let after = collapsedAfterAutoOpen else { return }
        if settings.settings.panel.collapsedModules == after {
            settings.update { $0.panel.collapsedModules = before }
        } else {
            autoOpenDeclined = autoOpenedModule
        }
    }

    /// Open the panel with `module` expanded, on the Now tab. Already open, the module
    /// unfolds where it is.
    public func show(expanding module: PanelModule, anchoredTo anchor: NSRect?, on screen: NSScreen?) {
        if settings.settings.panel.collapsedModules.contains(module) {
            settings.update { $0.panel.collapsedModules = $0.panel.collapsedModules(toggling: module) }
        }
        // The caller named the module; the one in alert does not get to replace it.
        if !isVisible { present(anchoredTo: anchor, on: screen, opensOnAlert: false) }
        layout?.request(module)
    }

    /// Open the panel on the list the tools are chosen and ordered from.
    public func showToolArranger(anchoredTo anchor: NSRect?, on screen: NSScreen?) {
        if !isVisible { present(anchoredTo: anchor, on: screen, opensOnAlert: false) }
        layout?.selectedTab = .tools
        layout?.arrangesTools = true
    }

    /// The same toggle a row click performs, for `mustats://toggle/<module>`:
    /// scripted driving goes through the identical staged transaction so what it
    /// exercises is what a click exercises.
    public func toggle(module: PanelModule, anchoredTo anchor: NSRect?, on screen: NSScreen?) {
        if !isVisible { present(anchoredTo: anchor, on: screen, opensOnAlert: false) }
        toggleModule(module)
    }

    public func hide() {
        // Unconditional: a monitor must never outlive the state that installed it,
        // even if this is called on a path where the panel was already hidden.
        removeDismissMonitors()
        guard let window, isVisible else { return }
        presentation &+= 1
        let generation = presentation
        isVisible = false
        returnFocus()
        restoreAfterAutoOpen()
        lastHidden = Date()
        layout?.isPanelVisible = false
        layout?.arrangesTools = false
        engine.setPanelDetails([], processCount: false)
        // A question left open is not one to find again at the next opening, and the
        // few seconds of follow-up after a Quit end with the panel.
        processActions.clear()
        // A disclosure interrupted by a dismiss would otherwise hold its transition
        // flag until the deadline fired; nothing is mid-flight once the panel is
        // gone, and the next open must not find every click ignored.
        isDisclosureTransitionActive = false
        disclosureAnimationsPending = 0
        disclosureDestination = nil
        disclosureDeadline = nil
        layout?.isDisclosureTransitionActive = false
        layout?.collapsedModulesOverride = nil
        layout?.focusedModule = nil
        layout?.disclosureOrigin = nil
        NSAnimationContext.runAnimationGroup { context in
            // Opacity only, so it stays under Reduce Motion as well.
            context.duration = 0.1
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            window.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                // The panel may have been re-opened during the fade; ordering it out
                // here would hide a window the user just asked for.
                guard let self, self.presentation == generation else { return }
                window.orderOut(nil)
            }
        }
        scheduleWindowRelease()
        WindowLog.log("panel hidden monitors=\(activeEventMonitorCount)")
    }

    /// Gives the keyboard back to the app that had it before the panel opened.
    ///
    /// Not when the panel closed because that app, or another, was clicked: it is
    /// already in front. Not when the panel closed to open another μStats window,
    /// such as Settings: that window is where the user is going. Not when the panel
    /// has been opened again. Checked a turn later, so a window opened right after
    /// `hide` is already on screen.
    private func returnFocus() {
        guard let previous = appBeforePanel else { return }
        appBeforePanel = nil
        DispatchQueue.main.async { [weak self] in
            // Reopened in the meantime: the keyboard belongs to the panel again, and
            // handing it away now would close the panel the user just opened.
            guard self?.isVisible != true else { return }
            guard NSApp.isActive, !previous.isTerminated else { return }
            let otherWindow = NSApp.windows.contains { $0 !== self?.window && $0.isVisible && $0.level == .normal }
            guard !otherWindow else { return }
            previous.activate()
        }
    }

    /// Throw away a long-hidden panel's window, and with it the SwiftUI view tree.
    ///
    /// `orderOut` alone reclaims nothing: AppKit keeps every window that has not been
    /// *closed* in the application's window list, so a panel opened once at breakfast
    /// still holds its whole view graph at midnight.
    private func scheduleWindowRelease() {
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in
            Task { @MainActor [weak self] in self?.handleMemoryPressure() }
        }
        source.activate()
        memoryPressureSource = source
        releaseWindow(after: Self.windowReleaseDelay)
    }

    func handleMemoryPressure() {
        guard !isVisible, window != nil else { return }
        releaseWindow(after: .zero)
    }

    private func releaseWindow(after delay: Duration) {
        releaseTask?.cancel()
        releaseTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, !self.isVisible, let window = self.window else { return }
            self.releaseTask = nil
            self.memoryPressureSource?.cancel()
            self.memoryPressureSource = nil
            self.window = nil
            self.layout = nil
            if let observer = self.listObserver { NotificationCenter.default.removeObserver(observer) }
            self.listObserver = nil
            self.lastAnchor = nil
            self.lastScreen = nil
            // Dropping the delegate first: `close` notifies it, and this controller has
            // nothing useful to do with a resize on a window it is discarding.
            window.delegate = nil
            window.close()
            WindowLog.log("hidden panel window released")
            // Closing frees the view tree, but the allocator keeps the freed pages: an
            // opened panel peaks near 185 MB and the process then sat at 66 MB for the
            // rest of the day. A turn of the run loop later, once the autorelease pool
            // has let go of the last of it, the free pages go back to the system.
            try? await Task.sleep(for: .seconds(1))
            malloc_zone_pressure_relief(nil, 0)
        }
    }

    public func reanchor(to anchor: NSRect?, on screen: NSScreen?) {
        guard let window, isVisible else { return }
        lastAnchor = anchor
        lastScreen = screen ?? anchor.flatMap(Self.screen(containing:))
        // Mid-transition the measured height is partway through the reveal;
        // the finish-time position() applies this anchor with an honest measure.
        guard !isDisclosureTransitionActive else { return }
        position(window, anchoredTo: anchor, on: lastScreen)
    }

    private var motionDuration: TimeInterval {
        Design.Motion.respectingAccessibility(Design.Motion.present) == nil ? 0 : 0.14
    }

    private func existingOrNewWindow() -> PanelWindow {
        if let window { return window }
        let layout = PanelLayoutState()
        layout.toggleModule = { [weak self] module in
            self?.toggleModule(module)
        }
        let root = PanelRootView(engine: engine, settings: settings, updates: updates,
                                 layout: layout, powerTools: powerTools)
            .environment(\.processActions, processActions)
            .environment(\.panelActions, PanelActions(
                openSettings: { [weak self] in self?.onRequestSettings?() },
                quit: { [weak self] in self?.onRequestQuit?() },
                openActivityMonitor: { [weak self] tab in
                    self?.hide()
                    self?.onRequestActivityMonitor?(tab)
                },
                dismiss: { [weak self] in self?.hide() }
            ))
        // The window tracks its content's height, so collapsing a module or ejecting a
        // volume resizes the panel instead of clipping it or leaving a gap.
        let hosting = ContentSizedHostingView(rootView: root)
        hosting.onContentSizeChange = { [weak self] in self?.scheduleContentResize() }

        let window = PanelWindow(contentView: hosting)
        window.delegate = self
        // Escape is handled here as well as by the key monitor, so it still works if
        // the panel is key but the monitor is not installed.
        window.onCancel = { [weak self] in self?.hide() }
        self.layout = layout
        self.window = window
        return window
    }

    // MARK: Geometry

    /// Toggle one module as a single AppKit/SwiftUI transaction.
    ///
    /// SwiftUI's intrinsic height is an animation value, so following each invalidation
    /// makes the window chase the content one run-loop turn behind. Instead, stage the
    /// final hierarchy synchronously to obtain one destination, restore the current
    /// hierarchy before anything is displayed, then animate both systems to that one
    /// destination. Intrinsic callbacks and resize delegate re-entry are ignored until
    /// the transaction has completed.
    func toggleModule(_ module: PanelModule) {
        Haptics.tap()
        guard !isDisclosureTransitionActive else { return }

        let current = settings.settings.panel.collapsedModules
        let target = settings.settings.panel.collapsedModules(toggling: module)

        guard let window, isVisible, let layout else {
            settings.update { $0.panel.collapsedModules = target }
            return
        }

        isDisclosureTransitionActive = true

        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        // Enter the transition on its own layout pass, before the hierarchy changes
        // shape. The scroll indicator is retired here, so the measurement below cannot
        // be the pass that flashes one.
        withTransaction(transaction) {
            layout.isDisclosureTransitionActive = true
            layout.disclosureOrigin = current
        }
        window.layoutIfNeeded()

        // Measure the final hierarchy without allowing the staging state to animate or
        // reach the screen. The window itself remains on its current frame throughout.
        withTransaction(transaction) {
            layout.collapsedModulesOverride = target
        }
        window.layoutIfNeeded()
        let fitting = stagedSize(of: window)
        let destination = targetFrame(for: fitting, anchoredTo: lastAnchor, on: lastScreen)
        WindowLog.log("disclosure \(module.rawValue) fitting=\(fitting) dest=\(destination) win=\(window.frame)")

        let duration = disclosureDuration
        // Reduce Motion: nothing to animate, so the ordering is the whole job. The
        // hierarchy is already staged at its final shape, so the window is taken to the
        // frame that fits it before anything is drawn, and the setting is written
        // behind that. Nothing is ever laid out taller than the window holding it, and
        // implicit AppKit animations are off for the exchange, so neither the scroller
        // nor the backdrop has anything to fade.
        if duration == 0 {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            window.setFrame(destination, display: false)
            settings.update { $0.panel.collapsedModules = target }
            withTransaction(transaction) {
                layout.collapsedModulesOverride = nil
                layout.disclosureOrigin = nil
                layout.isDisclosureTransitionActive = false
            }
            window.layoutIfNeeded()
            window.displayIfNeeded()
            CATransaction.commit()
            isDisclosureTransitionActive = false
            position(window, anchoredTo: lastAnchor, on: lastScreen)
            return
        }

        withTransaction(transaction) {
            layout.collapsedModulesOverride = current
        }
        window.layoutIfNeeded()

        // Persist behind the presentation override so this write cannot restructure the
        // visible tree before the coordinated transition begins.
        settings.update { $0.panel.collapsedModules = target }

        // The transition ends when the later of the two animations ends, not when
        // AppKit's does.
        //
        // The two are given the same curve and the same duration, but SwiftUI's starts
        // on its next render and AppKit's starts now, so the reveal is still a few
        // frames from done when the window arrives. Finishing on the window alone
        // measured the content while it was still short — 24pt short on a Memory open
        // — snapped the window down to that, and then let the resize path walk it back
        // up one intrinsic-size change at a time: seven visible steps after every
        // open. Waiting for both, the window sits at its destination while the reveal
        // catches up, and the one `position` at the end has nothing left to move.
        disclosureGeneration &+= 1
        let generation = disclosureGeneration
        disclosureDestination = destination
        disclosureDeadline = Date().addingTimeInterval(duration + 1)
        disclosureAnimationsPending = 2
        let animationDidEnd = { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.disclosureGeneration == generation,
                      self.disclosureAnimationsPending > 0 else { return }
                self.disclosureAnimationsPending -= 1
                guard self.disclosureAnimationsPending == 0,
                      let window = self.window, let layout = self.layout else { return }
                self.finishDisclosure(window: window, layout: layout)
            }
        }
        withAnimation(Design.Motion.disclosure, completionCriteria: .logicallyComplete) {
            layout.collapsedModulesOverride = target
        } completion: {
            animationDidEnd()
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            window.animator().setFrame(destination, display: true)
        } completionHandler: {
            animationDidEnd()
        }
        // A completion that never comes would leave every click ignored and every
        // resize dropped for the life of the window. Neither has been seen to fail,
        // but the cost of being wrong is a dead panel, so the transition is ended by
        // the clock if it is still open well after both animations should be over.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(Int(duration * 1000) + 250))
            guard let self, self.isDisclosureTransitionActive,
                  self.disclosureGeneration == generation,
                  self.disclosureAnimationsPending > 0,
                  let window = self.window, let layout = self.layout else { return }
            self.disclosureAnimationsPending = 0
            self.finishDisclosure(window: window, layout: layout)
        }
    }

    /// The frame the window is animating to, and the generation identifying this
    /// transaction's own completion callbacks. A stale completion from a previous
    /// transition — AppKit's group handler has been seen to arrive late enough to
    /// decrement a counter it never owned — must not count toward this one.
    private var disclosureDestination: NSRect?
    private var disclosureDeadline: Date?
    private var disclosureGeneration = 0

    private var disclosureDuration: TimeInterval {
        Design.Motion.respectingAccessibility(Design.Motion.disclosure) == nil
            ? 0 : Design.Motion.disclosureDuration
    }

    private func finishDisclosure(window: NSWindow, layout: PanelLayoutState) {
        // A completion can precede the window's own arrival: SwiftUI's logically
        // complete fires when its transaction resolves, and a stale AppKit group
        // handler can decrement a counter it never owned. Finishing early has been
        // seen to measure a fittingSize of zero — the window teleported to a 0×0
        // frame — and to drop the resize guard while the frame was still animating,
        // so every animated frame re-entered position() and chased the animated
        // height back to the destination one notification at a time. The
        // transaction is over when the frame has arrived; the deadline covers the
        // arrival that never comes.
        // The window can arrive while the reveal is still running: AppKit's
        // animation lands within tolerance a beat before SwiftUI's, and an early
        // finish here measured the hierarchy mid-reveal — a height partway
        // through — and snapped the window to it, leaving the panel a stub of
        // itself. The counter is the gate; the window's own arrivals only retry.
        let overdue = disclosureDeadline.map { Date() >= $0 } ?? false
        guard disclosureAnimationsPending == 0 || overdue else { return }
        let arrived = disclosureDestination.map { isNear(window.frame, $0) } ?? true
        guard arrived || overdue else {
            Task { @MainActor [weak self, weak window, weak layout] in
                try? await Task.sleep(for: .milliseconds(80))
                guard let self, let window, let layout,
                      self.isDisclosureTransitionActive else { return }
                self.finishDisclosure(window: window, layout: layout)
            }
            return
        }
        disclosureDestination = nil
        disclosureDeadline = nil

        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            layout.collapsedModulesOverride = nil
            layout.disclosureOrigin = nil
            layout.isDisclosureTransitionActive = false
        }
        isDisclosureTransitionActive = false
        // Resolve any sub-point discrepancy between the measured destination and the
        // final intrinsic size without producing a second visible move.
        position(window, anchoredTo: lastAnchor, on: lastScreen)
        WindowLog.log("disclosure finished win=\(window.frame)")
    }

    /// The hierarchy's ideal size, read after a layout pass.
    ///
    /// This is the honest measure for a settled hierarchy — what `position`
    /// needs once a disclosure has finished and the reveal has committed. It
    /// must not pull SwiftUI's render tick forward itself; that is `stagedSize`'s
    /// job, and only where its run-loop pass is safe.
    private func idealSize(of window: NSWindow) -> NSSize {
        window.layoutIfNeeded()
        let fitting = window.contentView?.fittingSize
            ?? NSSize(width: PanelSettings.width, height: window.frame.height)
        if #available(macOS 26.0, *) { return fitting }
        guard let height = listedHeight(of: window) else { return fitting }
        return NSSize(width: fitting.width > 0 ? fitting.width : PanelSettings.width, height: height)
    }

    /// The window height that shows the whole list: the list itself, and what the
    /// window holds around it.
    ///
    /// On macOS 15 `fittingSize` can answer with the height from before the last
    /// change. A module that opened measured 636 while its reveal ran and 365, the
    /// closed panel, once it had ended; the window went back to 365 and the module
    /// had to be scrolled to. The scroll view's own document had the right height at
    /// every one of those moments.
    private func listedHeight(of window: NSWindow) -> CGFloat? {
        guard let content = window.contentView, let scroll = Self.scrollView(in: content),
              let list = scroll.documentView?.frame.height, list > 0 else { return nil }
        return content.bounds.height - scroll.contentView.bounds.height + list
    }

    private static func scrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        for subview in view.subviews {
            if let found = scrollView(in: subview) { return found }
        }
        return nil
    }

    /// Fits the window again when the list changes height. Before macOS 26 the hosting
    /// view does not always say so itself: a section that filled in later, or another
    /// tab, left the window as it was.
    private func followList(in window: NSWindow) {
        if #available(macOS 26.0, *) { return }
        guard listObserver == nil,
              let list = window.contentView.flatMap(Self.scrollView(in:))?.documentView else { return }
        list.postsFrameChangedNotifications = true
        listObserver = NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification, object: list, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleContentResize() }
        }
    }

    private var listObserver: (any NSObjectProtocol)?

    /// The staged disclosure measure, taken while the final hierarchy is still
    /// pending on SwiftUI's render tick.
    ///
    /// `fittingSize` answers from the last committed layout: the override just
    /// written has not been rendered yet, and on macOS 15 `layoutIfNeeded`
    /// alone does not pull that tick forward — the measure then returns the
    /// height the window already had, the destination never grows, and the
    /// reveal plays inside a frame too small to hold it. One pass of the run
    /// loop services the pending commit before the size is read.
    ///
    /// The pass reenters the run loop, which UpdateCycle does not survive: a
    /// nested iteration during its own flush crashes the process. Only
    /// `toggleModule` may call this — it is reached from user events, key
    /// tasks and URL opens, never from inside a render — while `position` and
    /// `finishDisclosure` measure through `idealSize`, which never pumps.
    private func stagedSize(of window: NSWindow) -> NSSize {
        RunLoop.current.run(until: Date())
        return idealSize(of: window)
    }

    /// Anchor under the status item, nudged so the panel never hangs off the screen,
    /// slides under the menu bar, or grows past the bottom of the display.
    private func position(_ window: NSWindow, anchoredTo anchor: NSRect?, on screen: NSScreen?) {
        guard !isPositioning else { return }
        isPositioning = true
        defer { isPositioning = false }

        let fitting = idealSize(of: window)
        // A layout measured mid-transaction can report an empty intrinsic size;
        // applied, it once teleported the panel to a zero-sized frame.
        guard fitting.width > 0, fitting.height > 0 else { return }

        let frame = targetFrame(for: fitting, anchoredTo: anchor, on: screen)
        guard frame != window.frame else { return }
        // Already on its way there. Each animated frame posts a resize that comes back
        // here, and starting the animation over from every one of them walked the
        // window up a point at a time, over twenty steps, instead of one move.
        guard frame != animatingTo else { return }
        WindowLog.log("position \(window.frame) -> \(frame) fitting=\(fitting)")
        // On screen, a change of height is animated, the way a disclosure is. Set in
        // one step, the window grew but SwiftUI kept laying its content out at the
        // old height: when a section filled in after a module opened ("Keeping the
        // Mac awake" reads its list a beat later) the top of the panel slid out of
        // view and the bottom stayed empty. The animated path is the one the
        // disclosure takes, and it keeps the two together. A small correction, or a
        // window not yet shown, is still set at once.
        let grows = abs(frame.height - window.frame.height) > 2
        guard window.isVisible, grows, motionDuration > 0 else {
            animatingTo = nil
            window.setFrame(frame, display: true)
            return
        }
        animatingTo = frame
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0, 0, 1)
            context.allowsImplicitAnimation = true
            window.animator().setFrame(frame, display: true)
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.animatingTo == frame else { return }
                self.animatingTo = nil
                // The content may have moved again during the move.
                if let window = self.window, self.isVisible, !self.isDisclosureTransitionActive {
                    self.position(window, anchoredTo: self.lastAnchor, on: self.lastScreen)
                }
            }
        }
    }

    /// The frame an animated resize from `position` is heading to, while it runs.
    private var animatingTo: NSRect?

    private func targetFrame(for fitting: NSSize, anchoredTo anchor: NSRect?,
                             on screen: NSScreen?) -> NSRect {
        // The status item's own screen is the right one even when it is not the
        // primary: `visibleFrame` is in global coordinates, so a display whose menu
        // bar sits below or beside the primary's still resolves correctly.
        let targetScreen = screen
            ?? anchor.flatMap(Self.screen(containing:))
            ?? NSScreen.main
            ?? NSScreen.screens.first
        guard let visible = targetScreen?.visibleFrame else { return window?.frame ?? .zero }

        let margin = Design.Space.m
        let gap = Design.Space.s

        // Height is capped to the room actually below the status item. Without this a
        // panel with every module enabled runs off the bottom of a short display, and
        // the modules nearest the bottom become unreachable.
        let available = anchor.map { ($0.minY - gap) - (visible.minY + margin) }
            ?? (visible.height - margin * 2)
        // Whole points. A window cannot hold a half-point height, so a 568.5pt fit set
        // a 569pt frame that never compared equal to the frame asked for, and every
        // placement after it was a change that had to be applied again.
        let size = NSSize(width: fitting.width,
                          height: ceil(min(fitting.height, max(available, 160))))

        var x: CGFloat
        var y: CGFloat
        if let anchor {
            x = anchor.midX - size.width / 2
            y = anchor.minY - size.height - gap
        } else {
            // The status item is hidden — pushed off a crowded menu bar or behind the
            // notch. Fall back to the top trailing corner of its display, which is
            // where the item would have been.
            x = visible.maxX - size.width - margin
            y = visible.maxY - size.height - gap
        }

        // Keep fully on screen with a consistent margin, matching how macOS clamps
        // its own menu bar popovers.
        x = min(max(x, visible.minX + margin), max(visible.maxX - size.width - margin, visible.minX + margin))
        y = min(max(y, visible.minY + margin), max(visible.maxY - size.height - margin, visible.minY + margin))

        // One frame mutation, not two.
        //
        // This used to be `setContentSize` followed by `setFrameOrigin`. `setContentSize`
        // keeps the window's bottom-left origin and moves its top edge, which for a panel
        // pinned under the status item is the wrong edge entirely: the window grew upwards
        // into the menu bar and the origin call then dragged it back down. Two mutations
        // also meant two `windowDidResize` notifications, and that delegate re-enters this
        // method — `isPositioning` only guards the synchronous case, so the asynchronous
        // one came back a beat later and resized again. That second, late resize is what
        // read as a jitter.
        //
        // Setting the whole frame at once makes an unchanged placement a genuine no-op,
        // which is what stops the re-entrant pass from moving anything.
        return NSRect(x: x.rounded(), y: y.rounded(),
                      width: size.width, height: size.height)
    }

    private static func screen(containing rect: NSRect) -> NSScreen? {
        NSScreen.screens.first { $0.frame.intersects(rect) }
    }

    /// The frame an animation was sent to counts as arrived only once it is actually
    /// there; a point of tolerance covers AppKit's sub-point landings.
    private func isNear(_ a: NSRect, _ b: NSRect) -> Bool {
        abs(a.minX - b.minX) < 1 && abs(a.minY - b.minY) < 1
            && abs(a.width - b.width) < 1 && abs(a.height - b.height) < 1
    }

    private static let escapeKeyCode: UInt16 = 53

    /// SwiftUI can invalidate its size several times in one layout pass, so the
    /// window is re-measured once on the next turn rather than on every invalidation.
    private func scheduleContentResize() {
        guard !isDisclosureTransitionActive else { return }
        guard !hasPendingResize else { return }
        hasPendingResize = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.hasPendingResize = false
            // A resize queued on the turn before a click would otherwise fire mid-
            // transition and snap the window to the destination unanimated.
            guard let window = self.window, self.isVisible,
                  !self.isDisclosureTransitionActive else { return }
            self.position(window, anchoredTo: self.lastAnchor, on: self.lastScreen)
        }
    }

    private var hasPendingResize = false

    /// The height measured as the panel opens can be the one from before: on macOS 15
    /// `fittingSize` answers from SwiftUI's last committed layout, and a panel that
    /// changed while hidden (a new window, a module opened on alert, other rows) has
    /// not been committed yet. The window then opens short and the list scrolls inside
    /// it, and the resize that would correct it can be lost while the window was
    /// hidden. So the panel is measured again once SwiftUI has rendered, twice: on the
    /// next frame and a little later, for content that fills in a beat after. Each
    /// pass is a no-op when the frame is already right.
    private func remeasureAfterPresent() {
        let shown = presentation
        Task { @MainActor [weak self] in
            for delay in [16, 150] {
                try? await Task.sleep(for: .milliseconds(delay))
                guard let self, self.presentation == shown, self.isVisible,
                      !self.isDisclosureTransitionActive, let window = self.window else { return }
                self.position(window, anchoredTo: self.lastAnchor, on: self.lastScreen)
            }
        }
    }

    /// SwiftUI grows the window downwards from its bottom-left corner; re-running the
    /// placement re-pins it under the status item and re-applies the height cap.
    /// During a disclosure the notifications are the frames of the animation itself —
    /// ignored except as the arrival signal that ends the transaction.
    public func windowDidResize(_ notification: Notification) {
        guard let window, isVisible, !isPositioning else { return }
        if isDisclosureTransitionActive {
            if let layout {
                finishDisclosure(window: window, layout: layout)
            }
            return
        }
        position(window, anchoredTo: lastAnchor, on: lastScreen)
    }

    /// Covers the dismissal the mouse monitor cannot see: ⌘-tabbing to another app.
    public func windowDidResignKey(_ notification: Notification) {
        guard isVisible else { return }
        WindowLog.log("panel resigned key; dismissing")
        hide()
    }

    // MARK: Dismissal

    private func installDismissMonitors() {
        removeDismissMonitors()

        // The local monitor covers the case where the panel has taken the keyboard; the
        // global one covers the far more common case where it has not, and only exists
        // when the app is already trusted for accessibility — this never prompts for a
        // permission.
        if let escape = NSEvent.addLocalMonitorForEvents(matching: [.keyDown], handler: { [weak self] event in
            guard let self else { return event }
            switch event.keyCode {
            case Self.escapeKeyCode:
                Task { @MainActor in self.hide() }
                return nil
            case 126: // Up Arrow
                Task { @MainActor in self.moveFocus(delta: -1) }
                return nil
            case 125: // Down Arrow
                Task { @MainActor in self.moveFocus(delta: 1) }
                return nil
            case 36, 49: // Return or Space
                Task { @MainActor in self.toggleFocusedModule() }
                return nil
            default:
                // 1 to 9 jump to that module and open it.
                guard event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.numericPad).isEmpty,
                      let digit = event.charactersIgnoringModifiers.flatMap(Int.init),
                      (1...9).contains(digit) else { return event }
                Task { @MainActor in self.jump(to: digit - 1) }
                return nil
            }
        }) {
            monitors.append(escape)
        }
        if AXIsProcessTrusted(),
           let escape = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown], handler: { [weak self] event in
               guard event.keyCode == Self.escapeKeyCode else { return }
               Task { @MainActor in self?.hide() }
           }) {
            monitors.append(escape)
        }

        // Global monitors see only events destined for *other* apps, so a click inside
        // the panel never reaches this and cannot dismiss it.
        if let outside = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown],
            handler: { [weak self] _ in
                Task { @MainActor in self?.hide() }
            }) {
            monitors.append(outside)
        }

        observers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    WindowLog.log("active space changed; dismissing panel")
                    self?.hide()
                }
        })

        WindowLog.log("panel monitors installed count=\(activeEventMonitorCount)")
    }

    private func moveFocus(delta: Int) {
        let visible = settings.settings.panel.visibleModules
        guard !visible.isEmpty else { return }
        guard let current = layout?.focusedModule, let index = visible.firstIndex(of: current) else {
            layout?.focusedModule = delta > 0 ? visible.first : visible.last
            return
        }
        let nextIndex = min(max(index + delta, 0), visible.count - 1)
        layout?.focusedModule = visible[nextIndex]
    }

    private func jump(to index: Int) {
        let visible = settings.settings.panel.visibleModules
        guard visible.indices.contains(index) else { return }
        let module = visible[index]
        layout?.focusedModule = module
        if settings.settings.panel.collapsedModules.contains(module) {
            toggleModule(module)
        }
    }

    private func toggleFocusedModule() {
        guard let focused = layout?.focusedModule else { return }
        toggleModule(focused)
    }

    private func removeDismissMonitors() {
        for monitor in monitors { NSEvent.removeMonitor(monitor) }
        monitors.removeAll()
        for observer in observers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        observers.removeAll()
    }
}

/// Borderless, non-activating panel with the vibrancy macOS uses for menu surfaces.
final class PanelWindow: NSPanel {

    var onCancel: (() -> Void)?

    init(contentView: NSView) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 340, height: 400),
                   styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
                   backing: .buffered,
                   defer: false)

        isFloatingPanel = true
        level = .statusBar
        isOpaque = false
        backgroundColor = .clear
        // A window shadow can outline the rectangular backing instead of the glass.
        hasShadow = false
        hidesOnDeactivate = false
        animationBehavior = .none
        isRestorable = false
        // `close()` is how the controller reclaims the view tree, and the default here
        // is to have the window release itself when that happens — which, on a window
        // ARC already owns through `PanelController.window`, is an over-release.
        isReleasedWhenClosed = false
        // Follow the user across Spaces and appear over full-screen apps, the way
        // the system's own menu bar extras do.
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isMovableByWindowBackground = false
        title = "μStats Panel"

        let backdrop = glassWindowBackdrop(around: contentView, cornerRadius: Design.Radius.panel)
        // The glass rounds its material, but not the hosted content or its backing.
        backdrop.wantsLayer = true
        backdrop.layer?.cornerRadius = Design.Radius.panel
        backdrop.layer?.cornerCurve = .continuous
        backdrop.layer?.masksToBounds = true
        self.contentView = backdrop
    }

    /// Borderless windows are not key by default, which would break text fields
    /// and keyboard navigation inside the panel. Becoming key does not activate the
    /// app: that is exactly what `.nonactivatingPanel` buys.
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// The responder-chain half of Escape-to-dismiss, for when the key window is the
    /// panel but focus sits on a control that swallows the key event.
    override func cancelOperation(_ sender: Any?) { onCancel?() }
}

// MARK: - Actions plumbed through the environment

/// Not `Sendable`: every action targets the main actor by construction, and the
/// environment only ever carries it between main-actor views.
public struct PanelActions {
    public var openSettings: @MainActor () -> Void
    public var quit: @MainActor () -> Void
    public var openActivityMonitor: @MainActor (Int?) -> Void
    public var dismiss: @MainActor () -> Void

    public init(openSettings: @escaping @MainActor () -> Void = {},
                quit: @escaping @MainActor () -> Void = {},
                openActivityMonitor: @escaping @MainActor (Int?) -> Void = { _ in },
                dismiss: @escaping @MainActor () -> Void = {}) {
        self.openSettings = openSettings
        self.quit = quit
        self.openActivityMonitor = openActivityMonitor
        self.dismiss = dismiss
    }
}

private struct PanelActionsKey: EnvironmentKey {
    static let defaultValue = PanelActions()
}

extension EnvironmentValues {
    public var panelActions: PanelActions {
        get { self[PanelActionsKey.self] }
        set { self[PanelActionsKey.self] = newValue }
    }
}
