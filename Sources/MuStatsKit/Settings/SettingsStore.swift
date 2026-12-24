import Foundation
import Observation

/// Owns the user's configuration and its persistence.
///
/// Writes are atomic and debounced: dragging the opacity slider produces one file
/// write when the drag ends, not sixty during it. A last-known-good copy is kept
/// alongside so a truncated write can never brick the app's configuration.
@MainActor
@Observable
public final class SettingsStore {

    public private(set) var settings: Settings {
        didSet {
            guard settings != oldValue else { return }
            SettingsStore.currentTheme = settings.theme
            revision &+= 1
            scheduleSave()
        }
    }

    /// The colour overrides the UI layer draws with, mirrored out of the store.
    ///
    /// The palette is consulted from places that have no store to read from — chart
    /// tints supplied as default argument values, and `Design.Palette.metric` itself,
    /// which is a static function called from twenty sites. Threading a store through
    /// all of them to deliver a value that is process-wide anyway would be ceremony;
    /// mirroring it here is not.
    ///
    /// Written only from `didSet` above and from `load`, both of which are main-actor
    /// confined, and always before the `revision` bump that makes SwiftUI re-read it.
    public nonisolated(unsafe) private(set) static var currentTheme = ThemeSettings()

    /// Increments on every accepted change. Views observe this to recompute
    /// derived layout without diffing the whole settings tree.
    public private(set) var revision: UInt64 = 0

    /// Set when the on-disk file could not be read and defaults were substituted,
    /// so the UI can tell the user rather than silently resetting their setup.
    public private(set) var loadDiagnostic: String?

    private let fileURL: URL
    private let backupURL: URL
    private var saveTask: Task<Void, Never>?
    private let saveDebounce: Duration

    public init(directory: URL? = nil, saveDebounce: Duration = .milliseconds(400)) {
        let dir = directory ?? SettingsStore.defaultDirectory
        self.fileURL = dir.appendingPathComponent("settings.json")
        self.backupURL = dir.appendingPathComponent("settings.backup.json")
        self.saveDebounce = saveDebounce
        let (loaded, diagnostic) = SettingsStore.load(from: fileURL, backup: backupURL)
        self.settings = loaded
        self.loadDiagnostic = diagnostic
        // `didSet` does not fire during initialisation, so the first paint would use
        // the shipped palette and only pick up the user's colours on their next edit.
        SettingsStore.currentTheme = loaded.theme
    }

    /// Note that `HOME` does not redirect `applicationSupportDirectory`, so a test
    /// instance cannot be isolated by launching it with a fake home. Pass `directory:`
    /// instead; it is the only thing that keeps a test off the user's real settings.
    public nonisolated static var defaultDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let dir = base.appendingPathComponent("muStats", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: Mutation

    /// The single mutation entry point. Everything funnels through here so that
    /// persistence, clamping, and revision bumping cannot be bypassed.
    public func update(_ mutate: (inout Settings) -> Void) {
        var copy = settings
        mutate(&copy)
        settings = SettingsStore.sanitize(copy)
    }

    public func resetToDefaults() {
        settings = Settings()
        flush()
    }

    public func resetSection(_ section: SettingsSection) {
        update { s in
            switch section {
            case .general:
                var general = GeneralSettings()
                // Without them a microphone muted now could not be opened again.
                general.microphoneMuted = s.general.microphoneMuted
                general.microphoneVolumes = s.general.microphoneVolumes
                s.general = general
            case .menuBar: s.menuBar = MenuBarSettings()
            case .panel:
                // What Now shows goes back to the default; the order and the open module
                // are where the user left them. The other tabs have their own panes, and
                // the alert colours belong to Appearance.
                let fresh = PanelSettings()
                s.panel.statusLine = fresh.statusLine
                s.panel.opensOnAlert = fresh.opensOnAlert
                s.panel.showsGauges = fresh.showsGauges
                s.panel.showsHistoryChart = fresh.showsHistoryChart
                s.panel.defaultHistoryRange = fresh.defaultHistoryRange
                s.panel.showsDeveloperTools = fresh.showsDeveloperTools
                s.panel.hiddenModules = fresh.hiddenModules
                s.panel.hiddenElements = fresh.hiddenElements
            case .today:
                s.panel.showsToday = PanelSettings().showsToday
                s.panel.todayOrder = []
                s.panel.hiddenToday = []
            case .chip:
                s.panel.showsLiveChip = PanelSettings().showsLiveChip
                s.panel.chipOrder = []
                s.panel.hiddenChip = []
            case .charts: s.charts = ChartSettings()
            case .notifications: s.notifications = NotificationSettings()
            case .shortcuts: s.shortcuts = ShortcutSettings()
            case .theme: s.theme = ThemeSettings()
            case .tools:
                // The tools' switches live in General; resetting Tools turns them off.
                s.general.keepAwakeSession = .off
                s.general.keepAwakeLidClosed = false
                s.general.fanPercent = 0
                s.general.microphoneMuted = false
                s.general.locksMicrophoneLevel = false
                s.general.microphoneLevels = [:]
                s.general.appMicrophones = [:]
                s.general.soundByAppEnabled = false
                s.general.appVolumes = [:]
                s.general.appOutputs = [:]
                s.panel.showsTools = PanelSettings().showsTools
                s.panel.toolOrder = []
                s.panel.hiddenTools = []
                s.panel.toolSizes = [:]
            case .extras:
                // The desktop icons are the Mac's own setting and stay as they are.
                s.general.blocksMusic = false
                s.general.centersBalance = false
                s.general.keepsOutputOrder = false
                s.general.keepsMicrophoneOrder = false
                s.general.outputOrder = []
                s.general.microphoneOrder = []
                s.panel.showsExtras = true
                s.panel.extraOrder = []
                s.panel.hiddenExtras = []
            }
        }
    }

    public enum SettingsSection: String, Sendable, CaseIterable {
        case general, menuBar, panel, today, chip, charts, notifications, shortcuts, theme, tools, extras

        /// What this subtree is called in the window. Here rather than in the UI layer
        /// because the reset menu lists sections, not panes — one pane now edits more
        /// than one of these.
        public var label: String {
            switch self {
            case .general: return "General"
            case .menuBar: return "Menu Bar"
            case .panel: return "Now"
            case .today: return "Today"
            case .chip: return "Chip"
            case .charts: return "Charts"
            case .notifications: return "Notifications"
            case .shortcuts: return "Shortcuts"
            case .theme: return "Colors"
            case .tools: return "Tools"
            case .extras: return "Extras"
            }
        }
    }

    // MARK: Import / export

    public func exportJSON() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(settings)
    }

