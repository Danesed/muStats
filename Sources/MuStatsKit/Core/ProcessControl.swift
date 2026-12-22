import Foundation
import Darwin
import CoreAudio

/// A process as the kernel tells one from the next: its pid and the instant it started.
///
/// A pid alone is a seat, not a person. The kernel hands a dead process's pid to the
/// next one that asks, so anything that acts on a pid some seconds after reading it
/// (a force quit behind a confirmation, a priority restored at quit) compares the
/// start time first, and leaves a process that merely sits in the same seat alone.
public struct ProcessIdentity: Codable, Hashable, Sendable {
    public var pid: Int32
    public var startSeconds: UInt64
    public var startMicroseconds: UInt64

    public init(pid: Int32, startSeconds: UInt64, startMicroseconds: UInt64) {
        self.pid = pid
        self.startSeconds = startSeconds
        self.startMicroseconds = startMicroseconds
    }

    /// From the start time a `ProcessRow` carries. A row without one cannot be told
    /// from its successor, so it has no identity and nothing is ever sent to it.
    public init?(pid: Int32, startTime: Date?) {
        guard let startTime, startTime.timeIntervalSince1970 > 0 else { return nil }
        let interval = startTime.timeIntervalSince1970
        let seconds = interval.rounded(.down)
        // A Double holds this century's seconds to a quarter of a microsecond, so
        // rounding gives back exactly the microseconds the collector read.
        var micro = ((interval - seconds) * 1_000_000).rounded()
        var whole = seconds
        if micro >= 1_000_000 { micro = 0; whole += 1 }
        self.init(pid: pid, startSeconds: UInt64(whole), startMicroseconds: UInt64(micro))
    }

    /// Who holds `pid` right now, or nil when nobody does.
    public static func current(of pid: Int32) -> ProcessIdentity? {
        ProcessFacts.of(pid)?.identity
    }
}

/// What the rules about a process are decided on, read in one call.
public struct ProcessFacts: Equatable, Sendable {
    public var identity: ProcessIdentity
    public var parentPID: Int32
    public var uid: uid_t
    public var name: String
    public var path: String?

    public init(identity: ProcessIdentity, parentPID: Int32 = 1, uid: uid_t, name: String, path: String? = nil) {
        self.identity = identity
        self.parentPID = parentPID
        self.uid = uid
        self.name = name
        self.path = path
    }

    public static func of(_ pid: Int32) -> ProcessFacts? {
        guard pid > 0 else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        let read = withUnsafeMutablePointer(to: &info) {
            proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, $0, size)
        }
        guard read == size, info.pbi_start_tvsec > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        return ProcessFacts(identity: ProcessIdentity(pid: pid, startSeconds: info.pbi_start_tvsec,
                                                      startMicroseconds: info.pbi_start_tvusec),
                            parentPID: Int32(bitPattern: info.pbi_ppid),
                            uid: info.pbi_uid,
                            name: ProcessName.of(pid) ?? "",
                            path: length > 0 ? String(cString: buffer) : nil)
    }
}

/// What μStats refuses to quit or slow down, whoever asks.
///
/// The one list, on purpose: a row's menu, the action behind it and the registry
/// that restores priorities all ask here, so no path can reach a process this says
/// no to.
public enum ProcessGuard {

    public enum Block: Equatable, Sendable {
        /// pid 0 and pid 1, or no pid at all.
        case kernel
        /// μStats itself: it has a Quit of its own, which also puts back what it changed.
        case ownProcess
        /// The login session stands on it.
        case session
        /// Part of macOS, running as another user.
        case system
        /// Somebody else's: the kernel would refuse the signal anyway (EPERM).
        case otherUser
    }

