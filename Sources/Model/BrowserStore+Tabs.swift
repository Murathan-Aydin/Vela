import AppKit
import SwiftUI
import WebKit

/// Onglets : sélection, ouverture, fermeture, épingles et favoris, glisser-déposer.
extension BrowserStore {
    // MARK: - Onglets

    func select(_ tab: BrowserTab) {
        tab.clearNews()
        if peek != nil && tab !== peek { closePeek() }
        if tab !== currentTab { findVisible = false }
        let previous = currentTab
        previous?.lastActive = Date()
        if previous !== tab { previous?.captureThumbnail() }
        tabPreview = nil
        if let loc = essentialLocation(of: tab) {
            // Un favori s'ouvre dans son espace (avec la session de l'espace).
            if loc.space != spaceIndex { spaceDirection = loc.space > spaceIndex ? 1 : -1 }
            spaceIndex = loc.space
            spaces[loc.space].selectedTabID = tab.id
        } else {
            guard let loc = location(of: tab) else { return }
            if loc.space != spaceIndex { spaceDirection = loc.space > spaceIndex ? 1 : -1 }
            spaceIndex = loc.space
            spaces[loc.space].selectedTabID = tab.id
        }
        tab.lastActive = Date()
        tab.ensureWebView()
        if previous !== tab {
            ExtensionManager.shared.tabActivated(tab, previous: previous)
            // Comme Arc : la vidéo de l'onglet qu'on quitte continue en image dans l'image,
            // et revient dans sa page quand on y retourne.
            if UserDefaults.standard.bool(forKey: BrowserTab.autoPictureInPictureKey) {
                if let previous, !previous.isHibernated {
                    Task { await previous.togglePictureInPicture(onlyIfPlaying: true) }
                }
                tab.exitPictureInPicture()
            }
        }
    }

    @discardableResult
    func openTab(url: URL?, select shouldSelect: Bool = true) -> BrowserTab {
        let tab = BrowserTab(url: url)
        tab.store = self
        spaces[spaceIndex].tabs.insert(tab, at: 0)
        ExtensionManager.shared.tabOpened(tab)
        if shouldSelect {
            select(tab)
        } else {
            tab.ensureWebView()
            // Mode compact : on montre brièvement la barre pour voir le nouvel onglet (comme Zen).
            layout.flash()
        }
        save()
        return tab
    }

    /// Popup (window.open) : WebKit impose de créer la vue avec SA configuration.
    /// Nouvelle fenêtre demandée par une page (target="_blank", window.open).
    /// Comme Arc : depuis un favori ou un onglet épinglé, elle s'ouvre dans l'aperçu flottant ; sinon, nouvel onglet.
    func openPopup(configuration: WKWebViewConfiguration, from opener: BrowserTab? = nil) -> WKWebView {
        let tab = BrowserTab(url: nil)
        tab.store = self
        let wv = VelaWebView(frame: .zero, configuration: configuration)
        tab.attach(wv)
        if let opener, opener !== peek, isEssential(opener) || opener.isPinned {
            showPeek(tab)
            return wv
        }
        spaces[spaceIndex].tabs.insert(tab, at: 0)
        ExtensionManager.shared.tabOpened(tab)
        select(tab)
        return wv
    }

