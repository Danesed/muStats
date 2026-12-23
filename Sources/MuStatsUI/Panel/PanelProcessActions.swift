import SwiftUI
import AppKit
import Darwin
import MuStatsKit

/// What a row's actions are aimed at: an app with everything it runs, or one process.
///
/// The bill's rows are apps, so Quit there is the app's own Quit and the efficiency
/// cores take all of its processes. A row in a process list is one pid, and the
/// actions stay on that pid.
struct ProcessSubject: Equatable, Identifiable {
    enum Kind: Equatable {
        case app(leaderPID: Int32)
        /// Nil when the row came without a start time: it can be shown, not signalled.
        case process(pid: Int32, identity: ProcessIdentity?)
    }

    /// The bundle or executable path for an app, the pid for a process.
    var id: String
    var name: String
    var kind: Kind
    /// The `.app` or the executable, for Finder and for the registry's grouping.
    var path: String?
    /// False when the collector saw it running as somebody else. Nil when unknown,
    /// in which case the action reads the real owner before it does anything.
    var ownedByUser: Bool?

    init(app: AppUsage, owner: String? = nil) {
        id = app.path
        name = app.name
        kind = .app(leaderPID: app.leaderPID)
        path = app.path.hasPrefix("/") ? app.path : nil
        ownedByUser = owner.map { $0 == NSUserName() }
    }

    init(process: ProcessRow) {
        id = "pid:\(process.pid)"
        name = process.name
        kind = .process(pid: process.pid,
                        identity: ProcessIdentity(pid: process.pid, startTime: process.startTime))
        path = process.executablePath
        ownedByUser = process.userName.map { $0 == NSUserName() }
    }

    init(network app: NetworkApp) {
        id = app.id
        name = app.name
        kind = .app(leaderPID: app.leaderPID)
        path = app.id
    }

    /// Whoever keeps a disk from being ejected.
    init(holder: DiskEjector.Holder) {
        id = holder.id
        name = holder.name
        let pid = holder.process.identity.pid
        kind = holder.isApp ? .app(leaderPID: pid) : .process(pid: pid, identity: holder.process.identity)
        path = holder.isApp ? holder.id : holder.process.path
        ownedByUser = holder.process.uid == getuid()
    }

    var isBundle: Bool {
        if case .app = kind { return path?.hasSuffix(".app") == true }
        return false
    }

    /// The row this subject's processes are filed under in the efficiency registry,
    /// the same for a process as for the app it belongs to, so both rows show it.
    var group: String {
        switch kind {
        case .app: return id
        case .process: return path.map { AppUsage.identity(forExecutable: $0).path } ?? id
        }
    }

    /// Why the row offers no actions, decided from what the row already knows.
    var block: ProcessGuard.Block? {
        let foreign: ProcessGuard.Block? = ownedByUser == false
            ? (path.map { $0.hasPrefix("/System/") || $0.hasPrefix("/usr/libexec/") } == true ? .system : .otherUser)
            : nil
        switch kind {
        case .app:
            return ProcessGuard.block(appPath: id, name: name) ?? foreign
        case .process(let pid, _):
            return ProcessGuard.block(pid: pid, name: name, path: path, uid: nil) ?? foreign
        }
    }
}

/// The words for the priority actions. Most Apple silicon has efficiency cores to move
/// to; elsewhere the same call is a background priority, and "cores" would be a lie.
enum ProcessActionCopy {
    static func demoteTitle(cores: Bool = EfficiencyCores.hasEfficiencyCores) -> String {
        cores ? "Move to Efficiency Cores" : "Background Priority"
    }

    static func alwaysTitle(cores: Bool = EfficiencyCores.hasEfficiencyCores) -> String {
        cores ? "Always on Efficiency Cores" : "Always at Background Priority"
    }

    static func restoreTitle(cores: Bool = EfficiencyCores.hasEfficiencyCores) -> String {
        cores ? "Back to All Cores" : "Restore Priority"
    }

    static func markerTitle(cores: Bool = EfficiencyCores.hasEfficiencyCores) -> String {
        cores ? "On efficiency cores" : "At background priority"
    }

    static func othersTitle(cores: Bool = EfficiencyCores.hasEfficiencyCores) -> String {
        cores ? "Other Apps on Efficiency Cores" : "Other Apps at Background Priority"
    }

