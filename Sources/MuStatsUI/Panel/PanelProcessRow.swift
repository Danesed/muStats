import SwiftUI
import AppKit
import MuStatsKit

/// A process or app row with what can be done about it.
///
/// The actions live in the row's context menu, where the panel has always kept
/// them, and the same menu opens from the row's icon, which turns into a "more"
/// button under the pointer: a right click is not something everyone tries, and a
/// button that appears where the pointer already is costs the list no column. What
/// an action has to say afterwards is a line under the row, never a dialog: the
/// panel closes when another window takes the screen.
struct PanelProcessRow<Row: View>: View {
    let subject: ProcessSubject
    /// Which list this row is in; a note shows in the list its action was taken in.
    let origin: String
    var activityMonitorTab: Int?
    /// The row itself, told whether the pointer is on it and whether it has been
    /// moved to the efficiency cores.
    @ViewBuilder var row: (_ hovering: Bool, _ demoted: Bool) -> Row

    @Environment(\.processActions) private var actions
    @State private var hovering = false

    var body: some View {
        let note = actions?.note(for: subject, in: origin)
        let demoted = actions?.isDemoted(subject) ?? false
        VStack(alignment: .leading, spacing: Design.Space.xxs + 1) {
            row(hovering || PanelProcessRender.hovers(subject), demoted)
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
                .contextMenu {
                    PanelProcessMenu(subject: subject, origin: origin, actions: actions,
                                     activityMonitorTab: activityMonitorTab)
                }
                .accessibilityActions { accessibilityActions(demoted: demoted) }
            if let note, let actions {
                PanelProcessNoteView(note: note, actions: actions)
                    .transition(.opacity)
            }
        }
    }

    /// The menu's actions for VoiceOver, which has no pointer to hover with.
    @ViewBuilder
    private func accessibilityActions(demoted: Bool) -> some View {
        if let actions, subject.block == nil {
            Button("Quit \(subject.name)") { actions.quit(subject, in: origin) }
            Button("Force Quit \(subject.name)…") { actions.askForceQuit(subject, in: origin) }
            if actions.canKeepAwake, !actions.isAwaited(subject) {
                Button("Keep Awake Until \(subject.name) Quits") { actions.keepAwake(until: subject, in: origin) }
            }
            if actions.efficiency != nil {
                if demoted || actions.isAlways(subject) {
                    Button(LocalizedStringKey(ProcessActionCopy.restoreTitle())) { actions.restore(subject, in: origin) }
                } else {
                    Button(LocalizedStringKey(ProcessActionCopy.demoteTitle())) { actions.demote(subject, in: origin) }
                }
                if actions.canBeAlways(subject), !actions.isAlways(subject) {
                    Button(LocalizedStringKey(ProcessActionCopy.alwaysTitle())) {
                        actions.demote(subject, in: origin, always: true)
                    }
                }
            }
        }
    }
}

/// The icon of a row, which becomes the row's menu while the pointer is on the row.
struct PanelProcessIconSlot<Icon: View>: View {
    let subject: ProcessSubject
    let origin: String
    var activityMonitorTab: Int?
    let showsMenu: Bool
    @ViewBuilder var icon: Icon

    @Environment(\.processActions) private var actions

    var body: some View {
        ZStack {
            icon.opacity(showsMenu ? 0 : 1)
            Menu {
                PanelProcessMenu(subject: subject, origin: origin, actions: actions,
                                 activityMonitorTab: activityMonitorTab)
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(Design.Text.body)
                    .foregroundStyle(Design.Palette.secondaryText)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .opacity(showsMenu ? 1 : 0)
            .help("Actions for \(subject.name)")
            .accessibilityLabel("Actions for \(subject.name)")
        }
        .frame(width: Design.Space.l, height: Design.Space.l)
        .animation(Design.Motion.respectingAccessibility(Design.Motion.hover), value: showsMenu)
    }
}

/// What can be done about a row: quit it, slow it down, find it.
struct PanelProcessMenu: View {
    let subject: ProcessSubject
    let origin: String
    let actions: PanelProcessActions?
    var activityMonitorTab: Int?

