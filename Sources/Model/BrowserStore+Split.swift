import AppKit
import SwiftUI
import WebKit

/// Écran partagé (comme Arc), y compris le dépôt d'un onglet sur la page.
extension BrowserStore {
    // MARK: - Écran partagé (comme Arc)

    /// Onglet d'un espace (liste ou favoris) d'après son identifiant.
    func tab(withID id: UUID, in spaceIndex: Int) -> BrowserTab? {
        let space = spaces[spaceIndex]
        return space.tabs.first { tab in tab.id == id } ?? space.essentials.first { tab in tab.id == id }
    }

    /// Les deux pages affichées côte à côte (gauche, droite), si l'onglet affiché fait partie d'un écran partagé.
    var splitTabs: (left: BrowserTab, right: BrowserTab)? {
        guard let split = space.split, split.contains(space.selectedTabID),
              let left = tab(withID: split.left, in: spaceIndex),
              let right = tab(withID: split.right, in: spaceIndex) else { return nil }
        return (left, right)
    }

    /// L'onglet fait-il partie de l'écran partagé de son espace ?
    func isSplit(_ tab: BrowserTab) -> Bool { space.split?.contains(tab.id) == true }

    /// Met `tab` à droite de l'onglet affiché, et lui donne la main.
    func split(with tab: BrowserTab) {
        guard let current = currentTab, current !== tab else { return }
        spaces[spaceIndex].split = SplitPair(left: current.id, right: tab.id)
        select(tab)
        save()
    }

    /// Nouvel onglet à droite de l'onglet affiché : la barre ⌘T s'ouvre pour choisir la page.
    func splitWithNewTab() {
        guard currentTab != nil else { return }
        let tab = BrowserTab(url: nil)
        tab.store = self
        spaces[spaceIndex].tabs.insert(tab, at: spaces[spaceIndex].tabs.firstIndex { other in !other.isPinned }
                                       ?? spaces[spaceIndex].tabs.count)
        split(with: tab)
        openCommandBar(.editCurrent)
    }

    /// Défait l'écran partagé : chaque page redevient un onglet seul.
    func unsplit() {
        guard spaces[spaceIndex].split != nil else { return }
        spaces[spaceIndex].split = nil
        save()
    }

    /// Clic dans l'une des deux pages : elle devient l'onglet actif (adresse, ← → ↻, raccourcis).
    func focusSplitPane(_ tab: BrowserTab) {
        guard isSplit(tab), space.selectedTabID != tab.id else { return }
        spaces[spaceIndex].selectedTabID = tab.id
        tab.lastActive = Date()
    }

    /// Inverse les deux pages (gauche ↔ droite).
    func swapSplit() {
        guard let split = spaces[spaceIndex].split else { return }
        spaces[spaceIndex].split = SplitPair(left: split.right, right: split.left, ratio: 1 - split.ratio)
        save()
    }

    func setSplitRatio(_ ratio: Double) {
        guard spaces[spaceIndex].split != nil else { return }
        spaces[spaceIndex].split?.ratio = min(SplitPair.maxRatio, max(SplitPair.minRatio, ratio))
    }

    // Glisser un onglet sur la page (comme Arc) : une moitié s'éclaire, on lâche, l'écran se partage.

    func beginTabDrag(_ tab: BrowserTab) {
        draggingTab = tab
        tabPreview = nil
    }

    /// Onglet glissé en ce moment (pour l'aperçu de l'écran partagé).
    var tabBeingDragged: BrowserTab? { draggingTab }

    /// Onglet de l'espace affiché que l'on glisse en ce moment, s'il s'agit bien d'un glisser venu de Vela :
    /// source dans l'app (nil : autre app), et pas une page (texte, image…).
    /// Pas de test du bouton de la souris : à la dernière mise à jour du survol, juste avant le dépôt, il est déjà
    /// relâché ; la page refusait alors l'onglet et macOS annulait le dépôt (l'onglet repartait vers la barre).
    func draggedTab(for sender: NSDraggingInfo) -> BrowserTab? {
        guard let tab = draggingTab,
              let source = sender.draggingSource, !(source is WKWebView),
              self.tab(withID: tab.id, in: spaceIndex) === tab else { return nil }
        return tab
    }

    /// Survol d'une page avec un onglet : `side` est la moitié visée (en écran partagé, la page entière est remplacée).
    func hoverSplitDrop(_ dragged: BrowserTab?, over pane: BrowserTab, side: SplitSide) {
        let target = dragged.flatMap { dragged in
            dragged === pane ? nil : SplitDropTarget(paneID: pane.id, side: splitTabs == nil ? side : nil)
        }
        if splitDropTarget != target { splitDropTarget = target }
    }

    func endSplitDrop() {
        if splitDropTarget != nil { splitDropTarget = nil }
    }

    /// Fin du glisser (lâché quelque part, ou annulé).
    func endTabDrag() {
        draggingTab = nil
        endSplitDrop()
    }

    /// Lâcher : sans écran partagé, l'onglet glissé s'ouvre du côté visé ; en écran partagé, il remplace la page visée.
    func performSplitDrop(_ dragged: BrowserTab, onto pane: BrowserTab, side: SplitSide) {
        endTabDrag()
        guard dragged !== pane else { return }
        if var split = space.split, splitTabs != nil, split.contains(pane.id) {
            let other = split.partner(of: pane.id)
            if other == dragged.id {
                split = SplitPair(left: split.right, right: split.left, ratio: 1 - split.ratio)
            } else if split.left == pane.id {
                split.left = dragged.id
            } else {
                split.right = dragged.id
            }
            spaces[spaceIndex].split = split
        } else {
            spaces[spaceIndex].split = side == .left
                ? SplitPair(left: dragged.id, right: pane.id)
                : SplitPair(left: pane.id, right: dragged.id)
        }
        select(dragged)
        save()
    }

    /// Aperçu → écran partagé : la page de l'aperçu s'ouvre à droite de l'onglet affiché.
    func splitPeek() {
        guard let tab = peek, let current = currentTab else { return }
        expandPeek()
        spaces[spaceIndex].split = SplitPair(left: current.id, right: tab.id)
        save()
    }
}
