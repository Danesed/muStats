import Darwin
import Foundation
import Observation

/// What an app moves over the network now, with everything it runs counted in.
public struct NetworkApp: Identifiable, Equatable, Sendable {
    /// The `.app`, or the executable of a process outside one.
    public var id: String
    public var name: String
    public var processCount: Int
    /// Its busiest process, for an action that needs one.
    public var leaderPID: Int32
    /// Bytes a second.
    public var download: Double
    public var upload: Double

    public var total: Double { download + upload }

    public init(id: String, name: String, processCount: Int = 1, leaderPID: Int32 = 0, download: Double, upload: Double) {
        self.id = id
        self.name = name
        self.processCount = processCount
        self.leaderPID = leaderPID
        self.download = download
        self.upload = upload
    }
}

/// The apps that use the network, followed only while somebody looks at the list.
@Observable @MainActor
public final class NetworkApps {
    public nonisolated static let shown = 4

    /// Nil until the first reading, two seconds after the list comes on screen.
    public private(set) var apps: [NetworkApp]?
    private var isSample = false

    public init() {}

    public func watch() async {
        guard !isSample else { return }
        apps = nil
        var ranking = NetworkRanking()
        while !Task.isCancelled {
            for await traffic in Nettop.samples() {
                let now = ranking.take(traffic, count: Self.shown)
                if now != apps { apps = now }
            }
            // It ended by itself, which it should not do.
            try? await Task.sleep(for: .seconds(10))
        }
    }

    /// Renderer only.
    public func show(_ apps: [NetworkApp]) {
        self.apps = apps
        isSample = true
    }
}

/// Keeps the rows from trading places every two seconds. Traffic comes in bursts, so the
/// order follows what each app moved lately, and the figures say what it moves now.
struct NetworkRanking {
    private var known: [String: NetworkApp] = [:]
    private var recent: [String: Double] = [:]

    mutating func take(_ apps: [NetworkApp], count: Int) -> [NetworkApp] {
        for id in known.keys {
            known[id]?.download = 0
            known[id]?.upload = 0
        }
        for app in apps { known[app.id] = app }
        for (id, app) in known {
            let weight = (recent[id] ?? 0) / 2 + app.total
            recent[id] = weight
            if weight < 1 {
                known[id] = nil
                recent[id] = nil
            }
        }
        let order = known.values.sorted { a, b in
            let (x, y) = (recent[a.id] ?? 0, recent[b.id] ?? 0)
            return x != y ? x > y : a.id < b.id
        }
        return Array(order.prefix(count))
    }
}

/// What one process moved, in bytes a second.
struct ProcessTraffic: Equatable, Sendable {
    var pid: Int32
    var download: Double
    var upload: Double
}

/// `nettop`, the one tool macOS tells the traffic of each process to, kept running on a
/// terminal of its own while somebody reads.
///
/// It needs the terminal twice. It holds its output back when it writes to anything else,
/// and it spins on a whole core when it has none to read from. For the same reason it must
/// never be left behind, not even by a crash: a shell waits on a pipe from here and stops
/// it when the pipe closes, whoever closes it.
final class Nettop: @unchecked Sendable {
    static let interval = 2

