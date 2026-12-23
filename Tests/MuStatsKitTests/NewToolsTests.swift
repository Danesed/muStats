import Foundation
import Testing
@testable import MuStatsKit
@testable import MuStatsUI

@MainActor
private func temporaryStore() -> SettingsStore {
    SettingsStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent("muStatsTools-\(UUID().uuidString)"))
}

@Suite("Microphone")
@MainActor
struct MicrophoneMuteTests {
    /// A Mac with two microphones and an iPhone that has no mute.
    private final class Room {
        var devices = [Microphone(uid: "built-in", name: "MacBook Pro", isDefault: true),
                       Microphone(uid: "iphone", name: "iPhone", isDefault: false)]
        var volumes = ["built-in": 0.6, "usb": 0.8]
        var muted: Set<String> = []
        var change: (() -> Void)?
        var watches = 0

        var wires: MicrophoneMute.Wires {
            .init(devices: { [self] in devices },
                  mute: { [self] uid in
                      guard let volume = volumes[uid] else { return nil }
                      let before = muted.contains(uid) ? 0 : volume
                      muted.insert(uid)
                      return before
                  },
                  unmute: { [self] uid, volume in
                      muted.remove(uid)
                      volumes[uid] = volume
                  },
                  watch: { [self] _, handler in
                      watches += 1
                      change = handler
                      return [NSObject()]
                  })
        }
    }

    @Test("Mutes every microphone, says which one cannot be, and gives each its volume back")
    func mutes() {
        let room = Room(), store = temporaryStore()
        let microphone = MicrophoneMute(settings: store, wires: room.wires)
        microphone.apply()
        #expect(room.muted.isEmpty && room.watches == 0)

        microphone.toggle()
        microphone.apply()
        #expect(room.muted == ["built-in"])
        #expect(microphone.open == ["iPhone"])
        #expect(store.settings.general.microphoneVolumes == ["built-in": 0.6])

        microphone.toggle()
        microphone.apply()
        #expect(room.muted.isEmpty)
        #expect(room.volumes["built-in"] == 0.6)
        #expect(microphone.open.isEmpty)
        #expect(store.settings.general.microphoneVolumes.isEmpty)
    }

    @Test("A microphone plugged in while muted is muted too, and one opened by an app is shut again")
    func follows() {
        let room = Room(), store = temporaryStore()
        let microphone = MicrophoneMute(settings: store, wires: room.wires)
        microphone.toggle()
        microphone.apply()
        room.devices.append(.init(uid: "usb", name: "USB", isDefault: true))
        room.change?()
        #expect(room.muted == ["built-in", "usb"])
        #expect(room.watches == 2)
        room.muted.remove("built-in")
        room.change?()
        #expect(room.muted == ["built-in", "usb"])
        // The volume kept is the user's, not the zero of the second time.
        #expect(store.settings.general.microphoneVolumes == ["built-in": 0.6, "usb": 0.8])
        #expect(room.watches == 2)
    }

    @Test("Quitting opens the microphones, and a crash while muted does not lose the volumes")
    func quits() {
        let room = Room(), store = temporaryStore()
        store.update {
            $0.general.microphoneMuted = true
            $0.general.microphoneVolumes = ["built-in": 0.6]
        }
        room.muted = ["built-in"]
        let microphone = MicrophoneMute(settings: store, wires: room.wires)
        microphone.apply()
        #expect(store.settings.general.microphoneVolumes == ["built-in": 0.6])
        microphone.stop()
        #expect(room.muted.isEmpty)
        #expect(!store.settings.general.microphoneMuted)
        // Restoring General must not leave a microphone shut with no way back.
        microphone.toggle()
        microphone.apply()
        store.resetSection(.general)
        #expect(store.settings.general.microphoneMuted)
        #expect(!store.settings.general.microphoneVolumes.isEmpty)
        store.resetToDefaults()
        microphone.apply()
        #expect(room.muted.isEmpty)
        #expect(room.volumes["built-in"] == 0.6)
    }

