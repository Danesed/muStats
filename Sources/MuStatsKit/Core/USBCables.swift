import Foundation
import IOKit
import Observation

/// What a USB-C cable can carry, in its own words: a chip in the plug says it to whoever
/// asks, and the Mac asks when the cable goes in.
public struct USBCable: Equatable, Sendable {
    public var megabits: Int
    /// Nil when only the speed is known.
    public var watts: Int?

    public init(megabits: Int, watts: Int?) {
        self.megabits = megabits
        self.watts = watts
    }

    /// Reads the chip's answer: an identity whose fourth word describes the cable
    /// (USB Power Delivery 3.2, tables 6.42 and 6.43). Nil when it is not a cable that
    /// answered, or when the speed is a code the standard does not define.
    init?(answer: [UInt32]) {
        guard answer.count >= 4 else { return nil }
        let kind = answer[0] >> 27 & 0b111
        guard kind == 3 || kind == 4 else { return nil }
        let cable = answer[3]
        let speeds = [480, 5_000, 10_000, 40_000, 80_000]
        let code = Int(cable & 0b111)
        guard speeds.indices.contains(code) else { return nil }
        megabits = speeds[code]
        // An active cable can leave the power line out.
        let carriesPower = kind == 3 || cable >> 4 & 1 == 1
        let amps = cable >> 5 & 0b11 == 2 ? 5 : 3
        // 50 V is what the insulation stands; power delivery stops at 48.
        let volts = cable >> 9 & 0b11 == 3 ? 48 : 20
        watts = carriesPower ? amps * volts : nil
    }
}

/// One USB-C port of the Mac with something in it.
public struct USBCConnection: Identifiable, Equatable, Sendable {
    /// The number macOS gives the port.
    public var id: Int
    /// What is at the other end, by the name it gives itself.
    public var device: String?
    public var isCharger: Bool
    /// Nil when the cable said nothing: most cables made only for charging have no chip,
    /// and neither has an accessory with a cable of its own.
    public var cable: USBCable?
    /// How fast USB runs over it now.
    public var megabitsNow: Int?

    public init(id: Int, device: String? = nil, isCharger: Bool = false, cable: USBCable? = nil,
                megabitsNow: Int? = nil) {
        self.id = id
        self.device = device
        self.isCharger = isCharger
        self.cable = cable
        self.megabitsNow = megabitsNow
    }
}

/// The USB-C ports and the cables in them. macOS has already asked each cable by the time
/// this looks, so looking is a read of the registry and nothing is sent to anything.
@Observable @MainActor
public final class USBCables {
    /// Nil before the first look, and on a Mac whose ports say nothing of themselves:
    /// every Intel Mac, going by the reports of others.
    public private(set) var connections: [USBCConnection]?

    public init() {}

    /// Follows the ports for as long as the calling task runs, which is while the tool is
    /// on screen: a cable is looked up by plugging it in and watching.
    public func watch() async {
        while !Task.isCancelled {
            let found = await Task.detached(priority: .userInitiated) { USBCRegistry.connections() }.value
            if found != connections { connections = found }
            try? await Task.sleep(for: .seconds(2))
        }
    }

    /// Renderer only.
    public func show(_ connections: [USBCConnection]) { self.connections = connections }
}

enum USBCRegistry {
    /// A registry entry reduced to its class and the few properties read here.
    struct Node {
        var kind: Kind
        var properties: [String: Any]

        /// The Mac's own port, whatever it is a port of: accessories publish ports too.
        var port: Int? {
            if kind == .port {
                return properties["PortTypeDescription"] as? String == "USB-C" ? properties["PortNumber"] as? Int : nil
            }
            guard (properties["ParentBuiltInPortType"] ?? properties["ParentPortType"]) as? Int == 2 else { return nil }
            return (properties["ParentBuiltInPortNumber"] ?? properties["ParentPortNumber"]) as? Int
        }

        var isActive: Bool { properties["Active"] as? Bool ?? true }
    }