    static func blockReason(_ block: ProcessGuard.Block) -> String {
        switch block {
        case .kernel, .session, .system: return "Part of macOS. μStats does not quit it."
        case .ownProcess: return "This is μStats"
        case .otherUser: return "Belongs to another user"
        }
    }
}

/// What a row is saying about the action just taken on it.
struct ProcessNote: Equatable, Identifiable {
    enum State: Equatable {
        /// Asked to quit; the answer is a few seconds away.
        case quitting
        case stillRunning
        case confirmForce
        case gone(forced: Bool)
        /// Said in words; nothing more to do from here.
        case problem(String)
        /// Not moved to the efficiency cores, with the reason and a way to insist.
        case caution(String)
    }

    /// Which list the action was taken in: the note shows there and nowhere else.
    var origin: String
    var subject: ProcessSubject
    var state: State
    /// The processes the note is about, captured when the action started. A force
    /// quit goes to these and only if each is still the process it was then.
    var targets: [ProcessIdentity] = []
    /// For a caution: what was asked for was the rule and not a single move.
    var always = false

    var id: String { origin + "\u{1F}" + subject.id }
}

/// Carries out the row actions and remembers what each row has to say about them.
///
/// Owned by the panel controller, not by a view: a row whose app has just quit is
/// gone from the list, and "Xcode quit" still has to be said somewhere. Everything
/// here starts from a click. The only waiting it does is the few seconds after a
/// Quit, to report whether the app went.
@Observable @MainActor
final class PanelProcessActions {

    /// The system calls, replaceable so the flow can be tested on no real process.
    struct System {
        var members: (ProcessSubject) -> [ProcessFacts]
        /// Asks one process to quit: the app's own Quit when it has one, SIGTERM otherwise.
        var quit: (ProcessFacts) -> ProcessSignal.Outcome
        var kill: (ProcessIdentity) -> ProcessSignal.Outcome
        var isAlive: (ProcessIdentity) -> Bool
        /// The pids of an app's own bundle among `members`: the ones Quit talks to.
        var primaries: (ProcessSubject, [ProcessFacts]) -> [ProcessFacts]
        var frontmostPID: () -> Int32?
        var audioPIDs: () -> Set<Int32>
        var wantsForce: () -> Bool
        var step: Duration = .milliseconds(500)

        static let live = System(
            members: { subject in
                switch subject.kind {
                case .app(let leader):
                    return ProcessTable.members(ofGroup: subject.id, leaderPID: leader)
                case .process(let pid, let identity):
                    guard let identity, let facts = ProcessFacts.of(pid), facts.identity == identity else { return [] }
                    return [facts]
                }
            },
            quit: { facts in
                // An app with a face (or a menu bar item) quits the way its own Quit
                // command does, so it can ask about unsaved work. Anything else has
                // no such command, and SIGTERM is the polite request it understands.
                if let app = NSRunningApplication(processIdentifier: facts.identity.pid),
                   app.activationPolicy != .prohibited,
                   ProcessSignal.isAlive(facts.identity), app.terminate() {
                    return .sent
                }
                return ProcessSignal.send(SIGTERM, to: facts.identity)
            },
            kill: { ProcessSignal.send(SIGKILL, to: $0) },
            isAlive: { ProcessSignal.isAlive($0) },
            primaries: { subject, members in
                guard subject.isBundle else { return members }
                let bundle = URL(fileURLWithPath: subject.id).standardizedFileURL
                let own = members.filter {
                    NSRunningApplication(processIdentifier: $0.identity.pid)?
                        .bundleURL?.standardizedFileURL == bundle
                }
                // An app with only helpers left has nobody to ask, so they are all asked.
                return own.isEmpty ? members : own
            },
            frontmostPID: { NSWorkspace.shared.frontmostApplication?.processIdentifier },
            audioPIDs: AudioActivity.outputPIDs,
            wantsForce: { NSEvent.modifierFlags.contains(.option) })
    }

    let efficiency: EfficiencyCores?
    let rules: EfficiencyRules?
    /// Where a keep-awake session is asked for.
    private let settings: SettingsStore?
    /// The app the panel opened over. While the panel is up μStats is the one in front,
    /// and it is the app behind it that the user is working in.
    var pidBehindPanel: Int32?
    private let system: System
    private(set) var notes: [ProcessNote] = []
    private var followUps: [String: Task<Void, Never>] = [:]

