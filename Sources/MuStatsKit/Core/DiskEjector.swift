import Darwin
import Foundation
import IOKit
import IOKit.storage
import Observation

/// Ejects external disks, and when one refuses says which app has it open.
///
/// macOS only says that "one or more programs" may be using the disk. The answer is a
/// question to the kernel away, so this asks it, and once those apps have quit it ejects
/// the disk without being asked again. A disk is never forced: that is how files are lost.
///
/// Nothing runs until the tool is on screen.
@Observable @MainActor
public final class DiskEjector {
    /// One thing to unplug, whatever the number of volumes on it.
    public struct Disk: Identifiable, Equatable, Sendable {
        /// The name of the physical disk, "disk4".
        public var id: String
        public var volumes: [Volume]

        public init(id: String, volumes: [Volume]) {
            self.id = id
            self.volumes = volumes
        }

        public var name: String { volumes.map(\.name).joined(separator: ", ") }
    }

    public struct Volume: Equatable, Sendable {
        public var path: String
        public var name: String { path.split(separator: "/").last.map(String.init) ?? path }

        public init(path: String) { self.path = path }
    }

    /// Somebody with a file open on a disk: an app, or a process that is in none.
    public struct Holder: Identifiable, Equatable, Sendable {
        /// The bundle of an app; the executable and the pid of a bare process.
        public var id: String
        public var name: String
        /// The app a bare process was started from: the Terminal around a shell.
        public var host: String?
        public var process: ProcessFacts

        public init(id: String, name: String, host: String? = nil, process: ProcessFacts) {
            self.id = id
            self.name = name
            self.host = host
            self.process = process
        }

        public var isApp: Bool { id.hasSuffix(".app") }

        /// Part of macOS: it lets go by itself, and is not ours to quit.
        public var isSystem: Bool {
            if isApp { return ProcessGuard.block(appPath: id, name: name) != nil }
            return ProcessGuard.block(pid: process.identity.pid, name: name, path: process.path, uid: process.uid) != nil
        }
    }

    public enum Phase: Equatable, Sendable {
        case ready, ejecting
        /// Refused, by these. The disk goes as soon as they are gone.
        case held([Holder])
        /// Refused, and nobody we can name.
        case refused(String)
        /// Gone, and said for a few seconds: this is what one waits to read before
        /// pulling the cable.
        case ejected
    }

    public struct Entry: Identifiable, Equatable, Sendable {
        public var disk: Disk
        public var phase: Phase
        public var id: String { disk.id }

        public init(disk: Disk, phase: Phase = .ready) {
            self.disk = disk
            self.phase = phase
        }
    }

    struct Refusal: Error, Equatable {
        var words: String
        /// Who said no, when macOS tells.
        var dissenter: Int32?
    }

    /// The system, replaceable so the rest can be tested without a disk.
    struct Wires: Sendable {
        var disks: @Sendable () -> [Disk]
        var eject: @Sendable (Disk) async -> Refusal?
        var holders: @Sendable (Disk) -> [Holder]
        var holder: @Sendable (Int32) -> Holder? = { _ in nil }
        /// Between two looks.
        var pause: Duration = .seconds(2)
    }

    public private(set) var entries: [Entry] = []

    private let wires: Wires
    /// Looks an ejected disk stays listed for.
    private var farewell: [String: Int] = [:]
    /// Tries left for a disk only macOS itself was holding.
    private var retries: [String: Int] = [:]

    public convenience init() { self.init(wires: .live) }

    init(wires: Wires) { self.wires = wires }

    /// Follows the disks for as long as the calling task runs, which is while the tool is
    /// on screen.
    public func watch() async {
        farewell = [:]
        entries.removeAll { $0.phase == .ejected }
        while !Task.isCancelled {
            await look()
            try? await Task.sleep(for: wires.pause)
        }
    }

