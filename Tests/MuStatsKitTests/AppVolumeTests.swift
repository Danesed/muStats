import Testing
import Foundation
import CoreAudio
import MuStatsAudioTap
@testable import MuStatsKit

/// The per-app volume, as far as it can be held to account without tapping a real
/// app: the lever's arithmetic, what is kept in the settings, which apps get their
/// sound taken over, and the render callback's own code run on buffers made here.
@Suite("App volume")
struct AppVolumeTests {

    // MARK: Scale

    @Test("the lever runs from Mute to 100 by tens, and the gain is the share squared")
    func scale() {
        #expect(AppVolumeScale.count == 11)
        #expect(AppVolumeScale.percent(0) == 0)
        #expect(AppVolumeScale.percent(6) == 60)
        #expect(AppVolumeScale.percent(99) == 100)
        #expect(AppVolumeScale.position(60) == 6)
        #expect(AppVolumeScale.position(35) == 3.5)
        #expect(AppVolumeScale.gain(0) == 0)
        #expect(AppVolumeScale.gain(100) == 1)
        #expect(abs(AppVolumeScale.gain(50) - 0.25) < 1e-6)
        #expect(AppVolumeScale.gain(-20) == 0)
        #expect(AppVolumeScale.gain(400) == 1)
        #expect(AppVolumeScale.words(60) == "60%")
        #expect(AppVolumeScale.marks.count == AppVolumeScale.count)
        #expect(AppVolumeScale.marks[5] == "50")
        #expect(AppVolumeScale.marks[3] == nil)
    }

    // MARK: Settings

