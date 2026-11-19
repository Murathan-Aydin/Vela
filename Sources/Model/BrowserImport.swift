import Foundation
import SQLite3

/// Import depuis un autre navigateur, en lecture seule. Ni cookies ni mots de passe.
///
/// - **Arc** : la barre latérale est en clair (StorableSidebar.json) : espaces, favoris, épinglés, onglets.
///   L'historique vient du profil Chromium de chaque espace.
/// - **Dia** : la barre latérale est chiffrée (tabs.db). On prend un espace par profil, les épinglés
///   (recopiés par Dia dans la barre de favoris), les onglets de la dernière session, l'historique et les archives.
/// - **Chrome, Edge, Vivaldi, Brave** : un espace par profil, la barre de favoris en épinglés,
///   les onglets de la dernière session et l'historique.
enum BrowserImport {
    enum Kind { case arc, dia, chromium }

    struct Source: Identifiable {
        var id: String { name }
        var name: String
        var kind: Kind
        /// Dossier dans ~/Library/Application Support
        var folder: URL
        var appPath: String?
    }

    struct Page {
        var url: URL
        var title: String
    }

    struct Visit {
        var url: URL
        var title: String
        var visits: Int
        var last: Date
    }

    struct Profile {
        /// Dossier du profil (« Default », « Profile 5 »…)
        var directory: String
        /// Nom de l'espace
        var name: String
        /// Grille d'icônes (Arc)
        var favorites: [Page] = []
        var pinned: [Page]
        var open: [Page]
        var history: [Visit]
        var archived: [(page: Page, date: Date)]
    }

    private static let support = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support", isDirectory: true)

    /// Navigateurs dont on trouve les données sur ce Mac.
    static func detect() -> [Source] {
        let candidates: [(String, Kind, String, String)] = [
            ("Arc", .arc, "Arc", "/Applications/Arc.app"),
            ("Dia", .dia, "Dia", "/Applications/Dia.app"),
            ("Google Chrome", .chromium, "Google/Chrome", "/Applications/Google Chrome.app"),
            ("Microsoft Edge", .chromium, "Microsoft Edge", "/Applications/Microsoft Edge.app"),
            ("Brave", .chromium, "BraveSoftware/Brave-Browser", "/Applications/Brave Browser.app"),
            ("Vivaldi", .chromium, "Vivaldi", "/Applications/Vivaldi.app")
        ]
        return candidates.compactMap { name, kind, folder, app in
            let dir = support.appendingPathComponent(folder, isDirectory: true)
            guard FileManager.default.fileExists(atPath: dir.appendingPathComponent("User Data/Local State").path)
                    || FileManager.default.fileExists(atPath: dir.appendingPathComponent("Local State").path) else { return nil }
            return Source(name: name, kind: kind, folder: dir,
                          appPath: FileManager.default.fileExists(atPath: app) ? app : nil)
        }
    }

    /// À lancer hors du fil principal : l'historique peut compter des dizaines de milliers de lignes.
    static func read(_ source: Source, historyLimit: Int = 3000) -> [Profile] {
        switch source.kind {
        case .arc: return readArc(source, historyLimit: historyLimit)
        case .dia, .chromium: return readChromium(source, historyLimit: historyLimit)
        }
    }

    /// Dossier des profils : « User Data » (Arc, Dia, Chrome…) ou le dossier lui-même.
    private static func userData(_ source: Source) -> URL {
        let nested = source.folder.appendingPathComponent("User Data", isDirectory: true)
        return FileManager.default.fileExists(atPath: nested.path) ? nested : source.folder
    }

    // MARK: - Dia, Chrome, Edge…

