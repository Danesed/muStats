import SwiftUI
import MuStatsKit

/// The extras: whether their tab is in the panel, which ones it has and in what order,
/// and the switches themselves, so one left out of the panel can still be turned off.
struct ExtrasPane: View {
    let settings: SettingsStore
    /// Absent in the offscreen renderer: every device reads as connected.
    var powerTools: PowerTools?

    @State private var hidesIcons = false

    var body: some View {
        Form {
            PanelTabSections(isShown: settings.binding(\.panel.showsExtras)) {
                PanelElementList(settings: settings, items: settings.settings.panel.orderedExtras,
                                 hidden: \.hiddenExtras, order: \.extraOrder) { ($0.label, $0.symbolName) }
            }

            Section {
                ForEach(PanelExtra.allCases) { extra in
                    switch extra {
                    case .outputOrder:
                        Toggle(isOn: settings.binding(\.general.keepsOutputOrder)) { words(extra) }
                        if settings.settings.general.keepsOutputOrder {
                            AudioOrderList(settings: settings, list: \.outputOrder, connected: powerTools?.outputOrder.connected)
                        }
                    case .microphoneOrder:
                        Toggle(isOn: settings.binding(\.general.keepsMicrophoneOrder)) { words(extra) }
                        if settings.settings.general.keepsMicrophoneOrder {
                            AudioOrderList(settings: settings, list: \.microphoneOrder, connected: powerTools?.microphoneOrder.connected)
                        }
                    case .centerBalance:
                        Toggle(isOn: settings.binding(\.general.centersBalance)) { words(extra) }
                    case .blockMusic:
                        Toggle(isOn: settings.binding(\.general.blocksMusic)) { words(extra) }
                    case .hideDesktopIcons:
                        Toggle(isOn: Binding(get: { hidesIcons }, set: { hidesIcons = $0; DesktopIcons.areHidden = $0 })) { words(extra) }
                    case .lockKeyboard:
                        LabeledContent { Button("Lock") { KeyboardLock.shared.lock() } } label: { words(extra) }
                    }
                }
            } header: {
                Text("On or Off")
            } footer: {
                SettingsFootnote("Drag a device to move it. Click it to never use it automatically. A device you choose by hand stays in use. "
                                 + "An extra that is on stays on when it is hidden. Lock Keyboard can have a key combination in Shortcuts.")
            }
        }
        .settingsFormStyle()
        .onAppear { hidesIcons = DesktopIcons.areHidden }
    }

    private func words(_ extra: PanelExtra) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(localizing: extra.label)
            Text(localizing: extra.note)
                .font(.callout)
                .foregroundStyle(Design.Palette.secondaryText)
        }
    }
}

/// The speakers or the microphones, the one to prefer first.
private struct AudioOrderList: View {
    let settings: SettingsStore
    let list: WritableKeyPath<GeneralSettings, [RankedDevice]>
    let connected: Set<String>?

    var body: some View {
        let devices = settings.settings.general[keyPath: list]
        let ready = devices.filter { !$0.isSkipped }.map(\.uid)
        // By identifier, so a device that is renamed or skipped is still the same row.
        ArrangeList(items: devices.map(\.uid), rowHeight: 30, font: .body,
                    entry: { uid in
                        let device = devices.first { $0.uid == uid }
                        return .init(title: device?.name ?? "", symbol: device?.kind.symbol ?? "hifispeaker",
                                     note: connected?.contains(uid) ?? true ? nil : "Not connected",
                                     isOn: device?.isSkipped == false, isLocked: ready == [uid])
                    },
                    toggle: { uid in
                        settings.update {
                            guard let index = $0.general[keyPath: list].firstIndex(where: { $0.uid == uid }) else { return }
                            $0.general[keyPath: list][index].isSkipped.toggle()
                        }
                    },
                    reorder: { next in
                        settings.update { settings in
                            settings.general[keyPath: list] = next.compactMap { uid in
                                settings.general[keyPath: list].first { $0.uid == uid }
                            }
                        }
                    })
    }
}

private extension RankedDevice.Kind {
    var symbol: String {
        switch self {
        case .mac: "laptopcomputer"
        case .headphones: "headphones"
        case .monitor: "display"
        case .phone: "iphone"
        case .other: "hifispeaker"
        }
    }
}