    @Environment(\.panelActions) private var panel

    var body: some View {
        if let block = subject.block {
            // Shown, and not offered: the reason is the menu's first line.
            Text(localizing: ProcessActionCopy.blockReason(block))
            Divider()
        } else if let actions {
            quit(actions)
            if actions.efficiency != nil { priority(actions) }
            if actions.canKeepAwake {
                Toggle(isOn: Binding(
                    get: { actions.isAwaited(subject) },
                    set: { $0 ? actions.keepAwake(until: subject, in: origin) : actions.stopKeepingAwake() })) {
                        Label("Keep Awake Until It Quits", systemImage: "cup.and.saucer")
                    }
            }
            Divider()
        }
        Button {
            panel.openActivityMonitor(activityMonitorTab ?? PanelModule.processes.activityMonitorTab)
        } label: {
            Label("Show in Activity Monitor", systemImage: "list.bullet.rectangle")
        }
        if let path = subject.path, path.hasPrefix("/") {
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
            } label: {
                Label("Show in Finder", systemImage: "folder")
            }
        }
        if case .process(let pid, _) = subject.kind {
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString("\(pid)", forType: .string)
            } label: {
                Label("Copy PID (\(pid))", systemImage: "doc.on.doc")
            }
        }
    }

    /// Quit, and with Option held the force quit behind its question. The menu shows
    /// the alternate where macOS can; the click checks the key itself everywhere.
    @ViewBuilder
    private func quit(_ actions: PanelProcessActions) -> some View {
        let button = Button(role: .destructive) {
            actions.quit(subject, in: origin)
        } label: {
            if case .process = subject.kind {
                Label("Quit Process (\(subject.name))", systemImage: "xmark.circle")
            } else {
                Label("Quit \(subject.name)", systemImage: "xmark.circle")
            }
        }
        if #available(macOS 15.0, *) {
            button.modifierKeyAlternate(.option) {
                Button(role: .destructive) {
                    actions.askForceQuit(subject, in: origin)
                } label: {
                    Label("Force Quit \(subject.name)…", systemImage: "bolt.circle")
                }
            }
        } else {
            button
        }
    }

    /// One move, and the same move as a rule. The rule is a check mark: ticked, it is
    /// the only line, and clearing it undoes everything.
    @ViewBuilder
    private func priority(_ actions: PanelProcessActions) -> some View {
        if actions.isAlways(subject) {
            EmptyView()
        } else if actions.isDemoted(subject) {
            Button {
                actions.restore(subject, in: origin)
            } label: {
                Label(LocalizedStringKey(ProcessActionCopy.restoreTitle()), systemImage: "arrow.uturn.backward.circle")
            }
        } else {
            Button {
                actions.demote(subject, in: origin)
            } label: {
                Label(LocalizedStringKey(ProcessActionCopy.demoteTitle()), systemImage: "leaf")
            }
        }
        if actions.canBeAlways(subject) {
            Toggle(isOn: Binding(
                get: { actions.isAlways(subject) },
                set: { on in
                    if on {
                        actions.demote(subject, in: origin, always: true)
                    } else {
                        actions.restore(subject, in: origin)
                    }
                })) {
                    Label(LocalizedStringKey(ProcessActionCopy.alwaysTitle()), systemImage: "pin")
                }
        }
        let others = actions.others(than: subject)
        if !others.isEmpty {
            Menu {
                ForEach(others) { app in
                    // Ticked, as the rule above is: clearing it puts the app back.
                    Toggle(isOn: Binding(get: { true }, set: { if !$0 { actions.restore(app) } })) {
                        Text(verbatim: app.name)
                    }
                }
            } label: {
                Label(LocalizedStringKey(ProcessActionCopy.othersTitle()), systemImage: "square.stack.3d.down.right")
            }
        }
    }
}

/// "P" or "E" beside an app's name ("S" on an M5): the kind of core it has been running
/// on over the last few seconds. Measured by the kernel, not guessed from its priority, so it also
/// shows whether a move to the efficiency cores took.
struct PanelCoreBadge: View {
    let cores: CoreUse