    @Test("The pill is the glyph alone, or a word where the glyphs are off")
    func pill() throws {
        var general = GeneralSettings()
        #expect(MenuBarToolPill.pills(general: general, state: nil, now: Date()).isEmpty)
        general.microphoneMuted = true
        let pill = try #require(MenuBarToolPill.pills(general: general, state: nil, now: Date()).first)
        #expect(pill.symbolName == "mic.slash.fill" && pill.text.isEmpty)
        #expect(pill.withoutIcon.symbolName.isEmpty && !pill.withoutIcon.text.isEmpty)
    }
}

@Suite("Ejecting disks")
@MainActor
struct DiskEjectorTests {
    private final class Desk: @unchecked Sendable {
        private let lock = NSLock()
        private var _disks: [DiskEjector.Disk] = [.init(id: "disk4", volumes: [.init(path: "/Volumes/T7")]),
                                                  .init(id: "disk6", volumes: [.init(path: "/Volumes/A"), .init(path: "/Volumes/B")])]
        private var _holders: [DiskEjector.Holder] = []
        private var _tries = 0
        var refusal: DiskEjector.Refusal?
        var holders: [DiskEjector.Holder] {
            get { lock.withLock { _holders } }
            set { lock.withLock { _holders = newValue } }
        }
        var tries: Int { lock.withLock { _tries } }

        var wires: DiskEjector.Wires {
            .init(disks: { [self] in lock.withLock { _disks } },
                  eject: { [self] disk in
                      lock.withLock {
                          _tries += 1
                          if !_holders.isEmpty { return .init(words: "busy") }
                          if let refusal { return refusal }
                          _disks.removeAll { $0.id == disk.id }
                          return nil
                      }
                  },
                  holders: { [self] _ in holders },
                  holder: { $0 == 77 ? Self.system : nil },
                  pause: .milliseconds(5))
        }

        static func holder(_ id: String, _ name: String, uid: uid_t = getuid()) -> DiskEjector.Holder {
            .init(id: id, name: name, process: .init(identity: .init(pid: 4_000, startSeconds: 1, startMicroseconds: 0),
                                                    uid: uid, name: name, path: id))
        }
        static let preview = holder("/Applications/Some Viewer.app", "Some Viewer")
        static let system = holder("/usr/libexec/mds_stores", "mds_stores", uid: 0)
    }

    @Test("A free disk goes, and is said to have gone for a moment")
    func free() async {
        let ejector = DiskEjector(wires: Desk().wires)
        await ejector.look()
        #expect(ejector.entries.map(\.disk.name) == ["T7", "A, B"])
        await ejector.eject("disk4")
        #expect(ejector.entries.first?.phase == .ejected)
        await ejector.look()
        #expect(ejector.entries.contains { $0.id == "disk4" && $0.phase == .ejected })
        await ejector.look()
        await ejector.look()
        #expect(ejector.entries.map(\.id) == ["disk6"])
    }

    @Test("A disk in use names the apps, and goes by itself when they have quit")
    func held() async {
        let desk = Desk()
        desk.holders = [Desk.system, Desk.preview]
        let ejector = DiskEjector(wires: desk.wires)
        await ejector.look()
        await ejector.eject("disk4")
        // What macOS does on the disk is not worth a line beside an app.
        #expect(ejector.entries.first?.phase == .held([Desk.preview]))
        await ejector.look()
        #expect(desk.tries == 1)
        desk.holders = []
        await ejector.look()
        #expect(ejector.entries.first { $0.id == "disk4" }?.phase == .ejected)
        #expect(desk.tries == 2)
    }

    @Test("Held only by macOS, it tries again a few times and no more")
    func system() async {
        let desk = Desk()
        desk.holders = [Desk.system]
        #expect(Desk.system.isSystem && !Desk.preview.isSystem)
        let ejector = DiskEjector(wires: desk.wires)
        await ejector.look()
        await ejector.eject("disk4")
        for _ in 0..<12 { await ejector.look() }
        #expect(desk.tries == 6)
        #expect(ejector.entries.first?.phase == .held([Desk.system]))
    }

    @Test("A refusal with nobody behind it is said in macOS's words, or by the one macOS names")
    func refused() async {
        let desk = Desk()
        desk.refusal = .init(words: "No.")
        let ejector = DiskEjector(wires: desk.wires)
        await ejector.look()
        await ejector.eject("disk4")
        #expect(ejector.entries.first?.phase == .refused("No."))
        desk.refusal = .init(words: "No.", dissenter: 77)
        await ejector.eject("disk4")
        #expect(ejector.entries.first?.phase == .held([Desk.system]))
    }

