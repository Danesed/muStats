import Foundation

/// What the helper last said, parsed rather than raw. `mode` is the SMC's own per-fan
/// mode byte — 0 automatic, 1 manual, 3 system-managed — exposed because "is the
/// override really on" is a question only the hardware can answer.
public struct FanStatus: Sendable, Equatable {
    public struct Fan: Sendable, Equatable, Identifiable {
        public var index: Int
        public var rpm: Int
        public var mode: Int
        public var id: Int { index }

        public init(index: Int, rpm: Int, mode: Int) {
            self.index = index
            self.rpm = rpm
            self.mode = mode
        }
    }

    public var engaged: Bool
    public var fans: [Fan]
    public var error: String?

    public init(engaged: Bool, fans: [Fan], error: String? = nil) {
        self.engaged = engaged
        self.fans = fans
        self.error = error
    }
}

/// The app's end of the fan helper connection.
///
/// The connection is the lease: the helper returns the fans to automatic when its
/// last client goes away, so this object holds the socket open for as long as it
/// exists rather than connecting per command. All I/O happens on one serial queue
/// with deadlines, because a root daemon that stops answering must cost the app a
/// state row and nothing else — never a hang.
public final class FanControlClient: @unchecked Sendable {

    public enum Failure: Error, Equatable {
        /// No daemon answers at the socket: not installed, or installed and not running.
        case unreachable
        case malformedResponse
    }

    private let socketPath: String
    private let queue = DispatchQueue(label: "muStats.fancontrol", qos: .utility)
    private var fd: Int32 = -1
    private var buffer = Data()
    /// Reused for every read: a fresh 4 KB array per poll was an allocation per
    /// status line, three seconds apart, for the whole time the tab is open.
    private var chunk = [UInt8](repeating: 0, count: 4096)

    public init(socketPath: String = "/var/run/muStats-fanhelper.sock") {
        self.socketPath = socketPath
    }

    deinit {
        if fd >= 0 { close(fd) }
    }

    /// The shared deadlines. A local root daemon answers in milliseconds when it
    /// answers at all — but a first engagement can legitimately take seconds while
    /// thermalmonitord yields, which is why commands get the long rope.
    private static let statusTimeout: TimeInterval = 2
    private static let commandTimeout: TimeInterval = 15

    // MARK: Commands

    /// Throws rather than returning bool: the panel distinguishes "the helper is not
    /// there" from "the helper refused", and they read as different sentences.
    public func engageMax(completion: @escaping @MainActor (Result<Void, Error>) -> Void) {
        command("max") { completion($0.flatMap(Self.acknowledged)) }
    }

    public func releaseAuto(completion: @escaping @MainActor (Result<Void, Error>) -> Void) {
        command("auto") { completion($0.flatMap(Self.acknowledged)) }
    }

    /// The helper's one-word success is "ok"; anything beginning "error" is the
    /// refusal, carried in words because the panel shows it as written.
    private static func acknowledged(_ text: String) -> Result<Void, Error> {
        if text == "ok" { return .success(()) }
        if text.hasPrefix("error ") {
            return .failure(NSError(domain: "muStats.fancontrol", code: 1,
                                    userInfo: [NSLocalizedDescriptionKey: String(text.dropFirst(6))]))
        }
        return .failure(Failure.malformedResponse)
    }

    public func status(completion: @escaping @MainActor (Result<FanStatus, Error>) -> Void) {
        command("status", timeout: Self.statusTimeout) { result in
            let mapped = result.flatMap { text -> Result<FanStatus, Error> in
                guard let status = Self.parseStatus(text) else {
                    return .failure(Failure.malformedResponse)
                }
                return .success(status)
            }
            completion(mapped)
        }
    }

    private func command(_ text: String, timeout: TimeInterval = FanControlClient.commandTimeout,
                         completion: @escaping @MainActor (Result<String, Error>) -> Void) {
        queue.async { [self] in
            let result = Result<String, Error> {
                try self.roundtrip(text, timeout: timeout)
            }
            Task { @MainActor in completion(result) }
        }
    }

