import Carbon
import Foundation
import IOKit
import Observation

/// Which app has Secure Input on. It keeps what is typed from every other app, and with it
/// the shortcuts, the text expanders and the buttons of a mouse.
///
/// An app turns it on for a password and is meant to turn it off after. macOS does not say
/// when it stays on. It is asked for while the Tools tab is on screen, and never otherwise.
@Observable @MainActor
public final class SecureInput {
    public enum Holder: Equatable, Sendable {
        case app(DiskEjector.Holder)
        /// macOS names itself, which it also does for an app that has gone on to another field.
        case system
    }

    public private(set) var holder: Holder?

    private let read: @Sendable () -> Holder?

    public convenience init() { self.init(read: Self.current) }
    init(read: @escaping @Sendable () -> Holder?) { self.read = read }

    /// Follows it for as long as the calling task runs.
    public func watch() async {
        while !Task.isCancelled {
            let read = read
            let now = await Task.detached(priority: .userInitiated) { read() }.value
            if now != holder { holder = now }
            try? await Task.sleep(for: .seconds(2))
        }
    }

    /// Renderer only.
    public func show(_ holder: Holder?) { self.holder = holder }

    @Sendable nonisolated static func current() -> Holder? {
        // One flag, and the registry only when it is up.
        guard IsSecureEventInputEnabled() else { return nil }
        guard let pid, let holder = ExternalDisks.holder(pid), !holder.isSystem || holder.host != nil else { return .system }
        return .app(holder)
    }

    private nonisolated static var pid: Int32? {
        let root = IORegistryGetRootEntry(kIOMainPortDefault)
        defer { IOObjectRelease(root) }
        let users = IORegistryEntryCreateCFProperty(root, "IOConsoleUsers" as CFString, nil, 0)?
            .takeRetainedValue() as? [[String: Any]]
        return users?.lazy.compactMap { ($0["kCGSSessionSecureInputPID"] as? NSNumber)?.int32Value }.first
    }
}
