import SwiftUI
import MuStatsKit

/// The Tools tab laid out to be arranged: drag a tile to move it, its corner to resize
/// it, the minus to take it out. The others make way under the finger, with a tap on the
/// trackpad at each place and each size.
struct ToolGridEditor: View {
    let settings: SettingsStore

    /// The layout under the finger, while there is one.
    @State private var order: [PanelTool]?
    @State private var held: PanelTool?
    @State private var origin = CGRect.zero
    @State private var travel = CGSize.zero
    /// The tile last made way for. It has to be left before it gives way again, or two
    /// tiles of different sizes would trade places for as long as the finger is still.
    @State private var passed: PanelTool?
    @State private var resizing: PanelTool?
    @State private var newSize: ToolSize?

    static let tileHeight: CGFloat = 60

    private var panel: PanelSettings { settings.settings.panel }
    private var shown: [PanelTool] { order ?? panel.visibleTools }
    private var hidden: [PanelTool] { panel.orderedTools.filter(panel.hiddenTools.contains) }

    private func size(_ tool: PanelTool) -> ToolSize {
        if tool == resizing, let newSize { return newSize }
        return panel.size(of: tool)
    }

    private static var glide: Animation? {
        Design.Motion.respectingAccessibility(.spring(duration: 0.28, bounce: 0.18))
    }

    var body: some View {
        let frames = ToolGrid.frames(shown, height: Self.tileHeight, size: size)
        VStack(alignment: .leading, spacing: Design.Space.l) {
            ZStack(alignment: .topLeading) {
                Color.clear
                ForEach(panel.visibleTools) { tool in
                    let frame = frames[tool] ?? .zero
                    let isHeld = held == tool
                    let place = isHeld ? origin.origin + travel : frame.origin
                    tile(tool, isHeld: isHeld)
                        .frame(width: frame.width, height: frame.height)
                        .offset(x: place.x, y: place.y)
                        .zIndex(isHeld || resizing == tool ? 1 : 0)
                        .transition(.scale(scale: 0.8).combined(with: .opacity))
                }
            }
            .frame(width: ToolGrid.width, height: frames.values.map(\.maxY).max() ?? 0)
            .frame(maxWidth: .infinity)
            if !hidden.isEmpty { tray }
        }
        .padding(.vertical, Design.Space.xs)
        .onChange(of: panel.visibleTools) { if held == nil { order = nil } }
    }

    // MARK: Tile

    private func tile(_ tool: PanelTool, isHeld: Bool) -> some View {
        ToolEditorTile(tool: tool, size: size(tool), isHeld: isHeld,
                       hide: { hide(tool) }, resize: resize(tool))
            .contentShape(Rectangle())
            .gesture(drag(tool))
            .contextMenu {
                Picker("Size", selection: Binding(get: { size(tool) }, set: { set(tool, to: $0) })) {
                    ForEach(tool.sizes, id: \.self) { Text(localizing: $0.label).tag($0) }
                }
                .pickerStyle(.inline)
                Divider()
                Button("Move Up") { step(tool, by: -1) }.disabled(shown.first == tool)
                Button("Move Down") { step(tool, by: 1) }.disabled(shown.last == tool)
                Button("Hide") { hide(tool) }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(localizing: tool.label))
            .accessibilityValue(Text(localizing: size(tool).label))
            .accessibilityAdjustableAction { direction in
                guard let index = tool.sizes.firstIndex(of: size(tool)) else { return }
                let next = direction == .increment ? index + 1 : index - 1
                if tool.sizes.indices.contains(next) { set(tool, to: tool.sizes[next]) }
            }
            .accessibilityAction(named: Text("Move Up")) { step(tool, by: -1) }
            .accessibilityAction(named: Text("Move Down")) { step(tool, by: 1) }
            .accessibilityAction(named: Text("Hide")) { hide(tool) }
    }

