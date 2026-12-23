import SwiftUI
import MuStatsKit

/// Who is using the microphone, and the one each app is given.
struct MicrophoneAppList: View {
    let apps: [AppMicrophones.App]
    let microphones: [Microphone]
    let chosen: [String: ChosenMicrophone]
    let choose: (ChosenMicrophone?, String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Design.Space.s) {
            ForEach(apps) { app in
                HStack(spacing: Design.Space.m) {
                    Image(nsImage: AppIcons.icon(for: app.bundleID))
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 16, height: 16)
                        .opacity(app.isRecording ? 1 : 0.6)
                        // In line with the badge above, whose centre it shares.
                        .frame(width: ToolBadge.side)
                        .accessibilityHidden(true)
                    Text(verbatim: app.name)
                        .font(Design.Text.rowTitle)
                        .foregroundStyle(app.isRecording ? Design.Palette.primaryText : Design.Palette.secondaryText)
                        .lineLimit(1)
                    if app.isRecording {
                        // The mark macOS uses for the same thing.
                        Circle().fill(Color(nsColor: .systemOrange)).frame(width: 6, height: 6)
                            .help("Using the microphone now")
                            .accessibilityLabel("Using the microphone now")
                    }
                    Spacer(minLength: Design.Space.m)
                    MicrophoneMenu(app: app, chosen: chosen[app.bundleID], microphones: microphones) {
                        choose($0, app.bundleID)
                    }
                }
                if app.ignoresChoice {
                    WarningLine(text: String(localized: "\(app.name) uses its own microphone setting. Change it in \(app.name)."))
                }
            }
        }
    }
}

struct MicrophoneMenu: View {
    let app: AppMicrophones.App
    let chosen: ChosenMicrophone?
    let microphones: [Microphone]
    /// The picture of the place and not its name.
    var isIcon = false
    let choose: (ChosenMicrophone?) -> Void

    private var isAway: Bool { chosen.map { choice in !microphones.contains { $0.uid == choice.uid } } ?? false }

    var body: some View {
        Menu {
            option(nil) { Text("Same as the Mac") }
            Divider()
            ForEach(microphones, id: \.uid) { microphone in
                option(.init(uid: microphone.uid, name: microphone.name)) {
                    Label { Text(verbatim: microphone.name) } icon: { Image(systemName: microphone.kind.symbol) }
                }
            }
            if isAway, let chosen { option(chosen) { Text("\(chosen.name), not connected") } }
        } label: {
            ToolChip(isOn: chosen != nil && !isAway) {
                if isIcon {
                    let used = microphones.first { $0.uid == chosen?.uid } ?? microphones.first(where: \.isDefault)
                    Image(systemName: used?.kind.symbol ?? "mic")
                } else if let chosen { Text(verbatim: chosen.name) } else { Text("Same as the Mac") }
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
            }
            .frame(maxWidth: 170, alignment: .trailing)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(Text("Microphone for \(app.name)"))
        .accessibilityLabel(Text("Microphone for \(app.name)"))
        .accessibilityValue(chosen.map { Text(verbatim: $0.name) } ?? Text("Same as the Mac"))
    }

    private func option(_ microphone: ChosenMicrophone?, @ViewBuilder label: () -> some View) -> some View {
        Toggle(isOn: Binding(get: { chosen?.uid == microphone?.uid }, set: { _ in
            Haptics.tap()
            choose(microphone)
        }), label: label)
    }
}

private extension Microphone.Kind {
    var symbol: String {
        switch self {
        case .builtIn: "laptopcomputer"
        case .headphones: "headphones"
        case .phone: "iphone"
        case .other: "mic"
        }
    }
}
