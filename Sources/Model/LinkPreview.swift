import AppKit
import SwiftUI

/// Résumé d'un lien au survol : la souris reste un moment sur un lien, Vela lit la page visée (sans l'ouvrir)
/// et l'assistant la résume en deux ou trois phrases, dans une carte à côté du curseur.
///
/// La page est téléchargée sans les cookies du navigateur (pas de connexion à ton compte sur le site visé).
/// Avec un assistant dans le cloud, le texte de la page part chez le service : il faut donc l'autoriser
/// (réglage à part, désactivé par défaut).
@MainActor
final class LinkPreviewer: ObservableObject {
    static let enabledKey = "linkPreview.enabled"
    static let cloudKey = "linkPreview.cloud"
    static let delayKey = "linkPreview.delay"
    /// Résumés au survol sur tous les sites ; sinon (par défaut) seulement sur les pages de résultats de recherche.
    static let everywhereKey = "linkPreview.everywhere"

    struct Preview: Equatable {
        let url: URL
        /// Position du curseur dans la page quand la carte apparaît.
        let point: CGPoint
        var title: String?
        var summary = ""
        var loading = true
        var note: String?
    }

    @Published private(set) var preview: Preview?

    private weak var assistant: Assistant?
    private var task: Task<Void, Never>?
    private var cache: [URL: (title: String?, summary: String)] = [:]

    init(assistant: Assistant) {
        self.assistant = assistant
        UserDefaults.standard.register(defaults: [Self.enabledKey: true, Self.cloudKey: false, Self.delayKey: 1.5])
    }

    /// Le résumé est-il possible avec l'assistant choisi ?
    var canSummarize: Bool {
        guard let provider = assistant?.provider else { return false }
        return !provider.isCloud || UserDefaults.standard.bool(forKey: Self.cloudKey)
    }

    // MARK: - Survol

    /// Appelé quand le lien survolé change (nil : plus de lien sous la souris).
    func hover(_ link: URL?, in tab: BrowserTab) {
        task?.cancel()
        task = nil
        if preview != nil { withAnimation(.easeOut(duration: 0.12)) { preview = nil } }
        guard UserDefaults.standard.bool(forKey: Self.enabledKey), let link, let target = Self.target(of: link, from: tab.url)
        else { return }
        // Par défaut, seulement sur les résultats de recherche (Google…) : ailleurs, la carte gênait la lecture.
        guard UserDefaults.standard.bool(forKey: Self.everywhereKey) || Omnibox.isSearchResults(tab.url) else { return }
        let delay = max(0.5, UserDefaults.standard.double(forKey: Self.delayKey))
        task = Task { [weak self, weak tab] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, let tab, tab.hoveredLink == link, let point = Self.pointer(in: tab) else { return }
            await self.show(target, at: point)
        }
    }

    func dismiss() {
        task?.cancel()
        task = nil
        preview = nil
    }

    private func show(_ url: URL, at point: CGPoint) async {
        if let cached = cache[url] {
            withAnimation(.easeOut(duration: 0.15)) {
                preview = Preview(url: url, point: point, title: cached.title, summary: cached.summary, loading: false)
            }
            return
        }
        withAnimation(.easeOut(duration: 0.15)) { preview = Preview(url: url, point: point) }
        let page = await Self.fetch(url)
        guard !Task.isCancelled, preview?.url == url else { return }
        preview?.title = page?.title
        guard let page, !page.text.isEmpty else {
            preview?.loading = false
            preview?.note = "Page illisible sans l'ouvrir (connexion requise, ou contenu chargé par JavaScript)."
            return
        }
        guard canSummarize, let assistant else {
            preview?.summary = page.description ?? ""
            preview?.loading = false
            preview?.note = assistant?.provider == nil ? "Choisis un assistant (⌘J) pour avoir un résumé."
                : "Résumé désactivé avec un assistant cloud (Réglages > Assistant)."
            return
        }
        do {
            try await assistant.summarizeLink(title: page.title, url: url, text: page.text) { [weak self] chunk in
                guard let self, self.preview?.url == url else { return }
                self.preview?.summary += chunk
            }
            if preview?.url == url {
                preview?.loading = false
                cache[url] = (page.title, preview?.summary ?? "")
            }
        } catch {
            guard preview?.url == url else { return }
            preview?.loading = false
            if !(error is CancellationError) {
                preview?.summary = page.description ?? ""
                preview?.note = "Résumé impossible : \(error.localizedDescription)"
            }
        }
    }

    // MARK: - Lien et position

    /// Adresse à résumer : pages web d'un autre endroit (pas une ancre de la même page, ni un lien mailto:…).
    /// Les liens de redirection des moteurs de recherche (google.com/url?q=…) sont suivis jusqu'à leur cible.
    static func target(of link: URL, from current: URL?) -> URL? {
        guard let scheme = link.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
        var url = link
        if let components = URLComponents(url: link, resolvingAgainstBaseURL: false),
           components.host?.contains("google.") == true, components.path == "/url",
           let raw = components.queryItems?.first(where: { item in item.name == "q" || item.name == "url" })?.value,
           let real = URL(string: raw) {
            url = real
        }
        if let current, url.host == current.host, url.path == current.path, url.query == current.query { return nil }
        return url
    }

