import SwiftUI
import MuStatsKit

/// A list to put in order and to pick from: a click shows or hides a row, a drag moves it.
///
/// The rows make way under the finger as it goes, with a tick for each, so where a row
/// will land is seen and felt before it is let go. Shared by the Tools tab and Settings:
/// one gesture to learn for everything that can be put in order.
struct ArrangeList<Item: Hashable>: View {
    struct Entry {
        var title: String
        var symbol: String
        /// Beside the title: when the row is there, for one that is not always.
        var note: String?
        var isOn: Bool
        /// The last one on cannot go off where an empty list makes no sense.
        var isLocked = false
    }

    let items: [Item]
    var rowHeight: CGFloat = 32
    var font: Font = Design.Text.rowTitle
    let entry: (Item) -> Entry
    let toggle: (Item) -> Void
    /// The whole new order, once, when a row is put down.
    let reorder: ([Item]) -> Void

    /// The order under the finger, while there is one.
    @State private var order: [Item]?
    @State private var held: Item?
    @State private var travel: CGFloat = 0
    /// Where the held row was when it was picked up.
    @State private var origin = 0

    private var shown: [Item] { order ?? items }

    private static var glide: Animation? {
        Design.Motion.respectingAccessibility(.spring(duration: 0.28, bounce: 0.18))
    }

    var body: some View {
        ZStack(alignment: .top) {
            // Placed by hand and not by a stack: a row changes place by sliding there, and
            // the one held is wherever the finger is.
            ForEach(items, id: \.self) { item in
                let index = shown.firstIndex(of: item) ?? 0
                let isHeld = held == item
                ArrangeRow(entry: entry(item), font: font, isHeld: isHeld)
                    .frame(height: rowHeight)
                    .offset(y: isHeld ? heldOffset : CGFloat(index) * rowHeight)
                    .zIndex(isHeld ? 1 : 0)
                    .contentShape(Rectangle().offset(y: isHeld ? heldOffset : CGFloat(index) * rowHeight))
                    .onTapGesture { flip(item) }
                    .gesture(drag(item))
                    .contextMenu {
                        Button("Move Up") { move(item, by: -1) }.disabled(index == 0)
                        Button("Move Down") { move(item, by: 1) }.disabled(index == items.count - 1)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(localizing: entry(item).title))
                    .accessibilityValue(entry(item).isOn ? Text("Shown") : Text("Hidden"))
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { flip(item) }
                    .accessibilityAction(named: Text("Move Up")) { move(item, by: -1) }
                    .accessibilityAction(named: Text("Move Down")) { move(item, by: 1) }
            }
        }
        .frame(maxWidth: .infinity, minHeight: CGFloat(items.count) * rowHeight, alignment: .top)
        // The setting has answered with the order asked for.
        .onChange(of: items) { if held == nil { order = nil } }
    }

    private var heldOffset: CGFloat {
        let wanted = CGFloat(origin) * rowHeight + travel
        let last = CGFloat(items.count - 1) * rowHeight
        // Past either end it follows with a third of the finger's way, like a drawer at
        // the end of its run.
        if wanted < 0 { return wanted / 3 }
        return wanted > last ? last + (wanted - last) / 3 : wanted
    }

    private func drag(_ item: Item) -> some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .global)
            .onChanged { value in
                if held == nil {
                    origin = shown.firstIndex(of: item) ?? 0
                    order = shown
                    withAnimation(Self.glide) { held = item }
                    Haptics.tap()
                }
                guard held == item, var next = order, let now = next.firstIndex(of: item) else { return }
                travel = value.translation.height
                let target = Self.slot(origin: origin, travel: travel, height: rowHeight, count: items.count)
                guard target != now else { return }
                next.remove(at: now)
                next.insert(item, at: target)
                withAnimation(Self.glide) { order = next }
                Haptics.tick()
            }
            .onEnded { _ in
                guard held == item else { return }
                let final = shown
                withAnimation(Self.glide) {
                    held = nil
                    travel = 0
                }
                Haptics.thud()
                if final == items { order = nil } else { reorder(final) }
            }
    }

    /// The place a row picked up at `origin` is over, after so much travel.
    static func slot(origin: Int, travel: CGFloat, height: CGFloat, count: Int) -> Int {
        min(max(Int((CGFloat(origin) + travel / height).rounded()), 0), max(count - 1, 0))
    }

    private func flip(_ item: Item) {
        guard !entry(item).isLocked else { return }
        Haptics.tap()
        withAnimation(Self.glide) { toggle(item) }
    }

    private func move(_ item: Item, by step: Int) {
        guard let index = items.firstIndex(of: item), items.indices.contains(index + step) else { return }
        var next = items
        next.swapAt(index, index + step)
        Haptics.tick()
        withAnimation(Self.glide) { reorder(next) }
    }
}

private struct ArrangeRow<Item: Hashable>: View {
    let entry: ArrangeList<Item>.Entry
    let font: Font
    let isHeld: Bool

    @State private var isHovering = false

    var body: some View {
        HStack(spacing: Design.Space.m) {
            ArrangeCheck(isOn: entry.isOn)
                .opacity(entry.isLocked ? 0.45 : 1)
            Image(systemName: entry.symbol)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(entry.isOn ? Design.Palette.primaryText : Design.Palette.tertiaryText)
                .frame(width: 20)
            Text(localizing: entry.title)
                .font(font)
                .foregroundStyle(entry.isOn ? Design.Palette.primaryText : Design.Palette.secondaryText)
                .lineLimit(1)
            Spacer(minLength: Design.Space.s)
            if let note = entry.note {
                Text(localizing: note)
                    .font(Design.Text.caption)
                    .foregroundStyle(Design.Palette.secondaryText)
                    .lineLimit(1)
            }
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(isHovering || isHeld ? Design.Palette.secondaryText : Design.Palette.tertiaryText)
        }
        .padding(.horizontal, Design.Space.m)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            let shape = RoundedRectangle(cornerRadius: Design.Radius.control, style: .continuous)
            if isHeld {
                // Opaque: it passes over the others.
                shape.fill(Color(nsColor: .windowBackgroundColor))
                    .overlay(shape.fill(Design.Palette.accent.opacity(0.12)))
                    .overlay(shape.strokeBorder(Design.Palette.cardRim, lineWidth: Design.Space.hairline))
                    .shadow(color: .black.opacity(0.28), radius: 8, y: 3)
            } else {
                shape.fill(isHovering ? Design.Palette.primaryText.opacity(0.06) : .clear)
            }
        }
        .scaleEffect(isHeld ? 1.02 : 1)
        .onHover { isHovering = $0 }
    }
}

/// The mark of a row that is shown: a filled disc that pops in, an empty ring otherwise.
private struct ArrangeCheck: View {
    let isOn: Bool

    var body: some View {
        ZStack {
            Circle()
                .strokeBorder(Design.Palette.tertiaryText, lineWidth: 1.2)
                .opacity(isOn ? 0 : 1)
            Circle()
                .fill(Design.Palette.accent)
                .overlay {
                    Image(systemName: "checkmark")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.white)
                }
                .scaleEffect(isOn ? 1 : 0.4)
                .opacity(isOn ? 1 : 0)
        }
        .frame(width: 16, height: 16)
    }
}
