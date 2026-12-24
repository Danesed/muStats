import CoreAudio
import Foundation
import Testing
@testable import MuStatsKit
@testable import MuStatsUI

@MainActor
private func store() -> SettingsStore {
    SettingsStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent("muStatsSound-\(UUID().uuidString)"))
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
            $0.general.locksMicrophoneLevel = true
        }
        store.resetSection(.tools)
        let general = store.settings.general
        #expect(general.appOutputs.isEmpty && !general.soundByAppEnabled && !general.locksMicrophoneLevel)
    }
}
