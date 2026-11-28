import SwiftUI
import AppKit
import UniformTypeIdentifiers
import MuStatsKit

/// The Sound tool: one lever per app, to turn a single app down or off.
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

    /// Nil until the user opens or shuts it by hand.
    @State private var opened: Bool?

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

    /// `MUSTATS_RENDER_SOUND=denied` draws the list as it is without the permission.
    static var renderDenied: Bool {
        ProcessInfo.processInfo.environment["MUSTATS_RENDER_SOUND"] == "denied"
    }

    private var volumes: [String: Int] { settings.settings.general.appVolumes }
    private var isOpen: Bool { opened ?? (sample != nil || !volumes.isEmpty) }

    var body: some View {
        VStack(alignment: .leading, spacing: Design.Space.s) {
            Button {
                opened = !isOpen
            } label: {
                ToolReadout(title: "Sound by app",
                            value: Self.summary(volumes.count),
                            lit: !volumes.isEmpty) {
                    Image(systemName: "chevron.right")
                        .font(Design.Text.micro.weight(.semibold))
                        .foregroundStyle(Design.Palette.tertiaryText)
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(Text(verbatim: Self.summary(volumes.count)))
            if isOpen {
                SoundAppList(settings: settings, sound: sound,
                             apps: sample ?? sound?.apps ?? [],
                             denied: sample != nil && Self.renderDenied)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        // Fixed once it has been seen open, so that Reset all, which empties the
        // settings, does not shut it under the pointer.
        .onAppear { if opened == nil, isOpen { opened = true } }
        // The list is read while it is open in a panel that is on screen. Shut, or
        // behind a closed panel, the task is cancelled and the listeners go with it.
        .task(id: live && isOpen) {
            guard live, isOpen else { return }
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

    private static let iconSize: CGFloat = 16
    private var nameWidth: CGFloat { roomy ? 130 : 88 }
    private var valueWidth: CGFloat { roomy ? 52 : 42 }
    private var nameFont: Font { roomy ? .body : Design.Text.rowTitle }
    private var valueFont: Font { roomy ? .body.monospacedDigit() : Design.Text.value }
    private var markFont: Font { roomy ? Design.Text.caption : Design.Text.micro }

    private var volumes: [String: Int] { settings.settings.general.appVolumes }
    private var permission: AppVolumeController.Permission {
        denied ? .denied : sound?.permission ?? .granted
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Design.Space.s) {
            // Before the first volume is ever set there is nothing to warn about:
            // letting go of a lever is what brings up the system's question.
            if permission == .denied || (permission == .undetermined && !volumes.isEmpty) {
                permissionLine
            }
            if apps.isEmpty {
                ToolNote(String(localized: "No app is playing sound right now."))
            } else {
                VStack(alignment: .leading, spacing: Design.Space.xs) {
                    ForEach(apps) { row($0) }
                    HStack(spacing: Design.Space.m) {
                        Color.clear.frame(width: Self.iconSize + Design.Space.s + nameWidth, height: 1)
                        StopScale(marks: AppVolumeScale.marks, markFont: markFont)
                        Color.clear.frame(width: valueWidth, height: 1)
                    }
                }
            }
            if let name = sound?.failedApp {
                WarningLine(text: String(localized: "The volume of \(name) could not be changed."))
            }
            if !volumes.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: Design.Space.m) {
                    ToolNote(String(localized: "Back to full volume when you quit μStats."))
                    Spacer(minLength: 0)
                    Button("Reset all") { reset() }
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
        return HStack(alignment: .top, spacing: Design.Space.m) {
            HStack(alignment: .center, spacing: Design.Space.s) {
                Image(nsImage: AppIcons.icon(for: app.bundleID))
                    .resizable()
                    .interpolation(.high)
                    .frame(width: Self.iconSize, height: Self.iconSize)
                    .opacity(app.isPlaying ? 1 : 0.6)
                    .accessibilityHidden(true)
                // An app that is silent now is here because of its lever, and is
                // set back a tone so the ones making sound are found first.
                Text(verbatim: app.name)
                    .font(nameFont)
                    .foregroundStyle(app.isPlaying ? Design.Palette.primaryText : Design.Palette.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(width: nameWidth, alignment: .leading)
            }
            // The lever's cap is 14 points of the slider's 18: the name and the
            // reading are centred on the cap, not on the ticks under it.
            .frame(height: 14)
            StopSlider(count: AppVolumeScale.count,
                       position: AppVolumeScale.position(set),
                       label: app.name,
                       pocket: .leading,
                       valueText: { AppVolumeScale.words(AppVolumeScale.percent($0)) },
                       onPreview: { stop in
                           let share = stop.map(AppVolumeScale.percent)
                           previews[app.bundleID] = share
                           sound?.previewVolume(share, for: app.bundleID)
                       },
                       onCommit: { commit(AppVolumeScale.percent($0), for: app.bundleID) })
                .disabled(permission == .denied)
            Text(verbatim: AppVolumeScale.words(shown))
                .font(valueFont)
                .foregroundStyle(shown < AppVolumeScale.untouched ? Design.Palette.primaryText
                                                                  : Design.Palette.secondaryText)
                .lineLimit(1)
                .frame(width: valueWidth, height: 14, alignment: .trailing)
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

    private func reset() {
        previews = [:]
        if let sound {
            sound.resetAll()
        } else {
            settings.update { $0.general.appVolumes = [:] }
        }
    }
}

/// App icons by bundle identifier, looked up once each: the app if it is running,
/// its bundle on disk if it is not, the generic application otherwise.
@MainActor
private enum AppIcons {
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
