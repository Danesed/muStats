import AppKit
import CoreAudio
import Observation

/// The volume of one app at a time, and where it plays, from the Tools tab.
///
/// The settings say what the user asked for, a share below 100% or an output per
/// bundle identifier; this keeps Core Audio in line with it and tells the views what
/// is playing. The whole design is about what does *not* run:
///
/// - With nothing set and the list not on screen there is nothing: no listener,
///   no timer, no read of the process list.
/// - The list of playing apps is kept only while a view is watching it
///   (`watchApps`), on Core Audio's own notifications, and dropped when it closes.
/// - An app's sound is taken over only while its volume is below 100%, or its output
///   is not the one the Mac plays on, and the app has an audio process. Put back, its
///   tap and device are destroyed at once.
/// - Audio runs through μStats only while such an app is really playing, and never
///   for a muted one: see `AppVolumeTap`.
///
/// Owned by `PowerTools`, for its whole life, for the reason the other tools are:
/// it acts while the panel is shut.
@Observable @MainActor
public final class AppVolumeController {

    /// A row of the list.
    public struct App: Identifiable, Equatable, Sendable {
        public var bundleID: String
        public var name: String
        public var isPlaying: Bool
        public var id: String { bundleID }

        public init(bundleID: String, name: String, isPlaying: Bool) {
            self.bundleID = bundleID
            self.name = name
            self.isPlaying = isPlaying
        }
    }

    public enum Permission: Sendable { case granted, undetermined, denied }

    /// Process taps arrived with macOS 14.2 and were not dependable before 14.4.
    public nonisolated static var isSupported: Bool {
        if #available(macOS 14.4, *) { return true }
        return false
    }

    /// What is playing, and what has been changed. Empty unless a view is watching.
    public private(set) var apps: [App] = []
    /// Where an app can play, and which of these the Mac plays on. Empty unless a view
    /// is watching.
    public private(set) var outputs: [AudioOutput] = []
    public private(set) var systemOutput: AudioOutput?
    /// What macOS last said about capturing other apps' sound. Looked at when the
    /// list opens and when a volume is set, not before: asking is a round trip.
    public private(set) var permission: Permission = .granted
    /// The last app whose sound could not be taken over, by name.
    public private(set) var failedApp: String?

    @ObservationIgnored private let settings: SettingsStore
    @ObservationIgnored private var observationTask: Task<Void, Never>?
    /// Views showing the list now: the panel's tool and the Settings pane.
    @ObservationIgnored private var viewers = 0
    /// Rows shown since the list opened. See `AppVolumePlan.rows`.
    @ObservationIgnored private var kept: Set<String> = []
    @ObservationIgnored private var volumes: [String: Int] = [:]
    @ObservationIgnored private var chosen: [String: AudioOutput] = [:]
    /// The outputs connected now, read again when one comes or goes.
    @ObservationIgnored private var connected: [(object: AudioObjectID, output: AudioOutput)]?

    @ObservationIgnored private var listListener: AudioListener?
    @ObservationIgnored private var restartListener: AudioListener?
    @ObservationIgnored private var processListeners: [AudioObjectID: AudioListener] = [:]
    @ObservationIgnored private var deviceListener: AudioListener?
    @ObservationIgnored private var outputsListener: AudioListener?
    @ObservationIgnored private var rateListeners: [AudioObjectID: AudioListener] = [:]
    /// The app each audio process belongs to, empty for none. Working it out asks
    /// the system about the process, so it is done once per process.
    @ObservationIgnored private var owners: [AudioObjectID: String] = [:]
    @ObservationIgnored private var names: [String: String] = [:]

    /// The taps, by bundle identifier. `AppVolumeTap`, which only exists on 14.4.
    @ObservationIgnored private var taps: [String: AnyObject] = [:]
    /// One sleep per tap whose playback is about to be stopped.
    @ObservationIgnored private var parking: [String: Task<Void, Never>] = [:]
    /// Apps whose tap failed, left alone until the user or the process list moves.
    @ObservationIgnored private var failed: Set<String> = []
    @ObservationIgnored private var reconcileQueued = false
    /// Devices that changed their sample rate: what is built on them is built again.
    @ObservationIgnored private var staleOutputs: Set<AudioObjectID> = []

