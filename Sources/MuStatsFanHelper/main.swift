import Foundation
import IOKit

// muStatsFanHelper — the only part of μStats that ever runs as root, because the SMC
// refuses fan writes from anyone else (kIOReturnNotPrivileged, enforced per-key by
// the firmware; no entitlement changes that).
//
// Installed as a LaunchDaemon by the app, which talks to it over a unix socket.
// The protocol is deliberately narrow: "set N", "max", "auto", "status", "ping".
// The one number it takes is a share, 1 to 100, of each fan's own range between the
// minimum and maximum the fan reports: no RPM from anyone, so no client can ask a fan
// for a speed it was not built for. There is no "write this SMC key" command and
// there never will be.
//
// Two safety properties shape everything below.
//
// Manual mode latches: the SMC keeps the last commanded target after the client
// goes away, and there is no deadman timer in the firmware. So the engagement is
// owned by the connection — when the last client disconnects, for any reason
// including the app crashing, the fans go back to automatic here, and a crashed
// keeper can never leave a Mac screaming or, worse, silent and hot.
//
// The system argues back: thermalmonitord reclaims the fans on wake and can clamp
// a target even in manual mode. So while maximum is engaged the writes are repeated
// every two seconds, which is what the long-standing fan control apps all ended up
// doing. The engagement is a lease the helper renews, not a bit set once.

let socketPath = ProcessInfo.processInfo.environment["MUSTATS_FANHELPER_SOCKET"]
    ?? "/var/run/muStats-fanhelper.sock"
let label = "com.danesed.muStats.fanhelper"

// MARK: - SMC transport

/// The 80-byte AppleSMC request/reply block, written by raw offset because Swift
/// makes no layout promise the kernel would honour. Command 5 reads, 6 writes.
final class SMC {
    private enum Layout {
        static let size = 80
        static let key = 0
        static let dataSize = 28
        static let dataType = 32
        static let result = 40
        static let command = 42
        static let payload = 48
    }

    private var connection: io_connect_t = 0
    private let request = UnsafeMutableRawPointer.allocate(byteCount: Layout.size, alignment: 1)
    private let reply = UnsafeMutableRawPointer.allocate(byteCount: Layout.size, alignment: 1)

    static func fourChar(_ s: String) -> UInt32 {
        var v: UInt32 = 0
        for c in s.utf8 { v = (v << 8) | UInt32(c) }
        return v
    }

    func open() -> Bool {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return false }
        return IOServiceOpen(service, mach_task_self_, 0, &connection) == kIOReturnSuccess
    }

    /// One transaction. False when the kernel call fails or the firmware answers
    /// non-zero — 0x84 unknown key, 0x86 read-only, 0x82 refused.
    @discardableResult
    private func transact(key: UInt32, command: UInt8, dataSize: UInt32 = 0,
                          payload: [UInt8] = []) -> Bool {
        memset(request, 0, Layout.size)
        request.storeBytes(of: key, toByteOffset: Layout.key, as: UInt32.self)
        request.storeBytes(of: dataSize, toByteOffset: Layout.dataSize, as: UInt32.self)
        request.storeBytes(of: command, toByteOffset: Layout.command, as: UInt8.self)
        for (i, byte) in payload.enumerated() where i < 32 {
            request.storeBytes(of: byte, toByteOffset: Layout.payload + i, as: UInt8.self)
        }
        var replySize = Layout.size
        let kr = IOConnectCallStructMethod(connection, 2, request, Layout.size, reply, &replySize)
        guard kr == kIOReturnSuccess, replySize == Layout.size else { return false }
        return reply.loadUnaligned(fromByteOffset: Layout.result, as: UInt8.self) == 0
    }

    func keyExists(_ name: String) -> Bool {
        transact(key: SMC.fourChar(name), command: 9)
    }

    func readUInt8(_ name: String) -> UInt8? {
        guard transact(key: SMC.fourChar(name), command: 5, dataSize: 1) else { return nil }
        return reply.loadUnaligned(fromByteOffset: Layout.payload, as: UInt8.self)
    }

    func readFloat(_ name: String) -> Float? {
        guard transact(key: SMC.fourChar(name), command: 5, dataSize: 4) else { return nil }
        var bits: UInt32 = 0
        for i in 0..<4 {
            bits |= UInt32(reply.loadUnaligned(fromByteOffset: Layout.payload + i, as: UInt8.self)) << (8 * i)
        }
        return Float(bitPattern: bits)
    }

    func writeUInt8(_ name: String, _ value: UInt8) -> Bool {
        transact(key: SMC.fourChar(name), command: 6, dataSize: 1, payload: [value])
    }

    func writeFloat(_ name: String, _ value: Float) -> Bool {
        // Little-endian IEEE-754 on Apple Silicon — not the Intel fpe2 fixed point.
        let bits = value.bitPattern
        return transact(key: SMC.fourChar(name), command: 6, dataSize: 4, payload: [
            UInt8(truncatingIfNeeded: bits),
            UInt8(truncatingIfNeeded: bits >> 8),
            UInt8(truncatingIfNeeded: bits >> 16),
            UInt8(truncatingIfNeeded: bits >> 24),
        ])
    }
}

