import AppKit
import SwiftUI
import Testing
@testable import MuStatsKit
@testable import MuStatsUI

extension PanelWindowSuites {
    /// The editor under a real mouse: events go to a window nobody sees.
    @Suite("Arranging the tools by hand")
    @MainActor
    struct ToolGridEditorTests {
        /// Waits for what an event does, 5 seconds at most.
        private func settled(_ isDone: () -> Bool) async -> Bool {
            let end = ContinuousClock.now + .seconds(5)
            while !isDone(), ContinuousClock.now < end { try? await Task.sleep(for: .milliseconds(10)) }
            return isDone()
        }

        @MainActor
        private final class Desk {
            let store = SettingsStore(directory: FileManager.default.temporaryDirectory
                .appendingPathComponent("muStatsGrid-\(UUID().uuidString)"))
            let window: NSWindow
            private let inset: CGFloat = 20

            init() {
                store.update {
                    $0.panel.toolOrder = [.keepAwake, .microphone, .fans, .disks]
                    $0.panel.toolSizes[.keepAwake] = .medium
                }
                window = NSWindow(contentRect: NSRect(x: -4_000, y: -4_000, width: ToolGrid.width + 40, height: 600),
                                  styleMask: .borderless, backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.contentView = NSHostingView(rootView: ToolGridEditor(settings: store)
                    .padding(inset).frame(maxHeight: .infinity, alignment: .top))
                window.orderFrontRegardless()
            }

            /// A point of a tile, from its top left corner, in the window.
            func point(_ tool: PanelTool, x: CGFloat, y: CGFloat) -> NSPoint {
                let panel = store.settings.panel
                let frame = ToolGrid.frames(panel.visibleTools, height: ToolGridEditor.tileHeight, size: panel.size)[tool]!
                let top = inset + Design.Space.xs
                return NSPoint(x: inset + frame.minX + (x < 0 ? frame.width + x : x),
                               y: 600 - top - frame.minY - (y < 0 ? frame.height + y : y))
            }

            func send(_ type: NSEvent.EventType, _ point: NSPoint) async {
                window.sendEvent(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                                    timestamp: ProcessInfo.processInfo.systemUptime,
                                                    windowNumber: window.windowNumber, context: nil,
                                                    eventNumber: 0, clickCount: 1, pressure: 1)!)
                try? await Task.sleep(for: .milliseconds(20))
            }

            func drag(from start: NSPoint, to end: NSPoint) async {
                await send(.leftMouseDown, start)
                for step in 1...10 {
                    let share = CGFloat(step) / 10
                    await send(.leftMouseDragged, NSPoint(x: start.x + (end.x - start.x) * share,
                                                          y: start.y + (end.y - start.y) * share))
                }
                await send(.leftMouseUp, end)
                try? await Task.sleep(for: .milliseconds(50))
            }
        }

        @Test("Dragged onto another, a tile takes its place, and is felt on the way")
        func moves() async {
            let desk = Desk()
            defer { desk.window.close() }
            let (perform, isEnabled) = (Haptics.perform, Haptics.isEnabled)
            defer { (Haptics.perform, Haptics.isEnabled) = (perform, isEnabled) }
            var felt = 0
            Haptics.perform = { _ in felt += 1 }
            Haptics.isEnabled = { true }
            try? await Task.sleep(for: .milliseconds(100))
            let before = desk.store.settings.panel.visibleTools
            await desk.drag(from: desk.point(.keepAwake, x: 60, y: 28), to: desk.point(before[1], x: 60, y: 28))
            #expect(await settled { desk.store.settings.panel.visibleTools == [before[1], before[0]] + before.dropFirst(2) })
            #expect(felt >= 1)
        }

