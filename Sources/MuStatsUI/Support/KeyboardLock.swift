import AppKit
import SwiftUI
import MuStatsKit

/// Ignores the keyboard while it is wiped, behind black screens that also show the dust.
///
/// It asks for no permission: μStats takes the front in the mode a kiosk uses, where macOS
/// itself holds back the app switcher, Force Quit and the Dock, and drops every key that
/// reaches it. The keys macOS answers before any app, such as volume and brightness, still
/// work.
///
/// The way out is the pointer, held for a moment on the lock. It also ends by itself, so a
/// Mac whose trackpad does not answer is not stuck.
@MainActor
public final class KeyboardLock {
    public static let shared = KeyboardLock()

    static let limit: TimeInterval = 5 * 60

    public private(set) var isLocked = false
    /// The panel gets out of the way, and gives the front back to the app behind it.
    public var onLock: () -> Void = {}

    private var windows: [NSWindow] = []
    private var keys: Any?
    private var observers: [NSObjectProtocol] = []
    private var timeout: Task<Void, Never>?
    private var optionsBefore: NSApplication.PresentationOptions = []
    private var appBefore: NSRunningApplication?

    public func lock() {
        guard !isLocked, !NSScreen.screens.isEmpty else { return }
        onLock()
        isLocked = true
        optionsBefore = NSApp.presentationOptions
        appBefore = NSWorkspace.shared.frontmostApplication
        keys = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { _ in nil }
        cover()
        front()

        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.front() }
            },
            center.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.cover() }
            },
        ]
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.limit))
            if !Task.isCancelled { self?.unlock() }
        }
    }

    public func unlock() {
        guard isLocked else { return }
        isLocked = false
        timeout?.cancel()
        timeout = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        if let keys { NSEvent.removeMonitor(keys) }
        keys = nil
        NSApp.presentationOptions = optionsBefore
        let closing = windows
        windows = []
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.25
            closing.forEach { $0.animator().alphaValue = 0 }
        } completionHandler: {
            MainActor.assumeIsolated { closing.forEach { $0.orderOut(nil) } }
        }
        appBefore?.activate()
        appBefore = nil
    }

    /// Something else took the front, a notification or a panel of the system: take it back.
    private func front() {
        guard isLocked else { return }
        NSApp.activate(ignoringOtherApps: true)
        NSApp.presentationOptions = [.hideDock, .hideMenuBar, .disableAppleMenu, .disableProcessSwitching,
                                     .disableForceQuit, .disableHideApplication]
        windows.first?.makeKeyAndOrderFront(nil)
    }

    /// A black window on each screen, the lock on the one with the pointer.
    private func cover() {
        guard isLocked else { return }
        windows.forEach { $0.orderOut(nil) }
        let pointer = NSEvent.mouseLocation
        let main = NSScreen.screens.first { NSMouseInRect(pointer, $0.frame, false) } ?? NSScreen.main
        windows = NSScreen.screens.sorted { $0 == main && $1 != main }.map { screen in
            let window = KeyboardLockWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.level = .screenSaver
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            window.backgroundColor = .black
            window.animationBehavior = .none
            if screen == main {
                window.contentView = NSHostingView(rootView: KeyboardLockView(end: Date().addingTimeInterval(Self.limit)) {
                    [weak self] in self?.unlock()
                })
            }
            window.setFrame(screen.frame, display: true)
            window.orderFrontRegardless()
            return window
        }
        windows.first?.makeKey()
    }
}

private final class KeyboardLockWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// The lock in the middle of the black: held, a ring fills around it, with a tick for every
/// tenth of the way.
struct KeyboardLockView: View {
    let end: Date
    var progress: Double?
    let unlock: () -> Void

    static let holdTime = 1.2
    private static let steps = 12

    @State private var held = 0
    @State private var hold: Task<Void, Never>?

    private var share: Double { progress ?? Double(held) / Double(Self.steps) }

    var body: some View {
        VStack(spacing: 28) {
            ZStack {
                Circle().stroke(.white.opacity(0.16), lineWidth: 5)
                Circle().trim(from: 0, to: share)
                    .stroke(.white, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Image(systemName: share >= 1 ? "lock.open.fill" : "lock.fill")
                    .font(.system(size: 30, weight: .medium))
                    .foregroundStyle(.white)
                    .contentTransition(.symbolEffect(.replace))
            }
            .frame(width: 108, height: 108)
            .scaleEffect(share > 0 ? 0.94 : 1)
            .contentShape(Circle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { _ in begin() }.onEnded { _ in letGo() })
            .accessibilityElement()
            .accessibilityLabel("Unlock the keyboard")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default, unlock)

            VStack(spacing: 6) {
                Text("Keyboard locked").font(.system(size: 22, weight: .semibold)).foregroundStyle(.white)
                Text("Hold the lock with the pointer to finish.").foregroundStyle(.white.opacity(0.7))
            }
            Text("Unlocks by itself in \(Text(timerInterval: Date()...max(end, Date()), countsDown: true))")
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(.white.opacity(0.45))
        }
        .font(.system(size: 14))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black)
        .environment(\.colorScheme, .dark)
    }

    private func begin() {
        guard hold == nil else { return }
        Haptics.tap()
        hold = Task {
            while held < Self.steps {
                try? await Task.sleep(for: .seconds(Self.holdTime / Double(Self.steps)))
                guard !Task.isCancelled else { return }
                withAnimation(.linear(duration: Self.holdTime / Double(Self.steps))) { held += 1 }
                Haptics.tick()
            }
            Haptics.success()
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }
            unlock()
        }
    }

    private func letGo() {
        guard held < Self.steps else { return }
        hold?.cancel()
        hold = nil
        withAnimation(.spring(duration: 0.3)) { held = 0 }
    }
}
