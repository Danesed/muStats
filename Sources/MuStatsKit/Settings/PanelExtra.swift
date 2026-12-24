/// The switches of the Extras tab, in the order they come in before anybody moves one.
public enum PanelExtra: String, Sendable, Codable, CaseIterable, Identifiable {
    case outputOrder, microphoneOrder, centerBalance, blockMusic, hideDesktopIcons, lockKeyboard

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .outputOrder: "Sound Output Order"
        case .microphoneOrder: "Microphone Order"
        case .centerBalance: "Center Balance"
        case .blockMusic: "Block Music"
        case .hideDesktopIcons: "Hide Desktop Icons"
        case .lockKeyboard: "Lock Keyboard"
        }
    }

    public var note: String {
        switch self {
        case .outputOrder: "A monitor or a dock takes the sound only if it is higher in your list"
        case .microphoneOrder: "Headphones become the microphone only if they are higher in your list"
        case .centerBalance: "Left and right stay equal"
        case .blockMusic: "Apple Music does not open, also when you press Play"
        case .hideDesktopIcons: "The files stay in the Desktop folder"
        case .lockKeyboard: "The screen goes black and the keys do nothing while you clean them"
        }
    }

    public var symbolName: String {
        switch self {
        case .outputOrder: "hifispeaker.fill"
        case .microphoneOrder: "mic.fill"
        case .centerBalance: "headphones"
        case .blockMusic: "music.note"
        case .hideDesktopIcons: "menubar.dock.rectangle"
        case .lockKeyboard: "keyboard.fill"
        }
    }
}