    init(efficiency: EfficiencyCores? = nil, rules: EfficiencyRules? = nil, settings: SettingsStore? = nil,
         system: System = .live) {
        self.efficiency = efficiency
        self.rules = rules
        self.settings = settings
        self.system = system
    }

    // MARK: Reading

    func note(for subject: ProcessSubject, in origin: String) -> ProcessNote? {
        notes.first { $0.origin == origin && $0.subject.id == subject.id }
    }

    /// The notes of a list whose rows are no longer in it: the app that just quit.
    func orphans(in origin: String, shown: Set<String>) -> [ProcessNote] {
        notes.filter { $0.origin == origin && !shown.contains($0.subject.id) }
    }

    func isDemoted(_ subject: ProcessSubject) -> Bool {
        guard let efficiency else { return false }
        if case .process(let pid, _) = subject.kind { return efficiency.isDemoted(pid: pid) }
        return efficiency.isDemoted(group: subject.group)
    }

    /// An app kept off the fast cores: moved now, moved every time it opens, or both.
    struct MovedApp: Identifiable, Equatable {
        var id: String
        var name: String
        /// Where its processes are filed, when any has been moved.
        var group: String?
        /// The rule's key, when there is one.
        var rule: String?
    }

    /// The moved apps and the apps with a rule, each once, by name.
    static func movedApps(entries: [EfficiencyCores.Entry], rules: [String: String],
                          identifier: (String) -> String?) -> [MovedApp] {
        var apps: [String: MovedApp] = [:]
        for (id, name) in rules { apps[id] = MovedApp(id: id, name: name, rule: id) }
        for entry in entries {
            let id = rules.isEmpty ? nil : identifier(entry.group)
            if let id, rules[id] != nil {
                apps[id]?.group = entry.group
            } else {
                apps[entry.group] = MovedApp(id: entry.group, name: entry.name, group: entry.group)
            }
        }
        return apps.values.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }

    /// The apps kept off the fast cores, but for the row's own. A row's menu lists them
    /// because an app that has been slowed down is often in no list any more, and one
    /// with a rule may not even be open.
    func others(than subject: ProcessSubject) -> [MovedApp] {
        guard let efficiency else { return [] }
        let own = rules?.identifier(forApp: subject.group)
        return Self.movedApps(entries: efficiency.entries, rules: rules?.apps ?? [:]) { rules?.identifier(forApp: $0) }
            .filter { $0.group != subject.group && ($0.rule == nil || $0.rule != own) }
    }

    func restore(_ app: MovedApp) {
        if let rule = app.rule { rules?.remove(rule) }
        if let group = app.group { efficiency?.restore(group: group) }
    }

    // MARK: Quit

    /// Quit, or with Option held the question before a force quit.
    func quit(_ subject: ProcessSubject, in origin: String) {
        if system.wantsForce() {
            askForceQuit(subject, in: origin)
            return
        }
        guard let targets = targets(of: subject, in: origin, primariesOnly: true) else { return }
        let outcomes = targets.map(system.quit)
        if let refusal = Self.refusal(in: outcomes) {
            set(.problem(Self.quitProblem(refusal, name: subject.name)), subject, origin)
            return
        }
        let identities = targets.map(\.identity)
        set(.quitting, subject, origin, targets: identities)
        follow(subject, origin, steps: 6) { [weak self] in
            // Still there after three seconds: it may be asking about unsaved work,
            // or it may be stuck. Only the user can tell, so the choice is offered.
            self?.set(.stillRunning, subject, origin, targets: identities)
        }
    }

    func askForceQuit(_ subject: ProcessSubject, in origin: String) {
        // After a Quit, the processes that were asked are the ones in question.
        if let pending = note(for: subject, in: origin), !pending.targets.isEmpty,
           pending.state == .stillRunning || pending.state == .quitting {
            set(.confirmForce, subject, origin, targets: pending.targets)
            return
        }
        guard let targets = targets(of: subject, in: origin, primariesOnly: true) else { return }
        set(.confirmForce, subject, origin, targets: targets.map(\.identity))
    }

