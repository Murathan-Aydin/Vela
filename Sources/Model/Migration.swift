import Foundation

/// Nav s'appelle désormais Vela : au premier lancement, on reprend les données de Nav.
/// - ~/Library/Application Support/Nav → Vela (session, historique, archives, favicons, extensions)
/// - ~/Library/WebKit/fr.madev.nav → fr.madev.vela (cookies, sessions de chaque espace, données des extensions)
/// - ~/Library/HTTPStorages/fr.madev.nav → fr.madev.vela
/// - réglages (UserDefaults) de fr.madev.nav → fr.madev.vela
/// À lancer avant toute WKWebView et avant la lecture des réglages.
enum LegacyMigration {
    private static let oldID = "fr.madev.nav"
    private static let doneKey = "migration.fromNav"

    static func run() {
        let defaults = UserDefaults.standard
        let newID = Bundle.main.bundleIdentifier ?? "fr.madev.vela"
        guard newID != oldID, !defaults.bool(forKey: doneKey) else { return }

        let fm = FileManager.default
        let library = fm.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        func move(_ from: String, _ to: String) {
            let source = library.appendingPathComponent(from)
            let destination = library.appendingPathComponent(to)
            guard fm.fileExists(atPath: source.path), !fm.fileExists(atPath: destination.path) else { return }
            try? fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? fm.moveItem(at: source, to: destination)
        }
        move("Application Support/Nav", "Application Support/Vela")
        move("WebKit/\(oldID)", "WebKit/\(newID)")
        move("HTTPStorages/\(oldID)", "HTTPStorages/\(newID)")
        move("HTTPStorages/\(oldID).binarycookies", "HTTPStorages/\(newID).binarycookies")

        if var old = defaults.persistentDomain(forName: oldID) {
            // Les extensions installées gardent le chemin de leur dossier : il a changé de nom.
            if let data = old["extensions.installed"] as? Data, let moved = movingExtensionPaths(data) {
                old["extensions.installed"] = moved
            }
            for (key, value) in old where !key.hasPrefix("NSWindow Frame") {
                defaults.set(value, forKey: key)
            }
        }
        defaults.set(true, forKey: doneKey)
    }

    /// Liste des extensions installées (JSON) avec leurs dossiers passés de « Nav » à « Vela ».
    /// nil : données illisibles (elles sont alors gardées telles quelles).
    static func movingExtensionPaths(_ data: Data) -> Data? {
        guard var list = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return nil }
        for i in list.indices {
            if let path = list[i]["path"] as? String {
                list[i]["path"] = path.replacingOccurrences(of: "/Application Support/Nav/",
                                                            with: "/Application Support/Vela/")
            }
        }
        return try? JSONSerialization.data(withJSONObject: list)
    }
}
