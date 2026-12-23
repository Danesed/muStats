import SwiftUI
import AppKit
import UniformTypeIdentifiers
import MuStatsKit

/// The Sound tool: one lever per app, to turn a single app down or off, and where it plays.
///
/// Shut by default, and shut it is a line of text drawn from the settings: nothing
/// is asked of Core Audio. Open, the list of what is playing is kept by
/// `AppVolumeController` for as long as this is on screen and not a moment longer.
/// It opens by itself only when a volume is already set, because then there is
/// something here the user would otherwise have to remember.
struct SoundTool: View {
    let settings: SettingsStore
    /// Absent in the offscreen renderer, which touches no audio.
    var sound: AppVolumeController?
    /// Renderer only (`MUSTATS_RENDER_SOUND=1`): apps to draw the open list with.
    var sample: [AppVolumeController.App]?
    /// Whether the panel is on screen. See `PanelTools.live`.
    var live = true


    /// `MUSTATS_RENDER_SOUND=1`: two apps playing and one set earlier, now silent.
    /// The volumes that go with them are set in `OffscreenRenderer`.
    static var renderSample: [AppVolumeController.App]? {
        guard ProcessInfo.processInfo.environment["MUSTATS_RENDER_SOUND"] != nil else { return nil }
        return [
            .init(bundleID: "com.apple.Music", name: "Music", isPlaying: true),
            .init(bundleID: "com.apple.podcasts", name: "Podcasts", isPlaying: false),
            .init(bundleID: "com.apple.Safari", name: "Safari", isPlaying: true),
        ]
    }

    /// The outputs that go with them, the Mac's own first.
    static var renderOutputs: [AudioOutput] {
        guard renderSample != nil else { return [] }
        return [.init(uid: "mac", name: "MacBook Pro Speakers", kind: .mac),
                .init(uid: "monitor", name: "LG ULTRAWIDE", kind: .monitor),
                .init(uid: "headphones", name: "AirPods Pro", kind: .headphones)]
    }

    /// `MUSTATS_RENDER_SOUND=denied` draws the list as it is without the permission.
    static var renderDenied: Bool {
        ProcessInfo.processInfo.environment["MUSTATS_RENDER_SOUND"] == "denied"
    }

    /// The apps turned down or sent somewhere.
    static func changed(_ general: GeneralSettings) -> Int {
        Set(general.appVolumes.keys).union(general.appOutputs.keys).count
    }
    /// The tool's own switch. Off, it is one line and costs nothing: no list is read,
    /// no listener runs, no app is tapped. The renderer's sample shows it on.
    private var isOn: Bool { sample != nil || settings.settings.general.soundByAppEnabled }