    func confirmForceQuit(_ note: ProcessNote) {
        let (subject, origin) = (note.subject, note.origin)
        guard subject.block == nil else { return }
        // Each identity is checked against the pid's holder inside `kill`, so a pid
        // that changed hands while the question was open gets nothing.
        let outcomes = note.targets.map(system.kill)
        if let refusal = Self.refusal(in: outcomes) {
            set(.problem(Self.quitProblem(refusal, name: subject.name)), subject, origin)
            return
        }
        set(.quitting, subject, origin, targets: note.targets)
        follow(subject, origin, steps: 4, forced: true) { [weak self] in
            self?.set(.problem(String(localized: "\(subject.name) is still running. macOS did not stop it.")),
                      subject, origin)
        }
    }

    func dismiss(_ note: ProcessNote) {
        followUps.removeValue(forKey: note.id)?.cancel()
        notes.removeAll { $0.id == note.id }
    }

    /// The panel closed: a question left open is not one to find again tomorrow.
    func clear() {
        followUps.values.forEach { $0.cancel() }
        followUps = [:]
        notes = []
    }

    // MARK: Keep awake

    /// The process that stands for the row: an app's own, not one of its helpers.
    private static func pid(of subject: ProcessSubject) -> Int32 {
        switch subject.kind {
        case .app(let leader): return leader
        case .process(let pid, _): return pid
        }
    }

    var canKeepAwake: Bool { settings != nil }

    /// Whether the Mac is being kept awake until this row's process ends.
    func isAwaited(_ subject: ProcessSubject) -> Bool {
        settings?.settings.general.keepAwakeWhile?.identity.pid == Self.pid(of: subject)
    }

    func keepAwake(until subject: ProcessSubject, in origin: String) {
        guard let identity = ProcessIdentity.current(of: Self.pid(of: subject)) else {
            set(.gone(forced: false), subject, origin)
            expire(subject, origin)
            return
        }
        settings?.update {
            $0.general.keepAwakeSession = .whileRunning(AwaitedProcess(name: subject.name, identity: identity))
        }
    }

    func stopKeepingAwake() {
        settings?.update { $0.general.keepAwakeSession = .off }
    }

    // MARK: Efficiency cores

    /// Moves the subject's processes to the background band. The app in front and
    /// anything playing sound are held back with the reason; `anyway` is the user
    /// having read it and asked again.
    ///
    /// `always` also makes it a rule, carried out again every time the app opens.
    func demote(_ subject: ProcessSubject, in origin: String, always: Bool = false, anyway: Bool = false) {
        guard let efficiency,
              let targets = targets(of: subject, in: origin, primariesOnly: false) else { return }
        let pids = Set(targets.map(\.identity.pid))
        if !anyway {
            if let front = pidBehindPanel ?? system.frontmostPID(), pids.contains(front) {
                set(.caution(String(localized: "\(subject.name) is the active app. It can become slow.")),
                    subject, origin, always: always)
                return
            }
            if !system.audioPIDs().isDisjoint(with: pids) {
                set(.caution(String(localized: "\(subject.name) is playing audio. The audio can have interruptions.")),
                    subject, origin, always: always)
                return
            }
        }
        efficiency.prune()
        let outcome = (always ? rules?.add(app: subject.group, name: subject.name, moving: targets) : nil)
            ?? efficiency.demote(targets, group: subject.group, name: subject.name)
        if outcome.moved == 0 {
            set(.problem(String(localized: "macOS refused to change the priority of \(subject.name).")),
                subject, origin)
        } else if let note = note(for: subject, in: origin) {
            // The marker on the row says it from here on.
            dismiss(note)
        }
    }

    /// Whether the row's app can have a rule: a whole app, not one of its processes.
    func canBeAlways(_ subject: ProcessSubject) -> Bool {
        subject.isBundle && rules?.identifier(forApp: subject.group) != nil
    }

    func isAlways(_ subject: ProcessSubject) -> Bool {
        subject.isBundle && rules?.isAlways(app: subject.group) == true
    }

    /// Back on every core, and no rule left to move it again.
    func restore(_ subject: ProcessSubject, in origin: String) {
        if isAlways(subject), let identifier = rules?.identifier(forApp: subject.group) {
            rules?.remove(identifier)
        }
        efficiency?.restore(group: subject.group)
        if let note = note(for: subject, in: origin) { dismiss(note) }
    }

    /// Renderer only: puts a note on a row without doing what leads to it.
    func show(_ state: ProcessNote.State, for subject: ProcessSubject, in origin: String) {
        set(state, subject, origin)
    }

    // MARK: Internals

