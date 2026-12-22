import AppKit
import Observation

/// The apps the user wants on the efficiency cores every time, not only until they quit.
///
/// `EfficiencyCores` moves processes and puts them back; this remembers for which apps
/// to ask it. Apps are known by bundle identifier, so a rule outlives an update and a
/// move to another folder. Nothing runs on a timer: a rule is carried out when μStats
/// starts, when macOS says one of the apps has opened, and when the panel opens. Without
/// a rule nothing is listened to at all.
@Observable @MainActor
public final class EfficiencyRules {

    /// One running app, as much of it as a rule needs.
    public struct RunningApp: Equatable, Sendable {
        public var bundleIdentifier: String
        /// The `.app`, as `EfficiencyCores` files its processes under it. Read from the
        /// executable, like theirs: for Safari the two paths macOS gives differ.
        public var path: String

        public init(bundleIdentifier: String, path: String) {
            self.bundleIdentifier = bundleIdentifier
            self.path = path
        }

        public init?(_ app: NSRunningApplication) {
            guard let identifier = app.bundleIdentifier,
                  let executable = ProcessFacts.of(app.processIdentifier)?.path else { return nil }
            let path = AppUsage.identity(forExecutable: executable).path
            guard path.hasSuffix(".app") else { return nil }
            self.init(bundleIdentifier: identifier, path: path)
        }
    }

    /// The calls into the system, replaceable so the rules can be tested without
    /// opening an app.
    public struct System {
        public var bundleIdentifier: (String) -> String?
        public var running: () -> [RunningApp]
        /// The live processes of each of the given bundles.
        public var members: @Sendable (Set<String>) async -> [String: [ProcessFacts]]
        /// When after an app opens its processes are looked for. Not at once: it starts
        /// on every core and opens as fast as it would without a rule. Twice, for the
        /// helpers that arrive once it is up.
        public var passes: [Duration]

        public init(bundleIdentifier: @escaping (String) -> String?, running: @escaping () -> [RunningApp],
                    members: @escaping @Sendable (Set<String>) async -> [String: [ProcessFacts]],
                    passes: [Duration]) {
            self.bundleIdentifier = bundleIdentifier
            self.running = running
            self.members = members
            self.passes = passes
        }

        public static let live = System(
            bundleIdentifier: { Bundle(path: $0)?.bundleIdentifier },
            running: { NSWorkspace.shared.runningApplications.compactMap(RunningApp.init) },
            members: { paths in
                await Task.detached(priority: .utility) { ProcessTable.members(ofGroups: paths) }.value
            },
            passes: [.seconds(5), .seconds(20)])
    }

    private let settings: SettingsStore
    private let cores: EfficiencyCores
    private let system: System
    @ObservationIgnored private var observer: NSKeyValueObservation?
    @ObservationIgnored private var started = false
    private var pending: [String: Task<Void, Never>] = [:]
    /// Bundle identifiers by path: the panel asks for every row it draws.
    @ObservationIgnored private var identifiers: [String: String?] = [:]

    public init(settings: SettingsStore, cores: EfficiencyCores, system: System = .live) {
        self.settings = settings
        self.cores = cores
        self.system = system
    }

    /// Bundle identifier to the name the app had when the rule was made.
    public var apps: [String: String] { settings.settings.general.efficiencyApps }

    // MARK: Launch and quit

    public func start() {
        started = true
        listen()
        Task { await refresh() }
    }

    /// The processes are put back by `EfficiencyCores`; the rules stay for next time.
    public func stop() {
        started = false
        listen()
        pending.values.forEach { $0.cancel() }
        pending = [:]
    }

    /// Listens for apps opening while there is a rule to carry out.
    ///
    /// The list of running apps and not `didLaunchApplicationNotification`, which says
    /// nothing about an app that lives in the menu bar only.
    private func listen() {
        guard started, !apps.isEmpty else {
            observer?.invalidate()
            observer = nil
            return
        }
        guard observer == nil else { return }
        observer = NSWorkspace.shared.observe(\.runningApplications, options: [.new]) { [weak self] _, change in
            guard change.kind == .insertion, let opened = change.newValue else { return }
            let arrived = opened.compactMap(RunningApp.init)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { arrived.forEach { self?.opened($0) } }
            }
        }
    }

    // MARK: Reading

    /// Whether a rule can be made for the row at `path`: only an app has an identity
    /// macOS announces when it opens. A plain executable does not.
    public func identifier(forApp path: String) -> String? {
        guard path.hasSuffix(".app") else { return nil }
        if let known = identifiers[path] { return known }
        let found = system.bundleIdentifier(path).flatMap { $0.isEmpty ? nil : $0 }
        if identifiers.count > 512 { identifiers = [:] }
        identifiers[path] = found
        return found
    }

    public func isAlways(app path: String) -> Bool {
        guard !apps.isEmpty, let identifier = identifier(forApp: path) else { return false }
        return apps[identifier] != nil
    }

    // MARK: Acting

    /// Makes the rule and carries it out on what is running now.
    @discardableResult
    public func add(app path: String, name: String, moving targets: [ProcessFacts]) -> EfficiencyCores.Outcome? {
        guard let identifier = identifier(forApp: path) else { return nil }
        let outcome = cores.demote(targets, group: path, name: name)
        guard outcome.moved > 0 else { return outcome }
        settings.update { $0.general.efficiencyApps[identifier] = name }
        listen()
        return outcome
    }

    /// Ends the rule and puts the app back on every core.
    public func remove(_ identifier: String) {
        settings.update { $0.general.efficiencyApps[identifier] = nil }
        listen()
        pending.removeValue(forKey: identifier)?.cancel()
        for group in cores.groups where self.identifier(forApp: group) == identifier {
            cores.restore(group: group)
        }
    }

    /// Carries the rules out on every app that is open. Costs nothing without rules.
    public func refresh() async {
        cores.prune()
        let rules = apps
        guard !rules.isEmpty else { return }
        await move(system.running().filter { rules[$0.bundleIdentifier] != nil })
    }

    func opened(_ app: RunningApp) {
        guard apps[app.bundleIdentifier] != nil else { return }
        pending.removeValue(forKey: app.bundleIdentifier)?.cancel()
        pending[app.bundleIdentifier] = Task { [weak self, passes = system.passes] in
            var waited: Duration = .zero
            for pass in passes {
                try? await Task.sleep(for: pass - waited)
                waited = pass
                guard !Task.isCancelled, let self else { return }
                await self.move([app])
            }
            self?.pending[app.bundleIdentifier] = nil
        }
    }

    private func move(_ running: [RunningApp]) async {
        guard !running.isEmpty else { return }
        let members = await system.members(Set(running.map(\.path)))
        for app in running {
            // Read again after the wait: the rule may have been removed meanwhile.
            guard let name = apps[app.bundleIdentifier], let targets = members[app.path] else { continue }
            let known = Set(cores.entries.map(\.identity))
            let arrived = targets.filter { !known.contains($0.identity) }
            if !arrived.isEmpty { cores.demote(arrived, group: app.path, name: name) }
        }
    }
}
