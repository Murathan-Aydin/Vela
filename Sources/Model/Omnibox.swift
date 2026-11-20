import Foundation

/// Décide si ce qui est tapé est une adresse ou une recherche Google.
enum Omnibox {
    enum Target {
        case url(URL)
        case search(String)
    }

    static func interpret(_ input: String) -> Target {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)

        // URL complète : https://…, file://…, about:blank
        if let url = URL(string: text), let scheme = url.scheme?.lowercased(),
           ["http", "https", "file", "about"].contains(scheme),
           url.host != nil || scheme == "about" || scheme == "file" {
            return .url(url)
        }

        // Domaine sans schéma : github.com, oid-smart-solutions.com/x, localhost:3000, 192.168.1.10
        if !text.contains(" "), let host = hostPart(of: text), isLocal(host) || looksLikeDomain(host),
           let url = URL(string: (isLocal(host) ? "http://" : "https://") + text) {
            return .url(url)
        }

        return .search(text)
    }

    /// Même page à quelques détails près : http/https, « www. », barre finale, ancre (#…), majuscules du domaine.
    /// Sert à repérer les onglets en double.
    static func sameAddress(_ a: URL?, _ b: URL?) -> Bool {
        guard let a, let b else { return false }
        return addressKey(a) == addressKey(b)
    }

    static func addressKey(_ url: URL) -> String {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false), let host = parts.host else {
            return url.absoluteString
        }
        parts.fragment = nil
        var path = parts.path
        while path.hasSuffix("/") { path.removeLast() }
        let bareHost = host.lowercased().hasPrefix("www.") ? String(host.lowercased().dropFirst(4)) : host.lowercased()
        let query = parts.percentEncodedQuery.map { query in "?" + query } ?? ""
        return bareHost + (parts.port.map { port in ":\(port)" } ?? "") + path + query
    }

    /// Page de résultats d'un moteur de recherche (Google, Bing, DuckDuckGo, Brave, Ecosia, Qwant, Startpage,
    /// Kagi, Yahoo) : seul endroit où le résumé des liens au survol est utile par défaut.
    static func isSearchResults(_ url: URL?) -> Bool {
        guard let url, let host = url.host?.lowercased() else { return false }
        let path = url.path.lowercased()
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let hasQuery = query.contains { item in ["q", "p", "query"].contains(item.name) && !(item.value ?? "").isEmpty }
        let bare = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        if bare.hasPrefix("google.") { return path == "/search" && hasQuery }
        let engines: [(host: String, paths: [String])] = [
            ("bing.com", ["/search"]), ("duckduckgo.com", ["/", "/html", "/html/"]), ("html.duckduckgo.com", ["/html", "/html/"]),
            ("search.brave.com", ["/search"]), ("ecosia.org", ["/search"]), ("qwant.com", ["/"]),
            ("startpage.com", ["/sp/search", "/do/search"]), ("kagi.com", ["/search"]), ("search.yahoo.com", ["/search"])
        ]
        return engines.contains { engine in bare == engine.host && engine.paths.contains(path) } && hasQuery
    }

    /// Compteur de non-lus dans le titre d'un onglet : « Boîte de réception (3) - … - Gmail », « (12) Slack »,
    /// « Outlook (5+) ». nil s'il n'y en a pas.
    static func unreadCount(inTitle title: String) -> Int? {
        guard let regex = try? NSRegularExpression(pattern: #"\((\d{1,5})\+?\)"#),
              let match = regex.firstMatch(in: title, range: NSRange(title.startIndex..., in: title)),
              let range = Range(match.range(at: 1), in: title) else { return nil }
        return Int(title[range])
    }

    static func searchURL(_ query: String) -> URL {
        var components = URLComponents(string: "https://www.google.com/search")!
        components.queryItems = [URLQueryItem(name: "q", value: query)]
        return components.url!
    }

    private static func hostPart(of text: String) -> String? {
        let beforePath = text.split(separator: "/", maxSplits: 1).first.map(String.init) ?? ""
        let host = beforePath.split(separator: ":").first.map(String.init) ?? ""
        return host.isEmpty ? nil : host.lowercased()
    }

    private static func isLocal(_ host: String) -> Bool {
        if host == "localhost" || host.hasSuffix(".local") { return true }
        let parts = host.split(separator: ".")
        return parts.count == 4 && parts.allSatisfy { UInt8($0) != nil }
    }

    private static func looksLikeDomain(_ host: String) -> Bool {
        let parts = host.split(separator: ".")
        guard parts.count >= 2, let tld = parts.last, parts.allSatisfy({ !$0.isEmpty }) else { return false }
        return tld.count >= 2 && tld.allSatisfy { $0.isLetter }
    }
}

/// Suggestions de recherche Google pendant la saisie.
/// Point d'accès non officiel mais utilisé par la plupart des navigateurs alternatifs.
enum GoogleSuggest {
    static func fetch(_ query: String) async -> [String] {
        var components = URLComponents(string: "https://suggestqueries.google.com/complete/search")!
        components.queryItems = [
            URLQueryItem(name: "client", value: "firefox"),
            URLQueryItem(name: "hl", value: "fr"),
            URLQueryItem(name: "ie", value: "utf-8"),
            URLQueryItem(name: "oe", value: "utf-8"),
            URLQueryItem(name: "q", value: query)
        ]
        guard let url = components.url,
              let result = try? await URLSession.shared.data(from: url),
              let json = try? JSONSerialization.jsonObject(with: result.0) as? [Any],
              json.count > 1,
              let list = json[1] as? [String]
        else { return [] }
        return list
    }
}
