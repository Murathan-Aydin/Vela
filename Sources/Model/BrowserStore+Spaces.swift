import AppKit
import SwiftUI
import WebKit

/// Espaces et sessions séparées par espace.
extension BrowserStore {
    // MARK: - Espaces

    func selectSpace(_ index: Int) {
        guard spaces.indices.contains(index), index != spaceIndex else { return }
        // L'aperçu appartient à l'espace qu'on quitte (et à sa session).
        if peek != nil { closePeek() }
        let previous = currentTab
        previous?.lastActive = Date()
        spaceDirection = index > spaceIndex ? 1 : -1
        spaceIndex = index
        if let tab = currentTab {
            tab.lastActive = Date()
            tab.ensureWebView()
            if tab !== previous { ExtensionManager.shared.tabActivated(tab, previous: previous) }
        }
    }

    /// Geste à deux doigts sur la barre latérale (ZenSpacesSwipe) : espace suivant ou précédent.
    func selectSpace(offset: Int) {
        selectSpace(spaceIndex + offset)
    }

    func newSpace() {
        let n = spaces.count
        // Un nouvel espace a sa propre session par défaut (cookies, connexions, historique).
        spaceEditor = SpaceEditorRequest(spaceID: nil, name: "", symbol: "circle.fill",
                                         color: Space.palette[n % Space.palette.count], separateSession: true)
    }

    func editSpace(at index: Int) {
        guard spaces.indices.contains(index) else { return }
        let s = spaces[index]
        spaceEditor = SpaceEditorRequest(spaceID: s.id, name: s.name, symbol: s.symbol, color: s.color,
                                         separateSession: s.profileID != nil)
    }

    /// Enregistre la fenêtre d'édition : modifie l'espace, ou le crée et l'ouvre.
    func saveSpace(id: UUID?, name: String, symbol: String, color: UInt32, separateSession: Bool) {
        if let id, let i = spaces.firstIndex(where: { s in s.id == id }) {
            spaces[i].name = name
            spaces[i].symbol = symbol
            spaces[i].color = color
            setSeparateSession(separateSession, at: i)
        } else {
            spaces.append(Space(id: UUID(), name: name, symbol: symbol, color: color, tabs: [], selectedTabID: nil,
                                profileID: separateSession ? UUID() : nil))
            selectSpace(spaces.count - 1)
        }
        save()
    }

    // MARK: - Règles de liens

    /// « Toujours ouvrir github.com dans cet espace » (nil : plus de règle pour ce site).
    func setLinkRule(_ pattern: String, space spaceID: UUID?) {
        let pattern = LinkRules.normalized(pattern)
        guard !pattern.isEmpty else { return }
        linkRules.removeAll { rule in LinkRules.normalized(rule.pattern) == pattern }
        if let spaceID { linkRules.append(LinkRule(pattern: pattern, spaceID: spaceID)) }
    }

    func linkRuleSpace(for pattern: String) -> UUID? {
        let pattern = LinkRules.normalized(pattern)
        return linkRules.first { rule in LinkRules.normalized(rule.pattern) == pattern }?.spaceID
    }

    func removeSpace(at index: Int) {
        guard spaces.count > 1, spaces.indices.contains(index) else { return }
        let count = spaces[index].tabs.count
        if count > 0,
           !confirm("Supprimer l'espace « \(spaces[index].name) » ?",
                    detail: "Ses \(count) onglet(s) seront fermés.", action: "Supprimer") {
            return
        }
        for tab in spaces[index].tabs + spaces[index].essentials {
            ExtensionManager.shared.tabClosed(tab)
            tab.hibernate()
        }
        let profile = spaces[index].profileID
        spaces.remove(at: index)
        if let profile { deleteSession(profile) }
        let newIndex = index < spaceIndex ? spaceIndex - 1 : min(spaceIndex, spaces.count - 1)
        spaceIndex = newIndex
        currentTab?.ensureWebView()
        save()
    }

    // MARK: - Sessions par espace

    /// Active ou coupe la session séparée d'un espace (menu « … » ou fenêtre d'édition).
    func setSeparateSession(_ on: Bool, at index: Int) {
        guard spaces.indices.contains(index), on != (spaces[index].profileID != nil) else { return }
        let name = spaces[index].name
        if on {
            if !spaces[index].tabs.isEmpty,
               !confirm("Donner à « \(name) » sa propre session ?",
                        detail: "Ses onglets vont se recharger, déconnectés : tu pourras t'y connecter avec "
                            + "d'autres comptes. Les autres espaces gardent leurs connexions.",
                        action: "Séparer") {
                return
            }
        } else if !confirm("Revenir à la session commune pour « \(name) » ?",
                           detail: "Les connexions, cookies et l'historique propres à cet espace seront effacés.",
                           action: "Effacer et continuer") {
            return
        }
        let old = spaces[index].profileID
        spaces[index].profileID = on ? UUID() : nil
        // Les pages se rechargent dans la nouvelle session.
        for tab in spaces[index].tabs + spaces[index].essentials { reconcileSession(tab) }
        if let old {
            history.removeAll { entry in entry.profile == old }
            deleteSession(old)
        }
        save()
    }

    /// Session d'un onglet : celle de son espace, favoris compris (nil : session commune).
    func profileID(for tab: BrowserTab) -> UUID? {
        if tab === peek { return space.profileID }
        if let loc = location(of: tab) ?? essentialLocation(of: tab) { return spaces[loc.space].profileID }
        return nil
    }

    /// Cookies et connexions de l'onglet : ceux de son espace s'il a une session séparée.
    /// Les Essentials, communs à tous les espaces, restent dans la session commune.
    func dataStore(for tab: BrowserTab) -> WKWebsiteDataStore {
        guard let id = profileID(for: tab) else { return .default() }
        if let existing = Self.dataStores[id] { return existing }
        let created = WKWebsiteDataStore(forIdentifier: id)
        Self.dataStores[id] = created
        return created
    }

    /// Onglet changé de session (déplacé, ou espace modifié) : sa page est recréée dans la bonne session.
    func reconcileSession(_ tab: BrowserTab) {
        guard let wv = tab.webView else { return }
        let expected = dataStore(for: tab).identifier
        guard wv.configuration.websiteDataStore.identifier != expected else { return }
        tab.hibernate()
        if tab === currentTab { tab.ensureWebView() }
    }

    func deleteSession(_ id: UUID) {
        Self.dataStores[id] = nil
        Task {
            // Laisse le temps aux pages de cette session de se fermer.
            try? await Task.sleep(for: .seconds(2))
            try? await WKWebsiteDataStore.remove(forIdentifier: id)
        }
    }
}
