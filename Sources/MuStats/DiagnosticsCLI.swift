import Foundation
import MuStatsKit

/// Command-line entry points used for verification and debugging.
///
/// `muStats --probe` samples the collectors and prints what they produced, so any
/// metric can be checked against `top`, `vm_stat`, `netstat -ib`, `ioreg`, `pmset`
/// and `system_profiler` without launching the UI.
enum DiagnosticsCLI {

    /// Returns true when the process handled a command-line request and should exit.
    static func runIfRequested() -> Bool {
        let arguments = Array(CommandLine.arguments.dropFirst())
        guard let command = arguments.first else { return false }
        if CommandLineTool.run(arguments) { return true }
        // A word that is not a command is a typo, not a request for the app: starting
        // a second copy of the menu bar app from a terminal helps nobody. Flags are
        // left alone, since the system and Xcode pass their own (-NSDocument…, -psn_…).
        if !command.hasPrefix("-") {
            FileHandle.standardError.write(Data("mustats: unknown command '\(command)'. Try 'mustats help'.\n".utf8))
            exit(2)
        }

        switch command {
        case "--probe":
            runProbe(Array(arguments.dropFirst()))
            return true
        case "--render":
            RenderCLI.run(Array(arguments.dropFirst()))
            return true
        case "--sound-check":
            let seconds = arguments.dropFirst().first.flatMap(Double.init) ?? 5
            MainActor.assumeIsolated { runSoundCheck(seconds: seconds) }
            return true
        case "--help", "-h":
            print(usage)
            return true
        default:
            return false
        }
    }

    private static let usage = """
    μStats, macOS system statistics

      muStats                                launch the menu bar app
      muStats --probe [collectors…] [flags]  sample collectors and print results
      muStats --render [surfaces…] [flags]   render UI surfaces to PNG (no screen needed)
      muStats --sound-check [seconds]        list the apps playing sound, then time a silent playback

    Probe collectors:
      \(CollectorID.allCases.map(\.rawValue).joined(separator: ", "))
      (omit to probe everything)

    Probe flags:
      --repeat N      number of samples (default 2; rate metrics need at least 2)
      --interval S    seconds between samples (default 1)
      --verbose       print every sample, not just the last

    Render surfaces:  menuBar, panel, settings   (omit for all)
    Render flags:
      --out DIR       output directory (default ./render)
      --scenario S    nominal | underLoad | charging | degraded | pending  (omit for all)
      --light / --dark   appearance (omit for both)
      --scale N       backing scale, repeatable (omit for 1 and 2)
      --tint C        metric colour as #RRGGBB or r,g,b; the panel stays monochrome
      --menubar M[:S][,M…]  menu bar readouts to draw, as MenuBarMetric names with an optional :style

    Examples:
      muStats --probe cpu --repeat 5 --interval 1 --verbose
      muStats --probe network disk
      muStats --render panel --scenario nominal --dark --scale 2 --out /tmp/shots
    """

    /// The two halves of the per-app volume that need no permission, so they can be
    /// checked on any Mac: the list of apps playing sound, kept for `seconds` the
    /// way the open Tools tab keeps it, and the playback path with no app tapped,
    /// which sends silence to the current output. No setting is read or written.
    @MainActor
    private static func runSoundCheck(seconds: Double) {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("muStats-sound-check-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let controller = AppVolumeController(settings: SettingsStore(directory: scratch))
        controller.start()
        let watcher = Task { @MainActor in await controller.watchApps() }

        func cpuSeconds() -> Double {
            var usage = rusage()
            getrusage(RUSAGE_SELF, &usage)
            return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
                + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
        }
        func describe(_ apps: [AppVolumeController.App]) -> String {
            apps.isEmpty ? "nothing" : apps.map { "\($0.name)\($0.isPlaying ? "" : " (silent)")" }.joined(separator: ", ")
        }
        let began = Date()
        // The first pass, with its lookups of every audio process, is not the cost
        // of keeping the list: that is measured from here.
        RunLoop.main.run(until: began.addingTimeInterval(0.5))
        var shown = controller.apps
        print(String(format: "%5.1f s  playing: %@", 0.0, describe(shown)))
        let before = cpuSeconds()
        while Date().timeIntervalSince(began) < seconds {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            if controller.apps != shown {
                shown = controller.apps
                print(String(format: "%5.1f s  playing: %@", Date().timeIntervalSince(began), describe(shown)))
            }
        }
        let spent = cpuSeconds() - before
        print(String(format: "list kept for %.1f s: %.3f s of CPU, %.2f%% of one core",
                     seconds, spent, spent / max(seconds - 0.5, 0.1) * 100))
        watcher.cancel()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        controller.stop()
        print("playback: " + AppVolumeController.playbackSelfTest(seconds: seconds))
    }

    private static func runProbe(_ arguments: [String]) {
        var collectors = Set<CollectorID>()
        var repeatCount = 2
        var interval: TimeInterval = 1
        var verbose = false

        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            switch argument {
            case "--repeat":
                index += 1
                repeatCount = Int(arguments[safe: index] ?? "") ?? repeatCount
            case "--interval":
                index += 1
                interval = Double(arguments[safe: index] ?? "") ?? interval
            case "--verbose":
                verbose = true
            default:
                if let id = CollectorID(rawValue: argument) {
                    collectors.insert(id)
                } else {
                    FileHandle.standardError.write(
                        Data("unknown collector '\(argument)'. Known: \(CollectorID.allCases.map(\.rawValue).joined(separator: ", "))\n".utf8))
                    exit(2)
                }
            }
            index += 1
        }

        let options = MetricProbe.Options(
            collectors: collectors.isEmpty ? Set(CollectorID.allCases) : collectors,
            repeatCount: repeatCount,
            interval: interval,
            verbose: verbose
        )
        print(MetricProbe.run(options))
    }
}

extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
