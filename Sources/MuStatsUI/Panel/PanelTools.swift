import SwiftUI
import MuStatsKit

/// The Tools tab: the things μStats *does* rather than the things it measures.
///
/// One home for actions, kept out of the Now tab because a reading and a switch are
/// not the same object: the readings answer "how is the Mac", these answer "do this
/// for me". Everything here is on-demand: a tool that is off costs no sampling, no
/// helper, no redraws.
///
/// Every tool is one `ToolRow`: a symbol, a short name and its one control on the
/// first line, then what the tool is doing now, in a sentence that has the whole
/// width of the card. The control never shares its line with a paragraph, which is
/// what squeezed the text into a narrow column between the icon and the switch.
struct PanelTools: View {
    let settings: SettingsStore
    /// Absent in the offscreen renderer, which holds no assertions and talks to no
    /// helper. The controls still draw, from the settings alone.
    var powerTools: PowerTools?
    /// Renderer only (`MUSTATS_RENDER_FANS=1`): readings to draw the installed state
    /// without a helper, so the site and the reviews can see it.
    var sampleFans: FanStatus?

    /// `MUSTATS_RENDER_FANS=1`: two fans as the helper would report them at rest.
    static var renderSample: FanStatus? {
        guard ProcessInfo.processInfo.environment["MUSTATS_RENDER_FANS"] != nil else { return nil }
        return FanStatus(engaged: false, fans: [
            .init(index: 0, rpm: 1723, mode: 3),
            .init(index: 1, rpm: 1801, mode: 3),
        ])
    }

    static var fanControlSupported: Bool {
        #if arch(arm64)
        return true
        #else
        return false
        #endif
    }

