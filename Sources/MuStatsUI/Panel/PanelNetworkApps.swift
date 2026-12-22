import SwiftUI
import MuStatsKit

/// "Using the network": the apps that move the most, with both directions under the same
/// arrows as the module's row. Read only while it is on screen.
struct PanelNetworkApps: View {
    let network: NetworkApps
    /// Whether the panel is on screen: a closed one keeps its views for a while.
    let live: Bool

    @Environment(\.metricFormatter) private var formatter
    static let origin = PanelModule.network.rawValue + ".apps"
    private static let rateWidth: CGFloat = 62

    var body: some View {
        VStack(alignment: .leading, spacing: Design.Space.xxs + 1) {
            HStack(spacing: Design.Space.s) {
                PanelSectionLabel("Using the network")
                Spacer(minLength: Design.Space.xs)
                heading("arrow.up.right", "Upload")
                heading("arrow.down.left", "Download")
            }
            .padding(.trailing, Design.Space.s)
            if let apps = network.apps {
                let top = apps.map(\.total).max() ?? 0
                ForEach(apps) { app in
                    let subject = ProcessSubject(network: app)
                    PanelProcessRow(subject: subject, origin: Self.origin,
                                    activityMonitorTab: PanelModule.network.activityMonitorTab) { hovering, demoted in
                        row(app, subject: subject, fill: top > 0 ? app.total / top : 0, hovering: hovering, demoted: demoted)
                    }
                }
                if apps.isEmpty {
                    Text("No app is using the network.")
                        .font(Design.Text.caption)
                        .foregroundStyle(Design.Palette.secondaryText)
                }
                PanelProcessOrphanNotes(origin: Self.origin, shown: Set(apps.map(\.id)))
            } else {
                ForEach(0..<NetworkApps.shown, id: \.self) { _ in PanelProcessPlaceholder(filled: true) }
            }
        }
        .task(id: live) {
            if live { await network.watch() }
        }
    }

    private func heading(_ symbol: String, _ name: LocalizedStringKey) -> some View {
        Image(systemName: symbol)
            .font(Design.Text.micro)
            .foregroundStyle(Design.Palette.secondaryText)
            .frame(width: Self.rateWidth, alignment: .trailing)
            .accessibilityLabel(Text(name))
    }

    private func row(_ app: NetworkApp, subject: ProcessSubject, fill: Double, hovering: Bool, demoted: Bool) -> some View {
        HStack(spacing: Design.Space.s) {
            PanelProcessIconSlot(subject: subject, origin: Self.origin,
                                 activityMonitorTab: PanelModule.network.activityMonitorTab, showsMenu: hovering) {
                PanelAppIconView(icon: PanelAppIcon.icon(forKey: app.id, bundle: app.id.hasSuffix(".app") ? app.id : nil,
                                                         bundleIdentifier: nil))
            }
            Text(verbatim: app.name)
                .font(Design.Text.body)
                .foregroundStyle(Design.Palette.primaryText)
                .lineLimit(1)
                .truncationMode(.tail)
            if demoted { PanelEfficiencyMarker() }
            if app.processCount > 1 {
                Text(verbatim: "×\(app.processCount)")
                    .font(Design.Text.caption.monospacedDigit())
                    .foregroundStyle(Design.Palette.tertiaryText)
                    .lineLimit(1)
                    .fixedSize()
            }
            Spacer(minLength: Design.Space.xs)
            rate(app.upload)
            rate(app.download)
        }
        .padding(.horizontal, Design.Space.s)
        .frame(height: PanelAppBill.rowHeight)
        .background { PanelShareBar(fill: fill) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(app.name)
        .accessibilityValue(String(localized: "\(formatter.networkRate(app.download)) down, \(formatter.networkRate(app.upload)) up"))
    }

    /// Nothing moving is a dash: a column of zeros would hide the figures that count.
    private func rate(_ bytes: Double) -> some View {
        Text(verbatim: bytes < 1 ? "–" : formatter.networkRate(bytes))
            .font(Design.Text.value)
            .foregroundStyle(bytes < 1 ? Design.Palette.tertiaryText : Design.Palette.primaryText)
            .lineLimit(1)
            .frame(width: Self.rateWidth, alignment: .trailing)
    }
}

/// A row filled to its share of the row at the top.
struct PanelShareBar: View {
    let fill: Double

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: Design.Radius.control, style: .continuous)
                    .fill(Design.Palette.cardFill)
                RoundedRectangle(cornerRadius: Design.Radius.control, style: .continuous)
                    .fill(Design.Palette.primaryText.opacity(0.10))
                    .frame(width: proxy.size.width * CGFloat(min(max(fill, 0), 1)))
            }
        }
    }
}
