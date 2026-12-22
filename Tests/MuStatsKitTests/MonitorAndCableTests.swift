import Foundation
import Testing
@testable import MuStatsKit
@testable import MuStatsUI

@Suite("DDC/CI")
struct DDCTests {
    /// What a DELL S2725DC answered to the question for its brightness: 75 of 100.
    private let reply: [UInt8] = [0x6E, 0x88, 0x02, 0x00, 0x10, 0x00, 0x00, 0x64, 0x00, 0x4B]

    private func sealed(_ bytes: [UInt8]) -> [UInt8] { bytes + [bytes.reduce(0x50) { $0 ^ $1 }] }

    @Test("Question and order are the bytes of the standard")
    func words() {
        // The checksum covers the address the bytes go to, 0x6E, and ours, 0x51.
        #expect(DDC.question(0x10) == [0x82, 0x01, 0x10, 0xAC])
        #expect(DDC.order(0x10, to: 75) == [0x84, 0x03, 0x10, 0x00, 0x4B, 0xE3])
        #expect(DDC.order(0x10, to: 0x1234).dropFirst(3).prefix(2) == [0x12, 0x34])
        #expect(DDC.order(0x10, to: -5) == DDC.order(0x10, to: 0))
    }

    @Test("An answer is believed only when it is whole and about the same thing")
    func answer() throws {
        let good = sealed(reply)
        let heard = try #require(DDC.answer(good, about: 0x10))
        #expect(heard.value == 75)
        #expect(heard.maximum == 100)

        #expect(DDC.answer(good, about: 0x12) == nil)
        #expect(DDC.answer([], about: 0x10) == nil)
        #expect(DDC.answer([UInt8](repeating: 0, count: 11), about: 0x10) == nil)
        #expect(DDC.answer([UInt8](repeating: 0xFF, count: 11), about: 0x10) == nil)
        // Every byte counts for the checksum.
        for index in good.indices {
            var broken = good
            broken[index] ^= 0x04
            #expect(DDC.answer(broken, about: 0x10) == nil, "byte \(index)")
        }
        // The same DELL on its volume: 50 of 0xFF64, which is 50 of 100.
        let loud = try #require(DDC.answer(sealed([0x6E, 0x88, 0x02, 0x00, 0x62, 0x00, 0xFF, 0x64, 0x00, 0x32]), about: 0x62))
        #expect(loud.value == 50)
        #expect(loud.maximum == 100)
        // A monitor without the control says so, with a checksum in order.
        var without = reply
        without[3] = 1
        #expect(DDC.answer(sealed(without), about: 0x10) == nil)
    }

    @Test("The name and the maker come from the EDID")
    func identity() throws {
        var edid = [UInt8](repeating: 0, count: 128)
        edid.replaceSubrange(0..<8, with: [0, 255, 255, 255, 255, 255, 255, 0])
        edid.replaceSubrange(8..<10, with: [0x10, 0xAC])
        #expect(try #require(DDC.identity(edid: edid)).name == nil)
        edid.replaceSubrange(72..<90, with: [0, 0, 0, 0xFC, 0] + Array("DELL S2725DC".utf8) + [0x0A])
        #expect(try #require(DDC.identity(edid: edid)) == ("DELL S2725DC", false))
        edid.replaceSubrange(8..<10, with: [0x06, 0x10])
        #expect(try #require(DDC.identity(edid: edid)).isApple)
        #expect(DDC.identity(edid: Array(edid.prefix(100))) == nil)
        #expect(DDC.identity(edid: [UInt8](repeating: 0, count: 128)) == nil)
    }
}

