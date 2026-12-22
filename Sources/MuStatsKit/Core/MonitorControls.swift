import Foundation
import IOKit
import Observation

/// The words of DDC/CI, the two-wire conversation a monitor has with whatever drives it.
/// Two things are said here: how bright, and how loud.
enum DDC {
    /// The monitor's controls, by their numbers in the MCCS standard.
    static let brightness: UInt8 = 0x10
    static let volume: UInt8 = 0x62
    /// The monitor's address on the wires, and the one we answer to.
    static let chip: UInt32 = 0x37
    static let host: UInt32 = 0x51
    static let replyLength = 11

    /// Asks for a control's value.
    static func question(_ control: UInt8) -> [UInt8] { sealed([0x82, 0x01, control]) }

    /// Sets it.
    static func order(_ control: UInt8, to value: Int) -> [UInt8] {
        let value = min(max(value, 0), 0xFFFF)
        return sealed([0x84, 0x03, control, UInt8(value >> 8), UInt8(value & 0xFF)])
    }

    private static func sealed(_ bytes: [UInt8]) -> [UInt8] {
        bytes + [bytes.reduce(0x6E ^ 0x51) { $0 ^ $1 }]
    }

    /// What the monitor said about `control`, or nil when the reply is noise, is about
    /// something else, or says the control is not there. Monitors do send all three.
    static func answer(_ reply: [UInt8], about control: UInt8) -> (value: Int, maximum: Int)? {
        guard reply.count == replyLength, reply[2] == 0x02, reply[3] == 0, reply[4] == control,
              reply[..<10].reduce(0x50, { $0 ^ $1 }) == reply[10] else { return nil }
        // Some monitors leave 0xFF in the high byte of what is a one-byte number: a DELL
        // S2725DC says its volume goes up to 0xFF64 and means 100.
        func number(_ high: UInt8, _ low: UInt8) -> Int { high == 0xFF ? Int(low) : Int(high) << 8 | Int(low) }
        let maximum = number(reply[6], reply[7])
        let value = number(reply[8], reply[9])
        guard maximum > 0 else { return nil }
        return (min(value, maximum), maximum)
    }

    /// The name a monitor carries in its EDID, and whether Apple made it.
    static func identity(edid: [UInt8]) -> (name: String?, isApple: Bool)? {
        guard edid.count >= 128, Array(edid[..<8]) == [0, 255, 255, 255, 255, 255, 255, 0] else { return nil }
        let isApple = edid[8] == 0x06 && edid[9] == 0x10
        // Four descriptors of 18 bytes; the one tagged 0xFC is the name.
        for start in [54, 72, 90, 108] where edid[start] == 0 && edid[start + 1] == 0 && edid[start + 3] == 0xFC {
            let letters: ArraySlice<UInt8> = edid[(start + 5)..<(start + 18)].prefix { $0 != 0x0A }
            let blank = CharacterSet.whitespacesAndNewlines.union(.controlCharacters)
            let name = String(decoding: letters, as: UTF8.self).trimmingCharacters(in: blank)
            return (name.isEmpty ? nil : name, isApple)
        }
        return (nil, isApple)
    }
}

/// The brightness and the volume of external monitors, which macOS leaves to the buttons
/// on the monitor.
///
/// Nothing runs until the tool is on screen: opening it asks each monitor once, and an
/// order goes out when a lever moves. The monitor keeps the value itself, so there is
/// nothing to hold and nothing to put back.
@Observable @MainActor
public final class MonitorControls {
    public struct Monitor: Identifiable, Equatable, Sendable {
        public var id: UInt64
        public var name: String
        /// Nil when the monitor does not answer: DDC/CI is off in its own menu, or a dock
        /// or an adapter in between does not carry it.
        public var brightness: Int?
        /// Nil when it has no speakers, or says nothing of them.
        public var volume: Int?

        public init(id: UInt64, name: String, brightness: Int?, volume: Int? = nil) {
            self.id = id
            self.name = name
            self.brightness = brightness
            self.volume = volume
        }
    }

    public enum Control: Hashable, Sendable, CaseIterable {
        case brightness, volume

        var code: UInt8 { self == .brightness ? DDC.brightness : DDC.volume }
        var path: WritableKeyPath<Monitor, Int?> { self == .brightness ? \.brightness : \.volume }
    }

    typealias Reading = (value: Int, maximum: Int)

    /// The wires, replaceable so the rest can be tested without a monitor.
    struct Wires: Sendable {
        /// Every external monitor now connected.
        var monitors: @Sendable () -> [(id: UInt64, name: String)]
        var read: @Sendable (_ id: UInt64, _ control: Control) -> Reading?
        var set: @Sendable (_ id: UInt64, _ control: Control, _ value: Int) -> Bool
    }

