import AppKit

/// Keeps Apple Music shut: a Play key or a headset with nothing to play opens it.
///
/// macOS announces an app before it starts, and Music is ended there. Nothing runs between
/// one announcement and the next, and nothing at all while this is off. A Music already
/// open when this goes on is left alone.
@MainActor
public final class MusicBlocker {
    private let bundleID: String
    private var observers: [NSObjectProtocol] = []

    public init(bundleID: String = "com.apple.Music") { self.bundleID = bundleID }

    public var isOn: Bool {
        get { !observers.isEmpty }
        set {
            guard newValue != isOn else { return }
            let center = NSWorkspace.shared.notificationCenter
            guard newValue else {
                observers.forEach(center.removeObserver)
                observers = []
                return
            }
            // The second is for a launch the first was too early to end.
            observers = [NSWorkspace.willLaunchApplicationNotification, NSWorkspace.didLaunchApplicationNotification].map {
                center.addObserver(forName: $0, object: nil, queue: .main) { [bundleID] note in
                    guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                          app.bundleIdentifier == bundleID else { return }
                    app.forceTerminate()
                }
            }
        }
    }
}