    // MARK: Wire

    private func roundtrip(_ text: String, timeout: TimeInterval) throws -> String {
        if fd < 0 { try connect() }
        do {
            try write(text)
            return try readResponse(timeout: timeout)
        } catch {
            // One retry on a fresh connection: the daemon may have restarted under
            // us, and a stale fd is the ordinary case, not a failure worth reporting.
            disconnect()
            try connect()
            try write(text)
            return try readResponse(timeout: timeout)
        }
    }

    private func connect() throws {
        disconnect()
        let sock = socket(AF_UNIX, SOCK_STREAM, 0)
        guard sock >= 0 else { throw Failure.unreachable }
        // A write to a helper that has just gone away must be an error here, not a
        // SIGPIPE that ends the whole app.
        var on: Int32 = 1
        setsockopt(sock, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = socketPath.utf8CString
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (i, byte) in pathBytes.enumerated() where i < raw.count {
                raw[i] = UInt8(bitPattern: byte)
            }
        }
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let connected = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(sock, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else {
            close(sock)
            throw Failure.unreachable
        }
        fd = sock
        buffer = Data()
    }

    private func disconnect() {
        if fd >= 0 { close(fd) }
        fd = -1
        buffer = Data()
    }

    private func write(_ text: String) throws {
        var data = Data((text + "\n").utf8)
        let sent = data.withUnsafeMutableBytes { raw -> Int in
            guard let base = raw.baseAddress else { return 0 }
            return Darwin.write(fd, base, raw.count)
        }
        guard sent == data.count else { throw Failure.unreachable }
    }

    /// Reads until the lone "." line that ends every response. poll() before every
    /// read, so a dead daemon is a timeout error rather than a thread stuck forever.
    private func readResponse(timeout: TimeInterval) throws -> String {
        let deadline = Date().addingTimeInterval(timeout)
        var lines: [String] = []
        while Date() < deadline {
            if let response = drainLines(&lines) { return response }
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let remaining = max(0, Int(deadline.timeIntervalSinceNow * 1000))
            let ready = poll(&pfd, 1, Int32(min(remaining, 500)))
            guard ready != 0 else { continue }
            let count = chunk.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return 0 }
                return Darwin.read(fd, base, raw.count)
            }
            guard count > 0 else { throw Failure.unreachable }
            buffer.append(contentsOf: chunk[0..<count])
            if let response = drainLines(&lines) { return response }
        }
        throw Failure.unreachable
    }

    /// Consumes complete lines from the buffer into `lines`. Returns the joined
    /// response once the terminator line arrives.
    private func drainLines(_ lines: inout [String]) -> String? {
        while let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) {
            let line = String(decoding: buffer.prefix(upTo: newline), as: UTF8.self)
            buffer = buffer.suffix(from: buffer.index(after: newline))
            if line == "." {
                let joined = lines.joined(separator: "\n")
                lines = []
                return joined
            }
            lines.append(line)
        }
        return nil
    }

    // MARK: Parsing

    /// The helper's status lines: "state max", "error …", "fan0 1723 1".
    static func parseStatus(_ text: String) -> FanStatus? {
        var engaged = false
        var error: String?
        var fans: [FanStatus.Fan] = []
        var sawState = false
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: " ")
            guard let first = parts.first else { continue }
            switch first {
            case "state":
                sawState = true
                engaged = parts.dropFirst().first == "max"
            case "error":
                error = parts.dropFirst().joined(separator: " ")
            default:
                if first.hasPrefix("fan"), let index = Int(first.dropFirst(3)),
                   parts.count >= 3, let rpm = Int(parts[1]), let mode = Int(parts[2]) {
                    fans.append(FanStatus.Fan(index: index, rpm: rpm, mode: mode))
                }
            }
        }
        guard sawState else { return nil }
        return FanStatus(engaged: engaged, fans: fans, error: error)
    }
}