    private static func readChromium(_ source: Source, historyLimit: Int) -> [Profile] {
        let userData = userData(source)
        guard let state = json(userData.appendingPathComponent("Local State")),
              let cache = (state["profile"] as? [String: Any])?["info_cache"] as? [String: Any] else { return [] }
        let archives = source.kind == .dia ? readDiaArchives(source.folder) : [:]

        return cache.keys.sorted().compactMap { directory in
            let dir = userData.appendingPathComponent(directory, isDirectory: true)
            guard FileManager.default.fileExists(atPath: dir.path) else { return nil }
            let profileName = (cache[directory] as? [String: Any])?["name"] as? String ?? directory
            if profileName.hasPrefix("__") { return nil }   // profils système (Arc)
            var (folder, pinned) = readPinned(dir.appendingPathComponent("Bookmarks"))
            // Chrome : la barre de favoris peut être longue ; on n'en épingle que le début.
            if source.kind == .chromium {
                folder = nil
                pinned = Array(pinned.prefix(30))
            }
            let pinnedURLs = Set(pinned.map(\.url))
            var seen = pinnedURLs
            let open = readOpenTabs(dir.appendingPathComponent("Sessions", isDirectory: true))
                .filter { page in seen.insert(page.url).inserted }
            return Profile(directory: directory,
                           name: folder ?? (cache.count == 1 ? source.name : profileName),
                           pinned: pinned,
                           open: open,
                           history: readHistory(dir.appendingPathComponent("History"), limit: historyLimit),
                           archived: archives[directory] ?? [])
        }
    }

    // MARK: - Arc (StorableSidebar.json)

    // Lecteurs en visibilité interne (et non privée) : la cible de tests les appelle sur des fichiers d'exemple.
    static func readArc(_ source: Source, historyLimit: Int) -> [Profile] {
        guard let root = json(source.folder.appendingPathComponent("StorableSidebar.json")),
              let containers = (root["sidebar"] as? [String: Any])?["containers"] as? [[String: Any]],
              let main = containers.first(where: { c in c["spaces"] != nil }) else { return [] }
        let userData = userData(source)

        // Éléments : liste alternée [id, objet, id, objet…]
        var items: [String: [String: Any]] = [:]
        for case let item as [String: Any] in main["items"] as? [Any] ?? [] {
            if let id = item["id"] as? String { items[id] = item }
        }

        /// Onglets d'un conteneur, dossiers aplatis.
        func pages(in containerID: String) -> [Page] {
            guard let container = items[containerID] else { return [] }
            var out: [Page] = []
            for child in container["childrenIds"] as? [String] ?? [] {
                guard let node = items[child] else { continue }
                if let tab = (node["data"] as? [String: Any])?["tab"] as? [String: Any] {
                    let title = (node["title"] as? String) ?? (tab["savedTitle"] as? String)
                    if let page = page(tab["savedURL"] as? String, title) { out.append(page) }
                } else {
                    out += pages(in: child)
                }
            }
            return out
        }

        /// Profil Chromium d'un espace ou d'une grille : { default: true } ou { custom: { _0: { directoryBasename } } }
        func directory(_ profile: Any?) -> String {
            guard let profile = profile as? [String: Any],
                  let custom = (profile["custom"] as? [String: Any])?["_0"] as? [String: Any],
                  let name = custom["directoryBasename"] as? String else { return "Default" }
            return name
        }

        // Grilles d'icônes : une par profil (liste alternée [profil, conteneur…])
        var favorites: [String: [Page]] = [:]
        let tops = main["topAppsContainerIDs"] as? [Any] ?? []
        for i in stride(from: 0, to: tops.count - 1, by: 2) {
            if let id = tops[i + 1] as? String { favorites[directory(tops[i]), default: []] += pages(in: id) }
        }

        var histories: [String: [Visit]] = [:]
        var profiles: [Profile] = []
        for case let space as [String: Any] in main["spaces"] as? [Any] ?? [] {
            let dir = directory(space["profile"])
            // Conteneurs de l'espace : ["pinned", id, "unpinned", id]
            let ids = space["containerIDs"] as? [Any] ?? []
            var pinned: [Page] = []
            var open: [Page] = []
            for i in stride(from: 0, to: ids.count - 1, by: 2) {
                guard let kind = ids[i] as? String, let id = ids[i + 1] as? String else { continue }
                if kind == "pinned" { pinned += pages(in: id) } else { open += pages(in: id) }
            }
            if histories[dir] == nil {
                histories[dir] = readHistory(userData.appendingPathComponent("\(dir)/History"), limit: historyLimit)
            }
            // La grille et l'historique d'un profil vont à son premier espace seulement.
            let first = !profiles.contains { p in p.directory == dir }
            profiles.append(Profile(directory: dir,
                                    name: space["title"] as? String ?? "Arc",
                                    favorites: first ? favorites[dir] ?? [] : [],
                                    pinned: pinned,
                                    open: open,
                                    history: first ? histories[dir] ?? [] : [],
                                    archived: []))
        }
        return profiles
    }

