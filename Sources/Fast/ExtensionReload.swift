import Foundation

/// Keep the selected sign-in even if a second window takes focus while an
/// extension is asking for permission.
@MainActor
struct ExtensionReload {
    let list: Extensions
    let native: ChromiumExtensions?

    var ids: [String] {
        if let native {
            return native.items.filter { $0.on && !$0.absent && !$0.escalated }.map(\.id)
        }
        return list.installed.filter(\.enabled).map(\.id)
    }

    /// Serialize folder copies and permission questions. Continue after
    /// a missing folder, a declined permission or a failed restart.
    func run(restart: ((String) async throws -> Void)? = nil) async -> (reloaded: Int, skipped: Int) {
        let selected = ids
        var reloaded = 0
        for id in selected {
            let entry = list.installed.first { $0.id == id }
            guard entry?.enabled != false, entry?.wants == nil, entry?.chromeAsks == nil,
                  !ApplePasswordExtensionRoute.matches(id) else { continue }
            if let native {
                guard let row = native.items.first(where: { $0.id == id }), row.on, !row.absent, !row.escalated,
                      !row.hasOpenPages, !ChromiumPopupHost.shared.holdsPopup(of: id) else { continue }
                if !row.webKitOnly, entry?.source == nil {
                    do {
                        if let restart { try await restart(id) }
                        else { try await native.reloadPackage(id) }
                        reloaded += 1
                    } catch { continue }
                    continue
                }
            }
            if let entry, await list.reload(entry.id, quietly: true)?.value == true { reloaded += 1 }
        }
        return (reloaded, selected.count - reloaded)
    }
}
