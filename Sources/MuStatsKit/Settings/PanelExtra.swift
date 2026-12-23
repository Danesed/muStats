/// The switches of the Extras tab, in the order they come in before anybody moves one.
public enum PanelExtra: String, Sendable, Codable, CaseIterable, Identifiable {
    case blockMusic, hideDesktopIcons, lockKeyboard

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .blockMusic: "Block Music"
        case .hideDesktopIcons: "Hide Desktop Icons"
        case .lockKeyboard: "Lock Keyboard"
        }
    }

    public var note: String {
        switch self {
        case .blockMusic: "Apple Music does not open, also when you press Play"
        case .hideDesktopIcons: "The files stay in the Desktop folder"
        case .lockKeyboard: "The screen goes black and the keys do nothing while you clean them"
        }
    }

    public var symbolName: String {
        switch self {
        case .blockMusic: "music.note"
        case .hideDesktopIcons: "menubar.dock.rectangle"
        case .lockKeyboard: "keyboard.fill"
        }
    }
}