    /// Replace the entire configuration from a user-supplied file. Throws only when
    /// the data is not decodable at all; individual bad keys fall back to defaults.
    public func importJSON(_ data: Data) throws {
        let decoded = try JSONDecoder().decode(Settings.self, from: data)
        settings = SettingsStore.sanitize(decoded)
        flush()
    }

    // MARK: Persistence

    private func scheduleSave() {
        saveTask?.cancel()
        let snapshot = settings
        let url = fileURL
        let backup = backupURL
        let delay = saveDebounce
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await SettingsStore.write(snapshot, to: url, backup: backup)
            _ = self
        }
    }

    /// Write immediately. Called on quit so nothing is lost to the debounce window.
    public func flush() {
        saveTask?.cancel()
        saveTask = nil
        let snapshot = settings
        let url = fileURL
        let backup = backupURL
        // Synchronous on purpose: at termination there is no later to defer to.
        SettingsStore.writeSynchronously(snapshot, to: url, backup: backup)
    }

    private nonisolated static func write(_ settings: Settings, to url: URL, backup: URL) async {
        await Task.detached(priority: .utility) {
            writeSynchronously(settings, to: url, backup: backup)
        }.value
    }

    private nonisolated static func writeSynchronously(_ settings: Settings, to url: URL, backup: URL) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(settings) else { return }

        // Promote the current file to backup before overwriting, but only if it
        // parses — otherwise we would be preserving the corruption.
        if let existing = try? Data(contentsOf: url),
           (try? JSONDecoder().decode(Settings.self, from: existing)) != nil {
            try? existing.write(to: backup, options: .atomic)
        }
        try? data.write(to: url, options: .atomic)
    }

    private nonisolated static func load(from url: URL, backup: URL) -> (Settings, String?) {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return (Settings(), nil)
        }
        do {
            let data = try Data(contentsOf: url)
            let decoded = try JSONDecoder().decode(Settings.self, from: data)
            return (sanitize(decoded), nil)
        } catch {
            if let backupData = try? Data(contentsOf: backup),
               let decoded = try? JSONDecoder().decode(Settings.self, from: backupData) {
                return (sanitize(decoded), "Settings file was unreadable; restored the previous version.")
            }
            // Preserve the unreadable file for the user rather than deleting it.
            let quarantine = url.deletingLastPathComponent()
                .appendingPathComponent("settings.corrupt-\(Int(Date().timeIntervalSince1970)).json")
            try? FileManager.default.moveItem(at: url, to: quarantine)
            return (Settings(), "Settings file was unreadable and has been reset. The old file was kept at \(quarantine.lastPathComponent).")
        }
    }

    /// Enforce invariants that decoding alone cannot: cross-field consistency and
    /// states that would leave the app unusable.
    nonisolated static func sanitize(_ input: Settings) -> Settings {
        var s = input
        s.menuBar.items = s.menuBar.items.map { $0.sanitized() }
        if s.menuBar.items.isEmpty { s.menuBar.items = MenuBarSettings.defaultItems }
        // A user who disables every menu bar item still needs a way to open the app.
        // The rings are that way on their own, so with them on every readout can go.
        if !s.menuBar.showsRings && s.menuBar.enabledItems.isEmpty {
            s.menuBar.items[0].isEnabled = true
        }
        s.general.updateInterval = min(max(s.general.updateInterval, 0.5), 60)
        s.charts.historyDuration = min(max(s.charts.historyDuration, 30), 3600)
        return s
    }

    public var settingsFileURL: URL { fileURL }
}
