import SwiftUI
import AppKit
import MuStatsKit

/// One tool, on a card of its own.
struct ToolCard<Content: View>: View {
    @ViewBuilder var content: Content

    @State private var isHovering = false
    @Environment(\.toolIsCompact) private var isCompact
    @Environment(\.toolExpansion) private var expansion

    var body: some View {
        VStack(alignment: .leading, spacing: Design.Space.m) { content }
            .padding(.horizontal, Design.Space.l)
            .padding(.vertical, 10)
            // Centred in height: beside a taller tile, a short one does not hang from the top.
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background { if isCompact, let expansion { expander(expansion) } }
            .cardSurface()
            .accessibilityElement(children: .contain)
    }

    /// The whole tile, under its content, shows and hides the slider. Only the disc is above
    /// it: the disc is what turns the tool on, and it is small so that no press does it by
    /// accident.
    private func expander(_ expansion: ToolExpansion) -> some View {
        Button(action: expansion.toggle) {
            Rectangle()
                .fill(Design.Palette.controlFill.opacity(isHovering ? 0.5 : 0))
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableButtonStyle(scale: 1))
        .onHover { isHovering = $0 }
        .clipShape(RoundedRectangle(cornerRadius: Design.Radius.card + 2, style: .continuous))
        .help(expansion.isOpen ? "Hide the slider" : "Show the slider")
        .accessibilityLabel(expansion.isOpen ? "Hide the slider" : "Show the slider")
    }
}

/// The tool's glyph on a disc, full of colour while the tool is doing something: which
/// tools are on is read down the left edge without reading a word.
struct ToolBadge: View {
    let symbol: String
    let lit: Bool

    static let side: CGFloat = 28

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(lit ? Color.white : Design.Palette.primaryText)
            .contentTransition(.symbolEffect(.replace))
            .symbolEffect(.bounce, value: lit)
            .frame(width: Self.side, height: Self.side)
            .background(Circle().fill(lit ? Design.Palette.accent : Design.Palette.controlFill))
            .animation(Design.Motion.respectingAccessibility(Design.Motion.selection), value: lit)
            .accessibilityHidden(true)
    }
}

/// The top of a tool: its badge, its name, and what it is doing now. With an `action` the
/// badge switches the tool.
struct ToolHeader<Aside: View>: View {
    let symbol: String
    let title: String
    let value: String
    var detail: String?
    let lit: Bool
    var help: String?
    /// A tool that does one thing, and is not on or off, is a button all over.
    var isWhole = false
    var action: (() -> Void)?
    @ViewBuilder var aside: Aside

    @State private var isHovering = false
    @Environment(\.toolIsCompact) private var isCompact
    @Environment(\.toolExpansion) private var expansion
    @Environment(\.toolHeaderIsAbove) private var isAbove

    var body: some View {
        if !isAbove { header }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: Design.Space.m) {
            if let action, isWhole {
                Button(action: action) {
                    HStack(spacing: Design.Space.m) { badge; words }.contentShape(Rectangle())
                }
                .buttonStyle(PressableButtonStyle(scale: 0.97))
                .onHover { isHovering = $0 }
                .help(helpText)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(localizing: title))
                .accessibilityValue(Text(verbatim: value))
                .accessibilityAddTraits(.isButton)
                .accessibilityAction(.default, action)
            } else if let action {
                // Only the disc switches: a press on the words is not a wish to turn it on.
                Button(action: action) { badge.contentShape(Circle()) }
                    .buttonStyle(PressableButtonStyle())
                    .onHover { isHovering = $0 }
                    .help(helpText)
                    .accessibilityLabel(Text(localizing: title))
                    .accessibilityValue(Text(verbatim: value))
                    .accessibilityAddTraits(.isToggle)
                Group {
                    words
                    if isCompact, let expansion { arrow(expansion) }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            } else {
                HStack(spacing: Design.Space.m) { badge; words }.accessibilityElement(children: .combine)
            }
            if !isCompact { aside }
        }
    }

    private var helpText: Text { help.map { Text(localizing: $0) } ?? Text(verbatim: "") }

    private func arrow(_ expansion: ToolExpansion) -> some View {
        Image(systemName: "chevron.down")
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(Design.Palette.secondaryText)
            .rotationEffect(.degrees(expansion.isOpen ? 180 : 0))
            .frame(width: 22, height: 22)
            .background(Design.Palette.controlFill, in: Circle())
    }

    private var badge: some View {
        ToolBadge(symbol: symbol, lit: lit).brightness(isHovering ? 0.06 : 0)
    }

    private var words: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                Text(localizing: title)
                    .font(Design.Text.label)
                    .foregroundStyle(Design.Palette.secondaryText)
                HStack(alignment: .firstTextBaseline, spacing: Design.Space.s) {
                    Text(verbatim: value)
                        .font(.system(size: 13, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Design.Palette.primaryText)
                        .contentTransition(.numericText())
                        .minimumScaleFactor(0.85)
                    if let detail, !isCompact {
                        Text(verbatim: detail)
                            .font(Design.Text.label.monospacedDigit())
                            .foregroundStyle(Design.Palette.secondaryText)
                            .contentTransition(.numericText())
                    }
                }
            }
            .lineLimit(1)
            Spacer(minLength: 0)
        }
    }
}

extension ToolHeader where Aside == EmptyView {
    init(symbol: String, title: String, value: String, detail: String? = nil, lit: Bool,
         help: String? = nil, isWhole: Bool = false, action: (() -> Void)? = nil) {
        self.init(symbol: symbol, title: title, value: value, detail: detail, lit: lit,
                  help: help, isWhole: isWhole, action: action) { EmptyView() }
    }
}

/// An option of a tool, on or off, as a capsule under its lever.
struct ToolChip<Label: View>: View {
    let isOn: Bool
    @ViewBuilder var label: Label

    var body: some View {
        HStack(spacing: Design.Space.xs) { label }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(Design.Palette.primaryText)
            .lineLimit(1)
            .padding(.horizontal, 9)
            .frame(height: 22)
            .background(Capsule().fill(isOn ? Design.Palette.accent.opacity(0.28) : Design.Palette.controlFill))
            .contentShape(Capsule())
            .animation(Design.Motion.respectingAccessibility(Design.Motion.hover), value: isOn)
    }
}

/// A word on the track's grey: a small thing to press beside what it acts on.
struct SmallButton: View {
    let title: LocalizedStringKey
    var tint = Design.Palette.primaryText
    let action: () -> Void

    init(_ title: LocalizedStringKey, tint: Color = Design.Palette.primaryText, action: @escaping () -> Void) {
        self.title = title
        self.tint = tint
        self.action = action
    }

    @State private var isHovering = false

    var body: some View {
        Button {
            action()
        } label: {
            Text(title)
                .font(Design.Text.caption.weight(.medium))
                .foregroundStyle(tint)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, Design.Space.m)
                .frame(height: 20)
                .background(Design.Palette.controlFill, in: Capsule())
                .background(Design.Palette.controlFill.opacity(isHovering ? 0.8 : 0), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(PressableButtonStyle())
        .onHover { isHovering = $0 }
    }
}

/// A sentence under a control, only where the control cannot say it.
struct ToolNote: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(verbatim: text)
            .font(Design.Text.caption)
            .foregroundStyle(Design.Palette.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A problem the user can act on, said once, with the sign that it is one.
struct WarningLine: View {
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