// MARK: - Fan control

struct Fan {
    let index: Int
    /// `F0Md` on most Apple Silicon firmware, `F0md` on some late macOS 26 ones —
    /// probed, never assumed.
    let modeKey: String
    let targetKey: String
    let actualKey: String
    let minRPM: Float
    let maxRPM: Float
}

/// The fan state machine. Everything runs on the one poll loop's thread, so there
/// are no races to describe: socket events and the reassert timer interleave, they
/// never overlap.
final class FanControl {
    private let smc = SMC()
    private(set) var fans: [Fan] = []
    private var ftstExists = false
    /// The share of each fan's range being held, 1 to 100; 0 is automatic.
    private(set) var percent = 0
    var engaged: Bool { percent > 0 }
    /// Set when the last engage attempt failed; read back by "status" so the app can
    /// say why instead of silently showing automatic.
    private(set) var lastError: String?

    func setup() -> Bool {
        guard smc.open() else { return false }
        guard let count = smc.readUInt8("FNum"), count > 0 else { return false }
        ftstExists = smc.keyExists("Ftst")
        var found: [Fan] = []
        for i in 0..<Int(count) {
            let upper = "F\(i)Md"
            let lower = "F\(i)md"
            let modeKey = smc.keyExists(upper) ? upper : (smc.keyExists(lower) ? lower : nil)
            guard let modeKey,
                  smc.keyExists("F\(i)Tg"),
                  let maxRPM = smc.readFloat("F\(i)Mx"), maxRPM > 0 else { continue }
            // The minimum is optional: a fan that does not report one starts at 0.
            let minRPM = min(max(smc.readFloat("F\(i)Mn") ?? 0, 0), maxRPM)
            found.append(Fan(index: i, modeKey: modeKey, targetKey: "F\(i)Tg",
                             actualKey: "F\(i)Ac", minRPM: minRPM, maxRPM: maxRPM))
        }
        fans = found
        return !found.isEmpty
    }

    /// The speed a fan is held at for the current share: its minimum plus that share
    /// of the way to its maximum.
    func target(_ fan: Fan) -> Float {
        percent >= 100 ? fan.maxRPM : fan.minRPM + (fan.maxRPM - fan.minRPM) * Float(percent) / 100
    }

    /// Manual mode on every fan, at `share` of its range. The order is load-bearing
    /// and validated against real hardware by the fan control projects this follows:
    /// mode before target, because the target key is an input only in manual mode,
    /// and the Ftst unlock before the mode write when thermalmonitord is holding the
    /// fans in system mode 3. A fan that refuses sends every fan back to automatic:
    /// half the fans held by hand and half by the system is a state nobody asked for.
    func engage(share: Int) -> String? {
        percent = min(max(share, 1), 100)
        for fan in fans {
            if smc.readUInt8(fan.modeKey) != 1, !writeManual(fan) {
                return fail("the SMC refused manual mode for fan \(fan.index)")
            }
            if !smc.writeFloat(fan.targetKey, target(fan)) {
                return fail("the SMC refused the speed for fan \(fan.index)")
            }
        }
        // Writes land asynchronously: verify after a short settle, with tolerance
        // because the firmware quantises the float it stores.
        usleep(400_000)
        for fan in fans {
            let wanted = target(fan)
            guard let mode = smc.readUInt8(fan.modeKey), mode == 1,
                  let stored = smc.readFloat(fan.targetKey),
                  abs(stored - wanted) <= max(2, fan.maxRPM * 0.02) else {
                return fail("fan \(fan.index) did not take the speed")
            }
        }
        lastError = nil
        return nil
    }

