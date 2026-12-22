import Testing
import Foundation
@testable import MuStatsKit
@testable import MuStatsUI

@Suite("Cores an app runs on")
struct CoreUseTests {

    @Test("the kind is where most of the time went, and an idle app keeps the last one")
    func majority() throws {
        #expect(CoreUse.next(after: nil, performance: 0, total: 0) == nil)
        let fast = try #require(CoreUse.next(after: nil, performance: 9, total: 10))
        #expect(fast == CoreUse(kind: .performance, performanceShare: 0.9))
        #expect(CoreUse.next(after: fast, performance: 0, total: 0) == fast)
        #expect(CoreUse.next(after: nil, performance: 1, total: 10)?.kind == .efficiency)
    }

    @Test("an app that splits its time evenly keeps its letter")
    func steady() throws {
        let fast = CoreUse(kind: .performance, performanceShare: 0.9)
        let slow = CoreUse(kind: .efficiency, performanceShare: 0.1)
        for share in [0.42, 0.5, 0.58] {
            #expect(CoreUse.next(after: fast, performance: share, total: 1)?.kind == .performance)
            #expect(CoreUse.next(after: slow, performance: share, total: 1)?.kind == .efficiency)
        }
        #expect(CoreUse.next(after: fast, performance: 0.3, total: 1)?.kind == .efficiency)
        #expect(CoreUse.next(after: slow, performance: 0.7, total: 1)?.kind == .performance)
    }

    @Test("the letters are the ones macOS uses, on every chip")
    func tiers() {
        let m4 = CoreTiers(fast: "Performance", slow: "Efficiency", levels: 2)
        #expect(CoreKind.performance.tier(in: m4)?.letter == "P")
        #expect(CoreKind.efficiency.tier(in: m4)?.letter == "E")
        #expect(m4.hasEfficiencyCores)

        let m5 = CoreTiers(fast: "Super", slow: "Efficiency", levels: 2)
        #expect(CoreKind.performance.tier(in: m5)?.letter == "S")
        #expect(m5.hasEfficiencyCores)

        // Its slower cores are called performance cores: none of them is an "E".
        let m5Max = CoreTiers(fast: "Super", slow: "Performance", levels: 2)
        #expect(CoreKind.performance.tier(in: m5Max)?.coresLabel == "S-cores")
        #expect(CoreKind.efficiency.tier(in: m5Max)?.coresLabel == "P-cores")
        #expect(!m5Max.hasEfficiencyCores)

        // A Mac that does not name them, and one whose cores are all alike.
        // An M6 has all three.
        let m6 = CoreTiers(names: ["Super", "Performance", "Efficiency"], levels: 3)
        #expect([CoreKind.performance, .middle, .efficiency].map { $0.tier(in: m6)?.letter } == ["S", "P", "E"])
        #expect(m6.hasEfficiencyCores)
        #expect(CoreKind.middle.tier(in: m4) == nil)
        #expect(CoreTiers(fast: nil, slow: nil, levels: 2) == m4)
        #expect(!CoreTiers(fast: nil, slow: nil, levels: 1).hasEfficiencyCores)
        #expect(CoreKind.unknown.tier(in: m4) == nil)
    }
}

@Suite("Always on the efficiency cores")
@MainActor
struct EfficiencyRulesTests {

    private nonisolated static let path = "/Applications/Tool.app"
    private nonisolated static let id = "com.example.tool"

    /// One app of a few processes, none of them real.
    @MainActor
    private final class Fixture {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("mustats-rules-\(UUID().uuidString)")
        let store: SettingsStore
        let cores: EfficiencyCores
        var background: Set<Int32> { band.pids }
        private let band = Band()
        private let table: Table

        private final class Band { var pids: Set<Int32> = [] }
        final class Table: @unchecked Sendable {
            private let lock = NSLock()
            private var pids: [Int32]
            init(_ pids: [Int32]) { self.pids = pids }
            var now: [Int32] {
                get { lock.withLock { pids } }
                set { lock.withLock { pids = newValue } }
            }
        }

        static nonisolated func facts(_ pid: Int32) -> ProcessFacts {
            ProcessFacts(identity: ProcessIdentity(pid: pid, startSeconds: 1, startMicroseconds: 0),
                         uid: 501, name: "tool", path: EfficiencyRulesTests.path + "/Contents/MacOS/tool")
        }

        init(running pids: [Int32]) {
            store = SettingsStore(directory: directory)
            let (band, table) = (band, Table(pids))
            self.table = table
            cores = EfficiencyCores(fileURL: nil, system: .init(
                lookup: { pid in table.now.contains(pid) ? Fixture.facts(pid).identity : nil },
                setBackground: { pid, on in
                    if on { band.pids.insert(pid) } else { band.pids.remove(pid) }
                    return 0
                }, currentUID: 501, ownPID: 900))
        }

        var pids: [Int32] {
            get { table.now }
            set { table.now = newValue }
        }

        func rules(passes: [Duration] = [.milliseconds(5), .milliseconds(20)]) -> EfficiencyRules {
            let table = table
            return EfficiencyRules(settings: store, cores: cores, system: .init(
                bundleIdentifier: { $0 == EfficiencyRulesTests.path ? EfficiencyRulesTests.id : nil },
                running: { table.now.isEmpty ? [] : [EfficiencyRulesTests.app] },
                members: { paths in
                    paths.contains(EfficiencyRulesTests.path)
                        ? [EfficiencyRulesTests.path: table.now.map(Fixture.facts)] : [:]
                }, passes: passes))
        }
    }

