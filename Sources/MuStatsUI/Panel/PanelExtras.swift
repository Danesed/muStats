import SwiftUI
import MuStatsKit

/// Small changes to the Mac that are on or off and have nothing else to set.
struct PanelExtras: View {
    let settings: SettingsStore

    /// The Mac's own setting, read when the tab opens.
    @State private var hidesIcons = false

    var body: some View {
        let extras = settings.settings.panel.visibleExtras
        VStack(alignment: .leading, spacing: 0) {
            ForEach(extras) { extra in
                if extra != extras.first { divider }
                ExtraRow(extra: extra, isOn: isOn(extra))
            }
        }
        .padding(.horizontal, Design.Space.l)
        .padding(.vertical, Design.Space.xs)
        .cardSurface()
        .padding(.horizontal, Design.Space.s)
        .onAppear { hidesIcons = DesktopIcons.areHidden }
    }

    private func isOn(_ extra: PanelExtra) -> Binding<Bool> {
        switch extra {
        case .outputOrder: settings.binding(\.general.keepsOutputOrder)
        case .microphoneOrder: settings.binding(\.general.keepsMicrophoneOrder)
        case .centerBalance: settings.binding(\.general.centersBalance)
        case .blockMusic: settings.binding(\.general.blocksMusic)
        case .hideDesktopIcons:
            Binding(get: { hidesIcons }, set: { hidesIcons = $0; DesktopIcons.areHidden = $0 })
        // Goes off by itself: the lock is over before the panel can be seen again.
        case .lockKeyboard:
            Binding(get: { KeyboardLock.shared.isLocked }, set: { if $0 { KeyboardLock.shared.lock() } })
        }
    }

    private var divider: some View {
        Rectangle().fill(Design.Palette.cardRim).frame(height: Design.Space.hairline)
            .padding(.leading, ToolBadge.side + Design.Space.m)
    }
}

private struct ExtraRow: View {
    let extra: PanelExtra
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            HStack(spacing: Design.Space.m) {
                ToolBadge(symbol: extra.symbolName, lit: isOn)
                VStack(alignment: .leading, spacing: 1) {
                    Text(localizing: extra.label)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Design.Palette.primaryText)
                    Text(localizing: extra.note)
                        .font(Design.Text.caption)
                        .foregroundStyle(Design.Palette.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .toggleStyle(PanelSwitchStyle())
        .padding(.vertical, Design.Space.m + 1)
    }
}

/// A switch drawn here for the reason the tabs are: the panel is not the key window, and
/// AppKit draws a switch there in its inactive grey, on or off.
private struct PanelSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: Design.Space.m) {
            configuration.label
            Spacer(minLength: Design.Space.m)
            Button { configuration.isOn.toggle() } label: {
                Capsule()
                    .fill(configuration.isOn ? Color(nsColor: .controlAccentColor) : Design.Palette.track)
                    .frame(width: 34, height: 20)
                    .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                        Circle().fill(.white).shadow(color: .black.opacity(0.25), radius: 1, y: 0.5).padding(2)
                    }
                    .contentShape(Rectangle().inset(by: -6))
                    .animation(Design.Motion.respectingAccessibility(Design.Motion.selection), value: configuration.isOn)
            }
            .buttonStyle(PressableButtonStyle())
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(configuration.isOn ? Text("On") : Text("Off"))
    }
}
