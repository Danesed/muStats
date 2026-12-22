import Foundation
import IOKit
import IOKit.pwr_mgt

/// The lid of a MacBook. Shut, it cuts the Mac's own microphone off.
enum Lid {
    /// False on a Mac without one.
    static var isClosed: Bool {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        defer { IOObjectRelease(root) }
        return IORegistryEntryCreateCFProperty(root, "AppleClamshellState" as CFString, nil, 0)?
            .takeRetainedValue() as? Bool ?? false
    }

    /// Calls back on the main queue when the lid opens or closes, for as long as it lives.
    final class Watch {
        /// `kIOPMMessageClamshellStateChange`, a macro Swift does not see.
        private static let moved: UInt32 = 0xE003_4100

        private final class Box {
            let change: @MainActor () -> Void
            init(_ change: @escaping @MainActor () -> Void) { self.change = change }
        }

        private let port: IONotificationPortRef
        private let box: Unmanaged<Box>
        private var interest: io_object_t = 0

        init?(_ change: @escaping @MainActor () -> Void) {
            guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return nil }
            self.port = port
            box = .passRetained(Box(change))
            IONotificationPortSetDispatchQueue(port, .main)
            let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
            defer { IOObjectRelease(root) }
            IOServiceAddInterestNotification(port, root, kIOGeneralInterest, { context, _, message, _ in
                guard message == Watch.moved, let context else { return }
                let box = Unmanaged<Box>.fromOpaque(context).takeUnretainedValue()
                MainActor.assumeIsolated { box.change() }
            }, box.toOpaque(), &interest)
        }

        deinit {
            if interest != 0 { IOObjectRelease(interest) }
            IONotificationPortDestroy(port)
            // A message already on its way to the main queue may still need the box.
            let box = box
            DispatchQueue.main.async { box.release() }
        }
    }
}