    private nonisolated static let app = EfficiencyRules.RunningApp(bundleIdentifier: id, path: path)

    private func settle(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<1000 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return false
    }

    @Test("a rule moves the app now, and the next launch of μStats moves it again")
    func persists() async {
        let fixture = Fixture(running: [200, 201])
        let first = fixture.rules()
        #expect(!first.isAlways(app: Self.path))
        let outcome = first.add(app: Self.path, name: "Tool", moving: fixture.pids.map(Fixture.facts))
        #expect(outcome?.moved == 2)
        #expect(first.isAlways(app: Self.path))
        #expect(fixture.store.settings.general.efficiencyApps == [Self.id: "Tool"])
        #expect(fixture.background == [200, 201])

        // Quitting puts the processes back and keeps the rule.
        fixture.cores.restoreAll()
        #expect(fixture.background.isEmpty)
        let second = fixture.rules()
        #expect(second.isAlways(app: Self.path))
        await second.refresh()
        #expect(fixture.background == [200, 201])
    }

    @Test("an app with a rule is moved after it opens, with the helpers that come later")
    func followsLaunch() async {
        let fixture = Fixture(running: [200])
        let rules = fixture.rules(passes: [.milliseconds(5), .milliseconds(150)])
        rules.add(app: Self.path, name: "Tool", moving: [Fixture.facts(200)])

        fixture.pids = [300]
        rules.opened(Self.app)
        #expect(!fixture.background.contains(300), "it opens on every core")
        #expect(await settle { fixture.background.contains(300) })
        fixture.pids = [300, 301]
        #expect(await settle { fixture.background.contains(301) })
    }

    @Test("an app without a rule is left alone")
    func leavesOthers() async {
        let fixture = Fixture(running: [200])
        let rules = fixture.rules()
        rules.opened(Self.app)
        await rules.refresh()
        try? await Task.sleep(for: .milliseconds(60))
        #expect(fixture.background.isEmpty)
        // A plain executable has no identity macOS announces.
        #expect(rules.add(app: "/usr/local/bin/tool", name: "tool", moving: [Fixture.facts(200)]) == nil)
        #expect(rules.apps.isEmpty)
    }

    @Test("ending a rule puts the app back, also between opening and being moved")
    func removal() async {
        let fixture = Fixture(running: [200])
        let rules = fixture.rules()
        rules.add(app: Self.path, name: "Tool", moving: [Fixture.facts(200)])
        rules.opened(Self.app)
        rules.remove(Self.id)
        #expect(fixture.background.isEmpty)
        #expect(!rules.isAlways(app: Self.path))
        try? await Task.sleep(for: .milliseconds(80))
        #expect(fixture.background.isEmpty, "a pass already waiting must not move it again")
    }

    @Test("the row's menu makes the rule, asks first when it should, and undoes both")
    func throughTheRow() {
        let fixture = Fixture(running: [200])
        let rules = fixture.rules()
        let front = PanelProcessActions(efficiency: fixture.cores, rules: rules, system: .init(
            members: { _ in fixture.pids.map(Fixture.facts).map { facts in
                var mine = facts
                mine.uid = getuid()
                return mine
            } },
            quit: { _ in .sent }, kill: { _ in .sent }, isAlive: { _ in true },
            primaries: { _, members in members }, frontmostPID: { nil }, audioPIDs: { [] },
            wantsForce: { false }))
        let subject = ProcessSubject(app: AppUsage(path: Self.path, name: "Tool", leaderPID: 200))
        #expect(front.canBeAlways(subject))

        // The app behind the panel is the one in use, whatever is frontmost now.
        front.pidBehindPanel = 200
        front.demote(subject, in: "list", always: true)
        let note = front.note(for: subject, in: "list")
        #expect(note?.always == true)
        #expect(!rules.isAlways(app: Self.path))

        // "Move Anyway" carries out what was asked for: the rule.
        front.demote(subject, in: "list", always: note?.always ?? false, anyway: true)
        #expect(front.isAlways(subject))
        #expect(front.isDemoted(subject))
        #expect(front.notes.isEmpty)

        front.restore(subject, in: "list")
        #expect(!front.isAlways(subject))
        #expect(!front.isDemoted(subject))
        #expect(rules.apps.isEmpty)
    }

    @Test("the list names an app once, whether it was moved, has a rule, or both")
    func items() {
        func entry(_ pid: Int32, _ group: String, _ name: String) -> EfficiencyCores.Entry {
            .init(identity: .init(pid: pid, startSeconds: 1, startMicroseconds: 0), group: group, name: name)
        }
        let ids = ["/Applications/B.app": "b", "/Applications/C.app": "c"]
        let items = PanelProcessActions.movedApps(
            entries: [entry(1, "/Applications/B.app", "B"), entry(2, "/Applications/B.app", "B"),
                      entry(3, "/Applications/C.app", "C")],
            rules: ["b": "B", "a": "A"], identifier: { ids[$0] })
        #expect(items.map(\.name) == ["A", "B", "C"])
        #expect(items.map { $0.rule != nil } == [true, true, false])
        #expect(items.map { $0.group != nil } == [false, true, true])
    }

    @Test("the rules survive a round trip, and a file from before them reads as none")
    func settings() throws {
        var general = GeneralSettings()
        general.efficiencyApps = [Self.id: "Tool"]
        let data = try JSONEncoder().encode(general)
        #expect(try JSONDecoder().decode(GeneralSettings.self, from: data).efficiencyApps == [Self.id: "Tool"])
        #expect(try JSONDecoder().decode(GeneralSettings.self, from: Data("{}".utf8)).efficiencyApps.isEmpty)
    }
}
