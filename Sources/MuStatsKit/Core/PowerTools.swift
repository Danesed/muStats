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
    /// One sleep until the keep-awake session's end, replaced whenever the end
    /// changes. Nothing polls: the session ends on this one wake-up.
    private var expiryTask: Task<Void, Never>?
    private var expiryDate: Date?
    private var thermalObserver: NSObjectProtocol?

    /// Whether the awake assertions are really held — which is the setting, honestly
    /// reported: a session the power manager refuses reverts the setting rather than
    /// leaving the slider showing a Mac that will still sleep.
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
    /// The installed helper is the 0.2.4 one, which knows only "max" and "auto": the
    /// slider needs it set up again.
    public private(set) var fanHelperOutdated = false
    /// What the helper was last told, so a settings echo doesn't re-command it.
    private var fanCommanded = 0
    /// One status request at a time, and none sooner than a second after the last:
    /// the panel and the Settings pane both watch, and the helper answers either.
    private var statusInFlight = false
    private var lastStatusRequest = ContinuousClock.now.advanced(by: .seconds(-60))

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
        // A Mac that is running hot gets its fans back. The notification costs
        // nothing until the system's own thermal state changes.
        thermalObserver = NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.guardTemperature() }
        }
        // A Mac already hot at launch never posts the change: look once now.
        guardTemperature()
    }

    public func stop() {
        observationTask?.cancel()
        observationTask = nil
        expiryTask?.cancel()
        expiryTask = nil
        if let thermalObserver { NotificationCenter.default.removeObserver(thermalObserver) }
        thermalObserver = nil
        keeper.stop()
        // The fan override needs no closing action: the helper watches its clients,
        // and this process exiting closes the last of them.
    }

    private func apply() {
        applyKeepAwake()
        applyFans()
    }

    // MARK: Keep awake

    private func applyKeepAwake() {
        let general = settings.settings.general
        // A session whose end has passed, at launch or while the Mac was asleep, ends
        // here instead of holding the Mac for a moment it no longer wants.
        if general.keepAwake, let until = general.keepAwakeUntil, until <= Date() {
            settings.update {
                $0.general.keepAwake = false
                $0.general.keepAwakeUntil = nil
            }
            return
        }
        let wanted = general.keepAwake
        if wanted, !keeper.isActive {
            if !keeper.start() {
                settings.update {
                    $0.general.keepAwake = false
                    $0.general.keepAwakeUntil = nil
                }
            }
        } else if !wanted, keeper.isActive {
            keeper.stop()
        }
        if keepAwakeActive != keeper.isActive { keepAwakeActive = keeper.isActive }
        scheduleExpiry(wanted ? general.keepAwakeUntil : nil)
    }

    private func scheduleExpiry(_ until: Date?) {
        guard until != expiryDate else { return }
        expiryDate = until
        expiryTask?.cancel()
        guard let until else { expiryTask = nil; return }
        expiryTask = Task { @MainActor [weak self] in
            // The continuous clock keeps counting while the Mac sleeps, so a lid
            // closed past the end still ends the session on wake.
            try? await Task.sleep(for: .seconds(max(0, until.timeIntervalSinceNow)))
            guard !Task.isCancelled, let self else { return }
            self.expiryDate = nil
            self.applyKeepAwake()
        }
    }

    // MARK: Fan control

    private func applyFans() {
        let wanted = settings.settings.general.fanPercent
        guard wanted != fanCommanded else { return }
        fanCommanded = wanted
        commandFans(share: wanted)
    }

    private func commandFans(share: Int) {
        fanBusy = true
        fanClient.setShare(share) { [weak self] result in
            guard let self else { return }
            self.fanBusy = false
            switch result {
            case .success:
                self.fanError = nil
                self.refreshFanStatus(force: true)
            case .failure(let error):
                let words = Self.describe(error)
                if words.contains("unknown command") { self.fanHelperOutdated = true }
                self.fanError = self.fanHelperOutdated
                    ? String(localized: "This fan helper is from an older μStats. Update it to use the slider.")
                    : words
                // The intention could not be carried out: the helper has put every fan
                // back to automatic, and the slider says so.
                self.fanCommanded = 0
                if self.settings.settings.general.fanPercent != 0 {
                    self.settings.update { $0.general.fanPercent = 0 }
                }
            }
        }
    }

    /// macOS reports the Mac running hot: a share below the maximum goes back to the
    /// system, which raises the fans as far as the heat asks. The maximum stays, since
    /// it is already all the cooling the fans have.
    private func guardTemperature() {
        let state = ProcessInfo.processInfo.thermalState
        guard state == .serious || state == .critical else { return }
        let share = settings.settings.general.fanPercent
        guard share > 0, share < 100 else { return }
        settings.update { $0.general.fanPercent = 0 }
        fanError = String(localized: "The Mac got hot, so macOS controls the fans again.")
    }

    /// Ask the helper how things actually stand. Driven by the panel while the Tools
    /// tab is showing, never on a timer of its own: a status poll is three SMC reads
    /// in a root daemon, and nobody should pay for one nobody is reading.
    ///
    /// Without the helper on disk there is nobody to ask, and nothing is sent. A
    /// reply equal to the last one changes nothing: an assignment would redraw the
    /// panel every three seconds for the same numbers.
    /// `force` skips the one-second spacing, for the reading right after a command:
    /// the speed the user just chose should show at once, not on the next poll.
    public func refreshFanStatus(force: Bool = false) {
        guard fanHelperInstalled, !statusInFlight,
              force || lastStatusRequest.duration(to: .now) >= .seconds(1) else { return }
        statusInFlight = true
        lastStatusRequest = .now
        fanClient.status { [weak self] result in
            guard let self else { return }
            self.statusInFlight = false
            switch result {
            case .success(let status):
                if self.fanStatus != status { self.fanStatus = status }
                // A helper that reports no range is the 0.2.4 one.
                let outdated = status.fans.contains { $0.maxRPM == nil }
                if self.fanHelperOutdated != outdated { self.fanHelperOutdated = outdated }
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

    /// The fan readings for a view that is on screen: asked for every three seconds
    /// until the calling task is cancelled, which SwiftUI does when the view goes.
    /// Without a helper on disk the loop only waits.
    public func watchFans() async {
        checkFanHelper()
        while !Task.isCancelled {
            refreshFanStatus()
            try? await Task.sleep(for: .seconds(3))
        }
    }

    // MARK: Helper installation

    public enum InstallOutcome {
        case installed
        case cancelled
        case failed(String)

        /// What to show for this outcome: nothing for success or a cancelled password
        /// prompt, the reason for a failure, or `fallback` when it came without one.
        public func failure(_ fallback: String) -> String? {
            guard case .failed(let reason) = self else { return nil }
            return reason.isEmpty ? fallback : reason
        }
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
            if case .installed = outcome {
                self?.fanError = nil
                self?.fanHelperOutdated = false
            }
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
                // Nobody is left to hold the fans: the slider must say so too.
                self?.fanCommanded = 0
                self?.fanHelperOutdated = false
                if self?.settings.settings.general.fanPercent != 0 {
                    self?.settings.update { $0.general.fanPercent = 0 }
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
