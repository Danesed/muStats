import CoreAudio
import Foundation
import MuStatsAudioTap

// MARK: - Core Audio properties

/// The handful of Core Audio property reads the per-app volume needs, typed once.
/// Every one of them is a synchronous round trip to coreaudiod: cheap, but never
/// to be called on a timer.
enum AudioHAL {
    static let system = AudioObjectID(kAudioObjectSystemObject)
    static let unknown = AudioObjectID(kAudioObjectUnknown)

    static func address(_ selector: AudioObjectPropertySelector,
                        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain)
        -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    /// A fixed-size property. `initial` gives the type and the bytes to overwrite.
    static func value<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                         scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                         element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain,
                         initial: T) -> T? {
        var address = address(selector, scope: scope, element: element)
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0)
        }
        return status == noErr ? value : nil
    }

    static func objects(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [AudioObjectID] {
        var address = address(selector, scope: scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        let status = ids.withUnsafeMutableBytes {
            AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0.baseAddress!)
        }
        guard status == noErr else { return [] }
        return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0)
        }
        guard status == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    static func defaultOutputDevice() -> AudioObjectID? {
        guard let device = value(system, kAudioHardwarePropertyDefaultOutputDevice, initial: unknown),
              device != unknown else { return nil }
        return device
    }

    static func isPlaying(_ process: AudioObjectID) -> Bool {
        (value(process, kAudioProcessPropertyIsRunningOutput, initial: UInt32(0)) ?? 0) != 0
    }
}

/// One Core Audio property listener, removed when this object goes. The handler
/// runs on the main queue, which is where everything that owns one of these lives.
final class AudioListener {
    private let object: AudioObjectID
    private var address: AudioObjectPropertyAddress
    private let block: AudioObjectPropertyListenerBlock

    init?(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
          scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
          element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain,
          handler: @escaping @MainActor () -> Void) {
        self.object = object
        self.address = AudioHAL.address(selector, scope: scope, element: element)
        self.block = { _, _ in MainActor.assumeIsolated { handler() } }
        guard AudioObjectAddPropertyListenerBlock(object, &address, DispatchQueue.main, block) == noErr else {
            return nil
        }
    }

    deinit {
        // A process that has exited took its object with it, and removing a
        // listener from an object that is gone is an error worth nothing.
        AudioObjectRemovePropertyListenerBlock(object, &address, DispatchQueue.main, block)
    }
}

// MARK: - Tap

/// One app's sound, taken over: a process tap that silences the app's own output,
/// and, while the app plays, a private aggregate device that plays the tapped sound
/// back to the output device with the app's gain.
///
/// The tap is created muted, not "muted when tapped". That is what makes the rest
/// cheap: an app that is not playing, or is set to Mute, needs nothing running
/// here at all, the tap object alone keeps it quiet. And when the app starts
/// playing its first samples wait for our playback instead of escaping at full
/// volume. The price is that the app is silent if μStats hangs with a tap up; if
/// μStats quits or crashes, coreaudiod destroys the tap and the device with the
/// process and the app sounds as it always did.
///
/// Main thread only. The one thing shared with the audio thread is the gain, an
/// atomic inside `MuTapRender`.
@available(macOS 14.4, *)
final class AppVolumeTap {

    struct Failure: Error {
        let status: OSStatus
        let step: String
        /// Core Audio's status for a capture the user has not allowed.
        var isPermission: Bool { status == kAudioDevicePermissionsError }
    }

    private(set) var processes: [AudioObjectID]
    private let description: CATapDescription?
    private var tapID = AudioHAL.unknown
    private var aggregateID = AudioHAL.unknown
    private var procID: AudioDeviceIOProcID?
    private let render: OpaquePointer
    /// The device the aggregate plays to, while there is an aggregate.
    private(set) var outputDevice = AudioHAL.unknown
    /// Audio is running through μStats for this app.
    private(set) var isRunning = false

    /// - Parameter processes: Core Audio's objects for the app's audio processes.
    ///   Empty builds the playback half alone, with no tap: the diagnostics use
    ///   that to exercise the device and the callback without capturing anything.
    init(processes: [AudioObjectID]) throws {
        guard let render = MuTapRenderCreate() else {
            throw Failure(status: kAudioHardwareUnspecifiedError, step: "allocate")
        }
        self.render = render
        self.processes = processes
        guard !processes.isEmpty else {
            description = nil
            return
        }
        let description = CATapDescription(stereoMixdownOfProcesses: processes)
        description.uuid = UUID()
        description.name = "μStats volume"
        description.isPrivate = true
        description.muteBehavior = .muted
        self.description = description
        var tap = AudioHAL.unknown
        let status = AudioHardwareCreateProcessTap(description, &tap)
        guard status == noErr else {
            MuTapRenderDestroy(render)
            throw Failure(status: status, step: "create tap")
        }
        tapID = tap
    }