    var body: some View {
        VStack(alignment: .leading, spacing: Design.Space.m) {
            ToolHeader(symbol: PanelTool.sound.symbolName, title: PanelTool.sound.label,
                       value: isOn ? Self.summary(Self.changed(settings.settings.general)) : String(localized: "Off"), lit: isOn,
                       help: "The sound goes back to normal when you quit μStats.",
                       action: { settings.update { $0.general.soundByAppEnabled.toggle() } }) {
                if isOn, Self.changed(settings.settings.general) > 0 {
                    SmallButton("Reset all") { SoundAppList.reset(settings, sound) }
                }
            }
            if isOn {
                SoundAppList(settings: settings, sound: sound,
                             apps: sample ?? sound?.apps ?? [],
                             denied: sample != nil && Self.renderDenied)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        // The list is read while the tool is on in a panel that is on screen. Off,
        // or behind a closed panel, the task is cancelled and the listeners go with it.
        .task(id: live && isOn) {
            guard live, isOn else { return }
            await sound?.watchApps()
        }
    }

    /// What the tool says shut: how many apps are not as macOS has them.
    static func summary(_ count: Int) -> String {
        switch count {
        case 0: return String(localized: "No app changed")
        case 1: return String(localized: "1 app changed")
        default: return String(localized: "\(count) apps changed")
        }
    }
}

/// The rows, one app each, over one printed scale; then whatever needs saying.
/// Shared by the panel's tool and the Settings pane, which differ only in size.
struct SoundAppList: View {
    let settings: SettingsStore
    var sound: AppVolumeController?
    let apps: [AppVolumeController.App]
    /// Renderer only: draw the permission line.
    var denied = false
    /// The Settings window, where everything around is a size up.
    var roomy = false

    /// The share under the finger while a lever is held, by bundle identifier.
    @State private var previews: [String: Int] = [:]
    @Environment(\.toolIsCompact) private var isCompact

    private static let iconSize: CGFloat = 16
    private var nameWidth: CGFloat { roomy ? 130 : 88 }
    private var valueWidth: CGFloat { roomy ? 52 : 42 }
    private var nameFont: Font { roomy ? .body : Design.Text.rowTitle }
    private var valueFont: Font { roomy ? .body.monospacedDigit() : Design.Text.value }
    private var markFont: Font { roomy ? Design.Text.caption : Design.Text.micro }

    private var volumes: [String: Int] { settings.settings.general.appVolumes }
    private var chosen: [String: AudioOutput] { settings.settings.general.appOutputs }
    private var isChanged: Bool { !(volumes.isEmpty && chosen.isEmpty) }
    private var outputs: [AudioOutput] { sound?.outputs ?? SoundTool.renderOutputs }
    private var systemOutput: AudioOutput? { sound == nil ? outputs.first : sound?.systemOutput }
    /// With one way out and no app sent anywhere there is nothing to choose.
    private var choosesOutput: Bool { outputs.count > 1 || !chosen.isEmpty }
    private var permission: AppVolumeController.Permission {
        denied ? .denied : sound?.permission ?? .granted
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Design.Space.s) {
            // Before the first volume is ever set there is nothing to warn about:
            // letting go of a lever is what brings up the system's question.
            if permission == .denied || (permission == .undetermined && isChanged) {
                permissionLine
            }
            if apps.isEmpty {
                ToolNote(String(localized: "No app is playing sound right now."))
            } else {
                VStack(alignment: .leading, spacing: Design.Space.m) {
                    ForEach(isCompact ? Array(apps.prefix(3)) : apps) { row($0) }
                    if roomy { HStack(spacing: Design.Space.m) {
                        Color.clear.frame(width: Self.iconSize + Design.Space.s + nameWidth, height: 1)
                        StopScale(marks: AppVolumeScale.marks, markFont: markFont)
                        Color.clear.frame(width: valueWidth, height: 1)
                        if choosesOutput { Color.clear.frame(width: OutputMenu.width, height: 1) }
                    } }
                }
            }
            if let name = sound?.failedApp {
                WarningLine(text: String(localized: "The sound of \(name) could not be changed."))
            }
            if isChanged, roomy {
                HStack(alignment: .firstTextBaseline, spacing: Design.Space.m) {
                    ToolNote(String(localized: "The sound goes back to normal when you quit μStats."))
                    Spacer(minLength: 0)
                    Button("Reset all") { previews = [:]; Self.reset(settings, sound) }
                        .buttonStyle(.plain)
                        .font(roomy ? .callout : Design.Text.caption)
                        .foregroundStyle(Design.Palette.accent)
                        .fixedSize()
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // Back from System Settings with the permission changed: look again. Only
        // while this is on screen, like everything else here.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            sound?.recheckPermission()
        }
    }

    private func row(_ app: AppVolumeController.App) -> some View {
        let set = volumes[app.bundleID] ?? AppVolumeScale.untouched
        let shown = previews[app.bundleID] ?? set
        return HStack(spacing: Design.Space.m) {
            HStack(alignment: .center, spacing: Design.Space.s) {
                Image(nsImage: AppIcons.icon(for: app.bundleID))
                    .resizable()
                    .interpolation(.high)
                    .frame(width: Self.iconSize, height: Self.iconSize)
                    .opacity(app.isPlaying ? 1 : 0.6)
                    .accessibilityHidden(true)
                // In line with the badge above, whose centre it shares.
                    .frame(width: roomy ? Self.iconSize : ToolBadge.side)
                // An app that is silent now is here because of its lever, and is
                // set back a tone so the ones making sound are found first.
                if !isCompact { Text(verbatim: app.name)
                    .font(nameFont)
                    .foregroundStyle(app.isPlaying ? Design.Palette.primaryText : Design.Palette.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(width: nameWidth, alignment: .leading) }
            }
            StopSlider(count: AppVolumeScale.count,
                       position: AppVolumeScale.position(set),
                       label: app.name,
                       pocket: .leading,
                       showsTicks: false,
                       valueText: { AppVolumeScale.words(AppVolumeScale.percent($0)) },
                       onPreview: { stop in
                           let share = stop.map(AppVolumeScale.percent)
                           previews[app.bundleID] = share
                           sound?.previewVolume(share, for: app.bundleID)
                       },
                       onCommit: { commit(AppVolumeScale.percent($0), for: app.bundleID) })
                .disabled(permission == .denied)
            if !isCompact { Text(verbatim: AppVolumeScale.words(shown))
                .font(valueFont)
                .foregroundStyle(shown < AppVolumeScale.untouched ? Design.Palette.primaryText
                                                                  : Design.Palette.secondaryText)
                .lineLimit(1)
                .frame(width: valueWidth, alignment: .trailing) }
            if choosesOutput, !isCompact {
                OutputMenu(app: app, chosen: chosen[app.bundleID], outputs: outputs, system: systemOutput) {
                    send(app.bundleID, to: $0)
                }
                .disabled(permission == .denied)
            }
        }
        .help(app.name)
    }

    private var permissionLine: some View {
        HStack(alignment: .firstTextBaseline, spacing: Design.Space.m) {
            WarningLine(text: String(localized: "System Audio Recording is not allowed."))
            Spacer(minLength: 0)
            // The way out, drawn as the panel's other small actions are.
            Group {
                if permission == .denied {
                    Button("Open Settings…") { Self.openPrivacySettings() }
                } else {
                    Button("Allow…") { sound?.requestPermission() }
                }
            }
            .buttonStyle(.plain)
            .font(roomy ? .callout : Design.Text.caption)
            .foregroundStyle(Design.Palette.accent)
            .fixedSize()
        }
    }

    /// Privacy & Security, at Screen & System Audio Recording, where the "System
    /// Audio Recording Only" list is.
    static func openPrivacySettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture")
        else { return }
        NSWorkspace.shared.open(url)
    }

    /// Without a controller, in the renderer, the settings are all there is.
    private func commit(_ percent: Int, for bundleID: String) {
        if let sound {
            sound.setVolume(percent, for: bundleID)
        } else {
            settings.update {
                $0.general.appVolumes[bundleID] = percent < AppVolumeScale.untouched ? percent : nil
            }
        }
    }

    private func send(_ bundleID: String, to output: AudioOutput?) {
        if let sound {
            sound.setOutput(output, for: bundleID)
        } else {
            settings.update { $0.general.appOutputs[bundleID] = output }
        }
    }

    static func reset(_ settings: SettingsStore, _ sound: AppVolumeController?) {
        if let sound {
            sound.resetAll()
        } else {
            settings.update {
                $0.general.appVolumes = [:]
                $0.general.appOutputs = [:]
            }
        }
    }
}

/// Where one app plays, as the picture of the place: dim while it follows the Mac, lit
/// when it has been sent somewhere.
private struct OutputMenu: View {
    static let width: CGFloat = 18

    let app: AppVolumeController.App
    let chosen: AudioOutput?
    let outputs: [AudioOutput]
    let system: AudioOutput?
    let choose: (AudioOutput?) -> Void

    /// The chosen output is not plugged in: the app plays with the Mac until it is.
    private var isAway: Bool { chosen.map { choice in !outputs.contains { $0.uid == choice.uid } } ?? false }
    private var place: String {
        guard let chosen else { return system?.name ?? String(localized: "Same as the Mac") }
        return isAway ? String(localized: "\(chosen.name), not connected") : chosen.name
    }

    var body: some View {
        Menu {
            option(nil) { Text("Same as the Mac") }
            Divider()
            ForEach(outputs) { output in
                option(output) { Label { Text(verbatim: output.name) } icon: { Image(systemName: output.kind.symbol) } }
            }
            if isAway, let chosen { option(chosen) { Text(verbatim: place) } }
        } label: {
            Image(systemName: (isAway ? system : chosen ?? system)?.kind.symbol ?? "hifispeaker")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(chosen == nil ? Design.Palette.tertiaryText : Design.Palette.accent)
                .opacity(isAway ? 0.5 : 1)
                .frame(width: Self.width, height: 14)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(Text("Plays on \(place)"))
        .accessibilityLabel(Text("Output for \(app.name)"))
        .accessibilityValue(Text(verbatim: place))
    }

    private func option(_ output: AudioOutput?, @ViewBuilder label: () -> some View) -> some View {
        Toggle(isOn: Binding(get: { chosen?.uid == output?.uid }, set: { _ in
            Haptics.tap()
            choose(output)
        }), label: label)
    }
}

private extension AudioOutput.Kind {
    var symbol: String {
        switch self {
        case .mac: "laptopcomputer"
        case .monitor: "display"
        case .headphones: "headphones"
        case .airPlay: "airplayaudio"
        case .other: "hifispeaker"
        }
    }
}

/// App icons by bundle identifier, looked up once each: the app if it is running,
/// its bundle on disk if it is not, the generic application otherwise.
@MainActor
enum AppIcons {
    private static var cache: [String: NSImage] = [:]

    static func icon(for bundleID: String) -> NSImage {
        if let known = cache[bundleID] { return known }
        let icon = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.icon
            ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
                .map { NSWorkspace.shared.icon(forFile: $0.path) }
            ?? NSWorkspace.shared.icon(for: .applicationBundle)
        cache[bundleID] = icon
        return icon
    }
}
