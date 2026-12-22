import Darwin

/// The short name the kernel has for a pid, the one `ProcessRow.name` holds.
public enum ProcessName {
    public static func of(_ pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 256)
        let length = proc_name(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(cString: buffer)
    }

    /// Where its executable is, whoever it runs as.
    static func path(of pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer)
    }

    /// The process this one works for, which can be itself. Nil when macOS does not say.
    static func responsible(for pid: Int32) -> Int32? {
        guard let found = responsiblePID?(pid), found > 0 else { return nil }
        return found
    }

    /// Not in any public header, but in every macOS since 10.14 and what Activity
    /// Monitor's own grouping rests on. Without it a browser shows as its helper.
    private static let responsiblePID: (@convention(c) (pid_t) -> pid_t)? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid")
        else { return nil }
        return unsafeBitCast(symbol, to: (@convention(c) (pid_t) -> pid_t).self)
    }()
}
