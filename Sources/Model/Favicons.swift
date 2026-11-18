import AppKit
import WebKit

/// Icônes des sites, rangées par domaine. Par ordre de préférence :
/// 1. l'icône déclarée par la page (<link rel="icon">, apple-touch-icon), lue à la fin du chargement ;
/// 2. /favicon.ico du site ;
/// 3. le service de Google (sites jamais ouverts : historique, suggestions).
/// Gardées en mémoire et sur disque, dans ~/Library/Application Support/Vela/Favicons.
@MainActor
final class FaviconStore: ObservableObject {
    static let shared = FaviconStore()

    @Published private(set) var images: [String: NSImage] = [:]

    private var pending: Set<String> = []
    /// Domaines dont on a déjà lu l'icône de la page pendant cette session.
    private var readFromPage: Set<String> = []

    private let directory: URL = {
        let dir = SessionStore.directory.appendingPathComponent("Favicons", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    /// « www.github.com » et « github.com » partagent la même icône.
    nonisolated static func key(for url: URL?) -> String? {
        guard let host = url?.host?.lowercased(), !host.isEmpty else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// Appelé par la vue `Favicon` : disque, sinon /favicon.ico, sinon Google.
    func load(_ key: String) async {
        guard images[key] == nil, !pending.contains(key) else { return }
        pending.insert(key)
        defer { pending.remove(key) }

        let file = fileURL(key)
        let cached = await Task.detached { try? Data(contentsOf: file) }.value
        if let cached, let image = NSImage(data: cached) {
            images[key] = image
            return
        }

        let candidates = [
            URL(string: "https://\(key)/favicon.ico"),
            URL(string: "https://www.google.com/s2/favicons?domain=\(key)&sz=64")
        ].compactMap { $0 }
        for candidate in candidates where await fetch(candidate, key: key) {
            return
        }
    }

    /// À la fin du chargement d'une page : récupère l'icône qu'elle déclare (prioritaire sur le reste).
    func readIcon(from webView: WKWebView) {
        guard let pageURL = webView.url, let key = Self.key(for: pageURL),
              !readFromPage.contains(key) else { return }
        readFromPage.insert(key)

        Task {
            let result = try? await webView.evaluateJavaScript(Self.linksScript)
            let links = (result as? [[String: Any]]) ?? []
            var urls = Self.rank(links).compactMap { href in URL(string: href) }
            if let fallback = URL(string: "/favicon.ico", relativeTo: pageURL)?.absoluteURL {
                urls.append(fallback)
            }
            for url in urls where await fetch(url, key: key) {
                return
            }
        }
    }

    // MARK: - Interne

    private static let linksScript = """
    Array.from(document.querySelectorAll('link[rel~="icon"], link[rel="apple-touch-icon"], link[rel="apple-touch-icon-precomposed"]'))
      .map(l => ({ href: l.href, rel: (l.rel || '').toLowerCase(), sizes: l.getAttribute('sizes') || '' }))
    """

    /// Classe les icônes déclarées : les plus grandes d'abord (elles restent nettes une fois réduites).
    private static func rank(_ links: [[String: Any]]) -> [String] {
        let scored: [(href: String, score: Int)] = links.compactMap { link in
            guard let href = link["href"] as? String, !href.isEmpty else { return nil }
            let rel = link["rel"] as? String ?? ""
            let sizes = (link["sizes"] as? String ?? "").lowercased()
            let declared = sizes
                .split(separator: " ")
                .compactMap { size in Int(size.split(separator: "x").first ?? "") }
                .max()
            var score = declared ?? (rel.contains("apple-touch-icon") ? 180 : 32)
            if href.lowercased().hasSuffix(".svg") || sizes == "any" { score = 64 }
            return (href, min(score, 256))
        }
        return scored.sorted { a, b in a.score > b.score }.map(\.href)
    }

    private func fetch(_ url: URL, key: String) async -> Bool {
        guard let (data, response) = try? await URLSession.shared.data(from: url) else { return false }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { return false }
        guard let image = NSImage(data: data), image.size.width > 0 else { return false }
        images[key] = image
        let file = fileURL(key)
        Task.detached { try? data.write(to: file, options: .atomic) }
        return true
    }

    private func fileURL(_ key: String) -> URL {
        let safe = key.replacingOccurrences(of: "/", with: "_")
        return directory.appendingPathComponent(safe)
    }
}