    private var tray: some View {
        VStack(alignment: .leading, spacing: Design.Space.s) {
            Text("Not in the panel")
                .font(.callout)
                .foregroundStyle(Design.Palette.secondaryText)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: Design.Space.s, alignment: .leading)],
                      alignment: .leading, spacing: Design.Space.s) {
                ForEach(hidden) { tool in
                    Button { show(tool) } label: {
                        ToolChip(isOn: false) {
                            Image(systemName: "plus.circle.fill").foregroundStyle(Color(nsColor: .systemGreen))
                            Text(localizing: tool.label)
                        }
                    }
                    .buttonStyle(PressableButtonStyle())
                    .accessibilityLabel(Text("Show \(String(localized: String.LocalizationValue(tool.label)))"))
                }
            }
        }
        .frame(width: ToolGrid.width, alignment: .leading)
        .frame(maxWidth: .infinity)
    }

    // MARK: Moving

    private func drag(_ tool: PanelTool) -> some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .global)
            .onChanged { value in
                guard resizing == nil else { return }
                if held == nil {
                    origin = ToolGrid.frames(shown, height: Self.tileHeight, size: size)[tool] ?? .zero
                    order = shown
                    withAnimation(Self.glide) { held = tool }
                    Haptics.move()
                }
                guard held == tool else { return }
                travel = value.translation
                let finger = CGPoint(x: origin.midX + travel.width, y: origin.midY + travel.height)
                let frames = ToolGrid.frames(shown, height: Self.tileHeight, size: size)
                let over = frames.first { $0.key != tool && $0.value.contains(finger) }?.key
                guard over != passed else { return }
                passed = over
                guard let over else { return }
                withAnimation(Self.glide) { order = Self.moving(tool, onto: over, in: shown) }
                Haptics.move()
            }
            .onEnded { _ in
                guard held == tool else { return }
                let final = shown
                withAnimation(Self.glide) {
                    held = nil
                    travel = .zero
                }
                passed = nil
                Haptics.move(.firm)
                if final == panel.visibleTools { order = nil } else { save(final) }
            }
    }

    /// The order after `tool` takes the place of `target`, which moves toward where
    /// `tool` came from.
    static func moving(_ tool: PanelTool, onto target: PanelTool, in order: [PanelTool]) -> [PanelTool] {
        guard let from = order.firstIndex(of: tool), let to = order.firstIndex(of: target) else { return order }
        var next = order
        next.remove(at: from)
        next.insert(tool, at: to)
        return next
    }

    /// The hidden ones keep their order, after the ones that are shown.
    private func save(_ visible: [PanelTool]) {
        settings.update { $0.panel.toolOrder = visible + $0.panel.orderedTools.filter { !visible.contains($0) } }
    }

    private func step(_ tool: PanelTool, by step: Int) {
        let now = panel.visibleTools
        guard let index = now.firstIndex(of: tool), now.indices.contains(index + step) else { return }
        Haptics.tap()
        withAnimation(Self.glide) { save(Self.moving(tool, onto: now[index + step], in: now)) }
    }

    // MARK: Size

    /// Pulled, the corner goes from size to size under the finger. Clicked, it goes to
    /// the next one.
    private func resize(_ tool: PanelTool) -> AnyGesture<Void> {
        AnyGesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .onChanged { value in
                if resizing == nil {
                    resizing = tool
                    newSize = panel.size(of: tool)
                }
                guard resizing == tool else { return }
                let next = Self.size(of: tool, from: panel.size(of: tool), pulled: value.translation.width)
                guard next != newSize else { return }
                withAnimation(Self.glide) { newSize = next }
                Haptics.move()
            }
            .onEnded { value in
                guard resizing == tool else { return }
                let isClick = abs(value.translation.width) < 3 && abs(value.translation.height) < 3
                let final = isClick ? Self.next(after: panel.size(of: tool), of: tool) : newSize
                withAnimation(Self.glide) {
                    resizing = nil
                    newSize = nil
                    if let final, final != panel.size(of: tool) {
                        settings.update { $0.panel.toolSizes[tool] = final }
                    }
                }
                Haptics.move(.firm)
            }
            .map { _ in })
    }

    /// The size whose width is nearest to where the corner was pulled.
    static func size(of tool: PanelTool, from size: ToolSize, pulled: CGFloat) -> ToolSize {
        let width = ToolGrid.width(columns: CGFloat(size.columns)) + pulled
        return tool.sizes.min {
            abs(ToolGrid.width(columns: CGFloat($0.columns)) - width) < abs(ToolGrid.width(columns: CGFloat($1.columns)) - width)
        } ?? size
    }

    static func next(after size: ToolSize, of tool: PanelTool) -> ToolSize {
        guard let index = tool.sizes.firstIndex(of: size) else { return tool.defaultSize }
        return tool.sizes[(index + 1) % tool.sizes.count]
    }

    private func set(_ tool: PanelTool, to size: ToolSize) {
        Haptics.tap()
        withAnimation(Self.glide) { settings.update { $0.panel.toolSizes[tool] = size } }
    }

    // MARK: In and out

    private func hide(_ tool: PanelTool) {
        withAnimation(Self.glide) { settings.update { $0.panel.hiddenTools.insert(tool) } }
    }

    /// Back at the end, where there is room and where the eye is.
    private func show(_ tool: PanelTool) {
        withAnimation(Self.glide) {
            settings.update {
                let visible = $0.panel.visibleTools + [tool]
                $0.panel.hiddenTools.remove(tool)
                $0.panel.toolOrder = visible + $0.panel.orderedTools.filter { !visible.contains($0) }
            }
        }
    }
}

