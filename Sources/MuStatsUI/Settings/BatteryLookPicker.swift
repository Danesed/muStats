import SwiftUI
import MuStatsKit

/// The battery drawings side by side, each made by the view that draws the menu bar: on
/// battery, then on the charger.
struct BatteryLookPicker: View {
    @Binding var look: BatteryLook
    let showsPercentage: Bool

    /// Older systems draw the outlined one themselves.
    private static var looks: [BatteryLook] {
        BatteryLook.allCases.filter { $0 != .outline || MenuBarContentView.drawsSolidBattery }
    }

    var body: some View {
        LookGrid(looks: Self.looks, look: $look, label: \.label) { item, charging in
            Self.model(item, showsPercentage: showsPercentage, charging: charging)
        }
    }

    private static func model(_ look: BatteryLook, showsPercentage: Bool, charging: Bool) -> MenuBarRenderModel {
        var snapshot = SystemSnapshot()
        snapshot.power = .value(PowerSnapshot(hasBattery: true, percentage: 65, isCharging: charging, isPluggedIn: charging))
        var menuBar = MenuBarSettings(items: [MenuBarItemConfig(metric: .battery, style: .battery)])
        menuBar.batteryLook = look
        menuBar.showsBatteryPercentage = showsPercentage
        return MenuBarRenderModel(snapshot: snapshot, history: MetricHistory(),
                                  settings: MuStatsKit.Settings(menuBar: menuBar), isStale: false)
    }
}

/// The Wi-Fi drawings: on Wi-Fi, then on a hotspot.
struct WiFiLookPicker: View {
    @Binding var look: WiFiLook
    let showsPercentage: Bool

    var body: some View {
        LookGrid(looks: WiFiLook.allCases, look: $look, label: \.label) { item, isHotspot in
            Self.model(item, showsPercentage: showsPercentage, isHotspot: isHotspot)
        }
    }

    private static func model(_ look: WiFiLook, showsPercentage: Bool, isHotspot: Bool) -> MenuBarRenderModel {
        var wifi = WiFiInfo(rssi: -68)
        wifi.isHotspot = isHotspot
        var snapshot = SystemSnapshot()
        snapshot.network = .value(NetworkSnapshot(connectionType: .wifi, wifi: wifi))
        var menuBar = MenuBarSettings(items: [MenuBarItemConfig(metric: .wifi, style: .wifi)])
        menuBar.wifiLook = look
        menuBar.showsWiFiPercentage = showsPercentage
        return MenuBarRenderModel(snapshot: snapshot, history: MetricHistory(),
                                  settings: MuStatsKit.Settings(menuBar: menuBar), isStale: false)
    }
}

/// A tile per drawing, each with the drawing in two states.
private struct LookGrid<Look: Hashable & Identifiable>: View {
    let looks: [Look]
    @Binding var look: Look
    let label: (Look) -> String
    let model: (Look, Bool) -> MenuBarRenderModel

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Design.Space.s), count: 3),
                  spacing: Design.Space.s) {
            ForEach(looks) { item in
                Button { look = item } label: { tile(item) }
                    .buttonStyle(PressableButtonStyle(isFelt: false))
                    .accessibilityLabel(Text(localizing: label(item)))
                    .accessibilityAddTraits(item == look ? .isSelected : [])
            }
        }
        .padding(.vertical, Design.Space.xs)
    }

    private func previews(_ item: Look) -> some View {
        HStack(spacing: Design.Space.xs) {
            MenuBarPreview(model: model(item, false))
            MenuBarPreview(model: model(item, true))
        }
        .fixedSize()
    }

    private func tile(_ item: Look) -> some View {
        let shape = RoundedRectangle(cornerRadius: Design.Radius.control, style: .continuous)
        return VStack(spacing: Design.Space.xs) {
            // Two wide drawings with their numbers are smaller, so the tile keeps its width.
            ViewThatFits(in: .horizontal) {
                previews(item)
                previews(item).scaleEffect(0.8).frame(width: 130)
            }
            .frame(height: 24)
            Text(localizing: label(item))
                .font(.callout)
                .foregroundStyle(item == look ? Design.Palette.primaryText : Design.Palette.secondaryText)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Design.Space.s)
        .background(Design.Palette.controlFill.opacity(0.7), in: shape)
        .overlay { if item == look { shape.strokeBorder(Color.accentColor, lineWidth: 2) } }
        .contentShape(shape)
    }
}