    deinit {
        destroy()
        MuTapRenderDestroy(render)
    }

    var callbackCount: UInt64 { MuTapRenderCallbackCount(render) }

    func setGain(_ gain: Float) { MuTapRenderSetGain(render, gain) }

    /// A browser opens and closes audio helpers as tabs come and go: the tap is
    /// told its new set of processes, in place.
    func update(processes: [AudioObjectID]) throws {
        guard let description, tapID != AudioHAL.unknown else { return }
        let previous = description.processes
        description.processes = processes
        var address = AudioHAL.address(kAudioTapPropertyDescription)
        var reference = description
        let status = withUnsafePointer(to: &reference) {
            AudioObjectSetPropertyData(tapID, &address, 0, nil,
                                       UInt32(MemoryLayout<CATapDescription>.size), $0)
        }
        guard status == noErr else {
            description.processes = previous
            throw Failure(status: status, step: "update tap")
        }
        self.processes = processes
    }

    /// Plays the tapped sound to `device`, building the aggregate if there is none
    /// or it was built for another device. Fades in from silence.
    func start(output device: AudioObjectID) throws {
        if aggregateID != AudioHAL.unknown, device != outputDevice { dropOutput() }
        if aggregateID == AudioHAL.unknown { try buildAggregate(output: device) }
        guard !isRunning else { return }
        let rate = AudioHAL.value(aggregateID, kAudioDevicePropertyNominalSampleRate, initial: Float64(0)) ?? 0
        // The channels the device itself calls left and right, which on an
        // interface with many outputs are not always the first two. Counted from 1.
        let stereo = AudioHAL.value(device, kAudioDevicePropertyPreferredChannelsForStereo,
                                    scope: kAudioObjectPropertyScopeOutput,
                                    initial: (UInt32(1), UInt32(2))) ?? (1, 2)
        MuTapRenderPrepare(render, rate, max(stereo.0, 1) - 1, max(stereo.1, 1) - 1, 0)
        let status = AudioDeviceStart(aggregateID, procID)
        guard status == noErr else { throw Failure(status: status, step: "start device") }
        isRunning = true
    }

    /// Stops the playback and keeps the device, so the next start is quick. The
    /// app stays silent meanwhile: the tap is still there.
    func stop() {
        guard isRunning else { return }
        AudioDeviceStop(aggregateID, procID)
        isRunning = false
    }

    /// Stops the playback and destroys the aggregate device: for a muted app,
    /// which needs none, and for an output device that is no longer the one in use.
    func dropOutput() {
        guard aggregateID != AudioHAL.unknown else { return }
        if let procID {
            AudioDeviceStop(aggregateID, procID)
            // Returns only once the callback is no longer running, which is what
            // lets the render state be reused or freed after it.
            AudioDeviceDestroyIOProcID(aggregateID, procID)
        }
        AudioHardwareDestroyAggregateDevice(aggregateID)
        procID = nil
        aggregateID = AudioHAL.unknown
        outputDevice = AudioHAL.unknown
        isRunning = false
    }

