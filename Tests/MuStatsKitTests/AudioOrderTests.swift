import Foundation
import Testing
@testable import MuStatsKit

@MainActor
private func freshStore() -> SettingsStore {
    SettingsStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent("muStatsOrder-\(UUID().uuidString)"))
}

/// A Mac that, as macOS does, moves to whatever connects.
@MainActor private final class Room {
    var devices: [RankedDevice]
    var inUse: String?
    var lidIsClosed = false
    var time = ContinuousClock.now
    var change: (@MainActor () -> Void)?
    var reads = 0
    /// Kept here, so a test that only looks at the room still has it at work.
    var order: AudioOrder?
    let store = freshStore()

    init(_ side: AudioOrder.Side, _ devices: [RankedDevice], inUse: String, on: Bool = true) {
        self.devices = devices
        self.inUse = inUse
        store.update { $0.general.keepsOutputOrder = on; $0.general.keepsMicrophoneOrder = on }
        order = AudioOrder(side, settings: store, wires: .init(
            devices: { [unowned self] in reads += 1; return self.devices },
            inUse: { [unowned self] in self.inUse },
            choose: { [unowned self] in use($0) },
            lidIsClosed: { [unowned self] in lidIsClosed },
            watch: { [unowned self] in change = $0; return [NSObject()] },
            now: { [unowned self] in time }))
        order?.apply()
    }

    func use(_ uid: String) { inUse = uid; change?() }

    /// The list changes first, and the device in use some moments later.
    func connect(_ uid: String, _ kind: RankedDevice.Kind, delay: Duration = .milliseconds(400)) {
        time += .seconds(60)
        devices.append(.init(uid: uid, name: uid, kind: kind))
        change?()
        time += delay
        use(uid)
    }

    func disconnect(_ uid: String, to other: String) {
        time += .seconds(60)
        devices.removeAll { $0.uid == uid }
        if inUse == uid { inUse = other }
        change?()
    }
}

private let speakers = RankedDevice(uid: "mac", name: "Speakers", kind: .mac)
private let monitor = RankedDevice(uid: "monitor", name: "LG ULTRAWIDE", kind: .monitor)

@Suite("The order of the speakers and of the microphones")
@MainActor
struct AudioOrderTests {
    @Test("Off, nothing is read or followed")
    func off() {
        let room = Room(.output, [speakers], inUse: "mac", on: false)
        #expect(!GeneralSettings().keepsOutputOrder && !GeneralSettings().keepsMicrophoneOrder)
        #expect(room.reads == 0 && room.change == nil && room.order?.isIdle == true)
    }

    @Test("Turning it on moves nothing the first time")
    func quiet() {
        let room = Room(.output, [speakers, monitor], inUse: "monitor")
        #expect(room.inUse == "monitor")
        #expect(room.store.settings.general.outputOrder.map(\.uid) == ["monitor", "mac"])
    }

    @Test("A monitor that connects does not take the sound, also when macOS is late")
    func monitorConnects() {
        for delay in [Duration.zero, .milliseconds(400), .seconds(4)] {
            let room = Room(.output, [speakers], inUse: "mac")
            room.connect("monitor", .monitor, delay: delay)
            #expect(room.inUse == "mac")
        }
    }

    @Test("Headphones take the sound, and the next in the order has it when they go")
    func headphones() {
        let room = Room(.output, [speakers, monitor], inUse: "mac")
        room.connect("buds", .headphones)
        #expect(room.inUse == "buds")
        room.disconnect("buds", to: "monitor")
        #expect(room.inUse == "mac")
        room.connect("buds", .headphones)
        #expect(room.inUse == "buds")
    }

    @Test("A device chosen by hand stays, until a higher one connects")
    func byHand() {
        let room = Room(.output, [speakers, monitor], inUse: "mac")
        room.time += .seconds(60)
        room.use("monitor")
        #expect(room.inUse == "monitor")
        room.connect("dock", .other)
        #expect(room.inUse == "dock", "a dock is above a monitor")
        room.use("monitor")
        room.connect("second", .monitor)
        #expect(room.inUse == "monitor")
    }

    @Test("Choosing at once the device that was just refused is a choice")
    func insists() {
        let room = Room(.output, [speakers], inUse: "mac")
        room.connect("monitor", .monitor)
        #expect(room.inUse == "mac")
        room.time += .seconds(2)
        room.use("monitor")
        #expect(room.inUse == "monitor")
        // The next time it connects is a new one.
        room.disconnect("monitor", to: "mac")
        room.connect("monitor", .monitor)
        #expect(room.inUse == "mac")
    }

    @Test("A skipped device is never used by itself, and can be by hand")
    func skipped() {
        let room = Room(.output, [speakers, monitor], inUse: "mac")
        room.store.update { $0.general.outputOrder = [.init(uid: "monitor", name: "", kind: .monitor, isSkipped: true), speakers] }
        room.order?.apply()
        #expect(room.inUse == "mac")
        room.time += .seconds(60)
        room.use("monitor")
        #expect(room.inUse == "monitor")
    }

    @Test("AirPlay, or a virtual device, is left alone")
    func away() {
        let room = Room(.output, [speakers], inUse: "mac")
        room.use("airplay")
        room.connect("monitor", .monitor, delay: .zero)
        room.use("airplay")
        #expect(room.inUse == "airplay")
        let idle = Room(.output, [speakers], inUse: "virtual")
        #expect(idle.inUse == "virtual")
    }

    @Test("Headphones do not become the microphone, unless the lid is closed")
    func lid() {
        let room = Room(.input, [speakers], inUse: "mac")
        room.connect("buds", .headphones)
        #expect(room.inUse == "mac")
        room.lidIsClosed = true
        room.change?()
        #expect(room.inUse == "buds")
        room.lidIsClosed = false
        room.change?()
        #expect(room.inUse == "mac")
    }

