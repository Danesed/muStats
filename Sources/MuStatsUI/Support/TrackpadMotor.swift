import Foundation
import IOKit

/// The trackpad's motor, for the firm tap AppKit has no name for.
///
/// It goes through a private framework, looked up by name at run time. Where a macOS drops
/// it, or no trackpad answers, `tap` says so and the caller uses AppKit's strongest.
@MainActor
enum TrackpadMotor {
    private typealias Create = @convention(c) (UInt64) -> Unmanaged<CFTypeRef>?
    private typealias Open = @convention(c) (CFTypeRef) -> Int32
    private typealias Actuate = @convention(c) (CFTypeRef, Int32, UInt32, Float, Float) -> Int32

    private static let calls: (create: Create, open: Open, actuate: Actuate)? = {
        guard let library = dlopen("/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_LAZY),
              let create = dlsym(library, "MTActuatorCreateFromDeviceID"), let open = dlsym(library, "MTActuatorOpen"),
              let actuate = dlsym(library, "MTActuatorActuate") else { return nil }
        return (unsafeBitCast(create, to: Create.self), unsafeBitCast(open, to: Open.self),
                unsafeBitCast(actuate, to: Actuate.self))
    }()

    private static var trackpads: Set<UInt64> = []
    private static var motors: [CFTypeRef] = []

    /// Finds the trackpads there are now, 0.1 ms. Asked as a lever is picked up, since one
    /// may have been connected since the last.
    static func prepare() {
        guard let calls else { return }
        let now = isWanted ? connected() : []
        guard now != trackpads else { return }
        trackpads = now
        motors = now.compactMap { id in
            guard let motor = calls.create(id)?.takeRetainedValue(), calls.open(motor) == 0 else { return nil }
            return motor
        }
    }

    /// One tap, on every trackpad: which one the finger is on is not known here, and the
    /// others are not touched. False when none could give it.
    static func tap(_ number: Int32) -> Bool {
        guard let calls, !motors.isEmpty else { return false }
        let answered = motors.filter { calls.actuate($0, number, 0, 0, 2) == 0 }
        // One that stopped answering is looked for again at the next lever.
        if answered.count < motors.count { trackpads = [] }
        return !answered.isEmpty
    }

    /// Taps are off in System Settings > Trackpad.
    private static var isWanted: Bool {
        CFPreferencesCopyAppValue("ActuateDetents" as CFString, "com.apple.AppleMultitouchTrackpad" as CFString) as? Int != 0
    }

    private static func connected() -> Set<UInt64> {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleMultitouchDevice"),
                                           &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var found: Set<UInt64> = []
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            func value(_ key: String) -> Any? {
                IORegistryEntryCreateCFProperty(entry, key as CFString, nil, 0)?.takeRetainedValue()
            }
            guard value("ActuationSupported") as? Bool == true,
                  let id = (value("Multitouch ID") as? NSNumber)?.uint64Value else { continue }
            found.insert(id)
        }
        return found
    }
}
