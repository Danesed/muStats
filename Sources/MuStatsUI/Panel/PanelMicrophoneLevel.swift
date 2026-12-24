import SwiftUI
import MuStatsKit

/// How loud the microphone in use hears, and a lock that keeps other apps from moving it.
struct MicrophoneLevelRow: View {
    let settings: SettingsStore
    let level: Double
    var control: MicrophoneLevel?
    /// The Settings window, where everything around is a size up.
    var roomy = false

    @Environment(\.toolIsCompact) private var isCompact

    private var isLocked: Bool { settings.settings.general.locksMicrophoneLevel }

    var body: some View {
        let share = Int((level * 100).rounded())
        HStack(spacing: Design.Space.m) {
            if !roomy {
                Image(systemName: "waveform")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Design.Palette.secondaryText)
                    // As wide as the badge above, so the two share a centre line.
                    .frame(width: ToolBadge.side)
                    .accessibilityHidden(true)
            }
            StopSlider(count: 21,
                       position: level * 20,
                       label: "Microphone level",
                       pocket: .none,
                       showsTicks: false,
                       valueText: { "\($0 * 5)%" },
                       onPreview: { if let stop = $0 { control?.set(Double(stop) / 20, isFinal: false) } },
                       onCommit: { control?.set(Double($0) / 20, isFinal: true) })
            Text(verbatim: "\(share)%")
                .font(roomy ? .body.monospacedDigit() : Design.Text.value)
                .foregroundStyle(Design.Palette.primaryText)
                .frame(width: roomy ? 44 : 34, alignment: .trailing)
            Button {
                Haptics.tap()
                control?.toggleLock()
            } label: {
                Image(systemName: isLocked ? "lock.fill" : "lock.open")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(isLocked ? Design.Palette.accent : Design.Palette.secondaryText)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressableButtonStyle())
            .help(isLocked ? "Let apps change the level" : "Keep this level: apps cannot change it")
            .accessibilityLabel("Lock the level")
            .accessibilityAddTraits(isLocked ? [.isToggle, .isSelected] : .isToggle)
        }
        .disabled(settings.settings.general.microphoneMuted)
        .opacity(settings.settings.general.microphoneMuted ? 0.5 : 1)
    }
}

/// The microphone the Mac uses, to change it by hand.
struct MicrophonePicker: View {
    let microphones: [Microphone]
    /// The picture of the place and not its name.
    var isIcon = false
    let choose: (String) -> Void

    var body: some View {
        let used = microphones.first(where: \.isDefault)
        Menu {
            ForEach(microphones, id: \.uid) { microphone in
                Toggle(isOn: Binding(get: { microphone.isDefault }, set: { _ in
                    Haptics.tap()
                    choose(microphone.uid)
                })) {
                    Label { Text(verbatim: microphone.name) } icon: { Image(systemName: microphone.kind.symbol) }
                }
            }
        } label: {
            ToolChip(isOn: false) {
                Image(systemName: used?.kind.symbol ?? "mic")
                if !isIcon {
                    if let used { Text(verbatim: used.name) } else { Text("Choose a microphone") }
                }
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
            }
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("The microphone the Mac uses")
        .accessibilityLabel("The microphone the Mac uses")
        .accessibilityValue(Text(verbatim: used?.name ?? ""))
    }
}

/// Who blocks the shortcuts, while somebody does.
struct SecureInputTool: View {
    let holder: SecureInput.Holder

    @Environment(\.processActions) private var actions
    @Environment(\.toolIsCompact) private var isCompact

    private static let origin = "secureInput"

    var body: some View {
        ToolHeader(symbol: PanelTool.secureInput.symbolName, title: PanelTool.secureInput.label,
                   value: name, lit: false) {
            if case .app(let app) = holder, let actions, ProcessSubject(holder: app).block == nil {
                SmallButton("Quit") { actions.quit(ProcessSubject(holder: app), in: Self.origin) }
            }
        }
        .help(advice)
        if !isCompact { ToolNote(advice) }
        if case .app(let app) = holder, let actions, let note = actions.note(for: ProcessSubject(holder: app), in: Self.origin) {
            PanelProcessNoteView(note: note, actions: actions)
        }
    }

    private var name: String {
        switch holder {
        case .app(let app): app.host.map { "\(app.name) (\($0))" } ?? app.name
        case .system: "macOS"
        }
    }

    private var advice: String {
        switch holder {
        case .app: String(localized: "It has Secure Input on, for a password. Shortcuts and text expanders of other apps can fail. Leave the password field, or quit the app.")
        case .system: String(localized: "Secure Input is on and macOS does not say for which app. Lock the screen with ⌃⌘Q, then unlock it.")
        }
    }
}