    /// Position du curseur dans la page (repère SwiftUI : origine en haut à gauche).
    private static func pointer(in tab: BrowserTab) -> CGPoint? {
        guard let webView = tab.webView, let window = webView.window else { return nil }
        var point = webView.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        if !webView.isFlipped { point.y = webView.bounds.height - point.y }
        guard webView.bounds.contains(point) else { return nil }
        return point
    }

    // MARK: - Lecture de la page

    struct Page {
        let title: String?
        let description: String?
        let text: String
    }

    /// Télécharge la page (2 Mo au plus, 8 s au plus) et en tire le titre, la description et le texte.
    nonisolated static func fetch(_ url: URL) async -> Page? {
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")
        request.setValue("fr-FR,fr;q=0.9,en;q=0.7", forHTTPHeaderField: "Accept-Language")
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) "
                         + WebConfig.safariSuffix, forHTTPHeaderField: "User-Agent")
        request.httpShouldHandleCookies = false
        let configuration = URLSessionConfiguration.ephemeral
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        guard let (bytes, response) = try? await session.bytes(for: request),
              let http = response as? HTTPURLResponse, http.statusCode == 200,
              (http.mimeType ?? "text/html").contains("html") else { return nil }
        var data = Data()
        do {
            for try await byte in bytes {
                data.append(byte)
                if data.count > 2_000_000 { break }
            }
        } catch {
            return nil
        }
        let html = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
        return extract(html)
    }

    nonisolated static func extract(_ html: String) -> Page {
        func first(_ pattern: String) -> String? {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]),
                  let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
                  let range = Range(match.range(at: 1), in: html) else { return nil }
            let value = decode(String(html[range])).trimmingCharacters(in: .whitespacesAndNewlines)
            return value.isEmpty ? nil : value
        }
        let title = first(#"<meta[^>]+property=["']og:title["'][^>]+content=["']([^"']+)"#)
            ?? first(#"<title[^>]*>(.*?)</title>"#)
        let description = first(#"<meta[^>]+name=["']description["'][^>]+content=["']([^"']+)"#)
            ?? first(#"<meta[^>]+property=["']og:description["'][^>]+content=["']([^"']+)"#)

        var body = html
        if let start = body.range(of: "<body", options: .caseInsensitive) { body = String(body[start.lowerBound...]) }
        // Contenu principal s'il est balisé : sans les menus et barres latérales du site.
        for tag in ["main", "article"] {
            if let open = body.range(of: "<\(tag)\\b", options: [.regularExpression, .caseInsensitive]),
               let close = body.range(of: "</\(tag)>", options: [.caseInsensitive, .backwards]),
               open.lowerBound < close.lowerBound {
                body = String(body[open.lowerBound..<close.upperBound])
                break
            }
        }
        for tag in ["script", "style", "noscript", "svg", "nav", "footer", "header", "form", "iframe"] {
            body = body.replacingOccurrences(of: "(?s)<\(tag)\\b[^>]*>.*?</\(tag)>", with: " ",
                                             options: [.regularExpression, .caseInsensitive])
        }
        body = body.replacingOccurrences(of: "(?s)<!--.*?-->", with: " ", options: .regularExpression)
        body = body.replacingOccurrences(of: "<(br|p|div|li|h[1-6]|tr)\\b[^>]*>", with: "\n",
                                         options: [.regularExpression, .caseInsensitive])
        body = body.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        body = decode(body)
        body = body.replacingOccurrences(of: "[ \\t\\u{00A0}]+", with: " ", options: .regularExpression)
        body = body.replacingOccurrences(of: "\\s*\\n\\s*", with: "\n", options: .regularExpression)
        let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
        return Page(title: title, description: description, text: text)
    }

    nonisolated private static func decode(_ text: String) -> String {
        var result = text
        let entities: [String: String] = ["&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&apos;": "'",
                        "&nbsp;": " ", "&#x27;": "'", "&rsquo;": "’", "&lsquo;": "‘", "&laquo;": "«", "&raquo;": "»",
                        "&eacute;": "é", "&egrave;": "è", "&agrave;": "à", "&ccedil;": "ç", "&ecirc;": "ê"]
        for (entity, value) in entities { result = result.replacingOccurrences(of: entity, with: value) }
        // Entités numériques (&#233; &#xE9;)
        if let regex = try? NSRegularExpression(pattern: "&#(x?)([0-9a-fA-F]+);") {
            let matches = regex.matches(in: result, range: NSRange(result.startIndex..., in: result)).reversed()
            for match in matches {
                guard let whole = Range(match.range, in: result),
                      let hex = Range(match.range(at: 1), in: result),
                      let digits = Range(match.range(at: 2), in: result),
                      let code = UInt32(result[digits], radix: result[hex].isEmpty ? 10 : 16),
                      let scalar = Unicode.Scalar(code) else { continue }
                result.replaceSubrange(whole, with: String(Character(scalar)))
            }
        }
        return result
    }
}
