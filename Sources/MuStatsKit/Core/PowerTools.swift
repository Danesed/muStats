import Foundation
import IOKit.ps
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
    /// The per-app volume. A tool like the others, on demand like the others, but
    /// with nothing to do with power: it rides here so that everything already
    /// handed the tools, the panel, the Settings window, reaches it too.
    public let sound: AppVolumeController
    /// The brightness and volume of external monitors, asked for while the tool is on screen.
    public let monitors = MonitorControls()
    public let microphone: MicrophoneMute
    public let microphoneLevel: MicrophoneLevel
    /// Which output and which microphone the Mac uses when more than one is connected.
    public let outputOrder: AudioOrder
    public let microphoneOrder: AudioOrder
    /// Who is using the microphone, and the one each app asked for.
    public let appMicrophones: AppMicrophones
    /// The external disks, looked for while the tool is on screen.
    public let disks = DiskEjector()
    /// What the USB-C cables say of themselves, read while its tool is on screen.
    public let cables = USBCables()
    /// Who blocks the shortcuts, asked for while the Tools tab is on screen.
    public let secureInput = SecureInput()
    private let keeper = KeepAwake()
    private let fanClient = FanControlClient()
    private var observationTask: Task<Void, Never>?
    /// One sleep until the keep-awake session's end, replaced whenever the end
    /// changes. Nothing polls: the session ends on this one wake-up.
    private var expiryTask: Task<Void, Never>?
    private var expiryDate: Date?
    /// The process a session waits for, while one does.
    private var exitWatch: ProcessExitWatch?
    private var thermalObserver: NSObjectProtocol?
    /// What the helper was last told about the lid, so a settings echo is not a command.
    private var lidCommanded = false
    /// The battery check while lid-closed mode is held: once a minute, and only then.
    private var lidWatch: Task<Void, Never>?

    /// Whether the awake assertions are really held — which is the setting, honestly
    /// reported: a session the power manager refuses reverts the setting rather than
    /// leaving the slider showing a Mac that will still sleep.
    public private(set) var keepAwakeActive = false

    // MARK: Lid closed

    /// Whether the helper is really holding sleep off with the lid closed: the
    /// switch is the intention, this is what the helper last confirmed.
    public private(set) var lidClosedActive = false
    /// Why lid-closed mode stopped by itself, in words the row can show: low
    /// battery, heat, or a helper that refused. Cleared when it is turned on again.
    public private(set) var lidClosedNotice: String?
    /// Lid-closed mode needs the root helper, on every Mac (fans need Apple silicon
    /// as well, this does not).
    public var lidClosedNeedsHelper: Bool { !fanHelperInstalled || fanHelperOutdated }
    /// The battery level at or under which lid-closed mode ends on battery power.
    public static let lidClosedBatteryFloor = 20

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
    public var fanHelperOutdated: Bool { helperSpeaksOldProtocol || helperDiffersFromBundle }
    /// The helper answered a command of this version with "unknown command", or
    /// reported no fan range: the 0.2.4 or 0.2.5 one.
    private var helperSpeaksOldProtocol = false
    /// The installed binary is not the one inside this app. Catches a helper that
    /// speaks the same protocol but carries a fixed bug, which the protocol cannot.
    private var helperDiffersFromBundle = false
    /// What the helper was last told, so a settings echo doesn't re-command it.
    private var fanCommanded = 0
    /// One status request at a time, and none sooner than a second after the last:
    /// the panel and the Settings pane both watch, and the helper answers either.
    private var statusInFlight = false
    private var lastStatusRequest = ContinuousClock.now.advanced(by: .seconds(-60))

    public init(settings: SettingsStore) {
        self.settings = settings
        self.sound = AppVolumeController(settings: settings)
        self.microphone = MicrophoneMute(settings: settings)
        let given = AppMicrophones(settings: settings)
        self.appMicrophones = given
        self.microphoneLevel = MicrophoneLevel(settings: settings)
        self.outputOrder = AudioOrder(.output, settings: settings)
        self.microphoneOrder = AudioOrder(.input, settings: settings)
        microphoneOrder.isGiven = { [weak given] in given?.isHolding ?? false }
        self.fanHelperInstalled = Self.helperOnDisk()
    }

    private let musicBlocker = MusicBlocker()
    private let balance = BalanceKeeper()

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
            MainActor.assumeIsolated {
                self?.guardTemperature()
                self?.guardLid()
            }
        }
        // A Mac already hot at launch never posts the change: look once now.
        guardTemperature()
        guardLid()
        sound.start()
    }

    public func stop() {
        sound.stop()
        microphoneLevel.stop()
        microphone.stop()
        balance.isOn = false
        musicBlocker.isOn = false
        appMicrophones.stop()
        outputOrder.stop()
        microphoneOrder.stop()
        observationTask?.cancel()
        observationTask = nil
        expiryTask?.cancel()
        expiryTask = nil
        exitWatch?.cancel()
        exitWatch = nil
        if let thermalObserver { NotificationCenter.default.removeObserver(thermalObserver) }
        thermalObserver = nil
        keeper.stop()
        lidWatch?.cancel()
        lidWatch = nil
        // The fan override and the lid hold need no closing action: the helper
        // watches its clients, and this process exiting closes the last of them.
    }

    private func apply() {
        applyKeepAwake()
        applyLid()
        applyFans()
        microphone.apply()
        microphoneLevel.apply()
        appMicrophones.apply()
        outputOrder.apply()
        microphoneOrder.apply()
        musicBlocker.isOn = settings.settings.general.blocksMusic
        balance.isOn = settings.settings.general.centersBalance
    }

    // MARK: Lid closed

    /// Held only while a keep-awake session is on, the switch is on and the helper
    /// is there: a session that ends, by its timer or by hand, gives sleep back too.
    private func applyLid() {
        let general = settings.settings.general
        let wanted = general.keepAwake && general.keepAwakeLidClosed && !lidClosedNeedsHelper
        guard wanted != lidCommanded else { return }
        if wanted {
            if let reason = lidStopReason() {
                stopLid(because: reason)
                return
            }
            lidClosedNotice = nil
        }
        lidCommanded = wanted
        fanClient.setLidHold(wanted) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success:
                if self.lidClosedActive != wanted { self.lidClosedActive = wanted }
            case .failure(let error):
                let words = Self.describe(error)
                if words.contains("unknown command") { self.helperSpeaksOldProtocol = true }
                self.lidCommanded = false
                self.lidClosedActive = false
                if wanted {
                    self.lidClosedNotice = self.fanHelperOutdated
                        ? String(localized: "Update the helper to use this.")
                        : words
                    self.settings.update { $0.general.keepAwakeLidClosed = false }
                }
            }
        }
        lidWatch?.cancel()
        lidWatch = nil
        if wanted {
            lidWatch = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(60))
                    self?.guardLid()
                }
            }
        }
    }

    /// The two reasons lid-closed mode ends by itself: a battery nearly empty with no
    /// charger, and a Mac running hot. In a bag, either one is a Mac that should sleep.
    private func lidStopReason() -> String? {
        let thermal = ProcessInfo.processInfo.thermalState
        if thermal == .serious || thermal == .critical {
            return String(localized: "Lid closed turned off: the Mac got hot.")
        }
        if let battery = Self.batteryOnBattery(), battery <= Self.lidClosedBatteryFloor {
            return String(localized: "Lid closed turned off: the battery is at \(battery)%.")
        }
        return nil
    }

    private func guardLid() {
        guard lidCommanded, let reason = lidStopReason() else { return }
        stopLid(because: reason)
    }

    private func stopLid(because reason: String) {
        lidClosedNotice = reason
        settings.update { $0.general.keepAwakeLidClosed = false }
    }

    /// The battery level while running on battery, nil on a charger or a Mac
    /// without a battery. A charger means there is no floor to reach.
    private static func batteryOnBattery() -> Int? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(blob)?.takeUnretainedValue() as String?,
              type == kIOPSBatteryPowerValue,
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in list {
            guard let info = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any],
                  let current = info[kIOPSCurrentCapacityKey] as? Int,
                  let maximum = info[kIOPSMaxCapacityKey] as? Int, maximum > 0 else { continue }
            return current * 100 / maximum
        }
        return nil
    }

    // MARK: Keep awake

    private func applyKeepAwake() {
        let general = settings.settings.general
        // A session whose end has passed, at launch or while the Mac was asleep, ends
        // here instead of holding the Mac for a moment it no longer wants.
        if case .until(let end) = general.keepAwakeSession, end <= Date() {
            settings.update { $0.general.keepAwakeSession = .off }
            return
        }
        // So does one whose process ended while μStats was not running.
        guard watchProcess(of: general.keepAwakeSession) else {
            settings.update { $0.general.keepAwakeSession = .off }
            return
        }
        let wanted = general.keepAwake
        if wanted, !keeper.isActive {
            if !keeper.start() {
                settings.update { $0.general.keepAwakeSession = .off }
            }
        } else if !wanted, keeper.isActive {
            keeper.stop()
        }
        if keepAwakeActive != keeper.isActive { keepAwakeActive = keeper.isActive }
        scheduleExpiry(wanted ? general.keepAwakeUntil : nil)
    }

    /// Follows the process the session waits for, and none when it waits for none. False
    /// when that process is no longer there.
    private func watchProcess(of session: KeepAwakeSession) -> Bool {
        guard case .whileRunning(let awaited) = session else {
            exitWatch?.cancel()
            exitWatch = nil
            return true
        }
        guard exitWatch?.identity != awaited.identity else { return true }
        exitWatch?.cancel()
        exitWatch = ProcessExitWatch(awaited.identity) { [weak self] in
            guard let self, self.exitWatch?.identity == awaited.identity else { return }
            self.exitWatch?.cancel()
            self.exitWatch = nil
            // Unless the user has chosen something else in the meantime.
            guard self.settings.settings.general.keepAwakeWhile == awaited else { return }
            self.settings.update { $0.general.keepAwakeSession = .off }
        }
        return exitWatch != nil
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
                if words.contains("unknown command") { self.helperSpeaksOldProtocol = true }
                self.fanError = self.fanHelperOutdated
                    ? String(localized: "Update the helper to use this.")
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
        fanError = String(localized: "Back to Auto: the Mac got hot.")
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
                if self.lidCommanded, self.lidClosedActive != status.lidHeld {
                    self.lidClosedActive = status.lidHeld
                }
                // A helper that reports no range is the 0.2.4 one.
                let outdated = status.fans.contains { $0.maxRPM == nil }
                if self.helperSpeaksOldProtocol != outdated { self.helperSpeaksOldProtocol = outdated }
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
            return String(localized: "The helper does not answer. Remove it in Settings > Tools, then set it up again.")
        case .malformedResponse:
            return String(localized: "The helper does not answer. Remove it in Settings > Tools, then set it up again.")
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
        let differs = onDisk && Self.installedHelperDiffers()
        if differs != helperDiffersFromBundle { helperDiffersFromBundle = differs }
    }

    /// Byte for byte against the copy inside the app. Some 150 KB read, and only when
    /// the Tools tab or pane opens or after an install, never on a timer.
    private static func installedHelperDiffers() -> Bool {
        guard let bundled = Bundle.main.path(forResource: "MuStatsFanHelper", ofType: nil) else { return false }
        return !FileManager.default.contentsEqual(atPath: bundled,
                                                  andPath: "/Library/PrivilegedHelperTools/muStatsFanHelper")
    }

    private static func helperOnDisk() -> Bool {
        FileManager.default.fileExists(atPath: "/Library/PrivilegedHelperTools/muStatsFanHelper")
    }

    public func installFanHelper(completion: @escaping @MainActor (InstallOutcome) -> Void) {
        runPrivilegedHelperCommand("--install", missing: String(localized: "This build of μStats has no helper.")) { [weak self] outcome in
            self?.checkFanHelper()
            if case .installed = outcome {
                self?.fanError = nil
                self?.helperSpeaksOldProtocol = false
                self?.checkFanHelper()
                // A switch turned on before the helper existed takes effect now.
                self?.lidCommanded = false
                self?.applyLid()
            }
            completion(outcome)
        }
    }

    /// Removal goes through the bundle copy again — the one in PrivilegedHelperTools
    /// cannot delete itself from underneath its own feet. macOS asks for the
    /// password once more, as it should.
    public func uninstallFanHelper(completion: @escaping @MainActor (InstallOutcome) -> Void) {
        runPrivilegedHelperCommand("--uninstall", missing: String(localized: "This build of μStats has no helper.")) { [weak self] outcome in
            self?.checkFanHelper()
            if case .installed = outcome {
                self?.fanStatus = nil
                self?.fanError = nil
                // Nobody is left to hold the fans: the slider must say so too.
                self?.fanCommanded = 0
                self?.helperSpeaksOldProtocol = false
                self?.checkFanHelper()
                self?.lidCommanded = false
                self?.lidClosedActive = false
                if self?.settings.settings.general.keepAwakeLidClosed == true {
                    self?.settings.update { $0.general.keepAwakeLidClosed = false }
                }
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
