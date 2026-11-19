import Foundation

/// Règle de lien (comme « Air Traffic Control » d'Arc) : les liens d'un site qui arrivent d'une autre app
/// (Mail, Slack, Notes…) s'ouvrent dans un espace choisi.
struct LinkRule: Codable, Identifiable, Equatable {
    var id = UUID()
    /// Domaine, éventuellement suivi d'un début de chemin : « github.com », « notion.so », « google.com/maps ».
    var pattern: String
    var spaceID: UUID
}

enum LinkRules {
    static let key = "linkRules"

    /// « https://www.GitHub.com/x » → « github.com » : ce que propose « Toujours ouvrir … dans ».
    static func pattern(for url: URL) -> String? {
        guard let host = url.host?.lowercased(), !host.isEmpty else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// Ce que l'utilisateur tape (« https://www.notion.so/ », « *.notion.so ») ramené à « notion.so ».
    static func normalized(_ text: String) -> String {
        var pattern = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for prefix in ["https://", "http://", "*.", "www."] where pattern.hasPrefix(prefix) {
            pattern.removeFirst(prefix.count)
        }
        while pattern.hasSuffix("/") { pattern.removeLast() }
        return pattern
    }

    /// Le domaine et ses sous-domaines ; avec un chemin, seulement les adresses qui commencent par ce chemin.
    static func matches(_ pattern: String, _ url: URL) -> Bool {
        let pattern = normalized(pattern)
        guard !pattern.isEmpty, let host = self.pattern(for: url) else { return false }
        let parts = pattern.split(separator: "/", maxSplits: 1)
        let domain = String(parts[0])
        guard host == domain || host.hasSuffix("." + domain) else { return false }
        guard parts.count > 1 else { return true }
        let path = url.path.lowercased()
        let prefix = "/" + parts[1]
        return path == prefix || path.hasPrefix(prefix + "/")
    }

    /// Espace de la règle la plus précise (la plus longue) qui correspond.
    static func space(for url: URL, in rules: [LinkRule]) -> UUID? {
        rules.filter { rule in matches(rule.pattern, url) }
            .max { a, b in normalized(a.pattern).count < normalized(b.pattern).count }?
            .spaceID
    }

    static func load() -> [LinkRule] {
        guard let data = UserDefaults.standard.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([LinkRule].self, from: data)) ?? []
    }

    static func save(_ rules: [LinkRule]) {
        UserDefaults.standard.set(try? JSONEncoder().encode(rules), forKey: key)
    }
}
