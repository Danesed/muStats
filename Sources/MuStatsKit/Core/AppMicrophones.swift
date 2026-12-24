import CoreAudio
import Foundation
import Observation

/// A microphone the user picked for an app. Its name is kept for when it is unplugged.
public struct ChosenMicrophone: Sendable, Codable, Equatable, Hashable {
    public var uid: String
    public var name: String

    public init(uid: String, name: String) {
        self.uid = uid
        self.name = name
    }
}

/// Which apps are using a microphone, and a microphone for each.
///
/// macOS has no way to give another app a microphone: an app takes the Mac's, or one it was
/// told to use in its own settings. So while an app with a choice records, the Mac's
/// microphone is moved to that choice, and put back when it stops. An app that does not
/// follow the Mac is not moved by this, and `App.ignoresChoice` says so.
///
/// With no choice made and nobody looking, nothing runs. With one, Core Audio says when a
/// microphone opens; the apps are looked at only from then until it closes.
@Observable @MainActor
public final class AppMicrophones {
    public struct App: Identifiable, Equatable, Sendable {
        public var bundleID: String
        public var name: String
        public var isRecording: Bool
        /// It records from something else than the microphone chosen for it.
        public var ignoresChoice: Bool
        public var id: String { bundleID }

        public init(bundleID: String, name: String, isRecording: Bool, ignoresChoice: Bool = false) {
            self.bundleID = bundleID
            self.name = name
            self.isRecording = isRecording
            self.ignoresChoice = ignoresChoice
        }
    }

    /// The machine, replaceable so the rest can be tested without recording anybody.
    struct Wires {
        var devices: () -> [Microphone]
        /// The apps recording now, with the devices each records from.
        var recording: () -> [String: Set<String>]
        var choose: (String) -> Void
        var name: (String) -> String
        /// Calls back when a microphone or an app that records comes, goes or changes.
        /// What it returns keeps the watch alive.
        var watch: (_ change: @escaping @MainActor () -> Void) -> AnyObject?
        /// An app that is handed another microphone stops for a moment and starts again.
        /// Only one silent for longer than this has finished.
        var grace: Duration
    }

    /// The apps recording now and the ones with a choice. Empty unless a view is watching.
    public private(set) var apps: [App] = []
    /// What there is to choose from. Empty unless a view is watching.
    public private(set) var microphones: [Microphone] = []

    @ObservationIgnored private let settings: SettingsStore
    @ObservationIgnored private let wires: Wires
    @ObservationIgnored private var watch: AnyObject?
    @ObservationIgnored private var viewers = 0
    @ObservationIgnored private var choices: [String: ChosenMicrophone] = [:]
    @ObservationIgnored private var names: [String: String] = [:]

    private struct Hold: Equatable {
        var app: String
        var uid: String
    }
    /// The app whose choice the Mac's microphone follows now.
    @ObservationIgnored private var hold: Hold?
    /// The Mac's microphone before that.
    @ObservationIgnored private var before: String?
    @ObservationIgnored private var release: Task<Void, Never>?

    public convenience init(settings: SettingsStore) { self.init(settings: settings, wires: .live) }

    init(settings: SettingsStore, wires: Wires) {
        self.settings = settings
        self.wires = wires
    }

    var isHolding: Bool { hold != nil }
    var isIdle: Bool { watch == nil && hold == nil && release == nil }

    public func choose(_ microphone: ChosenMicrophone?, for bundleID: String) {
        guard !bundleID.isEmpty else { return }
        settings.update { $0.general.appMicrophones[bundleID] = microphone }
        apply()
    }

    /// Makes a microphone the Mac's own, by hand.
    public func use(_ uid: String) { wires.choose(uid) }

    /// Asked for by every settings change, so it does nothing when there is nothing to do.
    func apply() {
        guard settings.settings.general.appMicrophones != choices else { return }
        follow()
    }

    /// Keeps `apps` current for a view on screen, until the calling task is cancelled.
    public func watchApps() async {
        viewers += 1
        follow()
        await AppVolumeController.untilCancelled()
        viewers -= 1
        follow()
    }

    /// Quitting gives the Mac its microphone back at once.
    func stop() {
        letGo()
        watch = nil
        viewers = 0
    }

    private func follow() {
        choices = settings.settings.general.appMicrophones
        guard AppVolumeController.isSupported, viewers > 0 || !choices.isEmpty else {
            letGo()
            watch = nil
            if !apps.isEmpty { apps = [] }
            if !microphones.isEmpty { microphones = [] }
            return
        }
        if watch == nil { watch = wires.watch { [weak self] in self?.look() } }
        look()
    }

    private func look() {
        let devices = wires.devices()
        let recording = wires.recording()
        steer(devices, recording)
        publish(devices, recording)
    }

