import Foundation

/// Une page trouvée par la recherche web de l'assistant.
struct WebSource: Codable, Equatable, Identifiable {
    var id: String { url.absoluteString }
    let title: String
    let url: URL
    let snippet: String
}

/// Recherche web de l'assistant : DuckDuckGo (version HTML, sans compte ni clé), puis lecture des premières pages.
/// Les requêtes partent sans cookies ; seuls la recherche et les sites lus voient la requête.
enum WebSearch {
    static let enabledKey = "assistant.webSearch"

    /// Mots qui demandent une recherche web, même pastille « Web » éteinte.
    private static let triggers = ["cherche", "recherche", "trouve-moi", "trouve moi", "sur internet", "sur le web",
                                   "en ligne", "google", "search", "look up", "actualité", "dernières nouvelles"]

    static func wanted(by question: String) -> Bool {
        let lower = question.lowercased()
        return triggers.contains(where: lower.contains)
    }

    /// Résultats de recherche (publicités écartées).
    static func search(_ query: String, limit: Int = 6) async throws -> [WebSource] {
        var components = URLComponents(string: "https://html.duckduckgo.com/html/")!
        components.queryItems = [URLQueryItem(name: "q", value: query), URLQueryItem(name: "kl", value: "fr-fr")]
        var request = URLRequest(url: components.url!, timeoutInterval: 10)
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) "
                         + WebConfig.safariSuffix, forHTTPHeaderField: "User-Agent")
        request.setValue("fr-FR,fr;q=0.9,en;q=0.7", forHTTPHeaderField: "Accept-Language")
        request.httpShouldHandleCookies = false
        let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return parse(String(decoding: data, as: UTF8.self), limit: limit)
    }

    static func parse(_ html: String, limit: Int) -> [WebSource] {
        var results: [WebSource] = []
        // Chaque résultat commence par son lien « result__a » ; son extrait suit dans le même bloc.
        let blocks = html.components(separatedBy: "class=\"result__a\"").dropFirst()
        for block in blocks {
            guard let href = first(#"href="([^"]+)""#, in: block),
                  let title = first(#">(.*?)</a>"#, in: block) else { continue }
            var link = decode(href)
            if link.hasPrefix("//") { link = "https:" + link }
            if link.contains("duckduckgo.com/y.js") { continue }   // publicité
            // Ancien format : lien de redirection //duckduckgo.com/l/?uddg=<adresse>
            if let components = URLComponents(string: link), components.host?.hasSuffix("duckduckgo.com") == true,
               let target = components.queryItems?.first(where: { item in item.name == "uddg" })?.value {
                link = target
            }
            guard let url = URL(string: link), url.scheme?.hasPrefix("http") == true,
                  !results.contains(where: { other in other.url == url }) else { continue }
            let snippet = first(#"class="result__snippet"[^>]*>(.*?)</a>"#, in: block) ?? ""
            results.append(WebSource(title: clean(title), url: url, snippet: clean(snippet)))
            if results.count == limit { break }
        }
        return results
    }

    private static func first(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }

    private static func clean(_ html: String) -> String {
        decode(html.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression))
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    private static func decode(_ text: String) -> String {
        let entities: [String: String] = ["&amp;": "&", "&#x27;": "'", "&#39;": "'", "&quot;": "\"", "&lt;": "<",
                                          "&gt;": ">", "&nbsp;": " "]
        var result = text
        for (entity, value) in entities { result = result.replacingOccurrences(of: entity, with: value) }
        return result
    }
}
