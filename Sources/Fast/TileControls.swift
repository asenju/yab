import SwiftUI

/// The same layout control stays reachable in every pane, even when the
/// active page changes. Zoom and the title always belong to this tab.
struct TileBar: View {
    @ObservedObject var browser: Browser
    @ObservedObject var tab: Tab
    let group: TabTiles

    private var active: Bool { browser.activeID == tab.id }
    private var target: Tab? { browser.tileLinkTarget(of: tab) }

    var body: some View {
        HStack(spacing: 2) {
            Menu {
                ForEach(TilePattern.available(group.ids.count), id: \.rawValue) { pattern in
                    choice(pattern.rawValue, chosen: group.pattern == pattern) { browser.arrangeTiles(pattern) }
                }
                Divider()
                Menu("Open Links In") {
                    choice("This Tile", chosen: target == nil) { browser.linkTile(tab, to: nil) }
                    ForEach(browser.tileLinkTargets(of: tab)) { other in
                        choice(other.label, chosen: target === other) { browser.linkTile(tab, to: other) }
                    }
                }
                Toggle("Scroll Tiles Together", isOn: Binding(get: { group.scrollsTogether }, set: { browser.scrollTilesTogether($0) }))
                Divider()
                if group.ids.first != tab.id {
                    Button("Make This the First Tab") { browser.moveTileToFront(tab.id) }
                }
                Button("Separate Tiled Tabs") { browser.endTiles() }
            } label: {
                Image(systemName: "rectangle.split.2x2")
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .menuIndicator(.hidden)
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel("Tile layout")
            .keyTip("Tile Layout")

            if let target {
                mark("arrow.turn.down.right", title: "Links Open in \(target.label)") { browser.linkTile(tab, to: nil) }
            }
            if group.scrollsTogether {
                mark("arrow.up.and.down", title: "Scroll Tiles Separately") { browser.scrollTilesTogether(false) }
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

    private func select() {
        browser.focus(tab)
        if let page = tab.builtPage {
            BrowserWindows.shared.window(for: browser)?.makeFirstResponder(page)
        }
    }

    @ViewBuilder
    private func choice(_ title: String, chosen: Bool, act: @escaping () -> Void) -> some View {
        Button(action: act) {
            if chosen { Label(title, systemImage: "checkmark") } else { Text(title) }
        }
    }

    /// What this tile does with the others, while it does it. A click ends it.
    private func mark(_ symbol: String, title: String, act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Image(systemName: symbol)
                .foregroundStyle(Color.accentColor)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .accessibilityLabel(title)
        .keyTip(title)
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
