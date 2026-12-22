import Testing
import Foundation
@testable import MuStatsKit
@testable import MuStatsUI

@Suite("Process control")
@MainActor
struct ProcessControlTests {

    private let me: uid_t = 501
    private let own: Int32 = 900

    private func block(_ pid: Int32, _ name: String, _ path: String?, uid: uid_t?) -> ProcessGuard.Block? {
        ProcessGuard.block(pid: pid, name: name, path: path, uid: uid, currentUID: me, ownPID: own)
    }

    private func identity(_ pid: Int32, _ seconds: UInt64 = 1_000, _ micro: UInt64 = 0) -> ProcessIdentity {
        ProcessIdentity(pid: pid, startSeconds: seconds, startMicroseconds: micro)
    }

    private func facts(_ pid: Int32, name: String = "tool", path: String? = "/usr/local/bin/tool",
                       uid: uid_t = 501, parent: Int32 = 1) -> ProcessFacts {
        ProcessFacts(identity: identity(pid), parentPID: parent, uid: uid, name: name, path: path)
    }

    // MARK: Block list

    @Test("pid 0, pid 1 and μStats itself are never offered")
    func blocksKernelAndSelf() {
        #expect(block(0, "kernel_task", nil, uid: 0) == .kernel)
        #expect(block(1, "launchd", "/sbin/launchd", uid: 0) == .kernel)
        #expect(block(-4, "odd", nil, uid: me) == .kernel)
        #expect(block(own, "muStats", "/Applications/muStats.app/Contents/MacOS/muStats", uid: me) == .ownProcess)
    }