    private func fail(_ message: String) -> String {
        releaseAuto()
        lastError = message
        return message
    }

    private func writeManual(_ fan: Fan) -> Bool {
        // Fast path first: on firmware that allows it, no unlock is needed, and the
        // unlock is not free — while Ftst is held the platform's own thermal manager
        // is told to stand down, so it is held for as short a time as possible.
        if smc.writeUInt8(fan.modeKey, 1) {
            usleep(150_000)
            if smc.readUInt8(fan.modeKey) == 1 { return true }
        }
        guard ftstExists else { return false }
        guard smc.writeUInt8("Ftst", 1) else { return false }
        // thermalmonitord yields over seconds, not milliseconds. Retry the write
        // while it lets go; ten seconds is the outer bound the field reports agree on.
        for _ in 0..<100 {
            usleep(100_000)
            if smc.writeUInt8(fan.modeKey, 1), smc.readUInt8(fan.modeKey) == 1 {
                return true
            }
        }
        return false
    }

    /// Everything back to the system. Mode first, then the unlock — the reverse
    /// order is a documented silent failure.
    func releaseAuto() {
        for fan in fans {
            _ = smc.writeUInt8(fan.modeKey, 0)
        }
        usleep(150_000)
        if ftstExists, smc.readUInt8("Ftst") == 1 {
            _ = smc.writeUInt8("Ftst", 0)
        }
        percent = 0
    }

    /// The two-second lease renewal. Mode and target are rewritten because the
    /// firmware can clamp a manual target and wake resets the unlock; whatever the
    /// system did, the intention is restated.
    func reassert() {
        guard engaged else { return }
        if ftstExists, smc.readUInt8("Ftst") == 0 {
            _ = smc.writeUInt8("Ftst", 1)
        }
        for fan in fans {
            if smc.readUInt8(fan.modeKey) != 1 {
                _ = writeManual(fan)
            }
            let wanted = target(fan)
            if let stored = smc.readFloat(fan.targetKey), abs(stored - wanted) > 1 {
                _ = smc.writeFloat(fan.targetKey, wanted)
            }
        }
    }

    /// Hand the fans back to the system if any of them is still in manual mode.
    func releaseIfLatched() {
        if fans.contains(where: { smc.readUInt8($0.modeKey) == 1 }) {
            releaseAuto()
        }
    }

    func status() -> String {
        var parts = [engaged ? "state set \(percent)" : "state auto"]
        if let lastError { parts.append("error \(lastError)") }
        for fan in fans {
            let rpm = smc.readFloat(fan.actualKey).map { Int($0.rounded()) } ?? -1
            let mode = smc.readUInt8(fan.modeKey) ?? 255
            parts.append("fan\(fan.index) \(rpm) \(mode) \(Int(fan.minRPM.rounded())) \(Int(fan.maxRPM.rounded()))")
        }
        return parts.joined(separator: "\n")
    }
}

// MARK: - Install

