import AppKit
import SwiftUI
import WebKit

/// Aperçu flottant (Peek d'Arc) et aperçu de l'onglet au survol (Zen).
extension BrowserStore {
    // MARK: - Aperçu flottant (Peek d'Arc, Glance de Zen)

    func openPeek(_ url: URL) {
        let tab = BrowserTab(url: url)
        tab.store = self
        showPeek(tab)
        tab.ensureWebView()
    }

    func showPeek(_ tab: BrowserTab) {
        peek?.hibernate()
        peekAnchor = Self.pointerAnchor()
        peek = tab
    }

    /// Position de la souris dans la fenêtre, de (0, 0) en haut à gauche à (1, 1) en bas à droite.
    static func pointerAnchor() -> UnitPoint {
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow else { return .center }
        let frame = window.frame
        let mouse = NSEvent.mouseLocation
        guard frame.width > 0, frame.height > 0, frame.contains(mouse) else { return .center }
        return UnitPoint(x: (mouse.x - frame.minX) / frame.width, y: 1 - (mouse.y - frame.minY) / frame.height)
    }

    func closePeek() {
        guard let tab = peek else { return }
        peek = nil
        findVisible = false
        tab.hibernate()
    }

    /// « Ouvrir dans un onglet » : l'aperçu devient un vrai onglet, sans recharger la page.
    func expandPeek() {
        guard let tab = peek else { return }
        peek = nil
        findVisible = false
        spaces[spaceIndex].tabs.insert(tab, at: tab.isPinned ? 0 : (spaces[spaceIndex].tabs.firstIndex { other in !other.isPinned } ?? spaces[spaceIndex].tabs.count))
        select(tab)
        save()
    }

    /// Little Vela > « Ouvrir dans Vela » : la page devient un onglet de l'espace affiché, sans être rechargée.
    func adopt(_ tab: BrowserTab) {
        tab.store = self
        spaces[spaceIndex].tabs.insert(tab, at: spaces[spaceIndex].tabs.firstIndex { other in !other.isPinned }
                                       ?? spaces[spaceIndex].tabs.count)
        ExtensionManager.shared.tabOpened(tab)
        select(tab)
        save()
    }

    /// Lien venu d'une autre app : dans Little Vela (comme Little Arc), ou dans un nouvel onglet si c'est désactivé.
    func openExternal(_ url: URL) {
        // Règle de lien : le site a son espace (l'onglet existant est réutilisé s'il y en a un).
        if let spaceID = LinkRules.space(for: url, in: linkRules),
           let index = spaces.firstIndex(where: { space in space.id == spaceID }) {
            NSApp.activate()
            selectSpace(index)
            if let existing = openTab(matching: url) {
                select(existing)
                if existing.url != url { existing.load(url) }   // même page, autre ancre (#…)
            } else {
                openTab(url: url)
            }
            return
        }
        if LittleVela.isEnabled, NSApp.windows.contains(where: { window in window.isVisible }) {
            LittleVela.open(url, store: self)
        } else {
            openTab(url: url)
        }
    }

    // MARK: - Aperçu de l'onglet au survol (comme Zen)

    func showTabPreview(_ tab: BrowserTab, rowFrame: CGRect) {
        guard tab !== currentTab, draggingTab == nil else { return }
        tabPreview = TabPreviewRequest(tab: tab, rowFrame: rowFrame)
    }

    func hideTabPreview(_ tab: BrowserTab? = nil) {
        guard let preview = tabPreview, tab == nil || preview.tab === tab else { return }
        tabPreview = nil
    }
}