    // MARK: - Épinglés (Bookmarks)

    /// Dossiers de la barre de favoris (sauf « Imported », copie d'un ancien import).
    static func readPinned(_ file: URL) -> (folder: String?, pages: [Page]) {
        guard let root = json(file)?["roots"] as? [String: Any],
              let bar = root["bookmark_bar"] as? [String: Any] else { return (nil, []) }
        var folderName: String?
        var pages: [Page] = []
        var seen = Set<URL>()

        func walk(_ node: [String: Any]) {
            if node["type"] as? String == "url" {
                if let page = page(node["url"] as? String, node["name"] as? String), seen.insert(page.url).inserted {
                    pages.append(page)
                }
                return
            }
            for child in node["children"] as? [[String: Any]] ?? [] {
                if child["type"] as? String == "folder" {
                    let name = child["name"] as? String ?? ""
                    if name == "Imported" { continue }
                    if folderName == nil, !name.isEmpty { folderName = name }
                }
                walk(child)
            }
        }
        walk(bar)
        return (folderName, pages)
    }

    // MARK: - Onglets ouverts (fichier de session Chromium « SNSS »)

    private struct SessionTab {
        var window: Int32 = 0
        var index: Int32 = 0
        var selected: Int32?
        var closed = false
        var navigations: [Int32: (url: String, title: String)] = [:]
    }

    private static func readOpenTabs(_ directory: URL) -> [Page] {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let modified = { (url: URL) in
            (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
        }
        guard let latest = files.filter({ f in f.lastPathComponent.hasPrefix("Session_") })
                .max(by: { a, b in modified(a) < modified(b) }),
              let data = try? Data(contentsOf: latest) else { return [] }
        let bytes = [UInt8](data)
        guard bytes.count > 8, bytes[0..<4].elementsEqual("SNSS".utf8) else { return [] }

        func u16(_ p: Int) -> Int { Int(bytes[p]) | Int(bytes[p + 1]) << 8 }
        func i32(_ p: Int) -> Int32 {
            Int32(bitPattern: UInt32(bytes[p]) | UInt32(bytes[p + 1]) << 8
                  | UInt32(bytes[p + 2]) << 16 | UInt32(bytes[p + 3]) << 24)
        }

        var tabs: [Int32: SessionTab] = [:]
        var pos = 8
        while pos + 2 <= bytes.count {
            let size = u16(pos)
            pos += 2
            guard size > 0, pos + size <= bytes.count else { break }
            let command = bytes[pos]
            let start = pos + 1
            let end = pos + size
            pos = end

            switch command {
            case 6:   // UpdateTabNavigation : pickle (taille, onglet, index, adresse, titre…)
                var p = start + 4
                guard p + 12 <= end else { continue }
                let tab = i32(p); p += 4
                let index = i32(p); p += 4
                let length = Int(i32(p)); p += 4
                guard length >= 0, p + length <= end else { continue }
                let url = String(decoding: bytes[p..<(p + length)], as: UTF8.self)
                p += (length + 3) / 4 * 4
                var title = ""
                if p + 4 <= end {
                    let count = Int(i32(p)); p += 4
                    if count >= 0, p + 2 * count <= end {
                        let units = (0..<count).map { k in UInt16(bytes[p + 2 * k]) | UInt16(bytes[p + 2 * k + 1]) << 8 }
                        title = String(decoding: units, as: UTF16.self)
                    }
                }
                tabs[tab, default: SessionTab()].navigations[index] = (url, title)
            case 7 where start + 8 <= end:    // SetSelectedNavigationIndex
                tabs[i32(start), default: SessionTab()].selected = i32(start + 4)
            case 0 where start + 8 <= end:    // SetTabWindow (fenêtre, onglet)
                tabs[i32(start + 4), default: SessionTab()].window = i32(start)
            case 2 where start + 8 <= end:    // SetTabIndexInWindow
                tabs[i32(start), default: SessionTab()].index = i32(start + 4)
            case 16 where start + 4 <= end:   // TabClosed
                tabs[i32(start), default: SessionTab()].closed = true
            default:
                break
            }
        }

        var seen = Set<URL>()
        return tabs.values
            .filter { tab in !tab.closed && !tab.navigations.isEmpty }
            .sorted { a, b in (a.window, a.index) < (b.window, b.index) }
            .compactMap { tab -> Page? in
                let key = tab.selected.flatMap { s in tab.navigations[s] != nil ? s : nil }
                    ?? tab.navigations.keys.max()!
                let nav = tab.navigations[key]!
                guard let page = page(nav.url, nav.title), seen.insert(page.url).inserted else { return nil }
                return page
            }
    }

    // MARK: - Historique

    private static func readHistory(_ file: URL, limit: Int) -> [Visit] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        // immutable=1 : lecture sans verrou, même pendant que Dia est ouvert.
        var components = URLComponents(url: file, resolvingAgainstBaseURL: false)!
        components.scheme = "file"
        components.queryItems = [URLQueryItem(name: "mode", value: "ro"), URLQueryItem(name: "immutable", value: "1")]
        var db: OpaquePointer?
        guard let uri = components.string,
              sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else {
            sqlite3_close(db)
            return []
        }
        defer { sqlite3_close(db) }

        let sql = """
        SELECT url, title, visit_count, last_visit_time FROM urls
        WHERE url LIKE 'http%' AND hidden = 0
        ORDER BY visit_count DESC, last_visit_time DESC LIMIT \(limit)
        """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(statement) }