/// Self-installation, run once with administrator privileges through the app:
/// copies this binary next to the system's privileged helpers and registers the
/// LaunchDaemon. Done by the binary itself so the install is one osascript call
/// with nothing to quote but a path.
func installSelf() -> Int32 {
    let binary = "/Library/PrivilegedHelperTools/muStatsFanHelper"
    let plistPath = "/Library/LaunchDaemons/\(label).plist"
    do {
        let selfPath = Bundle.main.executablePath ?? CommandLine.arguments[0]
        if selfPath != binary {
            if FileManager.default.fileExists(atPath: binary) {
                try FileManager.default.removeItem(atPath: binary)
            }
            try FileManager.default.copyItem(atPath: selfPath, toPath: binary)
        }
        // copyItem carries the source file's owner along, and the source lives in a
        // user-writable bundle. A binary launchd runs as root must belong to root:
        // anything less is the user being able to replace what root executes.
        try FileManager.default.setAttributes([
            .posixPermissions: 0o755,
            .ownerAccountID: 0,
            .groupOwnerAccountID: 0,
        ], ofItemAtPath: binary)
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Label</key>
            <string>\(label)</string>
            <key>ProgramArguments</key>
            <array>
                <string>\(binary)</string>
            </array>
            <key>RunAtLoad</key>
            <true/>
            <key>KeepAlive</key>
            <dict>
                <key>SuccessfulExit</key>
                <false/>
            </dict>
        </dict>
        </plist>
        """
        try plist.write(toFile: plistPath, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: plistPath)
    } catch {
        FileHandle.standardError.write("install failed: \(error.localizedDescription)\n".data(using: .utf8)!)
        return 1
    }
    // Replace whatever is running under the label, then bootstrap. bootout errors
    // are fine — they mean nothing was loaded yet.
    let bootout = Process()
    bootout.executableURL = URL(fileURLWithPath: "/bin/launchctl")
    bootout.arguments = ["bootout", "system/\(label)"]
    try? bootout.run()
    bootout.waitUntilExit()
    let bootstrap = Process()
    bootstrap.executableURL = URL(fileURLWithPath: "/bin/launchctl")
    bootstrap.arguments = ["bootstrap", "system", plistPath]
    do {
        try bootstrap.run()
        bootstrap.waitUntilExit()
        return bootstrap.terminationStatus == 0 ? 0 : 1
    } catch {
        return 1
    }
}

/// The install reversed, so that wanting the helper is a decision rather than a
/// permanent consequence: the daemon is unloaded and every file it placed is
/// removed. Root again, because the files are root's.
func uninstallSelf() -> Int32 {
    let binary = "/Library/PrivilegedHelperTools/muStatsFanHelper"
    let plistPath = "/Library/LaunchDaemons/\(label).plist"
    let bootout = Process()
    bootout.executableURL = URL(fileURLWithPath: "/bin/launchctl")
    bootout.arguments = ["bootout", "system/\(label)"]
    try? bootout.run()
    bootout.waitUntilExit()
    for path in [plistPath, binary, "/var/run/muStats-fanhelper.sock"] {
        try? FileManager.default.removeItem(atPath: path)
    }
    return 0
}

// MARK: - Socket server

if CommandLine.arguments.contains("--install") {
    exit(installSelf())
}
if CommandLine.arguments.contains("--uninstall") {
    exit(uninstallSelf())
}

// A client that disconnects between its command and our answer would otherwise
// kill the daemon with SIGPIPE on the write. Dying while engaged is the one thing
// it must never do: manual mode latches, and nobody would be left to release it.
signal(SIGPIPE, SIG_IGN)

#if !arch(arm64)
// The target and maximum are written as Apple Silicon's little-endian floats. An
// Intel SMC stores them as fpe2 fixed point, and a float written there is a wrong
// speed, not an error. Until that format is written and tested, no fan is touched.
FileHandle.standardError.write("muStatsFanHelper: fan control is for Apple silicon only\n".data(using: .utf8)!)
exit(0)
#endif

let control = FanControl()
guard control.setup() else {
    // A Mac without fans (a MacBook Air) is not a failure to retry: exit cleanly,
    // and the plist's KeepAlive, which restarts only unsuccessful exits, lets it be.
    FileHandle.standardError.write("muStatsFanHelper: no controllable fans on this machine\n".data(using: .utf8)!)
    exit(0)
}
// No client can be engaged yet. A fan still in manual mode was left by a previous
// run of this daemon that died while engaged, and nobody else will release it.
control.releaseIfLatched()

unlink(socketPath)
let listenFD = socket(AF_UNIX, SOCK_STREAM, 0)
guard listenFD >= 0 else { exit(1) }

var addr = sockaddr_un()
addr.sun_family = sa_family_t(AF_UNIX)
let pathBytes = socketPath.utf8CString
withUnsafeMutableBytes(of: &addr.sun_path) { raw in
    for (i, byte) in pathBytes.enumerated() where i < raw.count {
        raw[i] = UInt8(bitPattern: byte)
    }
}
addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)

let bindResult = withUnsafePointer(to: &addr) {
    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        bind(listenFD, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
    }
}
guard bindResult == 0, listen(listenFD, 4) == 0 else {
    FileHandle.standardError.write("muStatsFanHelper: cannot listen on \(socketPath)\n".data(using: .utf8)!)
    exit(1)
}
// Admin group may command the fans; everyone else may not. There is no stable
// signing identity to check clients against in an ad-hoc distributed app, so the
// narrowness of the protocol is the boundary — and this is why there is no raw
// SMC write command.
chown(socketPath, 0, 80)
chmod(socketPath, 0o660)

/// One command connection. The fd doubles as the lease: while maximum is engaged,
/// losing every client hands the fans back to the system.
var clients: Set<Int32> = []
var buffers: [Int32: Data] = [:]
var lastReassert = Date.distantPast

func handle(_ line: String, fd: Int32) -> String {
    // "set N": the share of each fan's range, a whole number from 1 to 100 and
    // nothing else. Anything outside that is refused, not clamped, so a client bug
    // shows as an error instead of an unexpected speed.
    if line.hasPrefix("set ") {
        guard let share = Int(line.dropFirst(4)), (1...100).contains(share) else {
            return "error the speed must be a share from 1 to 100"
        }
        if control.percent == share { return "ok" }
        if let error = control.engage(share: share) { return "error \(error)" }
        return "ok"
    }
    switch line {
    case "max":
        if control.percent == 100 { return "ok" }
        if let error = control.engage(share: 100) { return "error \(error)" }
        return "ok"
    case "auto":
        control.releaseAuto()
        return "ok"
    case "status":
        return control.status()
    case "ping":
        return "ok"
    default:
        return "error unknown command"
    }
}

func send(_ fd: Int32, _ text: String) {
    var data = Data((text + "\n.\n").utf8)
    data.withUnsafeMutableBytes { raw in
        guard let base = raw.baseAddress else { return }
        _ = Darwin.write(fd, base, raw.count)
    }
}

// The one loop everything shares: the listen socket, the clients, and the lease
// renewal, all in poll(). Single-threaded by design — a race-free daemon is one
// that cannot interleave.
while true {
    var fds = [pollfd]()
    fds.append(pollfd(fd: listenFD, events: Int16(POLLIN), revents: 0))
    for fd in clients {
        fds.append(pollfd(fd: fd, events: Int16(POLLIN), revents: 0))
    }
    // Wake at least every two seconds for the lease renewal even when nothing
    // arrives; the fans' hold on maximum depends on it.
    let timeout: Int32 = control.engaged ? 2000 : 60_000
    let ready = poll(&fds, nfds_t(fds.count), timeout)

    if ready > 0 {
        if fds[0].revents & Int16(POLLIN) != 0 {
            let client = accept(listenFD, nil, nil)
            if client >= 0 {
                clients.insert(client)
                buffers[client] = Data()
            }
        }
        for entry in fds.dropFirst() where entry.revents != 0 {
            let fd = entry.fd
            var chunk = [UInt8](repeating: 0, count: 4096)
            let count = chunk.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return 0 }
                return Darwin.read(fd, base, raw.count)
            }
            if count <= 0 {
                // The client is gone — closed, quit or crashed, the kernel does not
                // say which and does not need to.
                close(fd)
                clients.remove(fd)
                buffers.removeValue(forKey: fd)
                if clients.isEmpty, control.engaged {
                    control.releaseAuto()
                }
                continue
            }
            buffers[fd, default: Data()].append(contentsOf: chunk[0..<count])
            // Every command is a few bytes. A client that sends a kilobyte without a
            // newline is not one of ours: drop it instead of growing root's memory.
            if (buffers[fd]?.count ?? 0) > 1024 {
                close(fd)
                clients.remove(fd)
                buffers.removeValue(forKey: fd)
                if clients.isEmpty, control.engaged { control.releaseAuto() }
                continue
            }
            // Commands are newline-terminated; a response ends with a lone "." line,
            // because "status" is several lines and the client needs an end marker.
            while let newline = buffers[fd]?.firstIndex(of: UInt8(ascii: "\n")) {
                let lineData = buffers[fd]!.prefix(upTo: newline)
                buffers[fd] = buffers[fd]!.suffix(from: buffers[fd]!.index(after: newline))
                let line = String(decoding: lineData, as: UTF8.self)
                    .trimmingCharacters(in: .whitespaces)
                guard !line.isEmpty else { continue }
                send(fd, handle(line, fd: fd))
            }
        }
    }

    if control.engaged, Date().timeIntervalSince(lastReassert) >= 2 {
        control.reassert()
        lastReassert = Date()
    }
}
