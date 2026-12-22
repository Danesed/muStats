import Foundation

// The parts of the per-app volume that are arithmetic and nothing else: the lever's
// scale, what a share means as a gain, and which apps need their sound handled.
// Free of Core Audio so all of it can be tested without a sound device.

// MARK: - Scale

/// Mute in its pocket at the far left, then a tenth at a time up to 100%.
public enum AppVolumeScale {
    public static let stops = [0, 10, 20, 30, 40, 50, 60, 70, 80, 90, 100]
    public static var count: Int { stops.count }
    /// An app at this share is left alone: nothing of μStats touches its sound.
    public static let untouched = 100

    public static func position(_ percent: Int) -> Double {
        Double(min(max(percent, 0), 100)) / 10
    }

    public static func percent(_ stop: Int) -> Int { stops[min(max(stop, 0), count - 1)] }

    /// "Muted" or "60%".
    public static func words(_ percent: Int) -> String {
        percent <= 0 ? String(localized: "Muted") : "\(min(percent, 100))%"
    }

    /// One word at each end and one in the middle: the rows are narrow, and the
    /// reading beside each lever already says the number.
    public static var marks: [String?] {
        stops.map { share in
            if share == 0 { return String(localized: "Mute") }
            return share == 50 || share == 100 ? "\(share)" : nil
        }
    }

    /// What a share multiplies the samples by. Squared, because loudness is not
    /// heard in a straight line: half the amplitude is still most of the sound, and
    /// a lever that did nothing until its last third would be the result. With the
    /// square, 50% is a quarter of the amplitude, which is heard as about half.
    public static func gain(_ percent: Int) -> Float {
        let share = Float(min(max(percent, 0), 100)) / 100
        return share * share
    }

    /// The volumes worth keeping: a known app, below 100%. An app at 100% is not
    /// in the table at all, which is what makes "nothing set" mean "nothing runs".
    public static func sanitized(_ volumes: [String: Int]) -> [String: Int] {
        var kept: [String: Int] = [:]
        for (bundleID, percent) in volumes where !bundleID.isEmpty && percent < untouched {
            kept[bundleID] = max(percent, 0)
        }
        return kept
    }
}

// MARK: - Processes

/// One of the audio processes Core Audio lists, under the app the user knows it by:
/// a browser's sound comes out of a helper, and it is the browser that has a lever.
public struct AudioProcess: Equatable, Sendable {
    /// Core Audio's object for the process.
    public var objectID: UInt32
    /// The owning app's bundle identifier.
    public var bundleID: String
    /// Sound is coming out of it now.
    public var isPlaying: Bool

    public init(objectID: UInt32, bundleID: String, isPlaying: Bool) {
        self.objectID = objectID
        self.bundleID = bundleID
        self.isPlaying = isPlaying
    }
}

// MARK: - Plan

/// What the settings and the processes on the machine add up to.
public enum AppVolumePlan {

    /// The sound of one app, taken over.
    public struct Tap: Equatable, Sendable {
        /// Every audio process of the app, in a stable order.
        public var objects: [UInt32]
        public var percent: Int
        public var isPlaying: Bool
        /// The device to play it on. Nil for the Mac's own output, whichever that is.
        public var output: UInt32?
        /// Whether anything has to be played back. A muted app needs none: its
        /// tap alone keeps it silent, with no audio running through μStats.
        public var renders: Bool { isPlaying && percent > 0 }
    }

    /// The apps that have to play somewhere else: their output is chosen, connected, and
    /// not the one the Mac plays on anyway.
    public static func routes(chosen: [String: AudioOutput], connected: [String: UInt32],
                              system: UInt32?) -> [String: UInt32] {
        chosen.compactMapValues { connected[$0.uid] }.filter { $0.value != system }
    }

    /// The apps whose sound has to be taken over: set below 100% or sent elsewhere, and
    /// with at least one audio process alive. Everything else is left as macOS has it.
    public static func taps(volumes: [String: Int], routes: [String: UInt32] = [:],
                            processes: [AudioProcess]) -> [String: Tap] {
        var taps: [String: Tap] = [:]
        for process in processes {
            let percent = volumes[process.bundleID] ?? AppVolumeScale.untouched
            let output = routes[process.bundleID]
            guard percent < AppVolumeScale.untouched || output != nil else { continue }
            var tap = taps[process.bundleID]
                ?? Tap(objects: [], percent: min(max(percent, 0), AppVolumeScale.untouched), isPlaying: false, output: output)
            tap.objects.append(process.objectID)
            tap.isPlaying = tap.isPlaying || process.isPlaying
            taps[process.bundleID] = tap
        }
        for key in taps.keys { taps[key]?.objects.sort() }
        return taps
    }

    /// The processes whose starting and stopping has to be heard about: all of them
    /// while the list is on screen, otherwise only those of an app taken over.
    public static func watched(volumes: [String: Int], routes: [String: UInt32] = [:],
                               processes: [AudioProcess], listing: Bool) -> Set<UInt32> {
        Set(processes.lazy.filter {
            listing || routes[$0.bundleID] != nil || (volumes[$0.bundleID] ?? 100) < AppVolumeScale.untouched
        }.map(\.objectID))
    }

    /// The apps the list shows, by bundle identifier, with whether each is playing:
    /// what plays now, what has been changed even if it is silent or closed, and
    /// what was in the list a moment ago (`kept`), so a row does not leave from
    /// under the pointer when a song ends.
    public static func rows(volumes: [String: Int], sentElsewhere: some Sequence<String> = [],
                            processes: [AudioProcess], kept: Set<String>) -> [String: Bool] {
        var rows: [String: Bool] = [:]
        for bundleID in kept { rows[bundleID] = false }
        for bundleID in sentElsewhere { rows[bundleID] = false }
        for (bundleID, percent) in volumes where percent < AppVolumeScale.untouched { rows[bundleID] = false }
        for process in processes where process.isPlaying { rows[process.bundleID] = true }
        return rows
    }
}