    private struct Line: Hashable, Sendable {
        var id: UInt64
        var control: Control
    }

    public private(set) var monitors: [Monitor] = []
    /// The monitor that did not take the last order.
    public private(set) var failed: UInt64?

    private let wires: Wires?
    /// The conversation is slow, tens of milliseconds a sentence, and one at a time.
    private let queue = DispatchQueue(label: "muStats.ddc", qos: .userInitiated)
    private var maximums: [Line: Int] = [:]
    /// The last value asked for and not yet sent: a lever in motion skips the ones the
    /// monitor has no time for.
    private var wanted: [Line: Int] = [:]
    private var sending: Set<Line> = []
    /// Monitors that said nothing about their volume. Not asked again until the tool is
    /// opened again: a question with no answer costs a quarter of a second.
    private var mute: Set<UInt64> = []
    /// The volume to come back to, for a monitor silenced here.
    private var loudness: [UInt64: Int] = [:]

    public convenience init() { self.init(wires: AppleSiliconWires.make()) }

    init(wires: Wires?) { self.wires = wires }

    /// False on an Intel Mac, whose graphics speak DDC in another way we cannot test.
    public var isSupported: Bool { wires != nil }

    /// Follows the monitors for as long as the calling task runs: SwiftUI ends it when the
    /// tool leaves the screen. A monitor can be plugged in, or its own buttons pressed,
    /// while the tool is open, so it looks again every few seconds.
    public func watch() async {
        mute = []
        while !Task.isCancelled {
            await refresh()
            try? await Task.sleep(for: .seconds(5))
        }
    }

    func refresh() async {
        guard let wires else { return }
        let mute = mute
        typealias Found = (id: UInt64, name: String, brightness: Reading?, volume: Reading?)
        let found: [Found] = await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: wires.monitors().map { monitor in
                    let brightness = wires.read(monitor.id, .brightness)
                    // One that is silent about its own backlight has nothing to add.
                    let volume = brightness == nil || mute.contains(monitor.id) ? nil : wires.read(monitor.id, .volume)
                    return (monitor.id, monitor.name, brightness, volume)
                })
            }
        }
        maximums = [:]
        let now = found.map { entry -> Monitor in
            if entry.brightness != nil, entry.volume == nil { self.mute.insert(entry.id) }
            var monitor = Monitor(id: entry.id, name: entry.name, brightness: nil)
            for (control, reading) in [(Control.brightness, entry.brightness), (.volume, entry.volume)] {
                let line = Line(id: entry.id, control: control)
                maximums[line] = reading?.maximum
                // A value still on its way is truer than the one just read.
                let isMoving = wanted[line] != nil || sending.contains(line)
                let shown = monitors.first { $0.id == entry.id }?[keyPath: control.path]
                monitor[keyPath: control.path] = isMoving ? shown
                    : reading.map { Int((Double($0.value) / Double($0.maximum) * 100).rounded()) }
            }
            return monitor
        }
        if now != monitors { monitors = now }
    }

    /// Asks for a level, now and while the lever moves.
    public func set(_ control: Control, to percent: Int, for id: UInt64) {
        let line = Line(id: id, control: control)
        guard let wires, let maximum = maximums[line],
              let index = monitors.firstIndex(where: { $0.id == id }) else { return }
        let percent = min(max(percent, 0), 100)
        guard monitors[index][keyPath: control.path] != percent else { return }
        monitors[index][keyPath: control.path] = percent
        wanted[line] = Int((Double(percent) * Double(maximum) / 100).rounded())
        guard sending.insert(line).inserted else { return }
        Task { [weak self, queue] in
            while let value = self?.wanted.removeValue(forKey: line) {
                let taken = await withCheckedContinuation { continuation in
                    queue.async { continuation.resume(returning: wires.set(id, control, value)) }
                }
                if let self, (self.failed == id) == taken { self.failed = taken ? nil : id }
            }
            self?.sending.remove(line)
        }
    }

    /// Silences a monitor, or brings back the volume it had. By way of the volume and not
    /// of the mute control, which many monitors do not have.
    public func toggleSound(of id: UInt64) {
        guard let volume = monitors.first(where: { $0.id == id })?.volume else { return }
        if volume > 0 {
            loudness[id] = volume
            set(.volume, to: 0, for: id)
        } else {
            set(.volume, to: loudness[id] ?? 30, for: id)
        }
    }

    /// Renderer only.
    public func show(_ monitors: [Monitor]) { self.monitors = monitors }
}

