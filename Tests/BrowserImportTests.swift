import Foundation
import Testing

/// Import depuis Arc et Chrome, sur des fichiers d'exemple écrits dans un dossier temporaire.
struct BrowserImportTests {
    private func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("vela-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func write(_ object: Any, to file: URL) throws {
        try JSONSerialization.data(withJSONObject: object).write(to: file)
    }

    @Test("Seules les pages web sont gardées")
    func webPagesOnly() {
        #expect(BrowserImport.page("https://example.com", "Exemple")?.title == "Exemple")
        #expect(BrowserImport.page("http://example.com", nil)?.title == "")
        #expect(BrowserImport.page("chrome://settings", "Réglages") == nil)
        #expect(BrowserImport.page("arc://newtab", nil) == nil)
        #expect(BrowserImport.page(nil, nil) == nil)
    }

    @Test("Barre de favoris Chrome : dossier, doublons, « Imported » ignoré")
    func chromiumBookmarks() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("Bookmarks")
        try write(["roots": ["bookmark_bar": ["children": [
            ["type": "folder", "name": "Travail", "children": [
                ["type": "url", "name": "Vikunja", "url": "https://vikunja.example.com"],
                ["type": "url", "name": "Doublon", "url": "https://vikunja.example.com"]
            ]],
            ["type": "folder", "name": "Imported", "children": [
                ["type": "url", "name": "Ancien", "url": "https://old.example.com"]
            ]],
            ["type": "url", "name": "Réglages", "url": "chrome://settings"],
            ["type": "url", "name": "GitHub", "url": "https://github.com"]
        ]]]], to: file)

        let result = BrowserImport.readPinned(file)
        #expect(result.folder == "Travail")
        #expect(result.pages.map(\.url.absoluteString) == ["https://vikunja.example.com", "https://github.com"])
    }

    @Test("Arc : espaces, épinglés, onglets ouverts et grille d'icônes")
    func arcSidebar() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        // Format d'Arc : listes alternées [id, objet…] et [« pinned », id, « unpinned », id].
        func tab(_ id: String, _ url: String, _ title: String) -> [String: Any] {
            ["id": id, "title": title, "data": ["tab": ["savedURL": url, "savedTitle": title]]]
        }
        let items: [Any] = [
            "pinnedBox", ["id": "pinnedBox", "childrenIds": ["t1", "folder"]],
            "t1", tab("t1", "https://vikunja.example.com", "Vikunja"),
            "folder", ["id": "folder", "childrenIds": ["t2"]],
            "t2", tab("t2", "https://grafana.example.com", "Grafana"),
            "openBox", ["id": "openBox", "childrenIds": ["t3", "t4"]],
            "t3", tab("t3", "https://github.com", "GitHub"),
            "t4", tab("t4", "arc://newtab", "Nouvel onglet"),
            "topBox", ["id": "topBox", "childrenIds": ["t5"]],
            "t5", tab("t5", "https://mail.google.com", "Gmail")
        ]
        try write(["sidebar": ["containers": [
            ["global": [:]],
            ["items": items,
             "topAppsContainerIDs": [["default": true], "topBox"],
             "spaces": [["title": "OID", "profile": ["default": true],
                         "containerIDs": ["pinned", "pinnedBox", "unpinned", "openBox"]]]]
        ]]], to: folder.appendingPathComponent("StorableSidebar.json"))

        let source = BrowserImport.Source(name: "Arc", kind: .arc, folder: folder, appPath: nil)
        let profiles = BrowserImport.readArc(source, historyLimit: 10)
        let space = try #require(profiles.first)
        #expect(profiles.count == 1)
        #expect(space.name == "OID")
        #expect(space.pinned.map(\.title) == ["Vikunja", "Grafana"])     // dossier aplati
        #expect(space.open.map(\.title) == ["GitHub"])                  // arc:// écarté
        #expect(space.favorites.map(\.title) == ["Gmail"])
        #expect(space.history.isEmpty)                                  // pas de fichier d'historique
    }
}
