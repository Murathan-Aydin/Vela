import AppKit
import SwiftUI

/// Raccourcis clavier, calqués sur Arc.
struct BrowserCommands: Commands {
    let primary: BrowserStore
    /// Fenêtre au premier plan : chaque fenêtre a ses onglets (⌘T, ⌘W… agissent sur elle).
    @FocusedObject private var focused: BrowserStore?
    @Environment(\.openWindow) private var openWindow
    private var store: BrowserStore { focused ?? primary }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Nouvelle fenêtre") { openWindow(id: "browser") }
                .keyboardShortcut("n")
            Button("Nouvel onglet") { store.openCommandBar(.newTab) }
                .keyboardShortcut("t")
            Button("Nouvelle fenêtre privée") { PrivateWindow.open(store: store) }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            Button("Rouvrir l'onglet fermé") { store.reopenClosed() }
                .keyboardShortcut("t", modifiers: [.command, .shift])
            Button("Modifier l'adresse…") { store.openCommandBar(.editCurrent) }
                .keyboardShortcut("l")
            Button("Historique…") { store.showHistoryWindow(archive: false) }
                .keyboardShortcut("y")
            Button("Onglets archivés…") { store.showHistoryWindow(archive: true) }
                .keyboardShortcut("a", modifiers: [.command, .shift])
            Button("Fermer les onglets en double") { store.closeDuplicateTabs() }
            Button("Importer depuis un navigateur…") { store.showImport = true }
            Button("Écran d'accueil…") { store.showOnboarding = true }
            Divider()
            Button("Ouvrir l'aperçu dans un onglet") { store.expandPeek() }
                .keyboardShortcut(.return, modifiers: .command)
        }

        CommandGroup(replacing: .textEditing) {
            Button("Rechercher dans la page…") { store.showFind() }
                .keyboardShortcut("f")
            Button("Occurrence suivante") { store.findNext() }
                .keyboardShortcut("g")
            Button("Occurrence précédente") { store.findNext(backwards: true) }
                .keyboardShortcut("g", modifiers: [.command, .shift])
            Divider()
            Button("Remplir avec 1Password") { store.onePasswordShortcut() }
                .keyboardShortcut("l", modifiers: [.command, .shift])
        }

        CommandGroup(replacing: .saveItem) {
            Button("Fermer l'onglet") { store.closeCurrent() }
                .keyboardShortcut("w")
            Button("Enregistrer la page sous…") { store.activeTab?.savePage() }
                .keyboardShortcut("s", modifiers: [.command, .shift])
        }

        CommandGroup(replacing: .printItem) {
            Button("Imprimer…") { store.activeTab?.printPage() }
                .keyboardShortcut("p")
        }

        CommandGroup(replacing: .sidebar) {
            Button("Mode compact (masquer la barre latérale)") { store.toggleSidebar() }
                .keyboardShortcut("s")
            Button("Étendre / réduire la barre latérale") { store.layout.toggleExpanded() }
                .keyboardShortcut("s", modifiers: [.command, .option])
            Button("Barre latérale à gauche / à droite") { store.layout.toggleSide() }
            Button("Largeur par défaut de la barre latérale") { store.layout.resetWidth() }
            Divider()
            Button("Assistant IA") { store.assistant.toggle() }
                .keyboardShortcut("j")
            Divider()
            // Comme Arc : ⌃⇧= ouvre un écran partagé avec un nouvel onglet.
            Button("Nouvel écran partagé") { store.splitWithNewTab() }
                .keyboardShortcut("=", modifiers: [.control, .shift])
            Button("Quitter l'écran partagé") { store.unsplit() }
            Button("Inverser les pages de l'écran partagé") { store.swapSplit() }
            Divider()
            Button("Zoom avant") { store.activeTab?.zoom(by: 0.1) }
                .keyboardShortcut("+")
            Button("Zoom arrière") { store.activeTab?.zoom(by: -0.1) }
                .keyboardShortcut("-")
            Button("Taille réelle") { store.activeTab?.resetZoom() }
                .keyboardShortcut("0")
        }

        CommandMenu("Navigation") {
            Button("Précédent") { store.activeTab?.goBack() }
                .keyboardShortcut("[")
            Button("Suivant") { store.activeTab?.goForward() }
                .keyboardShortcut("]")
            Button("Recharger") { store.activeTab?.reload() }
                .keyboardShortcut("r")
            // Comme Arc et Chrome : ⇧⌘R recharge sans le cache.
            Button("Forcer le rechargement") { store.activeTab?.webView?.reloadFromOrigin() }
                .keyboardShortcut("r", modifiers: [.command, .shift])
            Divider()
            Button("Image dans l'image") {
                Task { if await store.activeTab?.togglePictureInPicture() != true { NSSound.beep() } }
            }
            .keyboardShortcut("p", modifiers: [.command, .option])
            Button("Traduire la page") { store.activeTab?.translatePage() }
            Divider()
            Button("Épingler / désépingler") {
                if let tab = store.currentTab { store.togglePin(tab) }
            }
            .keyboardShortcut("d")
            Button("Copier l'adresse") {
                if let tab = store.activeTab { store.copyURL(of: tab) }
            }
            .keyboardShortcut("c", modifiers: [.command, .shift])
            Divider()
            Button("Onglet suivant") { store.cycleTab(by: 1) }
                .keyboardShortcut(.tab, modifiers: .control)
            Button("Onglet précédent") { store.cycleTab(by: -1) }
                .keyboardShortcut(.tab, modifiers: [.control, .shift])
            ForEach(1..<10) { i in
                Button("Onglet \(i)") { store.selectTab(at: i - 1) }
                    .keyboardShortcut(KeyEquivalent(Character(String(i))), modifiers: .command)
            }
            Divider()
            Button("Espace suivant") { store.selectSpace(offset: 1) }
                .keyboardShortcut(.rightArrow, modifiers: [.control, .option])
            Button("Espace précédent") { store.selectSpace(offset: -1) }
                .keyboardShortcut(.leftArrow, modifiers: [.control, .option])
            Button("Nouvel espace…") { store.newSpace() }
            ForEach(1..<6) { i in
                Button("Espace \(i)") { store.selectSpace(i - 1) }
                    .keyboardShortcut(KeyEquivalent(Character(String(i))), modifiers: .control)
            }
        }

        CommandMenu("Développement") {
            Button("Inspecteur web") { store.activeTab?.showInspector() }
                .keyboardShortcut("i", modifiers: [.command, .option])
            Button("Recharger sans le cache") { store.activeTab?.webView?.reloadFromOrigin() }
                .keyboardShortcut("r", modifiers: [.command, .option])
            Button("Capturer la page entière") { store.capture(fullPage: true) }
                .keyboardShortcut("2", modifiers: [.command, .shift])
            Button("Capturer la zone visible") { store.capture(fullPage: false) }
                .keyboardShortcut("1", modifiers: [.command, .shift])
            Divider()
            Button("Afficher le code source") { store.activeTab?.showSource() }
                .keyboardShortcut("u", modifiers: [.command, .option])
            Divider()
            Button("Journal des extensions") {
                NSWorkspace.shared.activateFileViewerSelecting([ExtensionLog.file])
            }
        }
    }
}
