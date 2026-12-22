import Foundation
import Dispatch

/// The process a keep-awake session waits for: an export, a build, a download.
public struct AwaitedProcess: Codable, Hashable, Sendable, Identifiable {
    public var id: ProcessIdentity { identity }
    /// What the user knows it as.
    public var name: String
    public var identity: ProcessIdentity

    public init(name: String, identity: ProcessIdentity) {
        self.name = name
        self.identity = identity
    }
}

/// How long the Mac is kept awake.
public enum KeepAwakeSession: Equatable, Sendable {
    case off, always
    case until(Date)
    /// For as long as the process runs.
    case whileRunning(AwaitedProcess)
}

extension GeneralSettings {
    /// The three stored fields as the one choice they are. Everything that starts, ends or
    /// changes a session goes through here, so none can leave the end of another behind.
    public var keepAwakeSession: KeepAwakeSession {
        get {
            guard keepAwake else { return .off }
            if let keepAwakeWhile { return .whileRunning(keepAwakeWhile) }
            return keepAwakeUntil.map(KeepAwakeSession.until) ?? .always
        }
        set {
            keepAwake = newValue != .off
            if case .until(let end) = newValue { keepAwakeUntil = end } else { keepAwakeUntil = nil }
            if case .whileRunning(let process) = newValue { keepAwakeWhile = process } else { keepAwakeWhile = nil }
        }
    }
}

/// Says when one process ends. The kernel does the watching: nothing runs until it does.
@MainActor
final class ProcessExitWatch {
    let identity: ProcessIdentity
    private let source: DispatchSourceProcess

    /// Nil when the process has already gone, or another now has its pid.
    init?(_ identity: ProcessIdentity, onExit: @escaping @MainActor () -> Void) {
        self.identity = identity
        source = DispatchSource.makeProcessSource(identifier: identity.pid, eventMask: .exit, queue: .main)
        source.setEventHandler { MainActor.assumeIsolated(onExit) }
        source.resume()
        // Looked at after the watch is in place, so an exit between the two is not missed.
        guard ProcessIdentity.current(of: identity.pid) == identity else {
            source.cancel()
            return nil
        }
    }

    func cancel() { source.cancel() }
}