    /// The processes of the taps that are waiting for their app to start playing.
    @ObservationIgnored private var waiting: Set<AudioObjectID> = []
    /// See `watchWaiting`.
    @ObservationIgnored private var waitingPoll: Task<Void, Never>?
    @ObservationIgnored private var listenerProven = false
    @ObservationIgnored private var listenerMissed = false

    public init(settings: SettingsStore) {
        self.settings = settings
    }

    /// Nothing of this exists in Core Audio: no listener, no tap, no pending work.
    /// What the tests hold the "costs nothing when off" promise to.
    /// Sound by app is switched on in the settings.
    public var enabled: Bool { settings.settings.general.soundByAppEnabled }
    private var wasEnabled = false

    var isIdle: Bool {
        listListener == nil && restartListener == nil && processListeners.isEmpty
            && deviceListener == nil && outputsListener == nil && rateListeners.isEmpty && taps.isEmpty
            && parking.isEmpty && waitingPoll == nil && apps.isEmpty && outputs.isEmpty
    }

    // MARK: Lifecycle

    public func start() {
        guard Self.isSupported else { return }
        wasEnabled = enabled
        // What was set in the last run is applied when its app next plays; the
        // permission is asked about only if there is such an app.
        let general = settings.settings.general
        if enabled, !(general.appVolumes.isEmpty && general.appOutputs.isEmpty) { refreshPermission() }
        reconcile()
        let changes = settings.changes
        observationTask = Task { @MainActor [weak self] in
            for await _ in changes {
                guard let self else { return }
                // Every settings change comes through here; only this one matters.
                let general = self.settings.settings.general
                if general.appVolumes != self.volumes || general.appOutputs != self.chosen
                    || self.enabled != self.wasEnabled {
                    self.wasEnabled = self.enabled
                    if self.enabled { self.refreshPermission() }
                    self.reconcile()
                }
            }
        }
    }

    /// Gives every app its sound back. The system would do the same on its own the
    /// moment this process is gone; on a clean quit it is done by hand.
    public func stop() {
        observationTask?.cancel()
        observationTask = nil
        viewers = 0
        standDown()
    }

    // MARK: The list

    /// Keeps `apps` current for a view that is on screen, until the calling task is
    /// cancelled, which SwiftUI does when the view goes. Nothing polls meanwhile:
    /// Core Audio says when a process appears, starts or stops.
    public func watchApps() async {
        guard Self.isSupported, enabled else { return }
        viewers += 1
        refreshPermission()
        reconcile()
        await Self.untilCancelled()
        viewers = max(viewers - 1, 0)
        if viewers == 0 { kept = [] }
        reconcile()
    }

    /// Returns when the calling task is cancelled, with no wake-up in between: a
    /// stream nobody ever feeds ends its loop on cancellation and on nothing else.
    static func untilCancelled() async {
        let never = AsyncStream<Void> { (_: AsyncStream<Void>.Continuation) in }
        for await _ in never {}
    }

    // MARK: Commands

    /// The lever was let go. 100 puts the app back as macOS has it.
    public func setVolume(_ percent: Int, for bundleID: String) {
        guard Self.isSupported, !bundleID.isEmpty else { return }
        failed.remove(bundleID)
        if failedApp != nil { failedApp = nil }
        settings.update { settings in
            if percent >= AppVolumeScale.untouched {
                settings.general.appVolumes[bundleID] = nil
            } else {
                settings.general.appVolumes[bundleID] = max(percent, 0)
            }
        }
        if percent < AppVolumeScale.untouched { askOnce() }
        reconcile()
    }

    /// Sends an app to one output, or with nil back to wherever the Mac plays.
    public func setOutput(_ output: AudioOutput?, for bundleID: String) {
        guard Self.isSupported, !bundleID.isEmpty else { return }
        failed.remove(bundleID)
        if failedApp != nil { failedApp = nil }
        settings.update { $0.general.appOutputs[bundleID] = output }
        if output != nil { askOnce() }
        reconcile()
    }

    /// The first app ever changed is what brings up the system's question.
    private func askOnce() {
        refreshPermission()
        if permission == .undetermined { requestPermission() }
    }