/// The I²C lines of an Apple silicon display port. The calls are IOKit's own but not in
/// its headers, so they are looked up by name, and a macOS without them has no tool.
private enum AppleSiliconWires {
    private typealias Create = @convention(c) (CFAllocator?, io_service_t) -> Unmanaged<CFTypeRef>?
    private typealias Transfer = @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn
    private typealias CopyEDID = @convention(c) (CFTypeRef, UnsafeMutablePointer<Unmanaged<CFData>?>) -> IOReturn

    private struct Calls: @unchecked Sendable {
        var create: Create
        var write: Transfer
        var read: Transfer
        var edid: CopyEDID
    }

    private static let calls: Calls? = {
        #if arch(arm64)
        guard let kit = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY),
              let create = dlsym(kit, "IOAVServiceCreateWithService"), let write = dlsym(kit, "IOAVServiceWriteI2C"),
              let read = dlsym(kit, "IOAVServiceReadI2C"), let edid = dlsym(kit, "IOAVServiceCopyEDID") else { return nil }
        return Calls(create: unsafeBitCast(create, to: Create.self), write: unsafeBitCast(write, to: Transfer.self),
                     read: unsafeBitCast(read, to: Transfer.self), edid: unsafeBitCast(edid, to: CopyEDID.self))
        #else
        return nil
        #endif
    }()

    static func make() -> MonitorControls.Wires? {
        guard let calls else { return nil }
        return .init(monitors: { monitors(calls) },
                     read: { id, control in
                         // The backlight is worth insisting on; speakers are often not there.
                         service(id, calls).flatMap { reading(control.code, $0, calls, tries: control == .brightness ? 4 : 2) }
                     },
                     set: { id, control, value in service(id, calls).map { set(control.code, to: value, $0, calls) } ?? false })
    }

    private static func monitors(_ calls: Calls) -> [(id: UInt64, name: String)] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("DCPAVServiceProxy"), &iterator)
                == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var found: [(id: UInt64, name: String)] = []
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            guard let service = service(entry, calls) else { continue }
            var id: UInt64 = 0
            var data: Unmanaged<CFData>?
            // A port with nothing plugged in has no EDID.
            guard IORegistryEntryGetRegistryEntryID(entry, &id) == KERN_SUCCESS,
                  calls.edid(service, &data) == KERN_SUCCESS, let bytes = data?.takeRetainedValue() as Data?,
                  let identity = DDC.identity(edid: [UInt8](bytes)) else { continue }
            // macOS already has the brightness of Apple's own displays, on the keyboard.
            guard !identity.isApple else { continue }
            found.append((id, identity.name ?? String(localized: "External monitor")))
        }
        return found
    }

    private static func service(_ entry: io_service_t, _ calls: Calls) -> CFTypeRef? {
        guard IORegistryEntryCreateCFProperty(entry, "Location" as CFString, nil, 0)?.takeRetainedValue() as? String
                == "External" else { return nil }
        return calls.create(nil, entry)?.takeRetainedValue()
    }

    private static func service(_ id: UInt64, _ calls: Calls) -> CFTypeRef? {
        let entry = IOServiceGetMatchingService(kIOMainPortDefault, IORegistryEntryIDMatching(id))
        guard entry != 0 else { return nil }
        defer { IOObjectRelease(entry) }
        return service(entry, calls)
    }

    /// Asks more than once: a monitor that is busy redrawing its picture says nothing.
    private static func reading(_ control: UInt8, _ service: CFTypeRef, _ calls: Calls,
                                tries: Int) -> MonitorControls.Reading? {
        for _ in 0..<tries {
            var question = DDC.question(control)
            if calls.write(service, DDC.chip, DDC.host, &question, UInt32(question.count)) == KERN_SUCCESS {
                // The standard gives a monitor 40 ms to find its answer.
                usleep(45_000)
                var reply = [UInt8](repeating: 0, count: DDC.replyLength)
                if calls.read(service, DDC.chip, DDC.host, &reply, UInt32(reply.count)) == KERN_SUCCESS,
                   let answer = DDC.answer(reply, about: control) { return answer }
            }
            usleep(30_000)
        }
        return nil
    }

    private static func set(_ control: UInt8, to value: Int, _ service: CFTypeRef, _ calls: Calls) -> Bool {
        var taken = false
        for _ in 0..<3 where !taken {
            var order = DDC.order(control, to: value)
            taken = calls.write(service, DDC.chip, DDC.host, &order, UInt32(order.count)) == KERN_SUCCESS
            // And 50 ms after an order before it hears the next.
            usleep(50_000)
        }
        return taken
    }
}
