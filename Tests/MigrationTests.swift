import Foundation
import Testing

/// Passage de « Nav » à « Vela » : les extensions installées doivent retrouver leur dossier.
struct MigrationTests {
    @Test("Chemins des extensions : Nav → Vela, le reste intact")
    func extensionPaths() throws {
        let list: [[String: Any]] = [
            ["id": "1password", "path": "/Users/u/Library/Application Support/Nav/Extensions/1password"],
            ["id": "ublock", "path": "/Users/u/Ailleurs/ublock"],
            ["id": "sans-chemin"]
        ]
        let data = try JSONSerialization.data(withJSONObject: list)
        let moved = try #require(LegacyMigration.movingExtensionPaths(data))
        let result = try #require(try JSONSerialization.jsonObject(with: moved) as? [[String: Any]])
        #expect(result[0]["path"] as? String == "/Users/u/Library/Application Support/Vela/Extensions/1password")
        #expect(result[1]["path"] as? String == "/Users/u/Ailleurs/ublock")
        #expect(result[2]["path"] == nil)
        #expect(result[2]["id"] as? String == "sans-chemin")
    }

    @Test("Données illisibles : rien n'est réécrit")
    func unreadable() {
        #expect(LegacyMigration.movingExtensionPaths(Data("pas du json".utf8)) == nil)
    }
}

@Suite struct UpdaterTests {
    @Test("Comparaison des numéros de version") func versions() {
        #expect(Updater.isNewer("1.1", than: "1.0"))
        #expect(Updater.isNewer("1.10", than: "1.9"))
        #expect(!Updater.isNewer("1.1.0", than: "1.1"))
        #expect(!Updater.isNewer("1.0", than: "1.2"))
    }
}