@Suite("Monitor controls")
@MainActor
struct MonitorControlsTests {
    /// Three monitors on a desk of our own: one that answers in steps of 50, one that does
    /// not, and one with no speakers.
    private final class Desk: @unchecked Sendable {
        private let lock = NSLock()
        private var _values: [MonitorControls.Control: Int] = [.brightness: 25, .volume: 10]
        private var _orders: [Int] = []
        private var _obeys = true
        private var _asked = 0
        var value: Int { self[.brightness] }
        subscript(_ control: MonitorControls.Control) -> Int { lock.withLock { _values[control]! } }
        var orders: [Int] { lock.withLock { _orders } }
        /// How often the monitor with no speakers was asked for its volume.
        var asked: Int { lock.withLock { _asked } }
        func ignore(_ ignore: Bool) { lock.withLock { _obeys = !ignore } }

        var wires: MonitorControls.Wires {
            .init(monitors: { [(1, "Desk"), (2, "Mute"), (3, "Plain")] }, read: { [self] id, control in
                switch (id, control) {
                case (1, _): return (self[control], 50)
                case (3, .brightness): return (100, 100)
                case (3, .volume):
                    lock.withLock { _asked += 1 }
                    return nil
                default: return nil
                }
            }, set: { [self] id, control, value in
                usleep(20_000)
                return lock.withLock {
                    guard _obeys, id == 1 else { return false }
                    _orders.append(value)
                    _values[control] = value
                    return true
                }
            })
        }
    }

    private func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<200 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    @Test("Reads each monitor on its own scale, and says which one does not answer")
    func reads() async {
        let desk = Desk()
        let controls = MonitorControls(wires: desk.wires)
        await controls.refresh()
        #expect(controls.monitors == [.init(id: 1, name: "Desk", brightness: 50, volume: 20),
                                      .init(id: 2, name: "Mute", brightness: nil),
                                      .init(id: 3, name: "Plain", brightness: 100)])
        // One with no speakers is not asked for its volume at every look.
        await controls.refresh()
        #expect(desk.asked == 1)
    }

    @Test("A lever in motion sends the first and the last value, not every one between")
    func coalesces() async {
        let desk = Desk()
        let controls = MonitorControls(wires: desk.wires)
        await controls.refresh()
        for percent in stride(from: 52, through: 100, by: 2) { controls.set(.brightness, to: percent, for: 1) }
        #expect(controls.monitors.first?.brightness == 100)
        // A look in the middle of it does not pull the lever back.
        await controls.refresh()
        #expect(controls.monitors.first?.brightness == 100)
        #expect(await eventually { desk.value == 50 })
        #expect(desk.orders.count <= 3, "\(desk.orders)")
        #expect(controls.failed == nil)
    }

    @Test("Muting keeps the volume to come back to")
    func mutes() async {
        let desk = Desk()
        let controls = MonitorControls(wires: desk.wires)
        await controls.refresh()
        controls.toggleSound(of: 1)
        #expect(controls.monitors.first?.volume == 0)
        #expect(await eventually { desk[.volume] == 0 })
        controls.toggleSound(of: 1)
        #expect(controls.monitors.first?.volume == 20)
        #expect(await eventually { desk[.volume] == 10 })
        #expect(desk.value == 25)
        controls.toggleSound(of: 3)
        #expect(controls.monitors.last?.volume == nil)
    }

    @Test("An order not taken is said, and the next look shows the truth")
    func refusal() async {
        let desk = Desk()
        desk.ignore(true)
        let controls = MonitorControls(wires: desk.wires)
        await controls.refresh()
        controls.set(.brightness, to: 80, for: 1)
        #expect(await eventually { controls.failed == 1 })
        await controls.refresh()
        #expect(controls.monitors.first?.brightness == 50)
        desk.ignore(false)
        controls.set(.brightness, to: 80, for: 1)
        #expect(await eventually { controls.failed == nil && desk.value == 40 })
    }

    @Test("Nothing is sent to a monitor that did not answer, or that is not there")
    func silence() async {
        let desk = Desk()
        let controls = MonitorControls(wires: desk.wires)
        controls.set(.brightness, to: 80, for: 1)
        await controls.refresh()
        controls.set(.brightness, to: 80, for: 2)
        controls.set(.brightness, to: 80, for: 9)
        try? await Task.sleep(for: .milliseconds(60))
        #expect(desk.orders.isEmpty)
    }

    @Test("Without wires there is no tool")
    func unsupported() async {
        let controls = MonitorControls(wires: nil)
        #expect(!controls.isSupported)
        await controls.refresh()
        #expect(controls.monitors.isEmpty)
    }

    @Test("Every stop of the lever is the percentage printed beside it")
    func scale() {
        for stop in 0..<MonitorTool.stops {
            #expect(MonitorTool.position(MonitorTool.percent(stop)) == Double(stop))
        }
        #expect(MonitorTool.percent(-1) == 0)
        #expect(MonitorTool.percent(99) == 100)
    }
}