    /// The lever is held over a stop: an app already taken over follows the finger.
    /// An app at 100% waits for the release, since following would mean taking its
    /// sound over for a drag that may end where it began.
    public func previewVolume(_ percent: Int?, for bundleID: String) {
        guard #available(macOS 14.4, *), let tap = taps[bundleID] as? AppVolumeTap else { return }
        let share = percent ?? volumes[bundleID] ?? AppVolumeScale.untouched
        tap.setGain(AppVolumeScale.gain(share))
    }

    public func resetAll() {
        failed.removeAll()
        if failedApp != nil { failedApp = nil }
        settings.update {
            $0.general.appVolumes = [:]
            $0.general.appOutputs = [:]
        }
        reconcile()
    }

    /// Shows the system's question, if it has never been answered.
    public func requestPermission() {
        guard permission == .undetermined else { return }
        let asked = AudioCapturePermission.request { [weak self] granted in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.permission = granted ? .granted : .denied
                self.failed.removeAll()
                self.reconcile()
            }
        }
        // No way to ask: the first tap is the question, and its error the answer.
        if !asked { permission = .granted }
    }

    /// The user may have answered in System Settings since this was last looked at.
    public func recheckPermission() {
        guard Self.isSupported else { return }
        let before = permission
        refreshPermission()
        if permission != before {
            failed.removeAll()
            reconcile()
        }
    }

    private func refreshPermission() {
        let status: Permission
        switch AudioCapturePermission.preflight() {
        case .granted: status = .granted
        case .denied: status = .denied
        case .undetermined: status = .undetermined
        }
        if status != permission { permission = status }
    }

    // MARK: Reconcile

    /// A burst of notifications, one per process as a browser wakes its helpers,
    /// becomes one pass.
    private func scheduleReconcile() {
        guard !reconcileQueued else { return }
        reconcileQueued = true
        Task { @MainActor [weak self] in self?.reconcile() }
    }

    /// Brings listeners, taps and the published list in line with the settings and
    /// with what is on the machine now. Everything that changes goes through here.
    private func reconcile() {
        reconcileQueued = false
        volumes = settings.settings.general.appVolumes
        chosen = settings.settings.general.appOutputs
        // The switch is above everything: off, every tap and listener goes, whatever
        // the tables hold or whoever is looking.
        let listing = enabled && viewers > 0
        let sends = enabled && !chosen.isEmpty && permission == .granted
        guard Self.isSupported, listing || sends || (enabled && !volumes.isEmpty && permission == .granted) else {
            standDown()
            return
        }

        if restartListener == nil {
            // coreaudiod restarted: every object and listener we hold is void.
            restartListener = AudioListener(AudioHAL.system, kAudioHardwarePropertyServiceRestarted) { [weak self] in
                self?.standDown()
                self?.scheduleReconcile()
            }
        }
        let system = AudioHAL.defaultOutputDevice()
        let routes = followOutputs(system: system, sends: sends, listing: listing)
        let armed = permission == .granted && !(volumes.isEmpty && routes.isEmpty)
        // An app is to play somewhere that is not plugged in: only that is waited for.
        guard armed || listing else {
            leaveApps()
            return
        }

        if listListener == nil {
            listListener = AudioListener(AudioHAL.system, kAudioHardwarePropertyProcessObjectList) { [weak self] in
                // A process came or went: an app that failed gets another try.
                self?.failed.removeAll()
                self?.scheduleReconcile()
            }
        }

        let quieter = armed ? volumes : [:]
        let processes = snapshot(all: listing) { quieter[$0] != nil || routes[$0] != nil }
        let watched = AppVolumePlan.watched(volumes: quieter, routes: routes, processes: processes, listing: listing)
        for object in Array(processListeners.keys) where !watched.contains(object) {
            processListeners[object] = nil
        }
        for object in watched where processListeners[object] == nil {
            // Core Audio announces this property when a process starts or stops
            // its audio; it does not announce IsRunningOutput, which is only read.
            processListeners[object] = AudioListener(object, kAudioProcessPropertyIsRunning) { [weak self] in
                self?.heard(object)
            }
        }

        if #available(macOS 14.4, *) {
            apply(armed ? AppVolumePlan.taps(volumes: volumes, routes: routes, processes: processes) : [:],
                  system: system)
        }

        if listing {
            let rows = AppVolumePlan.rows(volumes: volumes, sentElsewhere: chosen.keys, processes: processes, kept: kept)
            kept.formUnion(rows.keys)
            let list = rows.map { App(bundleID: $0.key, name: name(of: $0.key), isPlaying: $0.value) }
                .sorted {
                    let order = $0.name.localizedCaseInsensitiveCompare($1.name)
                    return order == .orderedSame ? $0.bundleID < $1.bundleID : order == .orderedAscending
                }
            if list != apps { apps = list }
        } else if !apps.isEmpty {
            apps = []
        }
    }

    /// Follows the outputs while an app is sent to one or the list is on screen, and says
    /// which apps have to be played somewhere else now.
    private func followOutputs(system: AudioObjectID?, sends: Bool, listing: Bool) -> [String: AudioObjectID] {
        guard sends || listing else {
            leaveOutputs()
            return [:]
        }
        if outputsListener == nil {
            outputsListener = AudioListener(AudioHAL.system, kAudioHardwarePropertyDevices) { [weak self] in
                // The devices we make for the taps come and go through here too. Answering
                // those would try a tap that fails again and again.
                let now = AudioOutputs.list()
                guard let self, !now.elementsEqual(self.connected ?? [], by: ==) else { return }
                self.connected = now
                self.failed.removeAll()
                self.scheduleReconcile()
            }
        }
        followSystemOutput()
        let now = connected ?? AudioOutputs.list()
        connected = now
        let list = listing ? now.map(\.output) : []
        if list != outputs { outputs = list }
        let current = listing ? now.first { $0.object == system }?.output : nil
        if current != systemOutput { systemOutput = current }
        guard sends else { return [:] }
        let objects = Dictionary(now.map { ($0.output.uid, $0.object) }, uniquingKeysWith: { first, _ in first })
        return AppVolumePlan.routes(chosen: chosen, connected: objects, system: system)
    }

    private func leaveOutputs() {
        outputsListener = nil
        connected = nil
        if !outputs.isEmpty { outputs = [] }
        if systemOutput != nil { systemOutput = nil }
    }

    /// Headphones plugged in: what follows the Mac's output moves with it.
    private func followSystemOutput() {
        guard deviceListener == nil else { return }
        deviceListener = AudioListener(AudioHAL.system, kAudioHardwarePropertyDefaultOutputDevice) { [weak self] in
            self?.scheduleReconcile()
        }
    }

    /// Back to nothing: no listener, no tap, no list.
    private func standDown() {
        leaveApps()
        leaveOutputs()
        deviceListener = nil
        restartListener = nil
    }

    /// Every app has its own sound back, and none is listened to.
    private func leaveApps() {
        reconcileQueued = false
        listListener = nil
        processListeners.removeAll()
        rateListeners.removeAll()
        staleOutputs.removeAll()
        owners.removeAll()
        waiting.removeAll()
        waitingPoll?.cancel()
        waitingPoll = nil
        for task in parking.values { task.cancel() }
        parking.removeAll()
        if #available(macOS 14.4, *) {
            for tap in taps.values { (tap as? AppVolumeTap)?.destroy() }
        }
        taps.removeAll()
        if !apps.isEmpty { apps = [] }
    }

    // MARK: Taps

    @available(macOS 14.4, *)
    private func apply(_ plan: [String: AppVolumePlan.Tap], system: AudioObjectID?) {
        for bundleID in Array(taps.keys) where plan[bundleID] == nil { release(bundleID) }

        let stale = staleOutputs
        staleOutputs.removeAll()
        var stillWaiting: Set<AudioObjectID> = []

        for (bundleID, wanted) in plan where !failed.contains(bundleID) {
            do {
                var tap = taps[bundleID] as? AppVolumeTap
                if let existing = tap, existing.processes != wanted.objects {
                    // Told in place when Core Audio allows it, rebuilt when not.
                    if (try? existing.update(processes: wanted.objects)) == nil {
                        release(bundleID)
                        tap = nil
                    }
                }
                if tap == nil {
                    let created = try AppVolumeTap(processes: wanted.objects)
                    taps[bundleID] = created
                    tap = created
                }
                guard let tap else { continue }
                tap.setGain(AppVolumeScale.gain(wanted.percent))
                if stale.contains(tap.outputDevice) { tap.dropOutput() }

                if wanted.renders {
                    parking.removeValue(forKey: bundleID)?.cancel()
                    // No output device at all: the app stays quiet with it.
                    if let output = wanted.output ?? system, !tap.isRunning || tap.outputDevice != output {
                        try tap.start(output: output)
                    }
                } else if wanted.percent == 0 {
                    // Muted needs no device: one that is playing fades out first,
                    // one left over from when the app had a volume goes now.
                    if tap.isRunning {
                        if parking[bundleID] == nil { park(bundleID) }
                    } else {
                        tap.dropOutput()
                    }
                } else {
                    if tap.isRunning, parking[bundleID] == nil { park(bundleID) }
                    stillWaiting.formUnion(wanted.objects)
                }
            } catch {
                release(bundleID)
                failed.insert(bundleID)
                if let failure = error as? AppVolumeTap.Failure, failure.isPermission {
                    permission = .denied
                } else {
                    failedApp = name(of: bundleID)
                }
            }
        }

        waiting = stillWaiting
        watchWaiting()
        watchOutput()
        // A tap was refused for want of the permission: the ones made before it in
        // this pass go too, on the next.
        if permission != .granted, !taps.isEmpty { scheduleReconcile() }
    }

    @available(macOS 14.4, *)
    private func release(_ bundleID: String) {
        parking.removeValue(forKey: bundleID)?.cancel()
        (taps.removeValue(forKey: bundleID) as? AppVolumeTap)?.destroy()
    }

    /// The app stopped playing, or was muted: its playback through μStats stops a
    /// moment later. Not at once, so the fade to silence is heard out and a gap
    /// between two songs does not stop and start the device.
    @available(macOS 14.4, *)
    private func park(_ bundleID: String) {
        let muted = volumes[bundleID] == 0
        parking[bundleID] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: muted ? .milliseconds(250) : .seconds(3))
            guard !Task.isCancelled, let self else { return }
            self.parking[bundleID] = nil
            guard let tap = self.taps[bundleID] as? AppVolumeTap else { return }
            // A muted app needs no device at all; a silent one keeps its own, so
            // its next sound starts without the wait of building one. Asked again
            // here: the lever may have moved while this slept.
            if self.volumes[bundleID] == 0 { tap.dropOutput() } else { tap.stop() }
            self.watchOutput()
        }
    }

    /// One of the processes we listen to started or stopped its audio.
    private func heard(_ object: AudioObjectID) {
        if waiting.contains(object), !listenerMissed, AudioHAL.isPlaying(object) { listenerProven = true }
        scheduleReconcile()
    }

    /// A net under the one thing here that could not be tried on a real tap before
    /// release: an app whose tap is waiting for it to play is silent until μStats
    /// hears it start, and what tells us is a Core Audio notification. Until that
    /// notification has woken a waiting tap once in this run, the waiting processes
    /// are also asked every two seconds. The first time it does, this ends for
    /// good; if the poll ever gets there first, it stays and quickens instead.
    private func watchWaiting() {
        guard !waiting.isEmpty, !listenerProven else {
            waitingPoll?.cancel()
            waitingPoll = nil
            return
        }
        guard waitingPoll == nil else { return }
        waitingPoll = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                let missed = self?.listenerMissed ?? false
                try? await Task.sleep(for: missed ? .milliseconds(500) : .seconds(2))
                guard !Task.isCancelled, let self else { return }
                if self.listenerProven || self.waiting.isEmpty { break }
                if self.waiting.contains(where: AudioHAL.isPlaying) {
                    self.listenerMissed = true
                    self.reconcile()
                }
            }
            self?.waitingPoll = nil
        }
    }

    /// A device changing its sample rate has what is built on it built again, and only
    /// that. The change of output is listened for while there is a tap, the sample rate
    /// while there is a device of ours built on it.
    private func watchOutput() {
        if !taps.isEmpty {
            followSystemOutput()
        } else if outputsListener == nil {
            deviceListener = nil
        }
        var used: Set<AudioObjectID> = []
        if #available(macOS 14.4, *) {
            used = Set(taps.values.compactMap { ($0 as? AppVolumeTap)?.outputDevice })
            used.remove(AudioHAL.unknown)
        }
        for device in Array(rateListeners.keys) where !used.contains(device) { rateListeners[device] = nil }
        for device in used where rateListeners[device] == nil {
            rateListeners[device] = AudioListener(device, kAudioDevicePropertyNominalSampleRate) { [weak self] in
                self?.staleOutputs.insert(device)
                self?.scheduleReconcile()
            }
        }
    }

    // MARK: Processes

    /// The audio processes that matter now, each under its app.
    /// - Parameter all: every app's, for the list; otherwise only those of an app that
    ///   `matters`, which spares the read of whether each of the others plays.
    private func snapshot(all: Bool, matters: (String) -> Bool) -> [AudioProcess] {
        let objects = AudioHAL.objects(AudioHAL.system, kAudioHardwarePropertyProcessObjectList)
        let alive = Set(objects)
        owners = owners.filter { alive.contains($0.key) }
        return objects.compactMap { object in
            let bundleID: String
            if let known = owners[object] {
                bundleID = known
            } else {
                bundleID = Self.owner(of: object) ?? ""
                owners[object] = bundleID
            }
            guard !bundleID.isEmpty, all || matters(bundleID) else { return nil }
            return AudioProcess(objectID: object, bundleID: bundleID, isPlaying: AudioHAL.isPlaying(object))
        }
    }

    /// The app a process plays for. A browser's sound comes out of a helper, a web
    /// view's out of a system service: the user knows neither, so each is traced to
    /// the app responsible for it, the way macOS does for its own privacy prompts.
    static func owner(of object: AudioObjectID) -> String? {
        guard let pid = AudioHAL.value(object, kAudioProcessPropertyPID, initial: pid_t(-1)), pid > 0,
              pid != getpid() else { return nil }
        let app = ProcessName.responsible(for: pid).flatMap(NSRunningApplication.init(processIdentifier:))
            ?? NSRunningApplication(processIdentifier: pid)
        guard let bundleID = app?.bundleIdentifier, bundleID != Bundle.main.bundleIdentifier else { return nil }
        return bundleID
    }

    /// The app's name as the Dock shows it, also for one that is not running now.
    private func name(of bundleID: String) -> String {
        if let known = names[bundleID] { return known }
        let resolved = Self.appName(of: bundleID)
        names[bundleID] = resolved
        return resolved
    }

    static func appName(of bundleID: String) -> String {
        var name = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.localizedName
        if name == nil, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            name = FileManager.default.displayName(atPath: url.path)
            if name?.hasSuffix(".app") == true { name = name.map { String($0.dropLast(4)) } }
        }
        return name ?? bundleID
    }
}

