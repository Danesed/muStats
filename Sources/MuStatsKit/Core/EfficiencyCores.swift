import Foundation
import Darwin
import Observation

/// Owns the processes μStats has moved to the efficiency cores, and the promise to
/// put every one of them back.
///
/// Darwin's background band (`PRIO_DARWIN_BG`) is what does it: on Apple silicon a
/// process in it runs on the E-cores only, on Intel it gets background CPU and I/O
/// priority. The band outlives whoever set it, so a process demoted here would stay
/// slow after μStats is gone. Hence one owner, for the app's whole life, that restores
/// them when μStats quits and writes the list down so a launch after a crash can
/// finish the job. Nothing here runs on a timer: it acts when a row is clicked, when
/// the app starts and when it stops.
@Observable @MainActor
public final class EfficiencyCores {

    public struct Entry: Codable, Hashable, Sendable {
        public var identity: ProcessIdentity
        /// The bill row it was moved under: an app bundle or an executable path.
        public var group: String
        public var name: String

        public init(identity: ProcessIdentity, group: String, name: String) {
            self.identity = identity
            self.group = group
            self.name = name
        }
    }

    /// The calls into the system, replaceable so the rules can be tested without
    /// touching a real process.
    public struct System {
        public var lookup: (Int32) -> ProcessIdentity?
        /// Puts a pid in the background band or takes it out. Zero, or the errno.
        public var setBackground: (Int32, Bool) -> Int32
        public var members: (String) -> [ProcessFacts]
        public var descendants: (Set<Int32>) -> [ProcessFacts]
        public var currentUID: uid_t
        public var ownPID: Int32

        public init(lookup: @escaping (Int32) -> ProcessIdentity?,
                    setBackground: @escaping (Int32, Bool) -> Int32,
                    members: @escaping (String) -> [ProcessFacts] = { _ in [] },
                    descendants: @escaping (Set<Int32>) -> [ProcessFacts] = { _ in [] },
                    currentUID: uid_t = getuid(), ownPID: Int32 = getpid()) {
            self.lookup = lookup
            self.setBackground = setBackground
            self.members = members
            self.descendants = descendants
            self.currentUID = currentUID
            self.ownPID = ownPID
        }

        public static let live = System(
            lookup: ProcessIdentity.current(of:),
            setBackground: { pid, on in
                setpriority(PRIO_DARWIN_PROCESS, id_t(pid), on ? PRIO_DARWIN_BG : 0) == 0 ? 0 : errno
            },
            members: { ProcessTable.members(ofGroup: $0, leaderPID: 0) },
            descendants: ProcessTable.descendants(of:))
    }

    public struct Outcome: Equatable, Sendable {
        public var moved = 0
        /// The errno of the first process the kernel would not move.
        public var refused: Int32?
    }

    /// Whether "background" means the E-cores here. Intel has no such cores, and the
    /// same call is background CPU and disk priority there, so the words differ.
    public nonisolated static var isAppleSilicon: Bool {
        #if arch(arm64)
        return true
        #else
        return false
        #endif
    }

    public private(set) var entries: [Entry] = []

    private let fileURL: URL?
    private let system: System
    /// What the file holds, so it is written only when the list really changed.
    private var saved: [Entry] = []

    /// `fileURL` nil keeps the list in memory only: tests, and the renderer.
    public init(fileURL: URL?, system: System = .live) {
        self.fileURL = fileURL
        self.system = system
    }

    public nonisolated static func fileURL(in directory: URL) -> URL {
        directory.appendingPathComponent("efficiency-cores.json")
    }

    // MARK: Reading

    public var groups: Set<String> { Set(entries.map(\.group)) }
    public func isDemoted(group: String) -> Bool { entries.contains { $0.group == group } }
    public func isDemoted(pid: Int32) -> Bool { entries.contains { $0.identity.pid == pid } }

    // MARK: Launch and quit

    /// At launch: whatever the last run left in the band, because it crashed or was
    /// killed, goes back to normal. An entry is acted on only if its pid still
    /// belongs to the process that was moved; the rest are forgotten.
    public func recover() {
        guard let fileURL, let data = try? Data(contentsOf: fileURL),
              let left = try? JSONDecoder().decode([Entry].self, from: data) else { return }
        saved = left
        entries = left
        restoreAll()
    }

    /// When μStats quits: nothing it slowed down stays slow behind its back.
    public func restoreAll() {
        restore(entries)
    }

    public func restore(group: String) {
        restore(entries.filter { $0.group == group })
    }

    // MARK: Acting

    /// Moves `targets` to the background band under one row. A process the guard
    /// refuses is skipped here as well as in the menu, so no caller can slow down
    /// something on the block list.
    @discardableResult
    public func demote(_ targets: [ProcessFacts], group: String, name: String) -> Outcome {
        var outcome = Outcome()
        for facts in targets {
            guard ProcessGuard.block(facts, currentUID: system.currentUID, ownPID: system.ownPID) == nil,
                  system.lookup(facts.identity.pid) == facts.identity else { continue }
            let code = system.setBackground(facts.identity.pid, true)
            guard code == 0 else {
                if code != ESRCH, outcome.refused == nil { outcome.refused = code }
                continue
            }
            outcome.moved += 1
            if !entries.contains(where: { $0.identity == facts.identity }) {
                entries.append(Entry(identity: facts.identity, group: group, name: name))
            }
        }
        save()
        return outcome
    }

    /// Forgets the entries whose process has exited. Called when the list is about
    /// to be shown or acted on, never on a timer.
    public func prune() {
        let alive = entries.filter { system.lookup($0.identity.pid) == $0.identity }
        guard alive.count != entries.count else { return }
        entries = alive
        save()
    }

    private func restore(_ chosen: [Entry]) {
        guard !chosen.isEmpty else { return }
        // Only a process that is provably the one that was moved is touched by pid.
        let alive = chosen.filter { system.lookup($0.identity.pid) == $0.identity }
        var pids = Set(alive.map(\.identity.pid))
        // The band is inherited: whatever a moved process started since is in it
        // too, and putting the parent back does not bring the child along. So the
        // children of the survivors, and the rest of their app, are put back with
        // them. Found by what they are now, not by a remembered pid, and asking the
        // kernel to restore a process that was never moved changes nothing.
        if !pids.isEmpty {
            let relatives = system.descendants(pids) + Set(alive.map(\.group)).flatMap(system.members)
            for facts in relatives
            where ProcessGuard.block(facts, currentUID: system.currentUID, ownPID: system.ownPID) == nil {
                pids.insert(facts.identity.pid)
            }
        }
        for pid in pids { _ = system.setBackground(pid, false) }
        let done = Set(chosen)
        entries.removeAll { done.contains($0) }
        save()
    }

    // MARK: Persistence

    private func save() {
        guard let fileURL, entries != saved else { return }
        saved = entries
        if entries.isEmpty {
            try? FileManager.default.removeItem(at: fileURL)
        } else if let data = try? JSONEncoder().encode(entries) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}