@Suite("USB-C cables")
struct USBCableTests {
    private func word(_ bytes: [UInt8]) -> Data { Data(bytes) }
    /// The answer of a real cable between a MacBook Pro and a DELL S2725DC.
    private let real: [UInt32] = [0x1860_228A, 0x0000_0298, 0, 0x0008_4041]

    private func passive(_ cable: UInt32) -> USBCable? { USBCable(answer: [3 << 27, 0, 0, cable]) }

    @Test("The chip's words are read as the standard writes them")
    func decoding() throws {
        #expect(try #require(USBCable(answer: real)) == USBCable(megabits: 5_000, watts: 100))
        // Speed codes, and the ones that mean nothing.
        #expect((0..<8).map { passive($0)?.megabits } == [480, 5_000, 10_000, 40_000, 80_000, nil, nil, nil])
        // 3 A, 5 A, and 5 A at 48 V. The two voltages in between were withdrawn and mean 20.
        #expect(passive(1 << 5)?.watts == 60)
        #expect(passive(0)?.watts == 60)
        #expect(passive(2 << 5)?.watts == 100)
        #expect(passive(2 << 5 | 1 << 9)?.watts == 100)
        #expect(passive(2 << 5 | 3 << 9)?.watts == 240)
        // An active cable says whether power goes through it at all.
        #expect(USBCable(answer: [4 << 27, 0, 0, 3 | 2 << 5]) == USBCable(megabits: 40_000, watts: nil))
        #expect(USBCable(answer: [4 << 27, 0, 0, 3 | 2 << 5 | 1 << 4]) == USBCable(megabits: 40_000, watts: 100))
    }

    @Test("Something that answers and is not a cable is not read as one")
    func others() {
        // Earphones with a USB-C plug answer in a cable's place.
        #expect(USBCable(answer: [6 << 27, 0, 0, 0x0008_4041]) == nil)
        #expect(USBCable(answer: Array(real.prefix(3))) == nil)
        #expect(USBCable(answer: []) == nil)
    }

    private let parent: [String: Any] = ["ParentBuiltInPortType": 2, "ParentBuiltInPortNumber": 1]

    private func port(_ number: Int, _ type: String = "USB-C", connected: Bool = true) -> USBCRegistry.Node {
        .init(kind: .port, properties: ["PortTypeDescription": type, "PortNumber": number, "ConnectionActive": connected])
    }

    private func node(_ kind: USBCRegistry.Kind, _ properties: [String: Any]) -> USBCRegistry.Node {
        .init(kind: kind, properties: parent.merging(properties) { $1 })
    }