    /// A reading every two seconds. The tool stops with the task that reads.
    static func samples() -> AsyncStream<[NetworkApp]> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let nettop = Nettop(continuation)
            continuation.onTermination = { _ in nettop.stop() }
            nettop.queue.async { nettop.start() }
        }
    }

    private let queue = DispatchQueue(label: "muStats.nettop", qos: .utility)
    private let continuation: AsyncStream<[NetworkApp]>.Continuation
    private let leash = Pipe()
    private var source: DispatchSourceRead?
    private var reader = NettopReader()
    private var pending: DispatchWorkItem?
    private var isOver = false

    private init(_ continuation: AsyncStream<[NetworkApp]>.Continuation) { self.continuation = continuation }

    private static let command = "/usr/bin/nettop -P -x -n -d -t external -J bytes_in,bytes_out -L 0 -s \(interval)"
        + " <&1 2>/dev/null & read x; kill -9 $!"

    private func start() {
        guard !isOver else { return }
        // Never this process's controlling terminal: closing that would end the app.
        let near = posix_openpt(O_RDWR | O_NOCTTY)
        guard near >= 0 else { return end() }
        _ = fcntl(near, F_SETFD, FD_CLOEXEC)
        let source = DispatchSource.makeReadSource(fileDescriptor: near, queue: queue)
        source.setCancelHandler { close(near) }
        source.setEventHandler { [weak self] in self?.read(near) }
        source.activate()
        self.source = source

        guard grantpt(near) == 0, unlockpt(near) == 0, let name = ptsname(near) else { return end() }
        let far = open(name, O_RDWR | O_NOCTTY | O_CLOEXEC)
        guard far >= 0 else { return end() }
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = ["-c", Self.command]
        shell.standardInput = leash
        shell.standardOutput = FileHandle(fileDescriptor: far, closeOnDealloc: true)
        shell.standardError = FileHandle.nullDevice
        // Holds on to this object until the shell is gone, so there is somebody to see it go.
        shell.terminationHandler = { _ in self.stop() }
        do { try shell.run() } catch { end() }
    }

    private func read(_ terminal: Int32) {
        var bytes = [UInt8](repeating: 0, count: 8_192)
        let count = Darwin.read(terminal, &bytes, bytes.count)
        guard count > 0 else { return end() }
        reader.take(String(decoding: bytes.prefix(count), as: UTF8.self))
        // A reading comes in a few pieces at once, and nothing says which is the last.
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let traffic = self.reader.reading(over: Double(Self.interval)) else { return }
            self.continuation.yield(Self.apps(of: traffic, owner: Self.owner))
        }
        pending = work
        queue.asyncAfter(deadline: .now() + .milliseconds(150), execute: work)
    }

    func stop() { queue.async { self.end() } }

    private func end() {
        guard !isOver else { return }
        isOver = true
        pending?.cancel()
        source?.cancel()
        source = nil
        try? leash.fileHandleForWriting.close()
        continuation.finish()
    }

    // MARK: Whose traffic it is

    static func apps(of traffic: [ProcessTraffic], owner: (Int32) -> (pid: Int32, path: String)?) -> [NetworkApp] {
        var apps: [String: NetworkApp] = [:]
        var most: [String: Double] = [:]
        for process in traffic {
            guard let owner = owner(process.pid) else { continue }
            let identity = AppUsage.identity(forExecutable: owner.path)
            var app = apps[identity.path] ?? NetworkApp(id: identity.path, name: identity.name, processCount: 0,
                                                        download: 0, upload: 0)
            app.processCount += 1
            app.download += process.download
            app.upload += process.upload
            let moved = process.download + process.upload
            if moved > most[identity.path] ?? -1 {
                most[identity.path] = moved
                app.leaderPID = owner.pid
            }
            apps[identity.path] = app
        }
        return Array(apps.values)
    }

    /// Safari's traffic is that of a system service, which the user does not know: a
    /// service of the system is counted with the app it works for.
    private static func owner(of pid: Int32) -> (pid: Int32, path: String)? {
        guard let path = ProcessName.path(of: pid) else { return nil }
        guard path.hasPrefix("/System/"), !path.hasPrefix("/System/Applications/"),
              let app = ProcessName.responsible(for: pid), app != pid, let its = ProcessName.path(of: app)
        else { return (pid, path) }
        return (app, its)
    }
}

/// Reads what `nettop` prints: a line of headings, then `time,name.pid,in,out,` for each
/// process, with what it moved since the line of headings before.
struct NettopReader {
    private var rest = ""
    private var headings = 0
    private var rows: [ProcessTraffic] = []

    mutating func take(_ text: String) {
        rest += text
        let lines = rest.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        rest = lines.last.map(String.init) ?? ""
        for line in lines.dropLast() {
            if line.contains("bytes_in") {
                headings += 1
                rows = []
            } else if let row = Self.row(line) {
                rows.append(row)
            }
        }
    }

    /// The processes that moved something. Nil for the first reading, which counts each
    /// connection from its start and not over the interval.
    func reading(over seconds: Double) -> [ProcessTraffic]? {
        guard headings > 1 else { return nil }
        return rows.map { .init(pid: $0.pid, download: $0.download / seconds, upload: $0.upload / seconds) }
    }

    /// Read from the end: a name can hold commas and dots of its own.
    private static func row(_ line: Substring) -> ProcessTraffic? {
        let fields = line.split(separator: ",", omittingEmptySubsequences: false)
        guard fields.count >= 5, let received = Double(fields[fields.count - 3]), let sent = Double(fields[fields.count - 2]),
              received + sent > 0, let last = fields[fields.count - 4].split(separator: ".").last, let pid = Int32(last)
        else { return nil }
        return .init(pid: pid, download: received, upload: sent)
    }
}