    /// The processes a login session cannot lose. Quitting any of them logs the user
    /// out, drops the screen or takes the desktop away, and none of them asks about
    /// unsaved work first. Finder and Dock belong to the user and would accept the
    /// signal, which is exactly why they are named: launchd restarts them, but the
    /// windows and whatever a copy was halfway through are gone. Slowing them down is
    /// refused for the same reason from the other side: the whole desktop waits on them.
    public static let sessionProcesses: Set<String> = [
        "kernel_task", "launchd", "WindowServer", "loginwindow", "Dock", "Finder", "SystemUIServer",
    ]

    /// Where macOS keeps its own daemons. One of these running as another user is the
    /// system's, not a tool the user started.
    static let systemPrefixes = ["/System/", "/usr/libexec/"]

    /// Why this process is off limits, or nil when it may be acted on.
    ///
    /// `uid` is nil only where it is not known yet, a row deciding what its menu
    /// offers; every action reads the real one and asks again before it sends anything.
    public static func block(pid: Int32, name: String, path: String?, uid: uid_t?,
                             currentUID: uid_t = getuid(), ownPID: Int32 = getpid()) -> Block? {
        guard pid > 1 else { return .kernel }
        if pid == ownPID { return .ownProcess }
        let file = path.flatMap { $0.split(separator: "/").last.map(String.init) }
        if sessionProcesses.contains(name) || file.map(sessionProcesses.contains) == true { return .session }
        if let uid, uid != currentUID {
            if let path, systemPrefixes.contains(where: path.hasPrefix) { return .system }
            return .otherUser
        }
        return nil
    }

    public static func block(_ facts: ProcessFacts, currentUID: uid_t = getuid(),
                             ownPID: Int32 = getpid()) -> Block? {
        block(pid: facts.identity.pid, name: facts.name, path: facts.path, uid: facts.uid,
              currentUID: currentUID, ownPID: ownPID)
    }

    /// The same question for a row that stands for a whole app, known by its bundle
    /// or executable path and the name the row shows.
    public static func block(appPath: String, name: String, ownBundlePath: String? = Bundle.main.bundlePath,
                             ownExecutablePath: String? = Bundle.main.executablePath) -> Block? {
        if appPath == ownBundlePath || appPath == ownExecutablePath { return .ownProcess }
        let file = appPath.split(separator: "/").last.map(String.init) ?? appPath
        let stem = file.hasSuffix(".app") ? String(file.dropLast(4)) : file
        return sessionProcesses.contains(name) || sessionProcesses.contains(stem) ? .session : nil
    }
}

/// One signal to one process, sent only to the process it was meant for.
public enum ProcessSignal {

    public enum Outcome: Equatable, Sendable {
        case sent
        /// Nobody holds the pid any more.
        case gone
        /// The pid belongs to a different process now. Nothing was sent.
        case recycled
        /// The kernel said no, with its errno.
        case refused(Int32)
    }

    /// Sends `signal` to `identity` if the pid still belongs to the process that
    /// started when `identity` says it did. The check and the signal are two calls,
    /// so a pid reused in the microseconds between them is the one case left; the
    /// seconds a confirmation takes are covered.
    public static func send(_ signal: Int32, to identity: ProcessIdentity,
                            lookup: (Int32) -> ProcessIdentity? = ProcessIdentity.current(of:),
                            kill: (Int32, Int32) -> Int32 = Darwin.kill) -> Outcome {
        guard identity.pid > 1 else { return .refused(EPERM) }
        guard let holder = lookup(identity.pid) else { return .gone }
        guard holder == identity else { return .recycled }
        guard kill(identity.pid, signal) == 0 else {
            return errno == ESRCH ? .gone : .refused(errno)
        }
        return .sent
    }

    /// Whether the process `identity` names is still running.
    public static func isAlive(_ identity: ProcessIdentity,
                               lookup: (Int32) -> ProcessIdentity? = ProcessIdentity.current(of:)) -> Bool {
        lookup(identity.pid) == identity
    }
}

/// The process table, read once when an action asks for it. Nothing here runs on a
/// timer: a row's menu item is the only caller.
public enum ProcessTable {

