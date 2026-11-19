import AppKit
import SwiftUI
import WebKit

/// Barre de commande ⌘T / ⌘L.
extension BrowserStore {
    // MARK: - Barre de commande

    func openCommandBar(_ mode: CommandBarMode) {
        let initial = mode == .editCurrent ? (currentTab?.url?.absoluteString ?? "") : ""
        commandBar = CommandBarRequest(mode: mode, initial: initial)
    }

    func perform(_ kind: OmniItem.Kind, mode: CommandBarMode) {
        commandBar = nil
        if mode == .newFavorite {
            let tab: BrowserTab
            switch kind {
            case .go(let url): tab = openTab(url: url)
            case .search(let query): tab = openTab(url: Omnibox.searchURL(query))
            case .switchTo(let existing): tab = existing
            }
            if !isEssential(tab) { toggleEssential(tab) }
            select(tab)
            return
        }
        switch kind {
        case .go(let url):
            go(to: url, mode: mode)
        case .search(let query):
            go(to: Omnibox.searchURL(query), mode: mode)
        case .switchTo(let tab):
            select(tab)
        }
    }

    func go(to url: URL, mode: CommandBarMode) {
        if let tab = currentTab, mode == .editCurrent || tab.url == nil {
            tab.load(url)
            save()
        } else if let existing = openTab(matching: url) {
            // Déjà ouverte : on y va plutôt que d'ouvrir un doublon.
            select(existing)
            show(toast: "Page déjà ouverte : onglet affiché")
        } else {
            openTab(url: url)
        }
    }

    /// Onglet de l'espace affiché (ou favori) qui montre déjà cette page.
    func openTab(matching url: URL) -> BrowserTab? {
        (essentials + space.tabs).first { tab in tab !== peek && Omnibox.sameAddress(tab.url, url) }
    }

    /// Onglets de l'espace affiché qui montrent la même page qu'un autre (le plus récemment utilisé est gardé).
    var duplicateTabs: [BrowserTab] {
        var kept: Set<String> = Set(essentials.compactMap { tab in tab.url.map(Omnibox.addressKey) })
        var duplicates: [BrowserTab] = []
        for tab in space.tabs.sorted(by: { a, b in
            a.isPinned != b.isPinned ? a.isPinned : a.lastActive > b.lastActive
        }) {
            guard let url = tab.url else { continue }
            let key = Omnibox.addressKey(url)
            if kept.contains(key) {
                if !tab.isPinned { duplicates.append(tab) }
            } else {
                kept.insert(key)
            }
        }
        return duplicates
    }

    /// « Fermer les onglets en double » : ils vont dans l'archive, comme une fermeture normale.
    func closeDuplicateTabs() {
        let duplicates = duplicateTabs
        guard !duplicates.isEmpty else { return show(toast: "Aucun onglet en double") }
        for tab in duplicates { close(tab) }
        show(toast: duplicates.count == 1 ? "1 onglet en double fermé" : "\(duplicates.count) onglets en double fermés")
    }

    /// ⌘S : mode compact (barre masquée, visible au survol du bord).
    func toggleSidebar() { layout.toggleCompact() }
}