    private var isPerformance: Bool { cores.kind == .performance }

    var body: some View {
        Text(verbatim: cores.kind.tier()?.letter ?? "")
            .font(.system(size: 8, weight: .semibold, design: .rounded))
            .foregroundStyle(isPerformance ? Design.Palette.primaryText : Design.Palette.secondaryText)
            .frame(width: 12, height: 12)
            .background {
                // Filled for the fast cores, an outline for the frugal ones: the two
                // can be told apart before the letter is read.
                let shape = RoundedRectangle(cornerRadius: 3, style: .continuous)
                if isPerformance {
                    shape.fill(Design.Palette.primaryText.opacity(0.14))
                } else {
                    shape.strokeBorder(Design.Palette.tertiaryText, lineWidth: 0.75)
                }
            }
            .help(Self.explanation(cores))
            .accessibilityLabel(Self.explanation(cores))
    }

    static func explanation(_ cores: CoreUse) -> String {
        let fast = Int((cores.performanceShare * 100).rounded())
        let share = cores.kind == .performance ? fast : 100 - fast
        switch cores.kind.tier() ?? .performance {
        case .superior:
            return String(localized: "On the super cores for \(share)% of its time")
        case .performance:
            return String(localized: "On the performance cores for \(share)% of its time")
        case .efficiency:
            return String(localized: "On the efficiency cores for \(share)% of its time")
        }
    }
}

/// The sign that a row's processes are in the background band. A leaf, the mark
/// macOS itself uses for running on less; it says a state, and no number.
struct PanelEfficiencyMarker: View {
    var body: some View {
        Image(systemName: "leaf.fill")
            .font(.system(size: 8, weight: .medium))
            .foregroundStyle(Design.Palette.secondaryText)
            .help(LocalizedStringKey(ProcessActionCopy.markerTitle()))
            .accessibilityLabel(LocalizedStringKey(ProcessActionCopy.markerTitle()))
    }
}

/// The line under a row: what the action did, or the question it needs answered.
struct PanelProcessNoteView: View {
    let note: ProcessNote
    let actions: PanelProcessActions

    private var name: String { note.subject.name }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Design.Space.s) {
            content
        }
        // Under the name, not under the icon: the line belongs to the row above.
        .padding(.leading, Design.Space.s + Design.Space.l + Design.Space.s)
        .padding(.trailing, Design.Space.s)
        .padding(.vertical, Design.Space.xxs)
        .frame(maxWidth: .infinity, minHeight: 20, alignment: .leading)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var content: some View {
        switch note.state {
        case .quitting:
            line(String(localized: "Quitting \(name)…"))
        case .gone(let forced):
            line(forced ? String(localized: "\(name) was force quit.") : String(localized: "\(name) quit."))
        case .stillRunning:
            line(String(localized: "\(name) is still running."))
            Spacer(minLength: Design.Space.xs)
            SmallButton("Force Quit…") { actions.askForceQuit(note.subject, in: note.origin) }
            dismiss
        case .confirmForce:
            VStack(alignment: .leading, spacing: 1) {
                line(String(localized: "Force quit \(name)?"), style: Design.Palette.primaryText)
                line(String(localized: "Unsaved changes will be lost."))
            }
            Spacer(minLength: Design.Space.xs)
            SmallButton("Cancel") { actions.dismiss(note) }
            // The system's own red, and only here: the one press that cannot be undone.
            SmallButton("Force Quit", tint: Color(nsColor: .systemRed)) { actions.confirmForceQuit(note) }
        case .problem(let text):
            Image(systemName: "exclamationmark.triangle.fill")
                .font(Design.Text.caption)
                .foregroundStyle(Design.Palette.warning)
                .accessibilityHidden(true)
            line(text, style: Design.Palette.warning)
            Spacer(minLength: Design.Space.xs)
            dismiss
        case .caution(let text):
            line(text)
            Spacer(minLength: Design.Space.xs)
            SmallButton(EfficiencyCores.hasEfficiencyCores ? "Move Anyway" : "Lower Anyway") {
                actions.demote(note.subject, in: note.origin, always: note.always, anyway: true)
            }
            dismiss
        }
    }

    private func line(_ text: String, style: Color = Design.Palette.secondaryText) -> some View {
        Text(verbatim: text)
            .font(Design.Text.caption)
            .foregroundStyle(style)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var dismiss: some View {
        Button {
            actions.dismiss(note)
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 8, weight: .semibold))
                .foregroundStyle(Design.Palette.tertiaryText)
                .frame(width: Design.Space.l, height: Design.Space.l)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableButtonStyle())
        .help("Dismiss")
        .accessibilityLabel("Dismiss")
    }
}