    enum Kind: String, CaseIterable {
        /// The parent class of the port on every Apple silicon Mac: M1 and M2 have one
        /// kind of port, later Macs others.
        case port = "IOAccessoryManagerUSBC"
        case cable = "IOPortTransportComponentCCUSBPDSOPp"
        case usb2 = "IOPortTransportStateUSB2"
        case usb3 = "IOPortTransportStateUSB3"
        case thunderbolt = "IOPortTransportStateCIO"
        case display = "IOPortTransportStateDisplayPort"
        case power = "IOPortFeaturePowerSource"

        var keys: [String] {
            let parent = ["ParentBuiltInPortType", "ParentBuiltInPortNumber", "ParentPortType", "ParentPortNumber"]
            switch self {
            case .port: return ["PortTypeDescription", "PortNumber", "ConnectionActive"]
            case .cable: return parent + ["Metadata"]
            case .usb2, .usb3: return parent + ["Active", "Product", "DataRateDescription"]
            case .thunderbolt: return parent + ["Active", "Metadata", "CableSpeed"]
            case .display: return parent + ["Active", "ProductName"]
            case .power: return parent + ["WinningPowerSourceOption"]
            }
        }
    }

    static func connections() -> [USBCConnection]? { connections(in: Kind.allCases.flatMap(nodes)) }

    static func connections(in nodes: [Node]) -> [USBCConnection]? {
        let ports = nodes.filter { $0.kind == .port && $0.port != nil }
        guard !ports.isEmpty else { return nil }
        let used = Set(ports.filter { $0.properties["ConnectionActive"] as? Bool == true }.compactMap(\.port))
        return used.sorted().map { port in
            let here = nodes.filter { $0.kind != .port && $0.port == port && $0.isActive }
            func first<T>(_ kind: Kind, _ value: (Node) -> T?) -> T? {
                here.lazy.filter { $0.kind == kind }.compactMap(value).first
            }
            let name = first(.display) { text($0.properties["ProductName"]) }
                ?? first(.thunderbolt) { text(($0.properties["Metadata"] as? [String: Any])?["Model Name"]) }
                ?? first(.usb3) { text($0.properties["Product"]) }
                ?? first(.usb2) { text($0.properties["Product"]) }
            let now = first(.usb3) { megabits($0.properties["DataRateDescription"]) }
                ?? first(.usb2) { megabits($0.properties["DataRateDescription"]) }
            return USBCConnection(id: port, device: name,
                                  isCharger: first(.power) { $0.properties["WinningPowerSourceOption"] } != nil,
                                  cable: cable(first(.cable, answer), thunderbolt: first(.thunderbolt, speed)),
                                  megabitsNow: now)
        }
    }

    /// A Thunderbolt 3 cable describes its USB side only, which is slower than what it
    /// does with Thunderbolt: there the link knows better.
    private static func cable(_ said: USBCable?, thunderbolt: Int?) -> USBCable? {
        guard let thunderbolt else { return said }
        return USBCable(megabits: max(said?.megabits ?? 0, thunderbolt), watts: said?.watts)
    }

    private static func answer(_ node: Node) -> USBCable? {
        let words = (node.properties["Metadata"] as? [String: Any])?["VDOs"] as? [Data]
        return USBCable(answer: (words ?? []).map { $0.prefix(4).reversed().reduce(0) { $0 << 8 | UInt32($1) } })
    }

    private static func speed(_ node: Node) -> Int? {
        switch node.properties["CableSpeed"] as? Int {
        case 2: 20_000
        case 3: 40_000
        case 4: 80_000
        default: nil
        }
    }

    /// "480 Mbps (High Speed)", "10 Gbps (…)".
    static func megabits(_ description: Any?) -> Int? {
        guard let words = (description as? String)?.split(separator: " "), words.count >= 2,
              let number = Double(words[0]) else { return nil }
        switch words[1] {
        case "Mbps": return Int(number)
        case "Gbps": return Int(number * 1_000)
        default: return nil
        }
    }

    private static func text(_ value: Any?) -> String? {
        let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return text?.isEmpty == false ? text : nil
    }

    private static func nodes(_ kind: Kind) -> [Node] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(kind.rawValue), &iterator)
                == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var found: [Node] = []
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            var properties: [String: Any] = [:]
            for key in kind.keys {
                properties[key] = IORegistryEntryCreateCFProperty(entry, key as CFString, nil, 0)?.takeRetainedValue()
            }
            found.append(Node(kind: kind, properties: properties))
        }
        return found
    }
}