private func + (point: CGPoint, travel: CGSize) -> CGPoint {
    CGPoint(x: point.x + travel.width, y: point.y + travel.height)
}

/// One tile of the editor: the tool's face with nothing live in it, and its two handles.
private struct ToolEditorTile: View {
    let tool: PanelTool
    let size: ToolSize
    let isHeld: Bool
    let hide: () -> Void
    let resize: AnyGesture<Void>

    @State private var isHovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Design.Radius.card + 2, style: .continuous)
        face
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                // Opaque: a held one passes over the others.
                shape.fill(Color(nsColor: .windowBackgroundColor))
                    .overlay(shape.fill(Design.Palette.controlFill.opacity(isHovering || isHeld ? 1 : 0.7)))
                    .overlay(shape.strokeBorder(Design.Palette.cardRim, lineWidth: Design.Space.hairline))
                    .shadow(color: .black.opacity(isHeld ? 0.3 : 0), radius: 10, y: 4)
            }
            .overlay(alignment: .topLeading) {
                Button(action: hide) {
                    Image(systemName: "minus.circle.fill")
                        .font(.system(size: 14))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(Color.white, Color(nsColor: .systemGray))
                        .padding(3)
                        .contentShape(Circle())
                }
                .buttonStyle(PressableButtonStyle())
                .help("Hide")
                .offset(x: -8, y: -8)
            }
            .overlay(alignment: .topTrailing) {
                Image(systemName: "arrow.down.left.and.arrow.up.right")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(isHovering ? Design.Palette.primaryText : Design.Palette.secondaryText)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
                    .highPriorityGesture(resize)
                    .help("Drag to resize")
            }
            .scaleEffect(isHeld ? 1.04 : 1)
            .onHover { isHovering = $0 }
    }

    @ViewBuilder
    private var face: some View {
        let badge = ToolBadge(symbol: tool.symbolName, lit: false)
        if size == .small {
            VStack(spacing: 3) {
                badge
                Text(localizing: tool.label).font(Design.Text.caption).lineLimit(1).minimumScaleFactor(0.85)
            }
            .padding(.horizontal, Design.Space.xs)
        } else {
            HStack(spacing: Design.Space.m) {
                badge
                VStack(alignment: .leading, spacing: 0) {
                    Text(localizing: tool.label).font(.system(size: 12, weight: .semibold))
                    if let condition = tool.condition {
                        Text(localizing: condition)
                            .font(Design.Text.caption)
                            .foregroundStyle(Design.Palette.secondaryText)
                            .minimumScaleFactor(0.8)
                    }
                }
                .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Design.Space.l)
        }
    }
}
