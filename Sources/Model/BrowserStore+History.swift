import AppKit
import SwiftUI
import WebKit

/// Archives (comme Arc) et historique de navigation.
extension BrowserStore {
    // MARK: - Archives (comme Arc)

    func addToArchive(_ tab: BrowserTab, space: UUID?, automatic: Bool) {
        guard let url = tab.url, let scheme = url.scheme, scheme.hasPrefix("http") else { return }
        archive.removeAll { item in item.url == url }
        archive.insert(ArchivedTab(url: url, title: tab.displayTitle, spaceID: space,
                                   date: Date(), automatic: automatic), at: 0)
        if archive.count > Self.maxArchive { archive.removeLast(archive.count - Self.maxArchive) }
    }

    /// Range les onglets non épinglés qu'on n'a pas ouverts depuis longtemps.
    func archiveIdleTabs(now: Date) {
        let limit = archiveAfter
        guard limit > 0 else { return }
        var changed = false
        for si in spaces.indices {
            // L'autre moitié d'un écran partagé est affichée : elle n'est pas « inactive ».
            let split = spaces[si].split
            let stale = spaces[si].tabs.filter { tab in
                !tab.isPinned && tab.id != spaces[si].selectedTabID && split?.contains(tab.id) != true
                    && now.timeIntervalSince(tab.lastActive) > limit
            }
            for tab in stale {
                addToArchive(tab, space: spaces[si].id, automatic: true)
                ExtensionManager.shared.tabClosed(tab)
                tab.hibernate()
            }
            if !stale.isEmpty {
                let ids = Set(stale.map(\.id))
                spaces[si].tabs.removeAll { tab in ids.contains(tab.id) }
                changed = true
            }
        }
        if changed { save() }
    }

    /// Rouvre un onglet archivé, dans son espace d'origine s'il existe encore.
    func restore(_ item: ArchivedTab) {
        if let i = spaces.firstIndex(where: { s in s.id == item.spaceID }) { selectSpace(i) }
        archive.removeAll { other in other.id == item.id }
        let tab = openTab(url: item.url)
        tab.title = item.title
        showArchive = false
    }

    func removeFromArchive(_ item: ArchivedTab) {
        archive.removeAll { other in other.id == item.id }
        SessionStore.write(archive, "archive.json")
    }

    func clearArchive() {
        archive.removeAll()
        SessionStore.write(archive, "archive.json")
    }

    func searchArchive(_ lowercasedQuery: String) -> [ArchivedTab] {
        archive.filter { item in
            item.title.lowercased().contains(lowercasedQuery)
                || item.url.absoluteString.lowercased().contains(lowercasedQuery)
        }
    }

    // MARK: - Historique

    func recordVisit(url: URL, title: String, from tab: BrowserTab) {
        guard let scheme = url.scheme, scheme.hasPrefix("http") else { return }
        let profile = profileID(for: tab)
        // Fenêtre supplémentaire : l'historique est celui de la fenêtre principale (le seul enregistré).
        if let primary {
            primary.record(url: url, title: title, profile: profile)
            history = primary.history
            return
        }
        record(url: url, title: title, profile: profile)
    }

    func record(url: URL, title: String, profile: UUID?) {
        if let i = history.firstIndex(where: { entry in entry.url == url && entry.profile == profile }) {
            history[i].visits += 1
            history[i].last = Date()
            if !title.isEmpty { history[i].title = title }
        } else {
            history.append(HistoryEntry(url: url, title: title, visits: 1, last: Date(), profile: profile))
            if history.count > Self.maxHistory {
                history.sort { a, b in a.last > b.last }
                history.removeLast(history.count - Self.maxHistory)
            }
        }
    }

    /// Historique de la session affichée, le plus récent d'abord (fenêtre Historique).
    func recentHistory(matching lowercasedQuery: String) -> [HistoryEntry] {
        let profile = space.profileID
        return history
            .filter { entry in
                entry.profile == profile && (lowercasedQuery.isEmpty
                    || entry.title.lowercased().contains(lowercasedQuery)
                    || entry.url.absoluteString.lowercased().contains(lowercasedQuery))
            }
            .sorted { a, b in a.last > b.last }
    }

    func removeFromHistory(_ entry: HistoryEntry) {
        history.removeAll { other in other.id == entry.id }
        save()
    }

    /// Efface l'historique de la session affichée depuis `date` (nil : tout).
    func clearHistory(since date: Date?) {
        let profile = space.profileID
        history.removeAll { entry in entry.profile == profile && (date.map { entry.last >= $0 } ?? true) }
        save()
    }

    func showHistoryWindow(archive: Bool) {
        historyWindowShowsArchive = archive
        showArchive = true
    }

    /// Historique de la session de l'espace affiché seulement.
    func searchHistory(_ lowercasedQuery: String) -> [HistoryEntry] {
        let profile = space.profileID
        return history
            .filter { e in
                e.profile == profile
            }
            .filter { e in
                e.title.lowercased().contains(lowercasedQuery)
                    || e.url.absoluteString.lowercased().contains(lowercasedQuery)
            }
            .sorted { a, b in (a.visits, a.last) > (b.visits, b.last) }
    }
}
