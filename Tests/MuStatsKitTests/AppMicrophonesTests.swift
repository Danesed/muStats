import Foundation
import Testing
@testable import MuStatsKit

@Suite("A microphone for each app", .enabled(if: AppVolumeController.isSupported))
@MainActor
struct AppMicrophonesTests {
    private final class Room {
        var devices = [Microphone(uid: "mac", name: "Mac", kind: .builtIn, isDefault: true),
                       Microphone(uid: "usb", name: "USB", isDefault: false),
                       Microphone(uid: "buds", name: "Buds", kind: .headphones, isDefault: false)]
        var recording: [String: Set<String>] = [:]
        var chosen: [String] = []
        var watches = 0
        var change: (@MainActor () -> Void)?

        func use(_ uid: String) {
            for i in devices.indices { devices[i].isDefault = devices[i].uid == uid }
        }

        var wires: AppMicrophones.Wires {
            .init(devices: { [self] in devices }, recording: { [self] in recording },
                  choose: { [self] in chosen.append($0); use($0) }, name: { $0.uppercased() },
                  watch: { [self] in watches += 1; change = $0; return NSObject() },
                  grace: .milliseconds(20))
        }
    }

    private func make(_ choices: [String: String]) -> (Room, SettingsStore, AppMicrophones) {
        let room = Room()
        let store = SettingsStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("muStatsMics-\(UUID().uuidString)"))
        store.update { $0.general.appMicrophones = choices.mapValues { .init(uid: $0, name: $0) } }
        return (room, store, AppMicrophones(settings: store, wires: room.wires))
    }

    @Test("With no choice and nobody looking, nothing runs")
    func idle() {
        let (room, _, microphones) = make([:])
        microphones.apply()
        #expect(room.watches == 0 && microphones.isIdle)
    }

    @Test("The Mac moves to an app's microphone while it records, and back when it has stopped")
    func follows() async throws {
        let (room, _, microphones) = make(["call": "usb"])
        microphones.apply()
        #expect(room.chosen.isEmpty)
        room.recording = ["call": ["mac"]]
        room.change?()
        #expect(room.chosen == ["usb"] && microphones.isHolding)

        // Handed another microphone, an app stops and starts again: that is not the end.
        room.recording = [:]
        room.change?()
        room.recording = ["call": ["usb"]]
        room.change?()
        try await Task.sleep(for: .milliseconds(60))
        #expect(room.chosen == ["usb"])

        room.recording = [:]
        room.change?()
        for _ in 0..<100 where microphones.isHolding { try await Task.sleep(for: .milliseconds(10)) }
        #expect(room.chosen == ["usb", "mac"] && !microphones.isHolding)
    }

    @Test("A second app does not move a call, and a microphone the user picks meanwhile stays")
    func yields() {
        let (room, _, microphones) = make(["call": "usb", "aaa": "buds"])
        microphones.apply()
        room.recording = ["call": ["mac"]]
        room.change?()
        room.recording["aaa"] = ["usb"]
        room.change?()
        #expect(room.chosen == ["usb"])
        room.use("mac")
        room.change?()
        #expect(room.chosen == ["usb"])
        microphones.stop()
        #expect(room.chosen == ["usb"] && microphones.isIdle)
    }

    @Test("A choice that is unplugged or taken back lets go at once")
    func letsGo() {
        let (room, _, microphones) = make(["call": "usb"])
        room.recording = ["call": ["mac"]]
        microphones.apply()
        #expect(room.chosen == ["usb"])
        microphones.choose(nil, for: "call")
        #expect(room.chosen == ["usb", "mac"] && microphones.isIdle)
    }

    @Test("The list has who records first, and says who does not follow the Mac")
    func list() async throws {
        let (room, _, microphones) = make(["call": "usb", "notes": "buds"])
        room.recording = ["call": ["mac"], "other": ["mac"]]
        let view = Task { await microphones.watchApps() }
        for _ in 0..<100 where microphones.apps.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        #expect(microphones.apps.map(\.bundleID) == ["call", "other", "notes"])
        #expect(microphones.apps.map(\.isRecording) == [true, true, false])
        #expect(microphones.apps.map(\.ignoresChoice) == [true, false, false])
        view.cancel()
        await view.value
        #expect(microphones.apps.isEmpty)
    }

    @Test("Headphones chosen for an app are not taken away by the setting that avoids them")
    func agrees() {
        let (room, store, microphones) = make(["call": "buds"])
        store.update { $0.general.keepsMicrophoneOrder = true }
        let keeper = AudioOrder(.input, settings: store, wires: .init(
            devices: { room.devices.map { .init(uid: $0.uid, name: $0.name, kind: $0.kind == .headphones ? .headphones : .mac) } },
            inUse: { room.devices.first(where: \.isDefault)?.uid },
            choose: { room.chosen.append($0); room.use($0) }, watch: { _ in [NSObject()] }))
        keeper.isGiven = { microphones.isHolding }
        room.recording = ["call": ["mac"]]
        microphones.apply()
        keeper.apply()
        #expect(room.chosen == ["buds"])
    }

    @Test("The busiest processes of the day, most minutes first")
    func leaders() {
        var day = MinuteHistory(capacity: 10)
        for (minute, name) in ["a", "b", "b", "c", "b", "a"].enumerated() {
            day.advance(to: Date(timeIntervalSince1970: 60 * Double(1_000 + minute)))
            day.note(.cpu, name: name, value: 0.5)
        }
        let leaders = day.leaders(.cpu, count: 2)
        #expect(leaders.map(\.name) == ["b", "a"] && leaders.map(\.buckets) == [3, 2])
    }
}
