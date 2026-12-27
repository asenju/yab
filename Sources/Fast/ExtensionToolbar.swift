import AppKit

/// The Extensions list's native text buttons. No custom view or
/// menu item: AppKit supplies the same bordered glass as other Settings tools.
@MainActor
final class ExtensionToolbar: NSObject {
    static let importID = NSToolbarItem.Identifier("SearchSettingsExtensionImport")
    static let reloadID = NSToolbarItem.Identifier("SearchSettingsExtensionReloadAll")
    static let addID = NSToolbarItem.Identifier("SearchSettingsExtensionAdd")
    static var identifiers: [NSToolbarItem.Identifier] { [importID, reloadID, addID] }

    private let add: () -> Void
    private let bring: () -> Void
    private let reload: () -> Void

    init(add: @escaping () -> Void, bring: @escaping () -> Void, reload: @escaping () -> Void) {
        self.add = add
        self.bring = bring
        self.reload = reload
        super.init()
    }

    func attach(to toolbar: NSToolbar, visible: Bool, chromium: Bool, canImport: Bool, canReload: Bool, busy: Bool) {
        toolbar.keep([Self.reloadID], shown: visible)
        toolbar.keep([Self.addID], shown: visible && chromium)
        // Import can become available after the other buttons are already in place.
        if visible && chromium && canImport {
            if !toolbar.items.contains(where: { $0.itemIdentifier == Self.importID }),
               let index = toolbar.items.firstIndex(where: { $0.itemIdentifier == Self.reloadID }) {
                toolbar.insertItem(withItemIdentifier: Self.importID, at: index)
            }
        } else {
            toolbar.keep([Self.importID], shown: false)
        }
        for item in toolbar.items where Self.identifiers.contains(item.itemIdentifier) {
            item.isEnabled = !busy && (item.itemIdentifier != Self.reloadID || canReload)
        }
    }

    func item(for id: NSToolbarItem.Identifier) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: id)
        let tip: String
        switch id {
        case Self.addID:
            item.label = "Add"
            tip = "Add Extension"
            item.action = #selector(addPressed(_:))
        case Self.importID:
            item.label = "Import"
            tip = "Import Yab Extensions"
            item.action = #selector(importPressed(_:))
        case Self.reloadID:
            item.label = "Reload All"
            tip = "Reload all enabled extensions"
            item.action = #selector(reloadPressed(_:))
        default: return nil
        }
        item.title = item.label
        item.toolTip = tip // design: native toolbar items have no custom view for keyTip.
        item.target = self
        item.isBordered = true
        item.autovalidates = false
        item.visibilityPriority = .high
        return item
    }

    @objc private func addPressed(_ sender: Any?) { add() }
    @objc private func importPressed(_ sender: Any?) { bring() }
    @objc private func reloadPressed(_ sender: Any?) { reload() }
}