    public static func allPIDs() -> [Int32] {
        let capacity = Int(proc_listallpids(nil, 0))
        guard capacity > 0 else { return [] }
        // Room for the processes that start between the two calls.
        var pids = [Int32](repeating: 0, count: capacity + 64)
        let count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<Int32>.size)))
        return count > 0 ? Array(pids.prefix(count)).filter { $0 > 0 } : []
    }

    /// Every process the collector counts under one bill row: all that runs from
    /// inside a `.app`, or every instance of a plain executable. A row with no path
    /// behind it is the one process that gave it its name.
    public static func members(ofGroup path: String, leaderPID: Int32) -> [ProcessFacts] {
        guard path.hasPrefix("/") else {
            return ProcessFacts.of(leaderPID).map { $0.name == path ? [$0] : [] } ?? []
        }
        return allPIDs().compactMap { pid in
            guard let facts = ProcessFacts.of(pid), let executable = facts.path,
                  AppUsage.identity(forExecutable: executable).path == path else { return nil }
            return facts
        }
    }

    /// The members of several apps, in one pass over the process list.
    public static func members(ofGroups paths: Set<String>) -> [String: [ProcessFacts]] {
        var found: [String: [ProcessFacts]] = [:]
        for facts in allPIDs().compactMap(ProcessFacts.of) {
            guard let executable = facts.path else { continue }
            let group = AppUsage.identity(forExecutable: executable).path
            if paths.contains(group) { found[group, default: []].append(facts) }
        }
        return found
    }

    /// The live processes started, at any remove, by one of `roots`.
    public static func descendants(of roots: Set<Int32>) -> [ProcessFacts] {
        guard !roots.isEmpty else { return [] }
        let all = allPIDs().compactMap(ProcessFacts.of)
        return descendants(of: roots, in: all)
    }

    static func descendants(of roots: Set<Int32>, in all: [ProcessFacts]) -> [ProcessFacts] {
        var family = roots
        var found: [ProcessFacts] = []
        var remaining = all.filter { !roots.contains($0.identity.pid) }
        // A pid is not ordered after its parent's, so sweep until nothing joins.
        var grew = true
        while grew {
            grew = false
            remaining.removeAll { facts in
                guard family.contains(facts.parentPID) else { return false }
                family.insert(facts.identity.pid)
                found.append(facts)
                grew = true
                return true
            }
        }
        return found
    }
}

/// Which processes are sending sound to an output right now, as Core Audio lists
/// them. Asked once, when a row is about to be slowed down; an empty answer on a
/// macOS without the list means "unknown", and the copy says audio may stutter.
public enum AudioActivity {
    public static func outputPIDs() -> Set<Int32> {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var list = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &list, 0, nil, &size) == noErr, size > 0 else { return [] }
        var objects = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &list, 0, nil, &size, &objects) == noErr else { return [] }
        var playing = Set<Int32>()
        for object in objects.prefix(Int(size) / MemoryLayout<AudioObjectID>.size) {
            var running = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyIsRunningOutput,
                                                     mScope: kAudioObjectPropertyScopeGlobal,
                                                     mElement: kAudioObjectPropertyElementMain)
            var flag: UInt32 = 0
            var flagSize = UInt32(MemoryLayout<UInt32>.size)
            guard AudioObjectGetPropertyData(object, &running, 0, nil, &flagSize, &flag) == noErr,
                  flag != 0 else { continue }
            var owner = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyPID,
                                                   mScope: kAudioObjectPropertyScopeGlobal,
                                                   mElement: kAudioObjectPropertyElementMain)
            var pid: pid_t = 0
            var pidSize = UInt32(MemoryLayout<pid_t>.size)
            if AudioObjectGetPropertyData(object, &owner, 0, nil, &pidSize, &pid) == noErr, pid > 0 {
                playing.insert(pid)
            }
        }
        return playing
    }
}