    @Test("volumes survive a round trip, and an app at 100% is never stored")
    func settingsRoundTrip() throws {
        var general = GeneralSettings()
        #expect(general.appVolumes.isEmpty)
        general.appVolumes = ["com.apple.Safari": 60, "com.apple.Music": 0]
        let decoded = try JSONDecoder().decode(GeneralSettings.self, from: JSONEncoder().encode(general))
        #expect(decoded.appVolumes == ["com.apple.Safari": 60, "com.apple.Music": 0])
        #expect(decoded == general)

        let messy = try JSONDecoder().decode(
            GeneralSettings.self,
            from: Data(#"{"appVolumes":{"a.b":100,"c.d":250,"e.f":-5,"":40,"g.h":30}}"#.utf8))
        #expect(messy.appVolumes == ["e.f": 0, "g.h": 30])
    }

    @Test("settings written before the tool existed, or with the key spoiled, decode to none")
    func settingsDefaults() throws {
        let old = try JSONDecoder().decode(GeneralSettings.self, from: Data(#"{"fanPercent":40}"#.utf8))
        #expect(old.appVolumes.isEmpty)
        #expect(old.fanPercent == 40)
        let spoiled = try JSONDecoder().decode(GeneralSettings.self, from: Data(#"{"appVolumes":"loud"}"#.utf8))
        #expect(spoiled.appVolumes.isEmpty)
    }

    // MARK: Plan

    private let processes = [
        AudioProcess(objectID: 12, bundleID: "com.apple.Safari", isPlaying: false),
        AudioProcess(objectID: 7, bundleID: "com.apple.Safari", isPlaying: true),
        AudioProcess(objectID: 20, bundleID: "com.apple.Music", isPlaying: true),
        AudioProcess(objectID: 31, bundleID: "com.apple.podcasts", isPlaying: false),
    ]

    @Test("with every app at 100% nothing is taken over")
    func nothingSetNothingTapped() {
        #expect(AppVolumePlan.taps(volumes: [:], processes: processes).isEmpty)
        #expect(AppVolumePlan.taps(volumes: ["com.apple.Music": 100], processes: processes).isEmpty)
        #expect(AppVolumePlan.watched(volumes: [:], processes: processes, listing: false).isEmpty)
    }

    @Test("an app below 100% is taken over with all of its processes, and only while it has one")
    func tapsFollowVolumesAndProcesses() {
        let volumes = ["com.apple.Safari": 60, "com.apple.podcasts": 0, "com.spotify.client": 30]
        let taps = AppVolumePlan.taps(volumes: volumes, processes: processes)
        #expect(Set(taps.keys) == ["com.apple.Safari", "com.apple.podcasts"])
        #expect(taps["com.apple.Safari"]?.objects == [7, 12])
        #expect(taps["com.apple.Safari"]?.percent == 60)
        #expect(taps["com.apple.Safari"]?.renders == true)
        #expect(taps["com.apple.Music"] == nil)
    }

    @Test("audio runs through μStats only for an app that is playing and not muted")
    func rendersOnlyWhenHeard() {
        let silent = AppVolumePlan.taps(volumes: ["com.apple.podcasts": 40], processes: processes)
        #expect(silent["com.apple.podcasts"]?.renders == false)
        let muted = AppVolumePlan.taps(volumes: ["com.apple.Music": 0], processes: processes)
        #expect(muted["com.apple.Music"]?.isPlaying == true)
        #expect(muted["com.apple.Music"]?.renders == false)
    }

    @Test("only the processes of an app with a volume are listened to while the list is shut")
    func watchedProcesses() {
        let volumes = ["com.apple.Safari": 60]
        #expect(AppVolumePlan.watched(volumes: volumes, processes: processes, listing: false) == [7, 12])
        #expect(AppVolumePlan.watched(volumes: volumes, processes: processes, listing: true) == [7, 12, 20, 31])
    }

    @Test("the list shows what plays, what has a volume, and what it showed a moment ago")
    func rows() {
        let rows = AppVolumePlan.rows(volumes: ["com.spotify.client": 30], processes: processes,
                                      kept: ["com.apple.podcasts"])
        #expect(rows == ["com.apple.Safari": true, "com.apple.Music": true,
                         "com.spotify.client": false, "com.apple.podcasts": false])
        #expect(AppVolumePlan.rows(volumes: [:], processes: [], kept: []).isEmpty)
    }

    // MARK: Ramp

    @Test("the gain moves by one step a frame and stops on the target")
    func ramp() {
        let step: Float = 0.01
        #expect(abs(MuTapRamp(1, 0, step, 10) - 0.9) < 1e-6)
        #expect(MuTapRamp(1, 0, step, 1000) == 0)
        #expect(abs(MuTapRamp(0.2, 0.8, step, 30) - 0.5) < 1e-6)
        #expect(MuTapRamp(0.2, 0.8, step, 61) == 0.8)
        #expect(MuTapRamp(0.5, 0.5, step, 512) == 0.5)
    }

    // MARK: Render

    /// One buffer list of `Float32` buffers with the given channel counts, owned
    /// for the length of `body`.
    private func withBuffers<T>(channels: [Int], frames: Int, fill: (Int, Int, Int) -> Float,
                                _ body: (UnsafeMutablePointer<AudioBufferList>) -> T) -> T {
        let list = AudioBufferList.allocate(maximumBuffers: max(channels.count, 1))
        defer {
            for buffer in list { free(buffer.mData) }
            free(list.unsafeMutablePointer)
        }
        for (index, count) in channels.enumerated() {
            let samples = UnsafeMutablePointer<Float>.allocate(capacity: frames * count)
            for frame in 0..<frames {
                for channel in 0..<count { samples[frame * count + channel] = fill(index, frame, channel) }
            }
            list[index] = AudioBuffer(mNumberChannels: UInt32(count),
                                      mDataByteSize: UInt32(frames * count * MemoryLayout<Float>.size),
                                      mData: UnsafeMutableRawPointer(samples))
        }
        return body(list.unsafeMutablePointer)
    }

    private func samples(_ list: UnsafeMutablePointer<AudioBufferList>, buffer: Int) -> [Float] {
        let buffers = UnsafeMutableAudioBufferListPointer(list)
        let count = Int(buffers[buffer].mDataByteSize) / MemoryLayout<Float>.size
        return Array(UnsafeBufferPointer(start: buffers[buffer].mData!.assumingMemoryBound(to: Float.self),
                                         count: count))
    }

    @Test("at a steady gain every sample is the tap's, scaled, left to left and right to right")
    func steadyGain() {
        let out: [Float] = withBuffers(channels: [2], frames: 8, fill: { _, _, c in c == 0 ? 1 : -1 }) { input in
            withBuffers(channels: [2], frames: 8, fill: { _, _, _ in 9 }) { output in
                let gain = MuTapMix(input, output, 0, 1, 0.25, 0.25, 0.01)
                #expect(gain == 0.25)
                return samples(output, buffer: 0)
            }
        }
        #expect(out == (0..<8).flatMap { _ in [Float(0.25), Float(-0.25)] })
    }

    @Test("a change of gain is a slope with no step larger than the ramp allows")
    func rampedGain() {
        let step: Float = 1 / (0.030 * 48_000)
        let out: [Float] = withBuffers(channels: [2], frames: 512, fill: { _, _, _ in 1 }) { input in
            withBuffers(channels: [2], frames: 512, fill: { _, _, _ in 0 }) { output in
                let gain = MuTapMix(input, output, 0, 1, 1, 0, step)
                #expect(abs(gain - (1 - step * 512)) < 1e-4)
                return samples(output, buffer: 0)
            }
        }
        var previous: Float = 1
        for frame in 0..<512 {
            let left = out[frame * 2], right = out[frame * 2 + 1]
            #expect(left == right)
            #expect(left <= previous)
            #expect(previous - left <= step * 1.001)
            previous = left
        }
        // 30 ms from full to silent: one buffer of 512 frames is not yet there.
        #expect(previous > 0.6)
    }

    @Test("muted and already silent, the output is zeroed and the gain stays at zero")
    func mutedIsSilence() {
        let out: [Float] = withBuffers(channels: [2], frames: 16, fill: { _, _, _ in 1 }) { input in
            withBuffers(channels: [2], frames: 16, fill: { _, _, _ in 7 }) { output in
                #expect(MuTapMix(input, output, 0, 1, 0, 0, 0.01) == 0)
                return samples(output, buffer: 0)
            }
        }
        #expect(out.allSatisfy { $0 == 0 })
    }

    @Test("with no tap to read, the device is given silence")
    func noInputIsSilence() {
        let out: [Float] = withBuffers(channels: [2], frames: 16, fill: { _, _, _ in 7 }) { output in
            #expect(MuTapMix(nil, output, 0, 1, 1, 0.5, 0.01) == 0.5)
            return samples(output, buffer: 0)
        }
        #expect(out.allSatisfy { $0 == 0 })
    }

    @Test("the tap is the last input stream: a microphone ahead of it is never played")
    func tapIsLastInput() {
        // Buffer 0 stands for the device's own microphone, buffer 1 for the tap.
        let out: [Float] = withBuffers(channels: [1, 2], frames: 4, fill: { b, _, _ in b == 0 ? 100 : 1 }) { input in
            withBuffers(channels: [2], frames: 4, fill: { _, _, _ in 0 }) { output in
                _ = MuTapMix(input, output, 0, 1, 0.5, 0.5, 0.01)
                return samples(output, buffer: 0)
            }
        }
        #expect(out.allSatisfy { $0 == 0.5 })
    }

    @Test("on a device with many outputs the sound goes to its stereo pair and nowhere else")
    func stereoPairOnWideDevice() {
        // Six channels in two streams of three; the device's stereo pair is 3 and 4,
        // which straddles the two.
        withBuffers(channels: [2], frames: 4, fill: { _, _, c in c == 0 ? 1 : 2 }) { input in
            withBuffers(channels: [3, 3], frames: 4, fill: { _, _, _ in 9 }) { output in
                _ = MuTapMix(input, output, 2, 3, 1, 1, 0.01)
                #expect(samples(output, buffer: 0) == (0..<4).flatMap { _ in [Float(0), 0, 1] })
                #expect(samples(output, buffer: 1) == (0..<4).flatMap { _ in [Float(2), 0, 0] })
            }
        }
    }

    @Test("a pair the device does not have falls back to its first two channels")
    func badPairFallsBack() {
        withBuffers(channels: [2], frames: 2, fill: { _, _, c in c == 0 ? 1 : 2 }) { input in
            withBuffers(channels: [2], frames: 2, fill: { _, _, _ in 9 }) { output in
                _ = MuTapMix(input, output, 6, 7, 1, 1, 0.01)
                #expect(samples(output, buffer: 0) == [1, 2, 1, 2])
            }
        }
    }

    @Test("a single speaker gets both sides, halved")
    func monoDevice() {
        withBuffers(channels: [2], frames: 3, fill: { _, _, c in c == 0 ? 1 : 0.5 }) { input in
            withBuffers(channels: [1], frames: 3, fill: { _, _, _ in 9 }) { output in
                _ = MuTapMix(input, output, 0, 1, 1, 1, 0.01)
                #expect(samples(output, buffer: 0) == [0.75, 0.75, 0.75])
            }
        }
    }

    @Test("a tap shorter than the device's buffer leaves the rest silent")
    func shortInputIsPadded() {
        withBuffers(channels: [2], frames: 2, fill: { _, _, _ in 1 }) { input in
            withBuffers(channels: [2], frames: 4, fill: { _, _, _ in 9 }) { output in
                _ = MuTapMix(input, output, 0, 1, 1, 1, 0.01)
                #expect(samples(output, buffer: 0) == [1, 1, 1, 1, 0, 0, 0, 0])
            }
        }
    }

    @Test("the callback takes its gain from the atomic and counts its runs")
    func callback() throws {
        let render = try #require(MuTapRenderCreate())
        defer { MuTapRenderDestroy(render) }
        MuTapRenderPrepare(render, 48_000, 0, 1, 0.5)
        MuTapRenderSetGain(render, 0.5)
        var now = AudioTimeStamp()
        withBuffers(channels: [2], frames: 8, fill: { _, _, _ in 1 }) { input in
            withBuffers(channels: [2], frames: 8, fill: { _, _, _ in 9 }) { output in
                #expect(MuTapRenderIOProc(0, &now, input, &now, output, &now, UnsafeMutableRawPointer(render)) == noErr)
                #expect(samples(output, buffer: 0).allSatisfy { $0 == 0.5 })
            }
        }
        #expect(MuTapRenderCallbackCount(render) == 1)
    }
}

/// The promise the whole tool is built around: off, it is not there.
@MainActor
@Suite("App volume cost")
struct AppVolumeCostTests {

    private func makeStore() -> SettingsStore {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MuStatsTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return SettingsStore(directory: dir)
    }

    @Test("with no volume set and the list shut, starting installs nothing")
    func idleWhenUnused() {
        let controller = AppVolumeController(settings: makeStore())
        #expect(controller.isIdle)
        controller.start()
        #expect(controller.isIdle)
        controller.stop()
        #expect(controller.isIdle)
    }

    @Test("the list is kept only while a view watches it, and leaves nothing behind")
    func idleAfterWatching() async {
        let controller = AppVolumeController(settings: makeStore())
        controller.start()
        let watcher = Task { @MainActor in await controller.watchApps() }
        for _ in 0..<8 { await Task.yield() }
        watcher.cancel()
        await watcher.value
        #expect(controller.isIdle)
        #expect(controller.apps.isEmpty)
        controller.stop()
    }

    @Test("switched off, volumes and a watching view install nothing at all")
    func idleWhenSwitchedOff() async {
        let store = makeStore()
        store.update {
            $0.general.soundByAppEnabled = false
            $0.general.appVolumes = ["com.apple.Music": 40]
        }
        let controller = AppVolumeController(settings: store)
        controller.start()
        #expect(controller.isIdle)
        let watcher = Task { @MainActor in await controller.watchApps() }
        for _ in 0..<8 { await Task.yield() }
        #expect(controller.isIdle)
        #expect(controller.apps.isEmpty)
        watcher.cancel()
        await watcher.value
        controller.stop()
    }

    @Test("Sound by app is off unless turned on")
    func offByDefault() throws {
        let fresh = try JSONDecoder().decode(GeneralSettings.self, from: Data("{}".utf8))
        #expect(!fresh.soundByAppEnabled)
    }

    @Test("a wait for cancellation ends when cancelled")
    func untilCancelled() async {
        let waiter = Task { await AppVolumeController.untilCancelled() }
        await Task.yield()
        waiter.cancel()
        await waiter.value
    }
}