    @Test("the session's own processes are blocked even when the user owns them")
    func blocksSession() {
        for name in ["WindowServer", "loginwindow", "Dock", "Finder", "SystemUIServer", "kernel_task", "launchd"] {
            #expect(block(321, name, nil, uid: me) == .session)
        }
        // By the executable too: the kernel's short name can be cut or differ.
        #expect(block(321, "Fin", "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder", uid: me) == .session)
        #expect(ProcessGuard.block(appPath: "/System/Library/CoreServices/Finder.app", name: "Finder",
                                   ownBundlePath: nil, ownExecutablePath: nil) == .session)
        #expect(ProcessGuard.block(appPath: "/System/Library/CoreServices/Dock.app", name: "Dock",
                                   ownBundlePath: nil, ownExecutablePath: nil) == .session)
        #expect(ProcessGuard.block(appPath: "/Applications/muStats.app", name: "muStats",
                                   ownBundlePath: "/Applications/muStats.app", ownExecutablePath: nil) == .ownProcess)
    }

    @Test("another user's process is blocked, and named as the system's under a system path")
    func blocksOtherUsers() {
        #expect(block(50, "mds_stores", "/System/Library/Frameworks/CoreServices.framework/mds_stores", uid: 0) == .system)
        #expect(block(51, "logd", "/usr/libexec/logd", uid: 0) == .system)
        #expect(block(52, "postgres", "/opt/homebrew/bin/postgres", uid: 502) == .otherUser)
        #expect(block(53, "nameless", nil, uid: 0) == .otherUser)
    }

    @Test("the user's own apps and tools pass, including Apple's apps under /System")
    func allowsOwnProcesses() {
        #expect(block(60, "Xcode", "/Applications/Xcode.app/Contents/MacOS/Xcode", uid: me) == nil)
        #expect(block(61, "Music", "/System/Applications/Music.app/Contents/MacOS/Music", uid: me) == nil)
        #expect(block(62, "sleep", "/bin/sleep", uid: me) == nil)
        #expect(ProcessGuard.block(appPath: "/Applications/Xcode.app", name: "Xcode",
                                   ownBundlePath: "/Applications/muStats.app", ownExecutablePath: nil) == nil)
    }

    // MARK: Identity

    @Test("an identity made from a row's start time equals the kernel's, to the microsecond")
    func identityFromDate() throws {
        for (seconds, micro) in [(UInt64(1_764_288_000), UInt64(0)), (1_764_288_123, 1), (1_764_288_123, 499_999),
                                 (1_764_288_123, 999_999), (1_900_000_000, 123_457)] {
            // The collector's own conversion.
            let date = Date(timeIntervalSince1970: Double(seconds) + Double(micro) / 1_000_000)
            let made = try #require(ProcessIdentity(pid: 7, startTime: date))
            #expect(made == identity(7, seconds, micro))
        }
        #expect(ProcessIdentity(pid: 7, startTime: nil) == nil)
    }

    @Test("this process has an identity that stays the same between two reads")
    func liveIdentity() throws {
        let first = try #require(ProcessFacts.of(getpid()))
        #expect(first.identity == ProcessIdentity.current(of: getpid()))
        #expect(first.uid == getuid())
        #expect(first.identity.startSeconds > 0)
        #expect(ProcessIdentity.current(of: 0) == nil)
    }

    @Test("a recycled pid is never signalled")
    func recycledPID() {
        var sent: [(Int32, Int32)] = []
        let kill: (Int32, Int32) -> Int32 = { pid, signal in sent.append((pid, signal)); return 0 }
        let shown = identity(123, 1_000, 250)

        // Same pid, started a microsecond later: somebody else.
        #expect(ProcessSignal.send(SIGKILL, to: shown, lookup: { _ in self.identity(123, 1_000, 251) },
                                   kill: kill) == .recycled)
        #expect(ProcessSignal.send(SIGKILL, to: shown, lookup: { _ in self.identity(123, 2_000, 250) },
                                   kill: kill) == .recycled)
        #expect(ProcessSignal.send(SIGKILL, to: shown, lookup: { _ in nil }, kill: kill) == .gone)
        #expect(sent.isEmpty)

        #expect(ProcessSignal.send(SIGKILL, to: shown, lookup: { _ in shown }, kill: kill) == .sent)
        #expect(sent.count == 1 && sent[0] == (123, SIGKILL))
    }

    @Test("a refusal carries the errno, a vanished process is gone, and pid 1 is never sent anything")
    func signalOutcomes() {
        let shown = identity(123)
        #expect(ProcessSignal.send(SIGTERM, to: shown, lookup: { _ in shown },
                                   kill: { _, _ in errno = EPERM; return -1 }) == .refused(EPERM))
        #expect(ProcessSignal.send(SIGTERM, to: shown, lookup: { _ in shown },
                                   kill: { _, _ in errno = ESRCH; return -1 }) == .gone)
        var called = false
        let one = identity(1)
        #expect(ProcessSignal.send(SIGKILL, to: one, lookup: { _ in one },
                                   kill: { _, _ in called = true; return 0 }) == .refused(EPERM))
        #expect(!called)
    }

    @Test("descendants are found at any depth, whatever the pid order")
    func descendants() {
        let all = [facts(10), facts(5, parent: 10), facts(40, parent: 5), facts(3, parent: 40),
                   facts(77, parent: 1), facts(78, parent: 77)]
        let found = ProcessTable.descendants(of: [10], in: all).map(\.identity.pid).sorted()
        #expect(found == [3, 5, 40])
    }

    // MARK: Efficiency registry

    /// A process table the registry can act on without touching a real process.
    private final class FakeSystem {
        var alive: [Int32: ProcessIdentity] = [:]
        var background: Set<Int32> = []
        var calls: [(pid: Int32, on: Bool)] = []
        var refuse: [Int32: Int32] = [:]
        var children: [ProcessFacts] = []
        var uid: uid_t = 501

        var system: EfficiencyCores.System {
            .init(lookup: { self.alive[$0] },
                  setBackground: { pid, on in
                      self.calls.append((pid, on))
                      if let code = self.refuse[pid] { return code }
                      if on { self.background.insert(pid) } else { self.background.remove(pid) }
                      return 0
                  },
                  descendants: { roots in self.children.filter { roots.contains($0.parentPID) } },
                  currentUID: uid, ownPID: 900)
        }
    }

    private func temporaryFile() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("mustats-efficiency-\(UUID().uuidString).json")
    }

    @Test("a demotion is written down, read back by the next launch, and restored there")
    func persistenceRoundTrip() throws {
        let file = temporaryFile()
        defer { try? FileManager.default.removeItem(at: file) }
        let fake = FakeSystem()
        fake.alive = [200: identity(200), 201: identity(201)]

        let first = EfficiencyCores(fileURL: file, system: fake.system)
        let outcome = first.demote([facts(200), facts(201)], group: "/Applications/Tool.app", name: "Tool")
        #expect(outcome == .init(moved: 2, refused: nil))
        #expect(fake.background == [200, 201])
        #expect(first.isDemoted(group: "/Applications/Tool.app"))
        #expect(first.isDemoted(pid: 201))

        let stored = try JSONDecoder().decode([EfficiencyCores.Entry].self, from: Data(contentsOf: file))
        #expect(stored == first.entries)
        #expect(stored.map(\.identity) == [identity(200), identity(201)])

        // The crash: `first` never restores. The next launch reads the file.
        let second = EfficiencyCores(fileURL: file, system: fake.system)
        second.recover()
        #expect(fake.background.isEmpty)
        #expect(second.entries.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test("after a crash, a pid that changed hands is forgotten and not touched")
    func recoverySkipsRecycledPIDs() throws {
        let file = temporaryFile()
        defer { try? FileManager.default.removeItem(at: file) }
        let fake = FakeSystem()
        fake.alive = [200: identity(200), 201: identity(201), 202: identity(202)]
        let first = EfficiencyCores(fileURL: file, system: fake.system)
        first.demote([facts(200), facts(201), facts(202)], group: "/bin/tool", name: "tool")

        fake.alive[200] = identity(200, 5_000)   // recycled
        fake.alive[201] = nil                    // gone
        fake.calls = []
        let second = EfficiencyCores(fileURL: file, system: fake.system)
        second.recover()
        #expect(fake.calls.map(\.pid) == [202])
        #expect(fake.calls.allSatisfy { !$0.on })
        #expect(second.entries.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test("pruning forgets the processes that exited and rewrites the file only then")
    func pruning() throws {
        let file = temporaryFile()
        defer { try? FileManager.default.removeItem(at: file) }
        let fake = FakeSystem()
        fake.alive = [200: identity(200), 201: identity(201)]
        let registry = EfficiencyCores(fileURL: file, system: fake.system)
        registry.demote([facts(200)], group: "a", name: "a")
        registry.demote([facts(201)], group: "b", name: "b")

        let before = try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date
        registry.prune()
        let untouched = try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date
        #expect(before == untouched)
        #expect(registry.entries.count == 2)

        fake.alive[200] = nil
        registry.prune()
        #expect(registry.entries.map(\.identity.pid) == [201])
        #expect(registry.groups == ["b"])
        let stored = try JSONDecoder().decode([EfficiencyCores.Entry].self, from: Data(contentsOf: file))
        #expect(stored == registry.entries)

        fake.alive[201] = identity(201, 9_999)
        registry.prune()
        #expect(registry.entries.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test("quitting restores every process, and the children that inherited the band")
    func restoreAll() {
        let fake = FakeSystem()
        fake.alive = [200: identity(200), 300: identity(300)]
        fake.children = [facts(250, parent: 200), facts(251, uid: 0, parent: 200)]
        let registry = EfficiencyCores(fileURL: nil, system: fake.system)
        registry.demote([facts(200)], group: "a", name: "a")
        registry.demote([facts(300)], group: "b", name: "b")
        fake.calls = []

        registry.restore(group: "a")
        // Its own child comes along; root's is not ours to touch.
        #expect(Set(fake.calls.map(\.pid)) == [200, 250])
        #expect(registry.groups == ["b"])

        registry.restoreAll()
        #expect(fake.background.isEmpty)
        #expect(registry.entries.isEmpty)
    }

    @Test("the registry itself refuses what the block list refuses")
    func registryGuards() {
        let fake = FakeSystem()
        fake.alive = [1: identity(1), 900: identity(900), 50: identity(50), 60: identity(60), 70: identity(70),
                      80: identity(80)]
        fake.refuse = [80: EPERM]
        let registry = EfficiencyCores(fileURL: nil, system: fake.system)
        let outcome = registry.demote([
            facts(1, name: "launchd", path: "/sbin/launchd", uid: 0),
            facts(900, name: "muStats"),
            facts(50, name: "logd", path: "/usr/libexec/logd", uid: 0),
            facts(60, name: "Finder", path: "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder"),
            facts(80),
            // Shown as pid 70, but pid 70 is somebody else by now.
            ProcessFacts(identity: identity(70, 4), uid: 501, name: "tool", path: "/usr/local/bin/tool"),
        ], group: "g", name: "g")
        #expect(outcome == .init(moved: 0, refused: EPERM))
        #expect(fake.calls.map(\.pid) == [80])
        #expect(registry.entries.isEmpty)
    }

    // MARK: Words

    @Test("the label says cores only where there are cores to move to")
    func labels() {
        #expect(ProcessActionCopy.demoteTitle(cores: true) == "Move to Efficiency Cores")
        #expect(ProcessActionCopy.demoteTitle(cores: false) == "Background Priority")
        #expect(ProcessActionCopy.alwaysTitle(cores: true) == "Always on Efficiency Cores")
        #expect(ProcessActionCopy.alwaysTitle(cores: false) == "Always at Background Priority")
        #expect(ProcessActionCopy.restoreTitle(cores: true) == "Back to All Cores")
        #expect(ProcessActionCopy.restoreTitle(cores: false) == "Restore Priority")
        #expect(ProcessActionCopy.markerTitle(cores: true) == "On efficiency cores")
        #expect(ProcessActionCopy.markerTitle(cores: false) == "At background priority")
        #if !arch(arm64)
        #expect(!EfficiencyCores.hasEfficiencyCores)
        #endif
    }

    // MARK: The row's flow

    private func subject(_ pid: Int32 = 200) -> ProcessSubject {
        ProcessSubject(process: ProcessRow(pid: pid, name: "tool", executablePath: "/usr/local/bin/tool",
                                           userName: NSUserName(),
                                           startTime: Date(timeIntervalSince1970: 1_000)))
    }

    private func system(alive: @escaping () -> Bool, option: Bool = false,
                        quit: @escaping (ProcessFacts) -> ProcessSignal.Outcome = { _ in .sent },
                        kill: @escaping (ProcessIdentity) -> ProcessSignal.Outcome = { _ in .sent },
                        front: Int32? = nil, audio: Set<Int32> = []) -> PanelProcessActions.System {
        .init(members: { _ in alive() ? [ProcessFacts(identity: .init(pid: 200, startSeconds: 1_000,
                                                                      startMicroseconds: 0),
                                                      uid: getuid(), name: "tool", path: "/usr/local/bin/tool")] : [] },
              quit: quit, kill: kill, isAlive: { _ in alive() },
              primaries: { _, members in members },
              frontmostPID: { front }, audioPIDs: { audio }, wantsForce: { option },
              step: .milliseconds(5))
    }

    private func wait(for state: ProcessNote.State, on actions: PanelProcessActions,
                      _ subject: ProcessSubject) async -> Bool {
        for _ in 0..<400 {
            if actions.note(for: subject, in: "list")?.state == state { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return false
    }

    @Test("a quit that works is reported as gone; one that does not offers the force quit")
    func quitOutcomes() async {
        var alive = true
        var asked = 0
        let actions = PanelProcessActions(system: system(alive: { alive }, quit: { _ in asked += 1; alive = false; return .sent }))
        actions.quit(subject(), in: "list")
        #expect(asked == 1)
        #expect(actions.note(for: subject(), in: "list")?.state == .quitting)
        #expect(await wait(for: .gone(forced: false), on: actions, subject()))

        let stubborn = PanelProcessActions(system: system(alive: { true }))
        stubborn.quit(subject(), in: "list")
        #expect(await wait(for: .stillRunning, on: stubborn, subject()))
    }

    @Test("a force quit waits for its confirmation and goes only to the processes captured")
    func forceQuitNeedsConfirmation() async throws {
        var killed: [ProcessIdentity] = []
        var alive = true
        let actions = PanelProcessActions(system: system(alive: { alive }, option: true,
                                                         quit: { _ in Issue.record("quit sent"); return .sent },
                                                         kill: { killed.append($0); alive = false; return .sent }))
        // Option held: Quit becomes the question, and nothing has been sent yet.
        actions.quit(subject(), in: "list")
        let note = try #require(actions.note(for: subject(), in: "list"))
        #expect(note.state == .confirmForce)
        #expect(killed.isEmpty)

        actions.confirmForceQuit(note)
        #expect(killed == [ProcessIdentity(pid: 200, startSeconds: 1_000, startMicroseconds: 0)])
        #expect(await wait(for: .gone(forced: true), on: actions, subject()))
    }

    @Test("a refusal is said in words, and a blocked row sends nothing at all")
    func refusals() {
        let actions = PanelProcessActions(system: system(alive: { true }, quit: { _ in .refused(EPERM) }))
        actions.quit(subject(), in: "list")
        #expect(actions.note(for: subject(), in: "list")?.state
                == .problem(PanelProcessActions.quitProblem(EPERM, name: "tool")))

        let finder = ProcessSubject(process: ProcessRow(pid: 300, name: "Finder", userName: NSUserName(),
                                                        startTime: Date(timeIntervalSince1970: 1_000)))
        #expect(finder.block == .session)
        let guarded = PanelProcessActions(system: system(alive: { true }, quit: { _ in
            Issue.record("signalled a blocked process"); return .sent
        }))
        guarded.quit(finder, in: "list")
        guard case .problem = guarded.note(for: finder, in: "list")?.state else {
            Issue.record("no reason shown"); return
        }

        let foreign = ProcessSubject(process: ProcessRow(pid: 301, name: "postgres", userName: "_postgres",
                                                         startTime: Date(timeIntervalSince1970: 1_000)))
        #expect(foreign.block == .otherUser)
    }

    @Test("the app in front and anything playing audio are held back until asked again")
    func efficiencyCautions() {
        let fake = FakeSystem()
        fake.alive = [200: identity(200)]
        // The row flow judges on the real uid, so the registry does here too.
        fake.uid = getuid()
        func actions(front: Int32? = nil, audio: Set<Int32> = []) -> PanelProcessActions {
            PanelProcessActions(efficiency: EfficiencyCores(fileURL: nil, system: fake.system),
                                system: system(alive: { true }, front: front, audio: audio))
        }
        func isCaution(_ model: PanelProcessActions) -> Bool {
            if case .caution = model.note(for: subject(), in: "list")?.state { return true }
            return false
        }

        let front = actions(front: 200)
        front.demote(subject(), in: "list")
        #expect(isCaution(front))
        #expect(fake.calls.isEmpty)

        let playing = actions(audio: [200, 7])
        playing.demote(subject(), in: "list")
        #expect(isCaution(playing))
        #expect(fake.calls.isEmpty)
        playing.demote(subject(), in: "list", anyway: true)
        #expect(playing.note(for: subject(), in: "list") == nil)
        #expect(playing.isDemoted(subject()))
        #expect(fake.background == [200])

        playing.restore(subject(), in: "list")
        #expect(!playing.isDemoted(subject()))
        #expect(fake.background.isEmpty)
    }
}