    @Test("Eject All ejects them all")
    func all() async {
        let ejector = DiskEjector(wires: Desk().wires)
        await ejector.look()
        await ejector.ejectAll()
        #expect(ejector.entries.allSatisfy { $0.phase == .ejected })
        #expect(ejector.entries.count == 2)
    }

    @Test("The disk the Mac runs on is not one to eject")
    func builtIn() {
        for disk in ExternalDisks.mounted() {
            #expect(disk.volumes.allSatisfy { $0.path.hasPrefix("/Volumes/") })
        }
    }
}

@Suite("Choosing the tools")
@MainActor
struct PanelToolTests {
    @Test("Every tool is there until it is hidden, in an order that outlives new tools")
    func order() throws {
        var panel = PanelSettings()
        #expect(panel.visibleTools == PanelTool.allCases.filter(\.isAvailable))
        panel.toolOrder = [.disks, .keepAwake]
        panel.hiddenTools = [.sound]
        #expect(Array(panel.orderedTools.prefix(2)) == [.disks, .keepAwake])
        #expect(Set(panel.orderedTools) == Set(PanelTool.allCases.filter(\.isAvailable)))
        #expect(!panel.visibleTools.contains(.sound))

        let back = try JSONDecoder().decode(PanelSettings.self, from: JSONEncoder().encode(panel))
        #expect(back == panel)
        // A tool this build does not know drops out and takes nothing with it.
        let odd = try JSONDecoder().decode(PanelSettings.self, from: Data(#"{"toolOrder":["teleport","cable"],"hiddenTools":["teleport","fans"]}"#.utf8))
        #expect(odd.toolOrder == [.cable] && odd.hiddenTools == [.fans])
    }

    @Test("Tiles fill four columns, a small one going back to the space an earlier row left")
    func rows() {
        let sizes: [PanelTool: ToolSize] = [.keepAwake: .medium, .monitors: .large, .fans: .medium, .sound: .small]
        func rows(_ tools: [PanelTool]) -> [[PanelTool]] { ToolGrid.rows(tools) { sizes[$0] ?? .small } }
        #expect(rows([.keepAwake, .monitors, .fans]) == [[.keepAwake, .fans], [.monitors]])
        #expect(rows([.sound, .keepAwake, .fans, .cable]) == [[.sound, .keepAwake, .cable], [.fans]])
        #expect(rows([]) == [])
        // A full row and one stretched to the edge are both as wide as the panel's cards.
        let frames = ToolGrid.frames([.keepAwake, .monitors, .fans, .disks], height: 60) { sizes[$0] ?? .small }
        #expect(frames[.fans]?.minX == frames[.keepAwake].map { $0.maxX + ToolGrid.gap })
        #expect(frames[.monitors]?.minY == 60 + ToolGrid.gap)
        for tool in [PanelTool.fans, .monitors, .disks] {
            #expect(abs((frames[tool]?.maxX ?? 0) - ToolGrid.width) < 0.01)
        }
    }

    @Test("A size is kept, and one a tool cannot have is not taken")
    func sizes() throws {
        var panel = PanelSettings()
        #expect(panel.size(of: .monitors) == .large && panel.size(of: .fans) == .medium)
        panel.toolSizes = [.fans: .small, .cable: .small]
        #expect(panel.size(of: .fans) == .small && panel.size(of: .cable) == .medium)
        let back = try JSONDecoder().decode(PanelSettings.self, from: JSONEncoder().encode(panel))
        #expect(back == panel)
        let odd = try JSONDecoder().decode(PanelSettings.self, from: Data(#"{"toolSizes":{"teleport":"small","fans":"huge","sound":"small"}}"#.utf8))
        #expect(odd.toolSizes == [.sound: .small])
    }

    @Test("A tile takes the place of the one it is dropped on, and its corner finds the nearest size")
    func arranging() {
        let order: [PanelTool] = [.keepAwake, .fans, .sound, .disks]
        #expect(ToolGridEditor.moving(.keepAwake, onto: .sound, in: order) == [.fans, .sound, .keepAwake, .disks])
        #expect(ToolGridEditor.moving(.disks, onto: .fans, in: order) == [.keepAwake, .disks, .fans, .sound])
        #expect(ToolGridEditor.size(of: .fans, from: .medium, pulled: 10) == .medium)
        #expect(ToolGridEditor.size(of: .fans, from: .medium, pulled: 120) == .large)
        #expect(ToolGridEditor.size(of: .fans, from: .medium, pulled: -80) == .small)
        #expect(ToolGridEditor.size(of: .cable, from: .medium, pulled: -80) == .medium)
        #expect(ToolGridEditor.next(after: .large, of: .fans) == .small)
    }

    @Test("A row held between two places is over the nearer one, and never outside the list")
    func slots() {
        typealias List = ArrangeList<PanelTool>
        #expect(List.slot(origin: 2, travel: 15, height: 32, count: 6) == 2)
        #expect(List.slot(origin: 2, travel: 17, height: 32, count: 6) == 3)
        #expect(List.slot(origin: 2, travel: -900, height: 32, count: 6) == 0)
        #expect(List.slot(origin: 2, travel: 900, height: 32, count: 6) == 5)
    }

    @Test("Restoring Tools brings them all back; restoring Panel leaves them alone")
    func reset() {
        let store = temporaryStore()
        store.update {
            $0.panel.toolOrder = [.cable]
            $0.panel.hiddenTools = [.fans]
            $0.panel.toolSizes = [.fans: .small]
            $0.general.microphoneMuted = true
        }
        store.resetSection(.panel)
        #expect(store.settings.panel.toolOrder == [.cable] && store.settings.panel.hiddenTools == [.fans])
        #expect(store.settings.panel.toolSizes == [.fans: .small])
        store.resetSection(.tools)
        #expect(store.settings.panel.toolSizes.isEmpty)
        #expect(store.settings.panel.toolOrder.isEmpty && store.settings.panel.hiddenTools.isEmpty)
        #expect(!store.settings.general.microphoneMuted)
    }

    @Test("Every moustache has the same curves, so one can turn into the next")
    func moustaches() {
        for style in Moustache.allCases {
            #expect(style.points.count == 32, "\(style)")
            #expect(MoustacheShape(style).path(in: CGRect(x: 0, y: 0, width: 24, height: 10)).boundingRect.width > 14)
        }
    }

    @Test("The trackpad stays quiet when the user says so, and a lever does not rattle")
    func haptics() {
        let (perform, isEnabled) = (Haptics.perform, Haptics.isEnabled)
        defer { (Haptics.perform, Haptics.isEnabled) = (perform, isEnabled) }
        var felt: [Haptics.Strength] = []
        Haptics.perform = { felt.append($0) }
        Haptics.isEnabled = { false }
        let start = ContinuousClock.now + .seconds(60)
        Haptics.tap()
        Haptics.move(.firm, at: start)
        #expect(felt.isEmpty)
        Haptics.isEnabled = { true }
        Haptics.move(at: start)
        Haptics.move(.firm, at: start + .milliseconds(40))
        #expect(felt == [.light])
        Haptics.move(.firm, at: start + .milliseconds(150))
        // A button is never held back by a lever.
        Haptics.tap()
        #expect(felt == [.light, .firm, .light])
    }

    @Test("A lever is felt lightly at each stop and firmly where it lands")
    func lever() {
        func taps(from position: Double, _ stops: [Int]) -> String {
            var touch = LeverTouch(from: position, last: 9)
            var felt = stops.compactMap { touch.moved(to: $0) }
            if touch.released() { felt.append(.firm) }
            return felt.map { $0 == .firm ? "F" : "l" }.joined()
        }
        #expect(taps(from: 0, [0, 1, 2, 3]) == "lllF")
        #expect(taps(from: 6, [7, 8, 9]) == "llF")
        #expect(taps(from: 2, [2, 1, 0]) == "lF")
        // Only pressed: nothing took. Back where it was: nothing new to land on.
        #expect(taps(from: 0, [0]).isEmpty)
        #expect(taps(from: 4, [4, 5, 4]) == "ll")
        // Into the end and out again: the end, then the place it stays.
        #expect(taps(from: 7, [8, 9, 8]) == "lFlF")
        // A countdown between two stops is on neither.
        #expect(taps(from: 4.6, [5]) == "lF")
    }
}
