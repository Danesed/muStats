import Foundation
import Observation

/// Owns the on-demand power tools: the keep-awake session and the fan override.
///
/// One object rather than two small ones because the two share their shape: the user
/// states an intention in the settings, this keeps reality in line with it, and the
/// panel reads back what reality actually is. Owned by the app for its whole life —
/// the tools act while the panel is shut, so they cannot live in a view.
@Observable @MainActor
public final class PowerTools {

    private let settings: SettingsStore
    private let keeper = KeepAwake()
    private let fanClient = FanControlClient()
    private var observationTask: Task<Void, Never>?

    /// Whether the awake assertions are really held — which is the setting, honestly
    /// reported: a session the power manager refuses reverts the setting rather than
    /// leaving a full cup drawn over a Mac that will still sleep.
    public private(set) var keepAwakeActive = false

    // MARK: Fans

    /// The helper's last answer, nil until the first successful one. The panel polls
    /// for it while its tab is on screen and never otherwise.
    public private(set) var fanStatus: FanStatus?
    /// The last fan command's failure, in words the row can show. Cleared by the
    /// next command that succeeds.
    public private(set) var fanError: String?
    /// A command is in flight: the first engagement takes seconds while
    /// thermalmonitord yields, and the row needs something to say meanwhile.
    public private(set) var fanBusy = false
    /// What the helper was last told to do, so a settings echo doesn't re-command it.
    private var fanCommandedMax = false

    public init(settings: SettingsStore) {
        self.settings = settings
        self.fanHelperInstalled = Self.helperOnDisk()
    }

    public func start() {
        apply()
        let changes = settings.changes
        observationTask = Task { @MainActor [weak self] in
            for await _ in changes {
                guard let self else { return }
                self.apply()
            }
        }
    }

    public func stop() {
        observationTask?.cancel()
        observationTask = nil
        keeper.stop()
        // The fan override needs no closing action: the helper watches its clients,
        // and this process exiting closes the last of them.
    }

    private func apply() {
        applyKeepAwake()
        applyFans()
    }

    private func applyKeepAwake() {
        let wanted = settings.settings.general.keepAwake
        if wanted, !keeper.isActive {
            if !keeper.start() {
                settings.update { $0.general.keepAwake = false }
            }
        } else if !wanted, keeper.isActive {
            keeper.stop()
        }
        keepAwakeActive = keeper.isActive
    }

    // MARK: Fan control

    private func applyFans() {
        let wanted = settings.settings.general.fansMaximum
        guard wanted != fanCommandedMax else { return }
        fanCommandedMax = wanted
        commandFans(max: wanted)
    }

    private func commandFans(max: Bool) {
        fanBusy = true
        let finish = { [weak self] (result: Result<Void, Error>) in
            guard let self else { return }
            self.fanBusy = false
            switch result {
            case .success:
                self.fanError = nil
                self.refreshFanStatus()
            case .failure(let error):
                self.fanError = Self.describe(error)
                // The intention could not be carried out; don't pretend it was.
                self.fanCommandedMax = !max
                if self.settings.settings.general.fansMaximum == max {
                    self.settings.update { $0.general.fansMaximum = !max }
                }
            }
        }
        if max {
            fanClient.engageMax(completion: finish)
        } else {
            fanClient.releaseAuto(completion: finish)
        }
    }