/// The notes of rows that have left the list: an app that quit takes its row with
/// it, and the line saying so is shown where the row was last.
struct PanelProcessOrphanNotes: View {
    let origin: String
    let shown: Set<String>

    @Environment(\.processActions) private var actions

    var body: some View {
        if let actions {
            ForEach(actions.orphans(in: origin, shown: shown)) { note in
                PanelProcessNoteView(note: note, actions: actions)
                    .transition(.opacity)
            }
        }
    }
}

/// Renderer only. `MUSTATS_RENDER_PROCESS=confirm:Xcode,demoted:Music,hover:Music`
/// draws the states a still image cannot reach by clicking: a row's note
/// (`quitting`, `running`, `confirm`, `gone`, `problem`, `caution`), the efficiency
/// marker, `always` for the same as a rule, and the icon as it is under the pointer.
@MainActor
enum PanelProcessRender {
    private static let requests: [(state: String, name: String)] = {
        (ProcessInfo.processInfo.environment["MUSTATS_RENDER_PROCESS"] ?? "")
            .split(separator: ",").compactMap { item in
                let parts = item.split(separator: ":", maxSplits: 1).map(String.init)
                return parts.count == 2 ? (parts[0], parts[1]) : nil
            }
    }()

    static func hovers(_ subject: ProcessSubject) -> Bool {
        requests.contains { $0.state == "hover" && $0.name == subject.name }
    }

    /// The model the offscreen panel draws with.
    static func actions(apps: [AppUsage], settings: SettingsStore) -> PanelProcessActions {
        // Every call answers "yes, done" and touches nothing.
        let efficiency = EfficiencyCores(fileURL: nil, system: .init(
            lookup: { ProcessIdentity(pid: $0, startSeconds: 1, startMicroseconds: 0) },
            setBackground: { _, _ in 0 }, currentUID: 501, ownPID: 1))
        let rules = EfficiencyRules(settings: settings, cores: efficiency, system: .init(
            bundleIdentifier: { $0 }, running: { [] }, members: { _ in [:] }, passes: []))
        let actions = PanelProcessActions(efficiency: efficiency, rules: rules, settings: settings)
        for request in requests {
            guard let app = apps.first(where: { $0.name == request.name }) else { continue }
            let subject = ProcessSubject(app: app)
            let state: ProcessNote.State?
            switch request.state {
            case "quitting": state = .quitting
            case "running": state = .stillRunning
            case "confirm": state = .confirmForce
            case "gone": state = .gone(forced: false)
            case "problem": state = .problem(PanelProcessActions.blockProblem(.otherUser, name: app.name))
            case "caution": state = .caution(String(localized: "\(app.name) is playing audio. The audio can have interruptions."))
            case "demoted", "always":
                let identity = ProcessIdentity(pid: max(app.leaderPID, 2), startSeconds: 1, startMicroseconds: 0)
                let facts = ProcessFacts(identity: identity, uid: 501, name: app.name, path: app.path)
                if request.state == "always" {
                    rules.add(app: app.path, name: app.name, moving: [facts])
                } else {
                    efficiency.demote([facts], group: app.path, name: app.name)
                }
                state = nil
            default: state = nil
            }
            if let state { actions.show(state, for: subject, in: PanelModule.processes.rawValue) }
        }
        return actions
    }
}
