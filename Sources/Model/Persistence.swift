import Foundation

struct TabSnap: Codable {
    var id: UUID
    var url: URL?
    var title: String
    var pinned: Bool
    /// Historique ← → et position dans la page (WKWebView.interactionState).
    var state: Data?
    /// Dernière fois que l'onglet a été affiché (pour l'archivage automatique).
    var lastActive: Date?
}

struct SpaceSnap: Codable {
    var id: UUID
    var name: String
    var symbol: String
    var color: UInt32
    var tabs: [TabSnap]
    var selected: UUID?
    var pinnedCollapsed: Bool?
    /// Session séparée : cookies et connexions propres à l'espace.
    var profile: UUID?
    /// Grille de favoris de l'espace.
    var essentials: [TabSnap]?
    /// Écran partagé : deux onglets côte à côte.
    var split: SplitPair?
}

enum SplitSide: Equatable { case left, right }

/// Moitié de page éclairée pendant qu'on y glisse un onglet. `side` nil : la page entière (écran déjà partagé).
struct SplitDropTarget: Equatable {
    var paneID: UUID
    var side: SplitSide?
}

/// Écran partagé (comme Arc) : deux onglets de l'espace côte à côte. Sélectionner l'un des deux affiche la paire.
struct SplitPair: Codable, Equatable {
    var left: UUID
    var right: UUID
    /// Part de la largeur donnée à la page de gauche.
    var ratio: Double = 0.5

    static let minRatio = 0.2
    static let maxRatio = 0.8

    func contains(_ id: UUID?) -> Bool { id == left || id == right }
    func partner(of id: UUID) -> UUID? { id == left ? right : id == right ? left : nil }
}

struct SessionSnap: Codable {
    var spaces: [SpaceSnap]
    var spaceIndex: Int
    /// Ancienne grille de favoris commune (avant la grille par espace) : reprise dans l'espace affiché.
    var essentials: [TabSnap]?
}

struct HistoryEntry: Codable, Identifiable {
    var id: String { (profile?.uuidString ?? "") + "|" + url.absoluteString }
    var url: URL
    var title: String
    var visits: Int
    var last: Date
    /// Session de l'espace où la page a été vue (nil : session commune).
    /// Chaque session a son propre historique, comme les profils d'Arc.
    var profile: UUID?
}

/// Onglet archivé : fermé à la main, ou rangé tout seul après un long moment sans être ouvert (comme Arc).
struct ArchivedTab: Codable, Identifiable {
    var id = UUID()
    var url: URL
    var title: String
    var spaceID: UUID?
    var date: Date
    /// true : archivé automatiquement ; false : fermé.
    var automatic: Bool
}

/// Fichiers JSON dans ~/Library/Application Support/Vela
enum SessionStore {
    static var directory: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Vela", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func read<T: Decodable>(_ name: String) -> T? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(name)) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    /// Dernier contenu écrit, par fichier : on n'écrit pas sur le disque ce qui n'a pas changé.
    @MainActor private static var written: [String: Data] = [:]

    @MainActor
    static func write<T: Encodable>(_ value: T, _ name: String) {
        guard let data = try? JSONEncoder().encode(value), written[name] != data else { return }
        written[name] = data
        try? data.write(to: directory.appendingPathComponent(name), options: .atomic)
    }
}
