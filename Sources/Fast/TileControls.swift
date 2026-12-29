import SwiftUI

/// The same layout control stays reachable in every pane, even when the
/// active page changes. Zoom and the title always belong to this tab.
struct TileBar: View {
    @ObservedObject var browser: Browser
    @ObservedObject var tab: Tab
    let group: TabTiles
    @State private var choosingLayout = false

    private var active: Bool { browser.activeID == tab.id }

    var body: some View {
        HStack(spacing: 2) {
            Button {
                choosingLayout.toggle()
            } label: {
                Image(systemName: "rectangle.split.2x2")
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .fixedSize()
            .accessibilityLabel("Tile layout")
            .accessibilityValue(group.pattern.rawValue)
            .keyTip("Tile Layout")
            .popover(isPresented: $choosingLayout, arrowEdge: .bottom) {
                VStack(spacing: 0) {
                    TileLayoutPicker(group: group) { pattern in
                        choosingLayout = false
                        browser.arrangeTiles(pattern)
                    }
                    Divider().padding(.vertical, 6).padding(.horizontal, 4)
                    if group.ids.first != tab.id {
                        action("Make This the First Tab") { browser.moveTileToFront(tab.id) }
                    }
                    action("Separate Tiled Tabs") { browser.endTiles() }
                }
                .buttonStyle(ChatMenuRow())
                .padding(10)
                .frame(width: 252)
                .onExitCommand { choosingLayout = false }
            }

            Button(action: select) {
                Text(tab.label)
                    .font(.system(size: 12, weight: active ? .semibold : .regular))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusable(false)
            .keyTip(tab.address?.absoluteString ?? tab.label)

            HStack(spacing: 0) {
                zoomButton("minus", title: "Zoom Out", increase: false)
                Button {
                    select()
                    tab.resetZoom()
                } label: {
                    Text("\(Int((tab.zoom * 100).rounded()))%")
                        .font(.system(size: 11).monospacedDigit())
                        .frame(width: 40, height: 24)
                        .contentShape(Rectangle())
                }
                .keyTip("Actual Size")
                zoomButton("plus", title: "Zoom In", increase: true)
            }
            .buttonStyle(.plain)
            .focusable(false)
        }
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(active ? Color.primary : Color.secondary)
        .padding(.horizontal, 6)
        .frame(height: 32)
        .background(Palette.ground)
        .overlay(alignment: .bottom) {
            Rectangle().fill(active ? Color.accentColor : Palette.ink.opacity(0.1)).frame(height: active ? 2 : 1)
        }
        .clipped()
    }

    private func action(_ title: String, perform: @escaping () -> Void) -> some View {
        Button {
            choosingLayout = false
            perform()
        } label: {
            Text(title)
                .font(.system(size: 13))
                .foregroundStyle(Palette.ink)
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
                .contentShape(Rectangle())
        }
    }

    private func select() {
        browser.focus(tab)
        if let page = tab.builtPage {
            BrowserWindows.shared.window(for: browser)?.makeFirstResponder(page)
        }
    }

    private func zoomButton(_ symbol: String, title: String, increase: Bool) -> some View {
        Button {
            select()
            tab.stepZoom(increasing: increase)
        } label: {
            Image(systemName: symbol).frame(width: 24, height: 24).contentShape(Rectangle())
        }
        .accessibilityLabel(title)
        .keyTip(title)
    }
}

struct TileLayoutPicker: View {
    let group: TabTiles
    let choose: (TilePattern) -> Void
    private static let equal: [TilePattern] = [.grid, .columns, .rows]
    private let size = CGSize(width: 40, height: 26)

    var rows: [[TilePattern]] {
        let patterns = TilePattern.available(group.ids.count)
        return [Self.equal.filter(patterns.contains), patterns.filter { !Self.equal.contains($0) }]
            .filter { !$0.isEmpty }
    }

    // A fresh arrangement resets the dividers. Draw the same plan at quarter
    // scale so its eight-point gutters leave two points between the panes.
    func frames(for pattern: TilePattern) -> [CGRect] {
        var preview = TabTiles(ids: group.ids)
        preview.pattern = pattern
        let scale = CGAffineTransform(scaleX: 4, y: 4)
        let bounds = CGRect(origin: .zero, size: size).applying(scale)
        return preview.plan(in: bounds).frames.map { $0.applying(scale.inverted()) }
    }

    var body: some View {
        VStack(spacing: 4) {
            ForEach(rows, id: \.self) { row in
                HStack(spacing: 4) {
                    ForEach(row, id: \.self) { pattern in
                        choice(pattern)
                    }
                }
            }
        }
    }

    private func choice(_ pattern: TilePattern) -> some View {
        let selected = group.pattern == pattern
        let equal = Self.equal.contains(pattern)
        let panes = frames(for: pattern)
        let shape = RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
        return Button {
            choose(pattern)
        } label: {
            Canvas { context, _ in
                for (index, pane) in panes.enumerated() {
                    let prominent = !equal && index == 0
                    let ink = Palette.ink.opacity(prominent ? 0.76 : 0.5)
                    let accent = Color.accentColor.opacity(equal || prominent ? 1 : 0.65)
                    let path = Path(roundedRect: pane, cornerRadius: 1.5) // design: miniature pane
                    context.fill(path, with: .color(selected ? accent : ink))
                }
            }
            .frame(width: size.width, height: size.height)
            .frame(maxWidth: .infinity)
            .frame(height: 46)
            .background(Color.accentColor.opacity(selected ? 0.1 : 0), in: shape)
            .overlay { if selected { shape.strokeBorder(Color.accentColor, lineWidth: 1.5) } }
            .contentShape(Rectangle())
        }
        .accessibilityLabel(pattern.rawValue)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .keyTip(pattern.rawValue)
    }
}

struct TileDivider: View {
    @ObservedObject var browser: Browser
    let index: Int
    let handle: TabTiles.Handle
    @State private var grabbed: CGFloat?
    @State private var hovered = false

    var body: some View {
        let vertical = handle.vertical
        Rectangle()
            .fill(Palette.ink.opacity(hovered || grabbed != nil ? 0.2 : 0.05))
            .overlay {
                Capsule()
                    .fill(Palette.ink.opacity(0.3))
                    .frame(width: vertical ? 2 : 24, height: vertical ? 24 : 2)
            }
            .overlay {
                EdgeHandle(
                    changed: { travel in
                        if grabbed == nil { grabbed = handle.value }
                        let change = vertical ? travel : -travel
                        browser.tiles?.shares[index] = handle.clamped((grabbed ?? handle.value) + change / handle.length)
                    },
                    ended: { _, _ in grabbed = nil },
                    doubled: { browser.tiles?.shares.removeAll() },
                    hover: { hovered = $0 },
                    vertical: !vertical
                )
            }
            .accessibilityLabel("Resize tiled tabs")
            .accessibilityAdjustableAction { direction in
                let delta: CGFloat = direction == .increment ? 0.05 : -0.05
                browser.tiles?.shares[index] = handle.clamped(handle.value + delta)
            }
    }
}

struct TileDividers: View {
    @ObservedObject var browser: Browser
    let group: TabTiles

    var body: some View {
        GeometryReader { room in
            let handles = group.plan(in: CGRect(origin: .zero, size: room.size)).handles
            ForEach(handles.indices, id: \.self) { index in
                let handle = handles[index]
                TileDivider(browser: browser, index: index, handle: handle)
                    .frame(width: handle.frame.width, height: handle.frame.height)
                    .position(x: handle.frame.midX, y: handle.frame.midY)
            }
        }
    }
}