    /// The processes an action may touch, or nil with the reason already on the row.
    private func targets(of subject: ProcessSubject, in origin: String, primariesOnly: Bool) -> [ProcessFacts]? {
        if let block = subject.block {
            set(.problem(Self.blockProblem(block, name: subject.name)), subject, origin)
            return nil
        }
        let members = system.members(subject)
        guard !members.isEmpty else {
            set(.gone(forced: false), subject, origin)
            expire(subject, origin)
            return nil
        }
        // The row was judged on its name; each process is judged again on its facts.
        let allowed = members.filter { ProcessGuard.block($0) == nil }
        guard !allowed.isEmpty else {
            let block = members.compactMap { ProcessGuard.block($0) }.first ?? .otherUser
            set(.problem(Self.blockProblem(block, name: subject.name)), subject, origin)
            return nil
        }
        return primariesOnly ? system.primaries(subject, allowed) : allowed
    }

    private func set(_ state: ProcessNote.State, _ subject: ProcessSubject, _ origin: String,
                     targets: [ProcessIdentity] = [], always: Bool = false) {
        let note = ProcessNote(origin: origin, subject: subject, state: state, targets: targets, always: always)
        followUps.removeValue(forKey: note.id)?.cancel()
        withAnimation(Design.Motion.respectingAccessibility(Design.Motion.value)) {
            if let index = notes.firstIndex(where: { $0.id == note.id }) {
                notes[index] = note
            } else {
                notes.append(note)
            }
        }
    }

    /// Looks a bounded number of times whether the targets have gone, and says so
    /// as soon as they have. Not a poll: it starts on a click and ends in seconds.
    private func follow(_ subject: ProcessSubject, _ origin: String, steps: Int, forced: Bool = false,
                        otherwise: @escaping @MainActor () -> Void) {
        guard let note = note(for: subject, in: origin) else { return }
        let (targets, step, isAlive) = (note.targets, system.step, system.isAlive)
        followUps[note.id] = Task { [weak self] in
            for _ in 0..<steps {
                try? await Task.sleep(for: step)
                guard !Task.isCancelled else { return }
                if !targets.contains(where: isAlive) {
                    self?.set(.gone(forced: forced), subject, origin)
                    self?.expire(subject, origin)
                    return
                }
            }
            otherwise()
        }
    }

    /// Good news does not need dismissing: it says itself and leaves.
    private func expire(_ subject: ProcessSubject, _ origin: String) {
        guard let note = note(for: subject, in: origin) else { return }
        let step = system.step
        followUps[note.id] = Task { [weak self] in
            try? await Task.sleep(for: step * 8)
            guard !Task.isCancelled else { return }
            withAnimation(Design.Motion.respectingAccessibility(Design.Motion.value)) {
                self?.notes.removeAll { $0.id == note.id }
            }
            self?.followUps[note.id] = nil
        }
    }

    /// The errno that stopped the action, when every process refused it. One that
    /// had already exited, or whose pid has a new owner, is not a refusal: it is gone.
    static func refusal(in outcomes: [ProcessSignal.Outcome]) -> Int32? {
        var code: Int32?
        for outcome in outcomes {
            switch outcome {
            case .sent, .gone, .recycled: return nil
            case .refused(let errno): code = code ?? errno
            }
        }
        return code
    }

    static func quitProblem(_ code: Int32, name: String) -> String {
        code == EPERM || code == EACCES
            ? String(localized: "macOS refused: \(name) belongs to another user.")
            : String(localized: "\(name) could not be quit (error \(Int(code))).")
    }

    static func blockProblem(_ block: ProcessGuard.Block, name: String) -> String {
        switch block {
        case .kernel, .session, .system:
            return String(localized: "\(name) is part of macOS. μStats does not quit it.")
        case .ownProcess:
            return String(localized: "This is μStats.")
        case .otherUser:
            return String(localized: "\(name) belongs to another user.")
        }
    }
}

private struct ProcessActionsKey: EnvironmentKey {
    static let defaultValue: PanelProcessActions? = nil
}

extension EnvironmentValues {
    /// Absent in previews and in the settings window: the rows then offer what
    /// needs no model, Activity Monitor and Finder.
    var processActions: PanelProcessActions? {
        get { self[ProcessActionsKey.self] }
        set { self[ProcessActionsKey.self] = newValue }
    }
}
