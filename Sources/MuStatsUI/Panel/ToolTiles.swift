import SwiftUI
import MuStatsKit

/// Where the tiles of the Tools tab go: four columns, like Control Center. The panel and
/// the editor in Settings both ask here, so what is arranged is what is seen.
enum ToolGrid {
    static let columns = 4
    static let gap = Design.Space.s
    /// The width of the panel's cards.
    static let width = CGFloat(PanelSettings.width) - Design.Space.s * 2

    /// The width of so many columns, whole or not.
    static func width(columns count: CGFloat) -> CGFloat {
        let unit = (width - gap * CGFloat(columns - 1)) / CGFloat(columns)
        return unit * count + gap * (count - 1)
    }

    /// The columns each tile of a row gets. A row that is not full is stretched to the
    /// edge: a hole beside a tile reads as something missing.
    static func spans(_ row: [PanelTool], size: (PanelTool) -> ToolSize) -> [CGFloat] {
        let asked = row.map { CGFloat(size($0).columns) }
        let total = asked.reduce(0, +)
        return asked.map { $0 * CGFloat(columns) / total }
    }

    /// Each tool in the first row with room for it, so a small one fills the space an
    /// earlier row has left.
    static func rows(_ tools: [PanelTool], size: (PanelTool) -> ToolSize) -> [[PanelTool]] {
        var rows: [(tools: [PanelTool], room: Int)] = []
        for tool in tools {
            let needed = size(tool).columns
            if let row = rows.firstIndex(where: { $0.room >= needed }) {
                rows[row].tools.append(tool)
                rows[row].room -= needed
            } else {
                rows.append(([tool], columns - needed))
            }
        }
        return rows.map(\.tools)
    }

    /// The place of every tile where all are as tall.
    static func frames(_ tools: [PanelTool], height: CGFloat, size: (PanelTool) -> ToolSize) -> [PanelTool: CGRect] {
        var frames: [PanelTool: CGRect] = [:]
        for (index, row) in rows(tools, size: size).enumerated() {
            var x: CGFloat = 0
            for (tool, span) in zip(row, spans(row, size: size)) {
                let width = width(columns: span)
                frames[tool] = CGRect(x: x, y: CGFloat(index) * (height + gap), width: width, height: height)
                x += width + gap
            }
        }
        return frames
    }
}

/// A tool as an icon with its name: one press switches it.
struct SmallToolTile: View {
    let tool: PanelTool
    var symbol: String?
    let value: String
    let lit: Bool
    var help: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                ToolBadge(symbol: symbol ?? tool.symbolName, lit: lit)
                Text(localizing: tool.label)
                    .font(Design.Text.caption)
                    .foregroundStyle(Design.Palette.secondaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .padding(.horizontal, Design.Space.xs)
            .padding(.vertical, Design.Space.m)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableButtonStyle())
        .cardSurface()
        .help(help.map { Text(localizing: $0) } ?? Text(verbatim: value))
        .accessibilityLabel(Text(localizing: tool.label))
        .accessibilityValue(Text(verbatim: value))
    }
}

/// The arrow of a tile that has a lever to show under it.
struct ToolExpansion {
    let isOpen: Bool
    let toggle: () -> Void
}

private struct ToolExpansionKey: EnvironmentKey {
    static let defaultValue: ToolExpansion? = nil
}

private struct ToolHeaderIsAboveKey: EnvironmentKey {
    static let defaultValue = false
}

private struct ToolIsCompactKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Set in a tile of half the width: the controls stay, the words around them go.
    var toolIsCompact: Bool {
        get { self[ToolIsCompactKey.self] }
        set { self[ToolIsCompactKey.self] = newValue }
    }

    var toolExpansion: ToolExpansion? {
        get { self[ToolExpansionKey.self] }
        set { self[ToolExpansionKey.self] = newValue }
    }

    /// Set under an open tile, which already has the tool's name and what it is doing.
    var toolHeaderIsAbove: Bool {
        get { self[ToolHeaderIsAboveKey.self] }
        set { self[ToolHeaderIsAboveKey.self] = newValue }
    }
}