    func look() async {
        let wires = wires
        let found = await Task.detached(priority: .userInitiated) { wires.disks() }.value
        var now = found.map { disk in Entry(disk: disk, phase: phase(of: disk.id).flatMap { $0 == .ejected ? nil : $0 } ?? .ready) }
        for entry in entries where entry.phase == .ejected && !found.contains(where: { $0.id == entry.id }) {
            guard let left = farewell[entry.id], left > 0 else { continue }
            farewell[entry.id] = left - 1
            now.append(entry)
        }
        if now != entries { entries = now }

        for entry in entries {
            guard case .held(let before) = entry.phase else { continue }
            let disk = entry.disk
            let holders = await Task.detached(priority: .utility) { wires.holders(disk) }.value
            // The user may have pressed the button, or pulled the cable, in the meantime.
            guard phase(of: disk.id) == .held(before) else { continue }
            if holders.contains(where: { !$0.isSystem }) {
                if holders != before { set(.held(Self.worthNaming(holders)), for: disk.id) }
            } else if let left = retries[disk.id], left > 0 {
                retries[disk.id] = left - 1
                await attempt(disk)
            }
        }
    }

    public func eject(_ id: String) async {
        guard let entry = entries.first(where: { $0.id == id }), entry.phase != .ejecting, entry.phase != .ejected
        else { return }
        retries[id] = 5
        await attempt(entry.disk)
    }

    /// Every disk, together: what one wants before unplugging a hub.
    public func ejectAll() async {
        let ids = entries.map(\.id)
        await withTaskGroup(of: Void.self) { group in
            for id in ids { group.addTask { await self.eject(id) } }
        }
    }

    private func attempt(_ disk: Disk) async {
        let wires = wires
        set(.ejecting, for: disk.id)
        guard let refusal = await wires.eject(disk) else {
            farewell[disk.id] = 2
            retries[disk.id] = nil
            set(.ejected, for: disk.id)
            return
        }
        var holders = await Task.detached(priority: .userInitiated) { wires.holders(disk) }.value
        if holders.isEmpty, let holder = refusal.dissenter.flatMap(wires.holder) { holders = [holder] }
        set(holders.isEmpty ? .refused(refusal.words) : .held(Self.worthNaming(holders)), for: disk.id)
    }

    /// The apps, when there are any: what macOS does on a disk of its own accord ends
    /// by itself and is not worth a line beside them.
    private static func worthNaming(_ holders: [Holder]) -> [Holder] {
        let apps = holders.filter { !$0.isSystem }
        return apps.isEmpty ? holders : apps
    }

    private func phase(of id: String) -> Phase? { entries.first { $0.id == id }?.phase }

    private func set(_ phase: Phase, for id: String) {
        guard let index = entries.firstIndex(where: { $0.id == id }), entries[index].phase != phase else { return }
        entries[index].phase = phase
    }

    /// Renderer only.
    public func show(_ entries: [Entry]) { self.entries = entries }
}

extension DiskEjector.Wires {
    static let live = DiskEjector.Wires(
        disks: { ExternalDisks.mounted() },
        eject: { disk in
            guard let volume = disk.volumes.first else { return nil }
            do {
                try await FileManager.default.unmountVolume(at: URL(fileURLWithPath: volume.path, isDirectory: true),
                                                            options: [.allPartitionsAndEjectDisk, .withoutUI])
                return nil
            } catch {
                let error = error as NSError
                let pid = error.userInfo[NSFileManagerUnmountDissentingProcessIdentifierErrorKey] as? Int32
                return .init(words: error.localizedDescription, dissenter: pid)
            }
        },
        holders: { disk in
            var seen = Set<String>()
            return disk.volumes.flatMap { ExternalDisks.users(of: $0.path) }
                .compactMap(ExternalDisks.holder)
                .filter { seen.insert($0.id).inserted }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        },
        holder: { ExternalDisks.holder($0) })
}

enum ExternalDisks {
    /// The disks the user can unplug, in the order they were mounted.
    static func mounted() -> [DiskEjector.Disk] {
        var disks: [DiskEjector.Disk] = []
        for (device, path) in volumes() {
            guard let id = physicalDisk(of: device) else { continue }
            if let index = disks.firstIndex(where: { $0.id == id }) {
                disks[index].volumes.append(.init(path: path))
            } else {
                disks.append(.init(id: id, volumes: [.init(path: path)]))
            }
        }
        return disks
    }

