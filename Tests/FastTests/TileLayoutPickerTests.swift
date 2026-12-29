import SwiftUI
import Testing
@testable import Fast

@MainActor
struct TileLayoutPickerTests {
    @Test(arguments: 2...4)
    func showsOnlyAvailableLayoutsOnce(count: Int) {
        let group = TabTiles(ids: (0..<count).map { _ in UUID() })
        let picker = TileLayoutPicker(group: group) { _ in }
        let equal: [TilePattern] = count == 4 ? [.grid, .columns, .rows] : [.columns, .rows]
        #expect(picker.rows == (count == 2 ? [equal] : [equal, [.left, .right, .top, .bottom]]))
        #expect(Set(picker.rows.joined()) == Set(TilePattern.available(count)))
    }

    @Test(arguments: 2...4)
    func diagramsShowWhereEveryTabWillGoAfterResizing(count: Int) {
        var group = TabTiles(ids: (0..<count).map { _ in UUID() })
        group.shares = [0: 0.3, 1: 0.8]
        let picker = TileLayoutPicker(group: group) { _ in }
        for pattern in TilePattern.available(count) {
            var fresh = TabTiles(ids: group.ids)
            fresh.pattern = pattern
            let cells = fresh.plan(in: CGRect(x: 0, y: 0, width: 1200, height: 780)).frames
            let panes = picker.frames(for: pattern)
            #expect(panes.count == count)
            for (pane, cell) in zip(panes, cells) {
                #expect(!pane.isEmpty)
                #expect(abs(pane.midX - cell.midX / 30) < 1)
                #expect(abs(pane.midY - cell.midY / 30) < 1)
                #expect(abs(pane.width - cell.width / 30) < 1.6)
                #expect(abs(pane.height - cell.height / 30) < 1.6)
            }
        }
    }
}