    /// Gives the app its own sound back. Safe to call twice.
    func destroy() {
        dropOutput()
        if tapID != AudioHAL.unknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioHAL.unknown
        }
    }

    private func buildAggregate(output device: AudioObjectID) throws {
        guard let uid = AudioHAL.string(device, kAudioDevicePropertyDeviceUID) else {
            throw Failure(status: kAudioHardwareBadDeviceError, step: "read output device")
        }
        var aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "μStats volume",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: uid,
            // Private: no other app sees the device, and it dies with this process.
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: uid]],
        ]
        if let description {
            aggregate[kAudioAggregateDeviceTapAutoStartKey] = true
            aggregate[kAudioAggregateDeviceTapListKey] = [[
                kAudioSubTapUIDKey: description.uuid.uuidString,
                // The tap runs on the app's clock, the device on its own.
                kAudioSubTapDriftCompensationKey: true,
            ]]
        }
        var created = AudioHAL.unknown
        var status = AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &created)
        guard status == noErr else { throw Failure(status: status, step: "create device") }

        var proc: AudioDeviceIOProcID?
        status = AudioDeviceCreateIOProcID(created, MuTapRenderIOProc, UnsafeMutableRawPointer(render), &proc)
        guard status == noErr, let proc else {
            AudioHardwareDestroyAggregateDevice(created)
            throw Failure(status: status, step: "create callback")
        }
        aggregateID = created
        procID = proc
        outputDevice = device
        if description != nil { leaveHardwareInputsOff() }
    }

    /// An output device with a microphone built in brings its input streams into
    /// the aggregate, ahead of the tap's. The callback reads the tap's alone, and
    /// says so here: otherwise starting the device would switch the microphone on,
    /// which shows the orange dot and drops Bluetooth headphones to call quality.
    /// Failing is not fatal: the sound is right either way.
    private func leaveHardwareInputsOff() {
        guard let procID else { return }
        let inputs = AudioHAL.objects(aggregateID, kAudioDevicePropertyStreams,
                                      scope: kAudioObjectPropertyScopeInput).count
        guard inputs > 1 else { return }
        // AudioHardwareIOProcStreamUsage ends in an array as long as the device
        // has streams, so it is laid out by hand.
        let flags = MemoryLayout<AudioHardwareIOProcStreamUsage>.offset(of: \.mStreamIsOn)
            ?? MemoryLayout<UnsafeMutableRawPointer>.size + MemoryLayout<UInt32>.size
        let size = flags + inputs * MemoryLayout<UInt32>.size
        let usage = UnsafeMutableRawPointer.allocate(byteCount: size,
                                                     alignment: MemoryLayout<UnsafeMutableRawPointer>.alignment)
        defer { usage.deallocate() }
        usage.storeBytes(of: unsafeBitCast(procID, to: UnsafeMutableRawPointer.self),
                         as: UnsafeMutableRawPointer.self)
        usage.storeBytes(of: UInt32(inputs), toByteOffset: MemoryLayout<UnsafeMutableRawPointer>.size,
                         as: UInt32.self)
        for stream in 0..<inputs {
            // The tap's stream is the last one.
            usage.storeBytes(of: stream == inputs - 1 ? 1 : 0,
                             toByteOffset: flags + stream * MemoryLayout<UInt32>.size, as: UInt32.self)
        }
        var address = AudioHAL.address(kAudioDevicePropertyIOProcStreamUsage,
                                       scope: kAudioObjectPropertyScopeInput)
        AudioObjectSetPropertyData(aggregateID, &address, 0, nil, UInt32(size), usage)
    }
}

// MARK: - Permission

/// Whether macOS lets μStats capture other apps' sound, the "System Audio Recording
/// Only" permission, which a process tap needs.
///
/// macOS has no public call to ask about this permission without using it. The two
/// functions here are TCC's own, looked up by name at run time: every app that
/// offers a per-app volume does the same. If a future macOS drops them, the lookup
/// fails and the tap is simply tried: a refusal then comes back as an error.
enum AudioCapturePermission {
    enum Status { case granted, denied, undetermined }

    private static let service = "kTCCServiceAudioCapture" as CFString
    private static let library = dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW)

    private typealias Preflight = @convention(c) (CFString, CFDictionary?) -> Int
    private typealias Request = @convention(c) (CFString, CFDictionary?, @escaping @convention(block) (Bool) -> Void) -> Void

    /// macOS ends an app that touches a protected resource without saying why in
    /// its Info.plist. A bare `swift build` binary has no Info.plist, so there the
    /// feature stays off instead of taking the process down.
    static var isDeclared: Bool {
        Bundle.main.object(forInfoDictionaryKey: "NSAudioCaptureUsageDescription") != nil
    }

    /// The current answer, without showing anything.
    static func preflight() -> Status {
        guard isDeclared else { return .denied }
        guard let library, let symbol = dlsym(library, "TCCAccessPreflight") else { return .granted }
        switch unsafeBitCast(symbol, to: Preflight.self)(service, nil) {
        case 0: return .granted
        case 1: return .denied
        default: return .undetermined
        }
    }

    /// Shows the system's question, once. Returns false when there is no way to
    /// ask, and the tap itself has to be the question.
    static func request(_ completion: @escaping @Sendable (Bool) -> Void) -> Bool {
        guard isDeclared, let library, let symbol = dlsym(library, "TCCAccessRequest") else { return false }
        unsafeBitCast(symbol, to: Request.self)(service, nil) { granted in completion(granted) }
        return true
    }
}