    /// The local volumes the Finder shows. `MNT_NOWAIT` answers from memory, so a disk
    /// that has gone to sleep is not woken by being listed.
    private static func volumes() -> [(device: String, path: String)] {
        let count = getfsstat(nil, 0, MNT_NOWAIT)
        guard count > 0 else { return [] }
        var list = Array(repeating: Darwin.statfs(), count: Int(count) + 4)
        let filled = getfsstat(&list, Int32(list.count * MemoryLayout<Darwin.statfs>.stride), MNT_NOWAIT)
        return list.prefix(Int(max(filled, 0))).compactMap { entry in
            guard entry.f_flags & UInt32(MNT_LOCAL) != 0, entry.f_flags & UInt32(MNT_DONTBROWSE) == 0 else { return nil }
            let path = text(entry.f_mntonname), device = text(entry.f_mntfromname)
            guard path.hasPrefix("/Volumes/"), device.hasPrefix("/dev/disk") else { return nil }
            return (String(device.dropFirst(5)), path)
        }
    }

    private static func text<T>(_ tuple: T) -> String {
        withUnsafeBytes(of: tuple) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    /// The physical disk under a volume, when it is one that can go: outside the Mac, a
    /// card in its slot, or a disk image. An APFS volume sits on a disk of its own that is
    /// made up, so the climb goes on to the last whole disk.
    private static func physicalDisk(of device: String) -> String? {
        var entry = IOServiceGetMatchingService(kIOMainPortDefault, IOBSDNameMatching(kIOMainPortDefault, 0, device))
        var name: String?, canGo = false
        while entry != 0 {
            if IOObjectConformsTo(entry, kIOMediaClass) != 0, property(entry, kIOMediaWholeKey) as? Bool == true {
                name = property(entry, kIOBSDNameKey) as? String ?? name
                canGo = canGo || property(entry, kIOMediaEjectableKey) as? Bool == true
            }
            if let place = (property(entry, "Protocol Characteristics") as? [String: Any])?["Physical Interconnect Location"] as? String {
                canGo = canGo || place != "Internal"
            }
            var parent: io_registry_entry_t = 0
            IORegistryEntryGetParentEntry(entry, kIOServicePlane, &parent)
            IOObjectRelease(entry)
            entry = parent
        }
        return canGo ? name : nil
    }

    private static func property(_ entry: io_registry_entry_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, nil, 0)?.takeRetainedValue()
    }

    /// The processes with a file open on a volume, or working in a folder of it: what
    /// `lsof` would say, in a tenth of the time.
    static func users(of path: String) -> [Int32] {
        let flags = UInt32(PROC_LISTPIDSPATH_PATH_IS_VOLUME | PROC_LISTPIDSPATH_EXCLUDE_EVTONLY)
        let size = proc_listpidspath(UInt32(PROC_ALL_PIDS), 0, path, flags, nil, 0)
        guard size > 0 else { return [] }
        var pids = [Int32](repeating: 0, count: Int(size) / MemoryLayout<Int32>.stride + 64)
        let filled = proc_listpidspath(UInt32(PROC_ALL_PIDS), 0, path, flags, &pids,
                                       Int32(pids.count * MemoryLayout<Int32>.stride))
        return pids.prefix(Int(max(filled, 0)) / MemoryLayout<Int32>.stride).filter { $0 > 0 }
    }

    static func holder(_ pid: Int32) -> DiskEjector.Holder? {
        guard let facts = ProcessFacts.of(pid), let path = facts.path else { return nil }
        let app = AppUsage.identity(forExecutable: path)
        if app.path.hasSuffix(".app") { return .init(id: app.path, name: app.name, process: facts) }
        // A shell says little by itself: the window it is in says where to look.
        var parent = facts.parentPID, host: String?
        for _ in 0..<8 where parent > 1 && host == nil {
            guard let above = ProcessFacts.of(parent) else { break }
            if let path = above.path, case let app = AppUsage.identity(forExecutable: path), app.path.hasSuffix(".app") {
                host = app.name
            }
            parent = above.parentPID
        }
        return .init(id: "\(path):\(pid)", name: facts.name.isEmpty ? app.name : facts.name, host: host, process: facts)
    }
}
