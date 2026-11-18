import SwiftUI

@main
struct VelaApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var store = BrowserStore()

    init() {
        // Avant tout le reste : reprend les données de l'ancien nom (Nav).
        LegacyMigration.run()
    }

    var body: some Scene {
        Window("Vela", id: "browser") {
            BrowserView()
                .environmentObject(store)
                .environmentObject(store.layout)
        }
        // Pas de barre de titre : la barre latérale monte jusqu'en haut, sous les feux (comme Arc et Zen)
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1440, height: 900)
        .commands { BrowserCommands(store: store) }

        Settings {
            SettingsView()
                .environmentObject(store)
                .environmentObject(store.layout)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Fermer la fenêtre quitte l'app : rien ne tourne en arrière-plan.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