    @Test("An iPhone is not reached for when nothing else is left")
    func phone() {
        let room = Room(.input, [.init(uid: "buds", name: "", kind: .headphones), .init(uid: "phone", name: "", kind: .phone)], inUse: "buds")
        room.disconnect("buds", to: "nothing")
        #expect(room.inUse == "nothing")
    }

    @Test("While an app has its own microphone the order waits")
    func given() {
        let room = Room(.input, [speakers], inUse: "mac")
        room.order?.isGiven = { true }
        room.connect("buds", .headphones)
        #expect(room.inUse == "buds")
    }

    @Test("The list remembers what is unplugged, but not for ever")
    func remembers() {
        let old = (0..<12).map { RankedDevice(uid: "old\($0)", name: "", kind: .headphones) }
        let next = AudioOrder.merged(old, with: [speakers], side: .output, inUse: "mac")
        #expect(next.count == AudioOrder.remembered)
        #expect(next.last?.uid == "mac" && next.first?.uid == "old0")
    }

    @Test("The rule of 0.3.2 for headphones becomes an order, and the order is kept")
    func settings() throws {
        let old = try JSONDecoder().decode(GeneralSettings.self, from: Data(#"{"keepsMacMicrophone":true}"#.utf8))
        #expect(old.keepsMicrophoneOrder && !old.keepsOutputOrder)
        var general = GeneralSettings()
        general.outputOrder = [monitor]
        general.microphoneLevels = ["mac": 0.5]
        #expect(try JSONDecoder().decode(GeneralSettings.self, from: JSONEncoder().encode(general)) == general)
    }

    @Test("What Core Audio says of this Mac can be read")
    func live() {
        for wires in [AudioOrder.Wires.outputs, .microphones] {
            let devices = wires.devices()
            #expect(Set(devices.map(\.uid)).count == devices.count)
        }
        #expect(Lid.Watch {} != nil)
    }
}

@Suite("The level of the microphone")
@MainActor
struct MicrophoneLevelTests {
    @MainActor private final class Room {
        var levels = ["mac": 0.7, "usb": 0.4]
        var inUse = "mac"
        var change: (@MainActor () -> Void)?
        let store = freshStore()
        lazy var level = MicrophoneLevel(settings: store, wires: .init(
            inUse: { [unowned self] in inUse }, level: { [unowned self] in levels[$0] },
            set: { [unowned self] in levels[$0] = $1; change?() },
            watch: { [unowned self] _, handler in change = handler; return [NSObject()] },
            pause: .milliseconds(20)))
        func touch(_ value: Double) { levels[inUse] = value; change?() }
    }

    @Test("Not locked and with nobody looking, nothing runs")
    func off() {
        let room = Room()
        room.level.apply()
        #expect(room.change == nil && room.level.isIdle && room.level.level == nil)
    }

    @Test("Locked, a level an app changes goes back, for each microphone")
    func locks() async throws {
        let room = Room()
        room.level.toggleLock()
        room.touch(0.2)
        #expect(room.levels["mac"] == 0.7)
        // At once again: answered after a pause, and not raced.
        room.touch(0.1)
        #expect(room.levels["mac"] == 0.1)
        for _ in 0..<100 where room.levels["mac"] != 0.7 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(room.levels["mac"] == 0.7)
        room.inUse = "usb"
        room.change?()
        #expect(room.levels["usb"] == 0.4)
        room.level.toggleLock()
        #expect(room.level.isIdle)
    }

    @Test("The user moves a locked level, and that is the one kept")
    func moves() {
        let room = Room()
        room.level.toggleLock()
        room.level.set(0.3, isFinal: false)
        #expect(room.levels["mac"] == 0.3)
        room.level.set(0.5, isFinal: true)
        #expect(room.levels["mac"] == 0.5 && room.store.settings.general.microphoneLevels["mac"] == 0.5)
    }

    @Test("The zero of a muted microphone is not corrected")
    func muted() {
        let room = Room()
        room.level.toggleLock()
        room.store.update { $0.general.microphoneMuted = true }
        room.level.apply()
        room.touch(0)
        #expect(room.levels["mac"] == 0)
        room.level.set(0.5, isFinal: true)
        #expect(room.levels["mac"] == 0, "a lever does not open a muted microphone")
    }
}

@Suite("The balance and Secure Input")
@MainActor
struct BalanceAndSecureInputTests {
    @Test("The balance is centered when it is turned on and after it moves, once")
    func balance() async throws {
        var centered = 0
        var change: (@MainActor () -> Void)?
        let keeper = BalanceKeeper(wires: .init(center: { centered += 1 }, watch: { change = $0; return [NSObject()] },
                                                settling: .milliseconds(20)))
        #expect(!keeper.isOn && change == nil)
        keeper.isOn = true
        #expect(centered == 1)
        for _ in 0..<5 { change?() }
        for _ in 0..<100 where centered < 2 { try await Task.sleep(for: .milliseconds(5)) }
        try await Task.sleep(for: .milliseconds(60))
        #expect(centered == 2)
        change?()
        keeper.isOn = false
        try await Task.sleep(for: .milliseconds(60))
        #expect(centered == 2)
    }

    @Test("Secure Input is asked for only while somebody looks")
    func secureInput() async throws {
        let input = SecureInput(read: { .system })
        #expect(input.holder == nil)
        let view = Task { await input.watch() }
        for _ in 0..<100 where input.holder == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(input.holder == .system)
        view.cancel()
    }
}