// MARK: - Diagnostics

extension AppVolumeController {
    /// Builds the playback half of a tap with no tap in it, an aggregate device on
    /// each output and the render callback, and runs it for `seconds`: silence goes
    /// out, nothing is captured, no permission is involved. Returns how many times the
    /// callback ran and what the process spent on it.
    public static func playbackSelfTest(seconds: Double) -> String {
        guard #available(macOS 14.4, *) else { return "needs macOS 14.4" }
        let outputs = AudioOutputs.list()
        guard !outputs.isEmpty else { return "no output device" }
        return outputs.map { "\($0.output.name) (\($0.output.kind)): \(play(on: $0.object, seconds: seconds))" }
            .joined(separator: "\n")
    }

    @available(macOS 14.4, *)
    private static func play(on device: AudioObjectID, seconds: Double) -> String {
        do {
            let tap = try AppVolumeTap(processes: [])
            tap.setGain(AppVolumeScale.gain(50))
            var before = rusage(), after = rusage()
            getrusage(RUSAGE_SELF, &before)
            try tap.start(output: device)
            Thread.sleep(forTimeInterval: seconds)
            let callbacks = tap.callbackCount
            getrusage(RUSAGE_SELF, &after)
            tap.destroy()
            func cpu(_ usage: rusage) -> Double {
                Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
                    + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
            }
            let spent = cpu(after) - cpu(before)
            return String(format: "%llu callbacks in %.1f s (%.0f per second), %.3f s of CPU, %.2f%% of one core",
                          callbacks, seconds, Double(callbacks) / seconds, spent, spent / seconds * 100)
        } catch let failure as AppVolumeTap.Failure {
            return "failed to \(failure.step): OSStatus \(failure.status)"
        } catch {
            return "failed: \(error)"
        }
    }
}