    func close(_ tab: BrowserTab) {
        if tab === peek {
            closePeek()
            return
        }
        if isEssential(tab) {
            // Comme les onglets épinglés de Zen : ⌘W décharge l'Essential et passe à un autre onglet,
            // mais il reste dans la grille.
            tab.hibernate()
            for i in spaces.indices where spaces[i].selectedTabID == tab.id {
                spaces[i].selectedTabID = spaces[i].tabs.first { other in !other.isPinned }?.id
            }
            currentTab?.ensureWebView()
            save()
            return
        }

        guard let loc = location(of: tab) else { return }
        // L'écran partagé se défait : l'autre page reste affichée seule.
        let partner = spaces[loc.space].split?.partner(of: tab.id)
        if partner != nil { spaces[loc.space].split = nil }
        if let url = tab.url { recentlyClosed.append(url) }
        addToArchive(tab, space: spaces[loc.space].id, automatic: false)
        ExtensionManager.shared.tabClosed(tab)
        let wasSelected = spaces[loc.space].selectedTabID == tab.id
        tab.hibernate()
        spaces[loc.space].tabs.remove(at: loc.index)

        // Espace affiché : `select` fait tout (barre de recherche fermée, extensions prévenues, image dans
        // l'image) ; il ne faut donc pas changer `selectedTabID` avant, sinon il croit l'onglet déjà affiché.
        if wasSelected, let partner, let other = self.tab(withID: partner, in: loc.space) {
            if loc.space == spaceIndex { select(other) } else { spaces[loc.space].selectedTabID = other.id }
        } else if wasSelected {
            let remaining = spaces[loc.space].tabs.filter { other in !other.isPinned }
            let next = remaining.isEmpty ? nil : remaining[min(loc.index, remaining.count - 1)]
            if let next, loc.space == spaceIndex {
                select(next)
            } else {
                spaces[loc.space].selectedTabID = next?.id
                if loc.space == spaceIndex { findVisible = false }
            }
        }
        save()
    }

    func closeCurrent() {
        if commandBar != nil {
            commandBar = nil
        } else if peek != nil {
            closePeek()
        } else if let tab = currentTab {
            close(tab)
        }
    }

    /// Bouton « Effacer » sous les épinglés (cmd_zenCloseUnpinnedTabs).
    func closeUnpinnedTabs() {
        let tabs = regularTabs
        guard !tabs.isEmpty else { return }
        // Zen demande confirmation quand il y a beaucoup d'onglets.
        if tabs.count >= 5,
           !confirm("Fermer les \(tabs.count) onglets non épinglés ?",
                    detail: "Les onglets épinglés et les Essentials sont conservés.", action: "Fermer") {
            return
        }
        for tab in tabs {
            if let url = tab.url { recentlyClosed.append(url) }
            addToArchive(tab, space: space.id, automatic: false)
            ExtensionManager.shared.tabClosed(tab)
            tab.hibernate()
        }
        let ids = Set(tabs.map(\.id))
        if let split = space.split, ids.contains(split.left) || ids.contains(split.right) {
            spaces[spaceIndex].split = nil
        }
        spaces[spaceIndex].tabs.removeAll { tab in ids.contains(tab.id) }
        if let selected = spaces[spaceIndex].selectedTabID, ids.contains(selected) {
            spaces[spaceIndex].selectedTabID = nil
        }
        save()
    }

    func reopenClosed() {
        guard let url = recentlyClosed.popLast() else { return }
        if let i = archive.firstIndex(where: { item in item.url == url && !item.automatic }) {
            archive.remove(at: i)
        }
        openTab(url: url)
    }

    func togglePin(_ tab: BrowserTab) {
        guard !isEssential(tab) else { return }
        objectWillChange.send()
        tab.isPinned.toggle()
        save()
    }

    /// Ajoute l'onglet à la grille des Essentials, ou l'en retire (il revient dans l'espace courant).
    func toggleEssential(_ tab: BrowserTab) {
        if let loc = essentialLocation(of: tab) {
            // Retiré de la grille : il redevient un onglet de son espace.
            spaces[loc.space].essentials.remove(at: loc.index)
            spaces[loc.space].tabs.insert(tab, at: 0)
        } else {
            guard let loc = location(of: tab), spaces[loc.space].essentials.count < Self.maxEssentials else { return }
            spaces[loc.space].tabs.remove(at: loc.index)
            tab.isPinned = false
            spaces[loc.space].essentials.append(tab)
        }
        reconcileSession(tab)
        save()
    }

    // MARK: - Glisser-déposer