    @State private var working = false
    @State private var installError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Design.Space.m) {
            keepAwake
            // Fan control writes Apple Silicon's format only (see the helper), so an
            // Intel Mac is not offered a switch that cannot work.
            if Self.fanControlSupported {
                Rectangle()
                    .fill(Design.Palette.separator)
                    .frame(height: Design.Space.hairline)
                fans
            }
        }
        .padding(.horizontal, Design.Space.m)
        .padding(.vertical, Design.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .task {
            // The fan readings are live only while someone is looking at them: polled
            // here, in the view's lifetime, never on a timer of the object's.
            guard Self.fanControlSupported, let powerTools else { return }
            powerTools.checkFanHelper()
            while !Task.isCancelled {
                // Nothing to ask without a helper; the check is a flag, not a call.
                if powerTools.fanHelperInstalled { powerTools.refreshFanStatus() }
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    // MARK: Keep awake

    private var keepAwake: some View {
        let on = settings.settings.general.keepAwake
        return ToolRow(symbol: on ? "cup.and.saucer.fill" : "cup.and.saucer",
                       active: on,
                       title: "Keep the Mac awake",
                       caption: on
                           ? String(localized: "Display and Mac stay on until you turn this off.")
                           : String(localized: "The Mac sleeps as usual when idle.")) {
            Toggle("Keep the Mac awake", isOn: Binding(
                get: { settings.settings.general.keepAwake },
                set: { value in settings.update { $0.general.keepAwake = value } }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.mini)
        } detail: {
            EmptyView()
        }
    }

    // MARK: Fans

    @ViewBuilder
    private var fans: some View {
        if let sampleFans {
            fansInstalled(status: sampleFans, busy: false, error: nil, tools: nil)
        } else if let tools = powerTools, tools.fanHelperInstalled {
            fansInstalled(status: tools.fanStatus, busy: tools.fanBusy, error: tools.fanError, tools: tools)
        } else {
            fansSetup(tools: powerTools)
        }
    }

    /// Helper absent: fan control is a decision the user makes here, once, with one
    /// password prompt, never something the app does on its own. What the helper is
    /// and why it needs root is said in the open, because a password prompt with no
    /// explanation is how malware behaves.
    private func fansSetup(tools: PowerTools?) -> some View {
        ToolRow(symbol: "fan",
                active: false,
                title: "Fans at full speed",
                caption: String(localized: "Needs a small helper, installed once. Only root can set fan speed, so macOS asks for your password.")) {
            if working {
                ProgressView().controlSize(.small)
            } else {
                Button("Set Up…") { install(tools) }
                    .controlSize(.small)
                    .disabled(tools == nil)
                    .help("The helper accepts four commands: max, auto, status and ping.")
            }
        } detail: {
            if let installError { WarningLine(text: installError) }
        }
    }

    private func fansInstalled(status: FanStatus?, busy: Bool, error: String?,
                               tools: PowerTools?) -> some View {
        let on = settings.settings.general.fansMaximum
        return ToolRow(symbol: on ? "fan.fill" : "fan",
                       active: on,
                       title: "Fans at full speed",
                       caption: fanCaption(on: on, busy: busy)) {
            if busy {
                ProgressView().controlSize(.small)
            } else {
                Toggle("Fans at full speed", isOn: Binding(
                    get: { settings.settings.general.fansMaximum },
                    set: { value in settings.update { $0.general.fansMaximum = value } }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
            }
        } detail: {
            // What the hardware says, per fan: the switch is the intention, these
            // lines are the truth. The mode is the SMC's own byte.
            if let status, !status.fans.isEmpty {
                Grid(alignment: .leading, horizontalSpacing: Design.Space.l, verticalSpacing: Design.Space.xxs) {
                    ForEach(status.fans) { fan in
                        GridRow {
                            Text("Fan \(fan.index + 1)")
                                .foregroundStyle(Design.Palette.secondaryText)
                            Text(fan.rpm >= 0 ? "\(fan.rpm) rpm" : "–")
                                .font(Design.Text.caption.monospacedDigit())
                                .foregroundStyle(Design.Palette.primaryText)
                                .contentTransition(.numericText())
                                .gridColumnAlignment(.trailing)
                            Text(fanModeLabel(fan.mode))
                                .foregroundStyle(Design.Palette.tertiaryText)
                        }
                    }
                }
                .font(Design.Text.caption)
            }
            if let error { WarningLine(text: error) }
            if let installError { WarningLine(text: installError) }
            // The exit door, small but present: a decision you cannot take back is
            // not one. Removal asks for the password again, because the files are root's.
            if working {
                ProgressView().controlSize(.mini)
            } else {
                Button("Remove Helper…") { uninstall(tools) }
                    .buttonStyle(.plain)
                    .font(Design.Text.caption)
                    .foregroundStyle(Design.Palette.accent)
                    .disabled(tools == nil)
                    .help("Unloads the helper and deletes it. macOS asks for your password.")
            }
        }
    }

    private func install(_ tools: PowerTools?) {
        guard let tools else { return }
        working = true
        installError = nil
        tools.installFanHelper { outcome in
            working = false
            switch outcome {
            case .installed: tools.refreshFanStatus()
            case .cancelled: break
            case .failed(let reason):
                installError = reason.isEmpty ? String(localized: "The helper was not installed.") : reason
            }
        }
    }

    private func uninstall(_ tools: PowerTools?) {
        guard let tools else { return }
        working = true
        installError = nil
        tools.uninstallFanHelper { outcome in
            working = false
            if case .failed(let reason) = outcome {
                installError = reason.isEmpty ? String(localized: "The helper was not removed.") : reason
            }
        }
    }

    private func fanCaption(on: Bool, busy: Bool) -> String {
        if busy { return String(localized: "Taking the fans from the system. This can take up to 10 seconds.") }
        if on { return String(localized: "Automatic again when you turn this off or quit μStats.") }
        return String(localized: "macOS sets the fan speed.")
    }

    private func fanModeLabel(_ mode: Int) -> String {
        switch mode {
        case 1: return String(localized: "Manual")
        case 0, 3: return String(localized: "Automatic")
        default: return ""
        }
    }
}

/// One tool: symbol, name and control on a line, then the state in full width.
private struct ToolRow<Control: View, Detail: View>: View {
    let symbol: String
    let active: Bool
    let title: String
    let caption: String
    @ViewBuilder var control: Control
    @ViewBuilder var detail: Detail

    /// The symbol's column, so the sentence below lines up with the name, not the icon.
    private static var symbolWidth: CGFloat { 18 }

    var body: some View {
        VStack(alignment: .leading, spacing: Design.Space.xxs) {
            HStack(spacing: Design.Space.s) {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(active ? Design.Palette.accent : Design.Palette.secondaryText)
                    .frame(width: Self.symbolWidth)
                Text(localizing: title)
                    .font(Design.Text.rowTitle.weight(.medium))
                    .foregroundStyle(Design.Palette.primaryText)
                    .lineLimit(1)
                Spacer(minLength: Design.Space.m)
                control
            }
            .frame(minHeight: 22)
            VStack(alignment: .leading, spacing: Design.Space.xs) {
                Text(verbatim: caption)
                    .font(Design.Text.caption)
                    .foregroundStyle(Design.Palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                detail
            }
            .padding(.leading, Self.symbolWidth + Design.Space.s)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }
}

/// A problem the user can act on, said once, with the sign that it is one.
private struct WarningLine: View {
    let text: String

    var body: some View {
        Label {
            Text(verbatim: text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
        }
        .font(Design.Text.caption)
        .foregroundStyle(Design.Palette.warning)
    }
}
