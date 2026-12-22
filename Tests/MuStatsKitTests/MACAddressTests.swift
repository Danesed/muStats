import Testing
@testable import MuStatsKit
@testable import MuStatsUI

@Suite("MAC addresses")
struct MACAddressTests {
    private func rows(_ type: ConnectionType, now: String?, factory: String?) -> [PanelModuleView.MACRow] {
        PanelModuleView.macRows(.init(name: "en0", displayName: "", type: type, isActive: true, macAddress: now,
                                      factoryMacAddress: factory))
    }

    @Test("The address of the hardware never passes for the one Wi-Fi uses")
    func labels() {
        #expect(rows(.wifi, now: "a", factory: "b")
                == [.init(label: "MAC", address: "a", isPrivate: true), .init(label: "Factory MAC", address: "b")])
        #expect(rows(.wifi, now: "b", factory: "b") == [.init(label: "MAC", address: "b")])
        #expect(rows(.wifi, now: "a", factory: nil) == [.init(label: "MAC", address: "a")])
        #expect(rows(.wifi, now: nil, factory: "b") == [.init(label: "Factory MAC", address: "b")])
        #expect(rows(.ethernet, now: nil, factory: "b") == [.init(label: "MAC", address: "b")])
        #expect(rows(.wifi, now: nil, factory: nil).isEmpty)
    }

    @Test("The stand-in macOS gives for every interface is not taken for an address")
    func standIn() throws {
        let collector = NetworkCollector()
        collector.start()
        defer { collector.stop() }
        // The first sample only sets the counters.
        _ = collector.collect(context: SampleContext(elapsed: 0, isFirstSample: true, activity: .panel))
        let state = collector.collect(context: SampleContext(elapsed: 1, isFirstSample: false, activity: .panel))
        let ports = try #require(state.value).interfaces.filter { $0.type == .wifi || $0.type == .ethernet }
        #expect(!ports.contains { $0.macAddress == "02:00:00:00:00:00" })
        let main = try #require(ports.first { $0.name == "en0" })
        let address = try #require(main.factoryMacAddress)
        #expect(address.split(separator: ":").count == 6)
        #expect(address != "02:00:00:00:00:00")
        print("macOS tells the address in use: \(main.macAddress != nil)")
    }
}