    /// Ask the helper how things actually stand. Driven by the panel while the Tools
    /// tab is showing, never on a timer of its own: a status poll is three SMC reads
    /// in a root daemon, and nobody should pay for one nobody is reading.
    ///
    /// Without the helper on disk there is nobody to ask, and nothing is sent. A
    /// reply equal to the last one changes nothing: an assignment would redraw the
    /// panel every three seconds for the same numbers.
    public func refreshFanStatus() {
        guard fanHelperInstalled else { return }
        fanClient.status { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let status):
                if self.fanStatus != status { self.fanStatus = status }
                if let error = status.error, self.fanError != error { self.fanError = error }
            case .failure(let error):
                if self.fanStatus != nil { self.fanStatus = nil }
                if self.fanError == nil { self.fanError = Self.describe(error) }
            }
        }
    }

    static func describe(_ error: Error) -> String {
        guard let failure = error as? FanControlClient.Failure else {
            return error.localizedDescription
        }
        switch failure {
        case .unreachable:
            return String(localized: "The fan helper is not answering. Remove it and install it again.")
        case .malformedResponse:
            return String(localized: "The fan helper sent a reply μStats cannot read. Remove it and install it again.")
        }
    }

    // MARK: Helper installation

    public enum InstallOutcome {
        case installed
        case cancelled
        case failed(String)
    }

    /// Whether the helper is on the machine, regardless of whether it is answering:
    /// the difference between offering installation and offering removal.
    /// Stored, not computed: a computed check stats the disk on every redraw of the
    /// panel, and Observation cannot see a file appear. Refreshed after an install or
    /// a removal, and when the Tools tab opens.
    public private(set) var fanHelperInstalled: Bool

    public func checkFanHelper() {
        let onDisk = Self.helperOnDisk()
        if onDisk != fanHelperInstalled { fanHelperInstalled = onDisk }
    }

    private static func helperOnDisk() -> Bool {
        FileManager.default.fileExists(atPath: "/Library/PrivilegedHelperTools/muStatsFanHelper")
    }

    public func installFanHelper(completion: @escaping @MainActor (InstallOutcome) -> Void) {
        runPrivilegedHelperCommand("--install", missing: String(localized: "This build of μStats has no fan helper.")) { [weak self] outcome in
            self?.checkFanHelper()
            if case .installed = outcome { self?.fanError = nil }
            completion(outcome)
        }
    }

    /// Removal goes through the bundle copy again — the one in PrivilegedHelperTools
    /// cannot delete itself from underneath its own feet. macOS asks for the
    /// password once more, as it should.
    public func uninstallFanHelper(completion: @escaping @MainActor (InstallOutcome) -> Void) {
        runPrivilegedHelperCommand("--uninstall", missing: String(localized: "This build of μStats has no fan helper.")) { [weak self] outcome in
            self?.checkFanHelper()
            if case .installed = outcome {
                self?.fanStatus = nil
                self?.fanError = nil
                // Nobody is left to hold the fans: the switch must say so too.
                self?.fanCommandedMax = false
                if self?.settings.settings.general.fansMaximum == true {
                    self?.settings.update { $0.general.fansMaximum = false }
                }
            }
            completion(outcome)
        }
    }

    /// The one privileged step, run when the user asks for it: the helper inside the
    /// bundle installs or removes itself as a LaunchDaemon, with macOS asking for
    /// the password once. Nothing here runs elevated — the osascript line is the
    /// whole of the privilege boundary, and what it runs is the helper's own flag.
    private func runPrivilegedHelperCommand(_ flag: String, missing: String,
                                            completion: @escaping @MainActor (InstallOutcome) -> Void) {
        guard let helper = Bundle.main.path(forResource: "MuStatsFanHelper", ofType: nil) else {
            completion(.failed(missing))
            return
        }
        let shellCommand = "\(Self.shellQuoted(helper)) \(flag)"
        let script = "do shell script \"\(Self.appleScriptQuoted(shellCommand))\" with administrator privileges"
        Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = ["-e", script]
            let pipe = Pipe()
            process.standardError = pipe
            do {
                try process.run()
                process.waitUntilExit()
            } catch {
                Task { @MainActor in completion(.failed(error.localizedDescription)) }
                return
            }
            let err = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            Task { @MainActor in
                if process.terminationStatus == 0 {
                    completion(.installed)
                } else if err.contains("User canceled") || err.contains("(-128)") {
                    completion(.cancelled)
                } else {
                    completion(.failed(err.trimmingCharacters(in: .whitespacesAndNewlines)))
                }
            }
        }
    }

    static func shellQuoted(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func appleScriptQuoted(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }
}