        @Test("Its corner pulled inward makes it small; the minus takes it out")
        func resizes() async {
            let desk = Desk()
            defer { desk.window.close() }
            try? await Task.sleep(for: .milliseconds(100))
            let corner = desk.point(.keepAwake, x: -10, y: 10)
            await desk.drag(from: corner, to: NSPoint(x: corner.x - 95, y: corner.y))
            #expect(await settled { desk.store.settings.panel.size(of: .keepAwake) == .small })
            #expect(desk.store.settings.panel.visibleTools.first == .keepAwake)

            // Clicked, the corner goes to the next size, and nothing is left in the hand.
            let next = desk.point(.keepAwake, x: -10, y: 10)
            await desk.send(.leftMouseDown, next)
            await desk.send(.leftMouseUp, next)
            #expect(await settled { desk.store.settings.panel.size(of: .keepAwake) == .medium })

            let minus = desk.point(.keepAwake, x: 3, y: 3)
            await desk.send(.leftMouseDown, minus)
            await desk.send(.leftMouseUp, minus)
            #expect(await settled { desk.store.settings.panel.hiddenTools == [.keepAwake] })
        }

        @Test("The chip on the Microphone tile takes the keys that mute, and not a bare letter")
        func records() async throws {
            let store = SettingsStore(directory: FileManager.default.temporaryDirectory
                .appendingPathComponent("muStatsKeys-\(UUID().uuidString)"))
            let window = NSWindow(contentRect: NSRect(x: -4_000, y: -4_000, width: 200, height: 60),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: ShortcutRecorderField(action: .muteMicrophone, settings: store, isChip: true)
                .frame(width: 200, height: 60))
            window.orderFrontRegardless()
            defer { window.close() }
            try await Task.sleep(for: .milliseconds(100))
            func press(_ type: NSEvent.EventType) {
                window.sendEvent(NSEvent.mouseEvent(with: type, location: NSPoint(x: 100, y: 30), modifierFlags: [], timestamp: 0,
                                                    windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                                    clickCount: 1, pressure: 1)!)
            }
            func key(_ flags: NSEvent.ModifierFlags) {
                NSApplication.shared.sendEvent(NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber,
                    context: nil, characters: "m", charactersIgnoringModifiers: "m", isARepeat: false, keyCode: 46)!)
            }
            press(.leftMouseDown)
            try await Task.sleep(for: .milliseconds(30))
            press(.leftMouseUp)
            try await Task.sleep(for: .milliseconds(100))
            #expect(await settled { ShortcutRecorderField.isListening })
            key([])
            #expect(store.settings.shortcuts.bindings[.muteMicrophone] == nil)
            key([.control, .option])
            let kept = try #require(store.settings.shortcuts.bindings[.muteMicrophone])
            #expect(ShortcutDisplay.string(for: kept) == "⌃⌥M")
            #expect(!ShortcutRecorderField.isListening)
        }

        @Test("Only the disc switches a tool: a press beside it brings out the lever")
        func disc() async throws {
            var switched = 0, expanded = 0
            let window = NSWindow(contentRect: NSRect(x: -4_000, y: -4_000, width: 181, height: 48),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: ToolCard {
                ToolHeader(symbol: "fan.fill", title: "Fans", value: "Auto", lit: false, action: { switched += 1 })
            }
            .environment(\.toolIsCompact, true)
            .environment(\.toolExpansion, ToolExpansion(isOpen: false) { expanded += 1 })
            .frame(width: 181, height: 48))
            window.orderFrontRegardless()
            defer { window.close() }
            try await Task.sleep(for: .milliseconds(100))
            func click(_ x: CGFloat, _ y: CGFloat = 24) async throws {
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    window.sendEvent(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: y), modifierFlags: [], timestamp: 0,
                                                        windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                                        clickCount: 1, pressure: 1)!)
                    try await Task.sleep(for: .milliseconds(30))
                }
            }
            try await click(26)
            #expect(await settled { switched == 1 } && expanded == 0)
            // Beside, above and before the disc, the name, the middle, the arrow, the very edge.
            let places: [(CGFloat, CGFloat)] = [(43, 24), (26, 44), (5, 24), (58, 24), (110, 24), (158, 24), (178, 24)]
            for (index, (x, y)) in places.enumerated() {
                try await click(x, y)
                try await Task.sleep(for: .milliseconds(50))
                #expect(await settled { expanded == index + 1 } && switched == 1, "at \(x), \(y)")
            }
        }
    }
}