    /// Dépose des onglets (identifiants) ou des liens (adresses glissées depuis une page) dans une zone.
    /// `before` : onglet devant lequel insérer ; sinon fin des favoris / des épinglés, ou haut de la liste.
    @discardableResult
    func drop(_ items: [String], into zone: TabDropZone, before target: BrowserTab? = nil, atEnd: Bool = false) -> Bool {
        endTabDrag()
        var changed = false
        for item in items {
            let tab: BrowserTab
            if let id = UUID(uuidString: item), let existing = allTabs.first(where: { other in other.id == id }) {
                tab = existing
            } else if let url = URL(string: item.trimmingCharacters(in: .whitespacesAndNewlines)),
                      let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
                tab = BrowserTab(url: url)
                tab.store = self
            } else {
                continue
            }
            if tab === target { continue }
            if zone == .favorites && !isEssential(tab) && essentials.count >= Self.maxEssentials { continue }

            // Retire l'onglet de là où il était
            if let loc = essentialLocation(of: tab) {
                spaces[loc.space].essentials.remove(at: loc.index)
                if loc.space != spaceIndex && spaces[loc.space].selectedTabID == tab.id {
                    spaces[loc.space].selectedTabID = nil
                }
            } else if let loc = location(of: tab) {
                spaces[loc.space].tabs.remove(at: loc.index)
                // Il quitte son espace : l'écran partagé de là-bas se défait.
                if spaces[loc.space].split?.contains(tab.id) == true { spaces[loc.space].split = nil }
                if loc.space != spaceIndex && spaces[loc.space].selectedTabID == tab.id {
                    spaces[loc.space].selectedTabID = spaces[loc.space].tabs.first { other in !other.isPinned }?.id
                }
            }

            // Et le range à sa nouvelle place
            switch zone {
            case .favorites:
                tab.isPinned = false
                let index = target.flatMap { t in essentials.firstIndex { other in other === t } } ?? essentials.count
                essentials.insert(tab, at: index)
            case .pinned, .regular:
                tab.isPinned = zone == .pinned
                let tabs = spaces[spaceIndex].tabs
                let index: Int
                if let target, let i = tabs.firstIndex(where: { other in other === target }) {
                    index = i
                } else if zone == .pinned || atEnd {
                    index = zone == .pinned ? (tabs.lastIndex { other in other.isPinned } ?? -1) + 1 : tabs.count
                } else {
                    index = tabs.firstIndex { other in !other.isPinned } ?? tabs.count
                }
                spaces[spaceIndex].tabs.insert(tab, at: index)
            }
            reconcileSession(tab)
            changed = true
        }
        if changed {
            objectWillChange.send()
            save()
        }
        return changed
    }

    func move(_ tab: BrowserTab, toSpace target: Int) {
        guard spaces.indices.contains(target), let loc = location(of: tab), loc.space != target else { return }
        if spaces[loc.space].split?.contains(tab.id) == true { spaces[loc.space].split = nil }
        spaces[loc.space].tabs.remove(at: loc.index)
        if spaces[loc.space].selectedTabID == tab.id {
            spaces[loc.space].selectedTabID = spaces[loc.space].tabs.first { other in !other.isPinned }?.id
        }
        spaces[target].tabs.insert(tab, at: 0)
        reconcileSession(tab)
        save()
    }

    func selectTab(at index: Int) {
        let list = orderedTabs
        guard list.indices.contains(index) else { return }
        select(list[index])
    }

    func cycleTab(by offset: Int) {
        let list = orderedTabs
        guard !list.isEmpty else { return }
        let current = list.firstIndex { tab in tab === currentTab } ?? 0
        select(list[(current + offset + list.count) % list.count])
    }

    func copyURL(of tab: BrowserTab) {
        guard let url = tab.url else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
        linkCopies += 1   // le bouton lien de la barre du haut l'affiche
    }
}
