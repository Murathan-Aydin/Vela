import SwiftUI
import UserNotifications

@main
struct VelaApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var store = BrowserStore()

    init() {
        // Avant tout le reste : reprend les données de l'ancien nom (Nav).
        LegacyMigration.run()
    }

    var body: some Scene {
        // Plusieurs fenêtres possibles (⌘N, menu du Dock) : la première est la fenêtre principale (session
        // enregistrée), les autres ont leurs propres onglets.
        WindowGroup("Vela", id: "browser") {
            BrowserWindowRoot(primary: store)
        }
        // Pas de barre de titre : la barre latérale monte jusqu'en haut, sous les feux (comme Arc et Zen)
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1440, height: 900)
        // Au lancement : une seule fenêtre, la principale (les fenêtres supplémentaires ne sont pas gardées).
        .restorationBehavior(.disabled)
        // Les liens venus d'autres apps passent par l'AppDelegate : ils n'ouvrent pas de nouvelle fenêtre.
        .handlesExternalEvents(matching: [])
        .commands { BrowserCommands(primary: store) }

        Settings {
            SettingsView()
                .environmentObject(store)
                .environmentObject(store.layout)
        }
    }
}

/// Une fenêtre du navigateur : la première prend le store principal, les suivantes en reçoivent un nouveau.
private struct BrowserWindowRoot: View {
    @StateObject private var holder: WindowStoreHolder
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    init(primary: BrowserStore) {
        _holder = StateObject(wrappedValue: WindowStoreHolder(primary: primary))
    }

    var body: some View {
        BrowserView()
            .environmentObject(holder.store)
            .environmentObject(holder.store.layout)
            .focusedSceneObject(holder.store)
            .onAppear {
                AppDelegate.openNewWindow = { openWindow(id: "browser") }
                SettingsWindow.openAction = { openSettings() }
                if !holder.store.isSecondary { AppDelegate.primary = holder.store }
            }
            .onDisappear { holder.release() }
    }
}

@MainActor
private final class WindowStoreHolder: ObservableObject {
    /// La fenêtre principale est-elle déjà affichée ? (Fermée, la prochaine fenêtre la reprend.)
    private static var primaryShown = false
    let store: BrowserStore

    init(primary: BrowserStore) {
        if Self.primaryShown {
            store = BrowserStore(primary: primary)
        } else {
            Self.primaryShown = true
            store = primary
        }
    }

    func release() {
        if store.isSecondary {
            // Fenêtre supplémentaire fermée : ses pages sont libérées.
            for tab in store.allTabs { tab.hibernate() }
        } else {
            Self.primaryShown = false
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Fermer la dernière fenêtre quitte l'app : rien ne tourne en arrière-plan.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    @MainActor
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Clic sur une notification d'un site : ouvre son onglet (WebNotifications).
        UNUserNotificationCenter.current().delegate = WebNotifications.shared
        Updater.shared.checkAtLaunchIfNeeded()
    }

    /// Ouvre une fenêtre du navigateur (fourni par la première fenêtre affichée).
    @MainActor static var openNewWindow: (() -> Void)?
    /// Store de la fenêtre principale ; les liens arrivés avant son affichage attendent.
    @MainActor static var primary: BrowserStore? {
        didSet {
            guard let primary else { return }
            for url in pendingURLs { primary.openExternal(url) }
            pendingURLs = []
        }
    }
    @MainActor private static var pendingURLs: [URL] = []

    /// Lien venu d'une autre app (Vela navigateur par défaut) : Little Vela ou un onglet de la fenêtre principale.
    @MainActor
    func application(_ application: NSApplication, open urls: [URL]) {
        guard let primary = Self.primary else { Self.pendingURLs += urls; return }
        for url in urls { primary.openExternal(url) }
    }

    /// Clic droit sur l'icône du Dock (comme Arc) : les espaces (✓ celui affiché), nouvel onglet, fenêtre privée,
    /// fenêtres Little Vela.
    @MainActor
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        // Les fenêtres ouvertes (nommées d'après leur espace) sont ajoutées par macOS au-dessus de ce menu.
        guard let store = Self.primary ?? WindowButtons.shared.store else { return nil }
        let menu = NSMenu()
        menu.addItem(DockItem(title: "Nouvelle fenêtre") {
            NSApp.activate()
            AppDelegate.openNewWindow?()
        })
        menu.addItem(DockItem(title: "Nouvelle fenêtre privée") { [weak store] in
            if let store { PrivateWindow.open(store: store) }
        })
        menu.addItem(.separator())
        let show = DockItem(title: "Afficher les fenêtres Little Vela") { LittleVela.showAll() }
        let close = DockItem(title: "Fermer les fenêtres Little Vela") { LittleVela.closeAll() }
        // Grisés sans fenêtre Little Vela ouverte, comme dans Arc.
        if LittleVela.count == 0 {
            show.action = nil
            close.action = nil
        }
        menu.autoenablesItems = false
        show.isEnabled = LittleVela.count > 0
        close.isEnabled = LittleVela.count > 0
        menu.addItem(show)
        menu.addItem(close)
        return menu
    }

    /// Fenêtre principale au premier plan (même réduite dans le Dock).
    @MainActor
    static func showBrowser() {
        NSApp.activate()
        if let main = NSApp.windows.first(where: { window in window.identifier?.rawValue.hasPrefix("browser") == true }) {
            if main.isMiniaturized { main.deminiaturize(nil) }
            main.makeKeyAndOrderFront(nil)
        }
    }
}

/// Élément de menu qui exécute une fermeture (le menu du Dock n'a pas de cible SwiftUI).
private final class DockItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError("init(coder:) n'est pas utilisé") }

    @objc private func run() { handler() }
}