        var visits: [Visit] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let rawURL = sqlite3_column_text(statement, 0),
                  let url = URL(string: String(cString: rawURL)) else { continue }
            let title = sqlite3_column_text(statement, 1).map { String(cString: $0) } ?? ""
            let count = Int(sqlite3_column_int64(statement, 2))
            // Chromium : microsecondes depuis le 1er janvier 1601.
            let micro = Double(sqlite3_column_int64(statement, 3))
            let last = Date(timeIntervalSince1970: micro / 1_000_000 - 11_644_473_600)
            visits.append(Visit(url: url, title: title, visits: max(1, count), last: last))
        }
        return visits
    }

    // MARK: - Archives

    /// Onglets archivés de Dia, par dossier de profil.
    private static func readDiaArchives(_ folder: URL) -> [String: [(page: Page, date: Date)]] {
        guard let root = json(folder.appendingPathComponent("StorableAutoArchive.json")),
              let containers = root["containers"] as? [[String: Any]] else { return [:] }
        var result: [String: [(page: Page, date: Date)]] = [:]
        for container in containers {
            guard let id = container["id"] as? [String: Any],
                  let profile = (id["profile"] as? [String: Any])?["_0"] as? String else { continue }
            for tab in container["archivedTabs"] as? [[String: Any]] ?? [] {
                let web = (tab["variant"] as? [String: Any])?["webContent"] as? [String: Any]
                guard let page = page(web?["_0"] as? String, tab["title"] as? String) else { continue }
                // Date Apple : secondes depuis le 1er janvier 2001.
                let date = Date(timeIntervalSinceReferenceDate: tab["archiveDate"] as? Double ?? 0)
                result[profile, default: []].append((page, date))
            }
        }
        return result
    }

    // MARK: - Utilitaires

    private static func json(_ file: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// Seulement les pages web (pas dia://, chrome://…).
    static func page(_ string: String?, _ title: String?) -> Page? {
        guard let string, let url = URL(string: string),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
        return Page(url: url, title: title ?? "")
    }
}
