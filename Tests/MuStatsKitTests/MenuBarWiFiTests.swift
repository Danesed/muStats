import Foundation
import Testing
@testable import MuStatsKit
@testable import MuStatsUI

@MainActor
@Suite("Wi-Fi in the menu bar")
struct MenuBarWiFiTests {
    private func model(_ look: WiFiLook = .system, percentage: Bool = false, wifi: WiFiInfo?) -> MenuBarRenderModel {
        var snapshot = SystemSnapshot()
        snapshot.network = .value(NetworkSnapshot(connectionType: .wifi, wifi: wifi))
        var menuBar = MenuBarSettings(items: [MenuBarItemConfig(metric: .wifi, style: .wifi)])
        menuBar.wifiLook = look
        menuBar.showsWiFiPercentage = percentage
        return MenuBarRenderModel(snapshot: snapshot, history: MetricHistory(),
                                  settings: Settings(menuBar: menuBar), isStale: false)
    }

    private func picture(_ model: MenuBarRenderModel) throws -> Data {
        let view = MenuBarContentView(frame: .zero)
        view.update(with: model)
        view.frame.size = view.intrinsicContentSize
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        return try #require(rep.tiffRepresentation)
    }

    @Test("every drawing tells a strong signal, a weak one, a hotspot and no connection apart",
          arguments: WiFiLook.allCases)
    func states(look: WiFiLook) throws {
        var hotspot = WiFiInfo(rssi: -55)
        hotspot.isHotspot = true
        let strong = try picture(model(look, wifi: WiFiInfo(rssi: -55)))
        #expect(try strong != picture(model(look, wifi: WiFiInfo(rssi: -90))))
        #expect(try strong != picture(model(look, wifi: hotspot)))
        #expect(try strong != picture(model(look, wifi: nil)))
    }

    @Test("the state is what the link says, in steps, and is said aloud")
    func state() throws {
        var hotspot = WiFiInfo(rssi: -61)
        hotspot.isHotspot = true
        let item = try #require(model(percentage: true, wifi: hotspot).items.first)
        #expect(item.wifi?.isHotspot == true && item.wifi?.digits == "80")
        #expect(item.accessibilityLabel.contains("Hotspot"))
        // One dBm is not a redraw.
        #expect(model(wifi: WiFiInfo(rssi: -61)).items == model(wifi: WiFiInfo(rssi: -60)).items
                || model(wifi: WiFiInfo(rssi: -61)).items.first?.wifi == model(wifi: WiFiInfo(rssi: -60)).items.first?.wifi)
        #expect(model(wifi: nil).items.first?.wifi?.isConnected == false)
    }

    @Test("the drawing and the side of the pills survive a save")
    func saved() throws {
        var settings = Settings()
        settings.menuBar.wifiLook = .ring
        settings.menuBar.showsWiFiPercentage = true
        settings.menuBar.toolsLead = true
        let read = try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(settings)).menuBar
        #expect(read.wifiLook == .ring && read.showsWiFiPercentage && read.toolsLead)
        #expect(!Settings().menuBar.toolsLead)
    }

    @Test("pills on the left ride on the first separate item, and move the readouts right")
    func pillsLead() throws {
        var settings = Settings()
        settings.general.keepAwake = true
        settings.menuBar.items = [.init(metric: .cpuUsage), .init(metric: .memoryUsage)]
        func model() -> MenuBarRenderModel {
            MenuBarRenderModel(snapshot: SnapshotFixtures.nominal, history: MetricHistory(), settings: settings, isStale: false)
        }
        func firstX() -> CGFloat? {
            let view = MenuBarContentView(frame: .zero)
            view.update(with: model())
            return stride(from: CGFloat(0), to: view.intrinsicContentSize.width, by: 1)
                .first { view.readout(atX: $0) == settings.menuBar.items[1].id }
        }
        let trailing = try #require(firstX())
        settings.menuBar.toolsLead = true
        #expect(try #require(firstX()) > trailing)
        let items = settings.menuBar.items
        #expect(StatusItemController.slice(model(), readout: items[0].id).tools.count == 1)
        #expect(StatusItemController.slice(model(), readout: items[1].id).tools.isEmpty)
    }
}