    private func steer(_ devices: [Microphone], _ recording: [String: Set<String>]) {
        func wanted(by app: String) -> Hold? {
            guard recording[app] != nil, let choice = choices[app],
                  devices.contains(where: { $0.uid == choice.uid }) else { return nil }
            return Hold(app: app, uid: choice.uid)
        }
        // The first to record keeps the microphone: a second app does not move a call.
        let next = hold.flatMap { wanted(by: $0.app) }
            ?? recording.keys.sorted().lazy.compactMap(wanted).first
        guard let next else {
            guard let hold else { return }
            // Its choice was taken away or unplugged: nothing to wait for.
            guard choices[hold.app]?.uid == hold.uid, devices.contains(where: { $0.uid == hold.uid }) else {
                return letGo()
            }
            guard release == nil else { return }
            release = Task { [weak self, grace = wires.grace] in
                try? await Task.sleep(for: grace)
                if !Task.isCancelled { self?.letGo() }
            }
            return
        }
        release?.cancel()
        release = nil
        // Moved once, not held in place: a microphone the user picks meanwhile stays.
        guard next != hold else { return }
        let current = devices.first(where: \.isDefault)?.uid
        if hold == nil { before = current }
        hold = next
        if current != next.uid { wires.choose(next.uid) }
    }

    private func letGo() {
        release?.cancel()
        release = nil
        guard let hold else { return }
        self.hold = nil
        let devices = wires.devices()
        let current = devices.first(where: \.isDefault)?.uid
        if let before, before != hold.uid, current == hold.uid, devices.contains(where: { $0.uid == before }) {
            wires.choose(before)
        }
        before = nil
    }

    private func publish(_ devices: [Microphone], _ recording: [String: Set<String>]) {
        guard viewers > 0 else {
            if !apps.isEmpty { apps = [] }
            if !microphones.isEmpty { microphones = [] }
            return
        }
        let now = Set(recording.keys).union(choices.keys).map { id -> App in
            let name = names[id] ?? wires.name(id)
            names[id] = name
            let uses = recording[id]
            // Only the app the Mac follows can be told apart from one waiting its turn.
            let ignores = hold?.app == id && uses.map { !$0.isEmpty && !$0.contains(hold?.uid ?? "") } ?? false
            return App(bundleID: id, name: name, isRecording: uses != nil, ignoresChoice: ignores)
        }.sorted {
            $0.isRecording != $1.isRecording ? $0.isRecording
                : $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        if now != apps { apps = now }
        if devices != microphones { microphones = devices }
    }
}

extension AppMicrophones.Wires {
    @MainActor static let live = AppMicrophones.Wires(
        devices: Microphones.list,
        recording: RecordingWatch.recording,
        choose: Microphones.choose,
        name: AppVolumeController.appName,
        watch: RecordingWatch.init,
        grace: .seconds(3))
}

/// Says when what records changes. While every microphone is closed it listens to the
/// microphones alone; the processes, a few dozen, are listened to only while one is open.
@MainActor
private final class RecordingWatch {
    private let change: @MainActor () -> Void
    private var machine: [AudioListener] = []
    private var microphones: [AudioObjectID: AudioListener] = [:]
    private var list: AudioListener?
    private var processes: [AudioObjectID: [AudioListener]] = [:]
    private var isQueued = false

    init(change: @escaping @MainActor () -> Void) {
        self.change = change
        machine = [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultInputDevice].compactMap {
            AudioListener(AudioHAL.system, $0) { [weak self] in self?.heard() }
        }
        arrange()
    }

    /// One app starting is several notifications; they become one look.
    private func heard() {
        guard !isQueued else { return }
        isQueued = true
        Task { [weak self] in
            guard let self else { return }
            isQueued = false
            arrange()
            change()
        }
    }

    private func arrange() {
        let inputs = Microphones.all()
        microphones = microphones.filter { inputs.contains($0.key) }
        for id in inputs where microphones[id] == nil {
            microphones[id] = AudioListener(id, kAudioDevicePropertyDeviceIsRunningSomewhere) { [weak self] in self?.heard() }
        }
        guard Self.isOpen(inputs) else {
            list = nil
            processes = [:]
            return
        }
        if list == nil {
            list = AudioListener(AudioHAL.system, kAudioHardwarePropertyProcessObjectList) { [weak self] in self?.heard() }
        }
        let alive = AudioHAL.objects(AudioHAL.system, kAudioHardwarePropertyProcessObjectList)
        processes = processes.filter { alive.contains($0.key) }
        for id in alive where processes[id] == nil {
            let listeners = [
                AudioListener(id, kAudioProcessPropertyIsRunning) { [weak self] in self?.heard() },
                AudioListener(id, kAudioProcessPropertyDevices, scope: kAudioObjectPropertyScopeInput) { [weak self] in self?.heard() },
            ]
            processes[id] = listeners.compactMap { $0 }
        }
    }

    private static func isOpen(_ inputs: [AudioObjectID]) -> Bool {
        inputs.contains { (AudioHAL.value($0, kAudioDevicePropertyDeviceIsRunningSomewhere, initial: UInt32(0)) ?? 0) != 0 }
    }

    static func recording() -> [String: Set<String>] {
        guard isOpen(Microphones.all()) else { return [:] }
        var found: [String: Set<String>] = [:]
        for id in AudioHAL.objects(AudioHAL.system, kAudioHardwarePropertyProcessObjectList) {
            guard (AudioHAL.value(id, kAudioProcessPropertyIsRunningInput, initial: UInt32(0)) ?? 0) != 0,
                  let app = AppVolumeController.owner(of: id) else { continue }
            let devices = AudioHAL.objects(id, kAudioProcessPropertyDevices, scope: kAudioObjectPropertyScopeInput)
                .compactMap { AudioHAL.string($0, kAudioDevicePropertyDeviceUID) }
            found[app, default: []].formUnion(devices)
        }
        return found
    }
}
