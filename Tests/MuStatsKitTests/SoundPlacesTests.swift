import CoreAudio
import Foundation
import Testing
@testable import MuStatsKit
@testable import MuStatsUI

@MainActor
private func store() -> SettingsStore {
    SettingsStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent("muStatsSound-\(UUID().uuidString)"))
}

@Suite("The microphone with Bluetooth headphones")
@MainActor
struct MicrophoneChoiceTests {
    /// A MacBook that, as macOS does, moves to the headphones' microphone when they connect.
    @MainActor private final class Room {
        var devices = [Microphone(uid: "mac", name: "MacBook Pro Microphone", kind: .builtIn, isDefault: true),
                       Microphone(uid: "iphone", name: "iPhone", kind: .phone, isDefault: false)]
        var lidIsClosed = false
        var change: (@MainActor () -> Void)?
        var watches = 0
        var reads = 0
        /// Kept here, so a test that only looks at the room still has it at work.
        var choice: MicrophoneChoice?
        var inUse: String? { devices.first(where: \.isDefault)?.uid }

        var wires: MicrophoneChoice.Wires {
            .init(devices: { [self] in reads += 1; return devices },
                  choose: { [self] in use($0) },
                  lidIsClosed: { [self] in lidIsClosed },
                  watch: { [self] handler in
                      watches += 1
                      change = handler
                      return [NSObject()]
                  })
        }

        func use(_ uid: String) {
            for index in devices.indices { devices[index].isDefault = devices[index].uid == uid }
            change?()
        }

        func connect(_ uid: String, _ kind: Microphone.Kind, takesOver: Bool = true) {
            devices.append(Microphone(uid: uid, name: uid, kind: kind, isDefault: false))
            if takesOver { use(uid) } else { change?() }
        }

        func disconnect(_ uid: String, to other: String) {
            devices.removeAll { $0.uid == uid }
            use(other)
        }
    }

    private func setUp(on: Bool = true) -> (Room, SettingsStore, MicrophoneChoice) {
        let (room, store) = (Room(), store())
        let choice = MicrophoneChoice(settings: store, wires: room.wires)
        room.choice = choice
        store.update { $0.general.keepsMacMicrophone = on }
        choice.apply()
        return (room, store, choice)
    }

    @Test("Off, nothing is read or followed, and it is off until turned on")
    func off() {
        let (room, store, choice) = setUp(on: false)
        #expect(!GeneralSettings().keepsMacMicrophone)
        room.connect("airpods", .headphones)
        store.update { $0.general.updateInterval = 3 }
        choice.apply()
        #expect(room.inUse == "airpods")
        #expect(room.reads == 0 && room.watches == 0 && choice.offer == nil)
    }

    @Test("Headphones that connect do not keep the microphone, and get it back when it goes off")
    func keeps() {
        let (room, store, choice) = setUp()
        room.connect("airpods", .headphones)
        #expect(room.inUse == "mac")
        #expect(choice.offer?.inUse.uid == "mac")
        store.update { $0.general.keepsMacMicrophone = false }
        choice.apply()
        #expect(room.inUse == "airpods")
        #expect(choice.offer == nil)
    }

    @Test("The microphone goes back to the one in use before, not always to the Mac's")
    func before() {
        let (room, _, _) = setUp()
        room.connect("usb", .other)
        #expect(room.inUse == "usb")
        room.connect("airpods", .headphones)
        #expect(room.inUse == "usb")
        // Unplugged with the headphones still there: the Mac's.
        room.disconnect("usb", to: "airpods")
        #expect(room.inUse == "mac")
    }

    @Test("Under a closed lid the headphones keep it, and give it up when the lid opens")
    func lid() {
        let (room, _, _) = setUp()
        room.connect("airpods", .headphones)
        room.lidIsClosed = true
        room.change?()
        #expect(room.inUse == "airpods")
        room.lidIsClosed = false
        room.change?()
        #expect(room.inUse == "mac")
    }

    @Test("An iPhone is never chosen, and with nothing else the headphones stay")
    func alone() {
        let (room, _, choice) = setUp()
        room.devices.removeFirst()
        room.connect("airpods", .headphones)
        #expect(room.inUse == "airpods")
        #expect(choice.offer == nil, "there is nothing to choose")
        #expect(MicrophoneChoice.instead(room.devices, usual: "iphone", lidIsClosed: false)?.uid == "iphone")
    }

    @Test("Another app that insists on the headphones is not fought for ever")
    func insists() {
        let (room, _, _) = setUp()
        room.connect("airpods", .headphones)
        #expect(room.inUse == "mac")
        for _ in 0..<20 { room.use("airpods") }
        #expect(room.inUse == "airpods")
    }