    @Test("A monitor that also charges the Mac")
    func monitor() {
        let found = USBCRegistry.connections(in: [
            port(2, connected: false), port(1), port(1, "MagSafe 3"),
            node(.cable, ["Metadata": ["VDOs": [word([0x8A, 0x22, 0x60, 0x18]), word([0x98, 2, 0, 0]), word([0, 0, 0, 0]),
                                                word([0x41, 0x40, 0x08, 0])]]]),
            node(.usb2, ["Active": true, "Product": "USB2.1 Hub", "DataRateDescription": "480 Mbps (High Speed)"]),
            node(.display, ["Active": true, "ProductName": "DELL S2725DC"]),
            node(.power, ["WinningPowerSourceOption": ["Max Power (mW)": 65_000]]),
        ])
        #expect(found == [USBCConnection(id: 1, device: "DELL S2725DC", isCharger: true,
                                         cable: USBCable(megabits: 5_000, watts: 100), megabitsNow: 480)])
    }

    @Test("What belongs to another port, or is not active, is left out")
    func strangers() {
        let found = USBCRegistry.connections(in: [
            port(1),
            .init(kind: .display, properties: ["ParentBuiltInPortType": 6, "ParentBuiltInPortNumber": 1, "ProductName": "TV"]),
            .init(kind: .usb3, properties: ["ParentPortType": 2, "ParentPortNumber": 2, "Product": "Disk"]),
            node(.usb2, ["Active": false, "Product": "Gone"]),
        ])
        #expect(found == [USBCConnection(id: 1)])
    }

    @Test("A Thunderbolt link knows more than a cable that describes only its USB side")
    func thunderbolt() {
        let answer: [String: Any] = ["Metadata": ["VDOs": [word([0, 0, 0, 0x18]), Data(count: 4), Data(count: 4), word([0x42, 0, 0, 0])]]]
        let link: [String: Any] = ["Active": true, "CableSpeed": 3, "Metadata": ["Model Name": "Dock"]]
        #expect(USBCRegistry.connections(in: [port(1), node(.cable, answer), node(.thunderbolt, link)])
                == [USBCConnection(id: 1, device: "Dock", cable: USBCable(megabits: 40_000, watts: 100))])
        #expect(USBCRegistry.connections(in: [port(1), node(.thunderbolt, link)])?.first?.cable
                == USBCable(megabits: 40_000, watts: nil))
    }

    @Test("No USB-C ports is not the same as nothing in them")
    func absence() {
        #expect(USBCRegistry.connections(in: []) == nil)
        #expect(USBCRegistry.connections(in: [port(1, "MagSafe 3")]) == nil)
        #expect(USBCRegistry.connections(in: [port(1, connected: false)]) == [])
    }

    @Test("Link speeds are read from the words macOS uses")
    func rates() {
        #expect(USBCRegistry.megabits("480 Mbps (High Speed)") == 480)
        #expect(USBCRegistry.megabits("10 Gbps (SuperSpeed+)") == 10_000)
        #expect(USBCRegistry.megabits("No Link") == nil)
        #expect(USBCRegistry.megabits(nil) == nil)
    }

    @Test("The tool says what the cable is good for, and today's speed only when it differs")
    func words() {
        #expect(CableTool.capacity(USBCable(megabits: 5_000, watts: 100)) == "5 Gbps · 100 W")
        #expect(CableTool.capacity(USBCable(megabits: 480, watts: 60)) == "480 Mbps · 60 W")
        #expect(CableTool.capacity(USBCable(megabits: 40_000, watts: nil)) == "40 Gbps")
        let same = CableTool.meaning(.init(id: 1, cable: .init(megabits: 480, watts: 60), megabitsNow: 480))
        #expect(!same.contains("480"))
        #expect(CableTool.meaning(.init(id: 1, cable: .init(megabits: 5_000, watts: 60), megabitsNow: 480)).contains("480 Mbps"))
    }

    /// A hub from VIA Labs with a network socket, as macOS lists it: two hubs for its two
    /// halves, one more inside, and a billboard. Then a monitor with an iPhone on it.
    private let bus: [USBCRegistry.Attached] = [
        .init(port: 3, location: 0x0220_0000, name: "USB3.0 Hub", bitsPerSecond: 5_000_000_000, deviceClass: 9),
        .init(port: 3, location: 0x0221_0000, name: "USB 10/100/1000 LAN", bitsPerSecond: 5_000_000_000,
              interfaceClasses: [2, 10], macAddress: "00:e0:4c:12:34:56"),
        .init(port: 3, location: 0x0210_0000, name: "USB2.0 Hub", bitsPerSecond: 480_000_000, deviceClass: 9),
        .init(port: 3, location: 0x0212_0000, name: "USB 2.0 Hub", bitsPerSecond: 480_000_000, deviceClass: 9),
        .init(port: 3, location: 0x0212_1000, name: "USB 2.0 BILLBOARD", bitsPerSecond: 480_000_000, deviceClass: 0x11),
        .init(port: 1, location: 0x0010_0000, name: "USB2.1 Hub", bitsPerSecond: 480_000_000, deviceClass: 9),
        .init(port: 1, location: 0x0015_0000, name: "HID Device", bitsPerSecond: 480_000_000, isBuiltIn: true,
              interfaceClasses: [3]),
        .init(port: 1, location: 0x0012_0000, name: "iPhone", bitsPerSecond: 480_000_000, interfaceClasses: [6, 255, 2, 10]),
    ]

    @Test("What is on a hub is listed under its own cable, without the hub's insides")
    func hub() throws {
        let found = try #require(USBCRegistry.connections(in: [port(1), port(2), port(3)], attached: bus))
        #expect(found.map { $0.devices.map(\.name) } == [["iPhone"], [], ["USB 10/100/1000 LAN"]])
        let adapter = try #require(found.last?.devices.first)
        #expect(adapter.bitsPerSecond == 5_000_000_000)
        #expect(adapter.macAddress == "00:e0:4c:12:34:56")
        #expect(adapter.isBehindHub)
    }

    @Test("A part that cannot be unplugged is shown when it does something for the person")
    func builtIn() {
        func shown(_ classes: [Int], mac: String? = nil) -> Bool {
            !USBCRegistry.devices([.init(port: 1, location: 0x0011_0000, isBuiltIn: true, interfaceClasses: classes,
                                         macAddress: mac)]).isEmpty
        }
        #expect(shown([8]), "a card reader")
        #expect(shown([1, 3]), "a sound socket with buttons")
        #expect(shown([255], mac: "00:e0:4c:12:34:56"), "a network adapter with a driver of its own")
        #expect(!shown([3]))
        #expect(!shown([255]))
        #expect(!shown([]))
    }

    @Test("Things keep the order of the sockets, whichever half of the hub they use")
    func order() {
        let found = USBCRegistry.devices([0x0223_0000, 0x0212_4000, 0x0221_0000, 0x0212_0000].map { .init(port: 3, location: $0) })
        #expect(found.map(\.id) == [0x0221_0000, 0x0212_0000, 0x0212_4000, 0x0223_0000])
    }

    @Test("Something plugged straight in is not behind a hub")
    func direct() {
        #expect(!USBDevice(id: 0x0220_0000, name: "Portable SSD T7", bitsPerSecond: 10_000_000_000).isBehindHub)
        #expect(USBDevice(id: 0x0220_1000, name: nil, bitsPerSecond: nil).isBehindHub)
    }

    @Test("Speeds are written the way USB names them")
    func speeds() {
        #expect([12_000_000, 480_000_000, 5_000_000_000, 20_000_000_000].map(CableTool.rate(bitsPerSecond:))
                == ["12 Mbps", "480 Mbps", "5 Gbps", "20 Gbps"])
        #expect(CableTool.rate(bitsPerSecond: 1_500_000) == "\(1.5.formatted()) Mbps")
    }

    @Test("A cable without a chip that runs fast is not called slow")
    func chipless() {
        #expect(!CableTool.meaning(.init(id: 1, megabitsNow: 5_000)).contains("480"))
        #expect(CableTool.meaning(.init(id: 1, megabitsNow: 5_000)).contains("5 Gbps"))
        #expect(CableTool.meaning(.init(id: 1)).contains("480"))
    }

    @Test("Looking at the ports of this Mac is quick")
    func cost() {
        let clock = ContinuousClock()
        let times = (0..<20).map { _ in clock.measure { _ = USBCRegistry.connections() } }.sorted()
        print("ports read in \(times[10])")
        #expect(times[10] < .milliseconds(20))
    }
}
