import Foundation
import Testing
@testable import MuStatsKit
@testable import MuStatsUI

@Suite("Apps using the network")
struct NetworkAppsTests {
    /// What nettop prints on macOS 27, cut in the middle of a line as a terminal does.
    private let pieces = [
        "time,,bytes_in,bytes_out,\r\n10:00:00.1,Safari.10,9000,9000,\r\n",
        "time,,bytes_in,bytes_out,\r\n10:00:02.1,com.apple.WebKi.11,40",
        "00,200,\r\n10:00:02.1,a,b.c.12,0,600,\r\n10:00:02.1,idle.13,0,0,\r\nrubbish\r\n",
    ]

    @Test("A reading is what moved since the one before, for each second")
    func reads() throws {
        var reader = NettopReader()
        reader.take(pieces[0])
        #expect(reader.reading(over: 2) == nil, "the first counts from the start of each connection")
        reader.take(pieces[1])
        reader.take(pieces[2])
        #expect(try #require(reader.reading(over: 2)) == [.init(pid: 11, download: 2_000, upload: 100),
                                                          .init(pid: 12, download: 0, upload: 300)])
        reader.take(pieces[0])
        #expect(reader.reading(over: 2)?.map(\.pid) == [10])
    }

    @Test("Helpers are counted with their app, and a process that is gone is left out")
    func groups() throws {
        let paths: [Int32: (pid: Int32, path: String)] = [
            1: (1, "/Applications/Chrome.app/Contents/Frameworks/Helper.app/Contents/MacOS/Helper"),
            2: (2, "/Applications/Chrome.app/Contents/MacOS/Chrome"), 3: (3, "/usr/bin/ssh"),
        ]
        let traffic: [ProcessTraffic] = [.init(pid: 1, download: 10, upload: 1), .init(pid: 2, download: 5, upload: 2),
                                         .init(pid: 3, download: 1, upload: 1), .init(pid: 4, download: 99, upload: 99)]
        let apps = Nettop.apps(of: traffic) { paths[$0] }.sorted { $0.total > $1.total }
        #expect(apps == [.init(id: "/Applications/Chrome.app", name: "Chrome", processCount: 2, leaderPID: 1, download: 15, upload: 3),
                         .init(id: "/usr/bin/ssh", name: "ssh", processCount: 1, leaderPID: 3, download: 1, upload: 1)])
    }

    @Test("A pause of two seconds does not send an app to the bottom, and a long one takes it out")
    func ranks() {
        func app(_ id: String, _ bytes: Double) -> NetworkApp { .init(id: id, name: id, download: bytes, upload: 0) }
        var ranking = NetworkRanking()
        #expect(ranking.take([app("a", 1_000), app("b", 100)], count: 4).map(\.id) == ["a", "b"])
        let paused = ranking.take([app("b", 200)], count: 4)
        #expect(paused.map(\.id) == ["a", "b"])
        #expect(paused.map(\.download) == [0, 200])
        #expect(ranking.take([app("b", 900), app("c", 1)], count: 2).map(\.id) == ["b", "a"])
        for _ in 0..<12 { _ = ranking.take([app("b", 1)], count: 4) }
        #expect(ranking.take([app("b", 1)], count: 4).map(\.id) == ["b"])
    }

    @Test("macOS answers, and the reading ends with whoever asked for it")
    func live() async throws {
        let first = Task {
            for await apps in Nettop.samples() { return Optional(apps) }
            return nil
        }
        let limit = Task {
            try await Task.sleep(for: .seconds(20))
            first.cancel()
        }
        let apps = try #require(await first.value, "no reading in 20 seconds")
        limit.cancel()
        print("apps on the network: \(apps.count)")
        #expect(apps.allSatisfy { $0.total > 0 && !$0.name.isEmpty })
    }

    @Test("A sample stays as it is")
    @MainActor func sample() async {
        let network = NetworkApps()
        network.show(SnapshotFixtures.networkApps(download: 1_000, upload: 1_000))
        await network.watch()
        #expect(network.apps?.count == NetworkApps.shown)
    }

    @Test("The list is on until somebody turns it off, and does not ask for the process list")
    func element() {
        var panel = PanelSettings()
        #expect(panel.shows(.networkApps))
        #expect(PanelElement.inside(.network).first == .networkApps)
        #expect(PanelElement.processes(in: .network) == nil)
        panel.hiddenElements.insert(.networkApps)
        #expect(!panel.shows(.networkApps))
    }
}