    @Test("With the tool on screen the choice is offered, and nothing is changed")
    func offered() async {
        let (room, _, choice) = setUp(on: false)
        let view = Task { await choice.watch() }
        while room.change == nil { await Task.yield() }
        #expect(choice.offer == nil)
        room.connect("airpods", .headphones)
        #expect(room.inUse == "airpods")
        #expect(choice.offer?.inUse.uid == "airpods" && choice.offer?.instead.uid == "mac")
        view.cancel()
        await view.value
        #expect(choice.offer == nil)
        #expect(PanelTools.rows([.microphone, .keyboardLock], wideMicrophone: true) == [[.microphone], [.keyboardLock]])
    }

    @Test("What Core Audio says of this Mac's microphones, and the lid, can be read")
    func live() {
        let microphones = Microphones.list()
        #expect(microphones.filter(\.isDefault).count <= 1)
        #expect(Set(microphones.map(\.uid)).count == microphones.count)
        print("microphones: \(microphones.map(\.kind)), lid closed: \(Lid.isClosed)")
        #expect(Lid.Watch {} != nil)
    }
}

@Suite("Where an app plays")
@MainActor
struct AppOutputTests {
    private let monitor = AudioOutput(uid: "monitor", name: "LG ULTRAWIDE", kind: .monitor)
    private let headphones = AudioOutput(uid: "headphones", name: "AirPods Pro", kind: .headphones)

    @Test("An app is played elsewhere only when that is connected and not where the Mac plays")
    func routes() {
        let chosen = ["music": monitor, "browser": headphones]
        #expect(AppVolumePlan.routes(chosen: chosen, connected: ["mac": 1, "monitor": 2], system: 1) == ["music": 2])
        #expect(AppVolumePlan.routes(chosen: chosen, connected: ["mac": 1, "monitor": 2], system: 2).isEmpty)
        #expect(AppVolumePlan.routes(chosen: chosen, connected: [:], system: nil).isEmpty)
    }

    @Test("An app at full volume is taken over only to be sent elsewhere")
    func plan() throws {
        let processes = [AudioProcess(objectID: 7, bundleID: "music", isPlaying: true),
                         AudioProcess(objectID: 8, bundleID: "browser", isPlaying: true)]
        #expect(AppVolumePlan.taps(volumes: [:], processes: processes).isEmpty)
        let taps = AppVolumePlan.taps(volumes: ["browser": 40], routes: ["music": 2], processes: processes)
        let music = try #require(taps["music"]), browser = try #require(taps["browser"])
        #expect(music.percent == 100 && music.output == 2 && music.renders)
        #expect(browser.percent == 40 && browser.output == nil)
        #expect(AppVolumePlan.watched(volumes: [:], routes: ["music": 2], processes: processes, listing: false) == [7])
        #expect(AppVolumePlan.rows(volumes: [:], sentElsewhere: ["closed"], processes: [], kept: []) == ["closed": false])
    }

    @Test("Each kind of output has its picture")
    func kinds() {
        #expect(AudioOutputs.kind(transport: kAudioDeviceTransportTypeBuiltIn, source: 0) == .mac)
        #expect(AudioOutputs.kind(transport: kAudioDeviceTransportTypeBuiltIn, source: 0x6864_706E) == .headphones)
        #expect(AudioOutputs.kind(transport: kAudioDeviceTransportTypeBluetooth, source: 0) == .headphones)
        #expect(AudioOutputs.kind(transport: kAudioDeviceTransportTypeHDMI, source: 0) == .monitor)
        #expect(AudioOutputs.kind(transport: kAudioDeviceTransportTypeUSB, source: 0) == .other)
    }

    @Test("The choice is kept, and one that cannot be read is no choice")
    func settings() throws {
        var general = GeneralSettings()
        general.appOutputs = ["music": monitor]
        let kept = try JSONDecoder().decode(GeneralSettings.self, from: JSONEncoder().encode(general))
        #expect(kept.appOutputs == ["music": monitor])
        let spoiled = try JSONDecoder().decode(GeneralSettings.self, from: Data(#"{"appOutputs":{"music":"loud"}}"#.utf8))
        #expect(spoiled.appOutputs.isEmpty)
    }

    @Test("With the tool off a chosen output runs nothing, and resetting the tools forgets it")
    func off() {
        let store = store()
        store.update { $0.general.appOutputs = ["music": monitor] }
        let controller = AppVolumeController(settings: store)
        controller.start()
        #expect(controller.isIdle)
        controller.stop()
        store.update {
            $0.general.soundByAppEnabled = true
            $0.general.keepsMacMicrophone = true
        }
        store.resetSection(.tools)
        let general = store.settings.general
        #expect(general.appOutputs.isEmpty && !general.soundByAppEnabled && !general.keepsMacMicrophone)
    }
}
