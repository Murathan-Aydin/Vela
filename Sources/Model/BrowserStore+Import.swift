import AppKit
import SwiftUI
import WebKit

/// Import depuis un autre navigateur (Arc, Dia, Chrome…).
extension BrowserStore {
    // MARK: - Import depuis un autre navigateur

    func finishOnboarding() {
        UserDefaults.standard.set(true, forKey: "onboarding.done")
        withAnimation(.easeOut(duration: 0.3)) { showOnboarding = false }
        currentTab?.ensureWebView()
    }

    struct ImportOptions {
        var favoritesAndPinned = true
        var openTabs = true
        var history = true
        var archived = true
    }

    /// Lit les navigateurs choisis (hors du fil principal), puis range tout dans Vela.
    /// Les espaces de même nom sont fusionnés : on peut prendre la grille d'Arc et les onglets de Dia.
    /// Renvoie un résumé à afficher.
    func importBrowsers(_ sources: [BrowserImport.Source], options: ImportOptions) async -> String {
        let profiles = await Task.detached(priority: .userInitiated) {
            sources.flatMap { source in BrowserImport.read(source) }
        }.value
        guard !profiles.isEmpty else { return "Rien n'a pu être lu." }

        // Premier lancement : l'espace vide de départ laisse la place aux espaces importés.
        let startedEmpty = spaces.count == 1 && spaces[0].tabs.isEmpty && spaces[0].essentials.isEmpty
        let initialID = spaces[0].id

        var lines: [String] = []
        for profile in profiles {
            let index: Int
            if let existing = spaces.firstIndex(where: { s in
                s.name.compare(profile.name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
            }) {
                index = existing
            } else {
                let symbol = profile.name.lowercased().contains("oid") ? "briefcase.fill" : "person.fill"
                spaces.append(Space(id: UUID(), name: profile.name, symbol: symbol,
                                    color: Space.palette[(spaces.count + 1) % Space.palette.count],
                                    tabs: [], selectedTabID: nil))
                index = spaces.count - 1
            }
            if spaces[index].profileID == nil {
                spaces[index].profileID = UUID()
                for tab in spaces[index].tabs + spaces[index].essentials { reconcileSession(tab) }
            }
            let profileID = spaces[index].profileID
            var counts: [String] = []

            var known = Set((spaces[index].tabs + spaces[index].essentials).compactMap(\.url))
            if options.favoritesAndPinned {
                let room = max(0, Self.maxEssentials - spaces[index].essentials.count)
                let favorites = profile.favorites.filter { page in known.insert(page.url).inserted }.prefix(room)
                    .map { page in BrowserTab(url: page.url, title: page.title) }
                let pinned = profile.pinned.filter { page in known.insert(page.url).inserted }
                    .map { page in BrowserTab(url: page.url, title: page.title, isPinned: true) }
                for tab in favorites + pinned { tab.store = self }
                spaces[index].essentials += favorites
                let firstRegular = spaces[index].tabs.firstIndex { tab in !tab.isPinned } ?? spaces[index].tabs.count
                spaces[index].tabs.insert(contentsOf: pinned, at: firstRegular)
                if !favorites.isEmpty { counts.append("\(favorites.count) favoris") }
                if !pinned.isEmpty { counts.append("\(pinned.count) épinglés") }
            }
            if options.openTabs {
                let open = profile.open.filter { page in known.insert(page.url).inserted }
                    .map { page in BrowserTab(url: page.url, title: page.title) }
                for tab in open { tab.store = self }
                spaces[index].tabs.append(contentsOf: open)
                if !open.isEmpty { counts.append("\(open.count) onglets") }
            }
            if options.history {
                var visited = Set(history.filter { e in e.profile == profileID }.map(\.url))
                let visits = profile.history.filter { v in visited.insert(v.url).inserted }
                history += visits.map { v in
                    HistoryEntry(url: v.url, title: v.title, visits: v.visits, last: v.last, profile: profileID)
                }
                if !visits.isEmpty { counts.append("\(visits.count) pages d'historique") }
            }
            if options.archived {
                var archivedURLs = Set(archive.map(\.url))
                let archived = profile.archived.filter { item in archivedURLs.insert(item.page.url).inserted }
                archive += archived.map { item in
                    ArchivedTab(url: item.page.url, title: item.page.title, spaceID: spaces[index].id,
                                date: item.date, automatic: true)
                }
                if !archived.isEmpty { counts.append("\(archived.count) archivés") }
            }
            lines.append("« \(spaces[index].name) » : " + (counts.isEmpty ? "déjà à jour" : counts.joined(separator: ", ")))
        }

        if startedEmpty, spaces.count > 1, let i = spaces.firstIndex(where: { s in s.id == initialID }),
           spaces[i].tabs.isEmpty, spaces[i].essentials.isEmpty {
            spaces.remove(at: i)
            spaceIndex = 0
        }
        spaceIndex = min(spaceIndex, spaces.count - 1)
        currentTab?.ensureWebView()

        archive.sort { a, b in a.date > b.date }
        if archive.count > Self.maxArchive { archive.removeLast(archive.count - Self.maxArchive) }
        if history.count > Self.maxHistory {
            history.sort { a, b in a.last > b.last }
            history.removeLast(history.count - Self.maxHistory)
        }
        save()
        saveHistory()
        return lines.joined(separator: "\n")
    }
}
