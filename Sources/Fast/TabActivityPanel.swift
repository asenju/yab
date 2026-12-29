import SwiftUI

/// One window for all regular browser windows. The timer and its last
/// readings live only for the duration of this window.
@MainActor
final class TabActivityWindow: NSObject, NSWindowDelegate {
    static let shared = TabActivityWindow()
    private var window: NSWindow?
    private var timer: Timer?

    func show() {
        if let window {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
            return
        }
        let model = TabActivity()
        let panel = TabActivityPanel(model: model)
        let frame = NSRect(x: 0, y: 0, width: 728, height: 508)
        let window = NSWindow(contentRect: frame, styleMask: [.titled, .closable, .resizable, .miniaturizable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.title = "Tab Activity"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.contentView = NSHostingView(rootView: panel)
        window.contentMinSize = NSSize(width: 610, height: 280)
        window.delegate = self
        window.center()
        self.window = window
        model.refresh(BrowserWindows.shared.normalBrowsers)
        window.makeKeyAndOrderFront(nil)

        let timer = Timer(timeInterval: 2, repeats: true) { [weak window, weak model] _ in
            MainActor.assumeIsolated {
                guard let window, window.occlusionState.contains(.visible), let model else { return }
                model.refresh(BrowserWindows.shared.normalBrowsers)
            }
        }
        timer.tolerance = 0.2
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func closeIfKey() -> Bool {
        guard let window, window.isKeyWindow else { return false }
        window.performClose(nil)
        return true
    }

    func windowWillClose(_ notification: Notification) {
        timer?.invalidate()
        timer = nil
        window = nil
    }
}

struct TabActivityPanel: View {
    @Bindable var model: TabActivity
    @State private var expanded = Set<TabActivity.Group.ID>()
    private let spaceWidth: CGFloat = 90
    private let cpuWidth: CGFloat = 64
    private let memoryWidth: CGFloat = 88
    private let actionWidth: CGFloat = 84

    var body: some View {
        let groups = model.groups
        let peak = groups.compactMap { $0.reading.value(model.column) }.max() ?? 0
        VStack(spacing: 0) {
            header
            HStack(spacing: 10) {
                Text("Tab").frame(maxWidth: .infinity, alignment: .leading)
                Text("Space").frame(width: spaceWidth, alignment: .leading)
                sortButton("CPU", .cpu, width: cpuWidth)
                sortButton("Memory", .memory, width: memoryWidth)
                Color.clear.frame(width: actionWidth, height: 1)
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .padding(.top, 16)
            .padding(.bottom, 8)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(groups) { group in
                        if group.shared {
                            let open = expanded.contains(group.id) || !model.query.isEmpty
                            shared(group, open: open, peak: peak)
                            if open {
                                ForEach(group.entries) { entry in
                                    row(entry, reading: nil, peak: peak)
                                }
                            }
                        } else if let entry = group.entries.first {
                            row(entry, reading: group.reading, peak: peak)
                        }
                    }
                }
            }
            .overlay {
                if groups.isEmpty {
                    Text(model.query.isEmpty ? "No tabs" : "No matching tabs").foregroundStyle(.secondary)
                }
            }
            .background(Color(nsColor: .textBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: Radius.surface))
            .overlay(RoundedRectangle(cornerRadius: Radius.surface).strokeBorder(.quaternary))
            Text(model.message ?? "Sleep keeps the tab in its space. Select it to reload.")
                .font(.system(size: 12)).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 12)
        }
        .font(.system(size: 13))
        .lineLimit(1)
        .padding(16)
    }

    private var header: some View {
        let tabs = model.count == 1 ? "1 tab" : "\(model.count) tabs"
        let spaces = model.spaceCount == 1 ? "1 space" : "\(model.spaceCount) spaces"
        return HStack(spacing: 10) {
            Text("Tab Activity").font(.system(size: 17, weight: .semibold))
            Text("\(tabs) in \(spaces)").font(.system(size: 12)).foregroundStyle(.secondary)
            Spacer()
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Filter tabs or spaces", text: $model.filter).textFieldStyle(.plain)
                if !model.filter.isEmpty {
                    Button { model.filter = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Clear filter")
                }
            }
            .frame(width: 174)
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: Radius.control))
            .overlay(RoundedRectangle(cornerRadius: Radius.control).strokeBorder(.quaternary))
        }
    }

    private func sortButton(_ title: String, _ column: TabActivity.Column, width: CGFloat) -> some View {
        let selected = model.column == column
        return Button {
            model.sort(by: column)
        } label: {
            HStack(spacing: 4) {
                Text(title)
                if selected {
                    Image(systemName: model.descending ? "arrow.down" : "arrow.up")
                        .font(.system(size: 11, weight: .semibold))
                }
            }
            .frame(width: width, alignment: .trailing)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(selected ? Color.primary : Color.secondary)
        .accessibilityLabel("Sort by \(title)")
        .accessibilityValue(selected ? (model.descending ? "Descending" : "Ascending") : "")
        .keyTip(column == .cpu ? "Recent CPU use. 100% is one core." : "Memory used by the page process.")
    }

    private func shared(_ group: TabActivity.Group, open: Bool, peak: Double) -> some View {
        let names = Set(group.entries.map(\.space))
        let title = group.entries.count > 1 ? "\(group.entries.count) tabs share a process" : "Shared process"
        return HStack(spacing: 10) {
            Button {
                if open { expanded.remove(group.id) } else { expanded.insert(group.id) }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: open ? "chevron.down" : "chevron.right").frame(width: 22)
                    Text(title).fontWeight(.medium)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!model.query.isEmpty)
            .accessibilityValue(open ? "Expanded" : "Collapsed")
            space(names.count == 1 ? group.entries[0].space : "\(names.count) spaces")
            numbers(group.reading, peak: peak)
            status("Shared").pointerTip("These readings cover the whole process. Sleeping one tab may leave it running.")
        }
        .padding(.horizontal, 12).frame(height: 50)
        .overlay(alignment: .bottom) { Divider() }
    }

    private func row(_ entry: TabActivity.Entry, reading: TabActivity.Reading?, peak: Double) -> some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                if reading == nil { Color.clear.frame(width: 14) }
                if let icon = entry.icon {
                    Image(nsImage: icon).resizable().scaledToFit().frame(width: 22, height: 22)
                } else {
                    Image(systemName: "globe").foregroundStyle(.secondary).frame(width: 22)
                }
                Text(entry.name).fontWeight(.medium)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .pointerTip(entry.name + (entry.host.map { "\n" + $0 } ?? ""))
            space(entry.space)
            numbers(model.slept.contains(entry.id) ? nil : reading, peak: peak)
            if model.slept.contains(entry.id) {
                status("Asleep")
            } else if model.pending.contains(entry.id) {
                status("Checking…")
            } else if let label = entry.status {
                status(label)
            } else {
                Button("Sleep") {
                    model.sleep(entry) { [weak model = model] in model?.refresh(BrowserWindows.shared.normalBrowsers) }
                }
                .controlSize(.small)
                .accessibilityLabel("Put \(entry.name) to sleep")
                .onHover { over in
                    if over { model.hovering = entry.id }
                    else if model.hovering == entry.id { model.hovering = nil }
                }
                .onDisappear { if model.hovering == entry.id { model.hovering = nil } }
                .frame(width: actionWidth, alignment: .trailing)
            }
        }
        .padding(.horizontal, 12).frame(height: reading == nil ? 40 : 50)
        .opacity(entry.status == "Asleep" ? 0.66 : 1)
        .overlay(alignment: .bottom) { Divider() }
    }

    private func space(_ name: String) -> some View {
        Text(name).font(.system(size: 12)).foregroundStyle(.secondary)
            .frame(width: spaceWidth, alignment: .leading).pointerTip(name)
    }

    private func status(_ title: String) -> some View {
        Text(title).font(.system(size: 12)).foregroundStyle(.secondary)
            .frame(width: actionWidth, alignment: .trailing)
    }

    @ViewBuilder private func numbers(_ reading: TabActivity.Reading?, peak: Double) -> some View {
        number(.cpu, reading, width: cpuWidth, peak: peak)
        number(.memory, reading, width: memoryWidth, peak: peak)
    }

    private func number(_ column: TabActivity.Column, _ reading: TabActivity.Reading?, width: CGFloat, peak: Double) -> some View {
        let value = reading?.value(column)
        return Text(reading?.text(column) ?? "")
            .font(.system(size: 12.5)).monospacedDigit()
            .frame(width: width, height: 26, alignment: .trailing)
            .background(alignment: .trailing) {
                if column == model.column, let value, peak > 0 {
                    RoundedRectangle(cornerRadius: Radius.small).fill(Color.accentColor.opacity(0.14))
                        .frame(width: width * value / peak).offset(x: 4)
                }
            }
    }
}
