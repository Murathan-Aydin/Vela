import AppKit
import WebKit

/// Fenêtre « Se connecter à site.com » d'une authentification HTTP, sur la fenêtre de la page.
@MainActor
enum HTTPAuthPrompt {
    /// Identifiants acceptés pendant ce lancement, par site et zone (« realm ») : les requêtes suivantes de la page
    /// (images, appels de l'appli) ne redemandent rien.
    private static var accepted: [String: URLCredential] = [:]
    /// Fenêtre déjà ouverte pour ce site : les demandes simultanées attendent la même réponse (une seule fenêtre).
    private static var pending: [String: Task<URLCredential?, Never>] = [:]
    /// « Annuler » : pas de nouvelle fenêtre pour ce site pendant 30 s (la page relance souvent ses requêtes).
    private static var declined: [String: Date] = [:]

    private static func key(_ space: URLProtectionSpace, isPrivate: Bool) -> String {
        "\(isPrivate ? "privé|" : "")\(space.protocol ?? "")://\(space.host):\(space.port)|\(space.realm ?? "")"
    }

    /// Identifiant pour cette demande : celui déjà accepté pour le site, sinon la fenêtre de connexion.
    static func credential(for challenge: URLAuthenticationChallenge, in webView: WKWebView,
                           tab: BrowserTab) async -> URLCredential? {
        let key = key(challenge.protectionSpace, isPrivate: tab.isPrivate)
        if challenge.previousFailureCount == 0, let known = accepted[key] { return known }
        // Refusé par le serveur : on oublie et on redemande.
        if challenge.previousFailureCount > 0 { accepted[key] = nil }
        if let running = pending[key] { return await running.value }
        if let date = declined[key], Date().timeIntervalSince(date) < 30 { return nil }
        let task = Task { await ask(challenge: challenge, in: webView, tab: tab) }
        pending[key] = task
        let result = await task.value
        pending[key] = nil
        accepted[key] = result
        declined[key] = result == nil ? Date() : nil
        return result
    }

    private static func ask(challenge: URLAuthenticationChallenge, in webView: WKWebView, tab: BrowserTab) async -> URLCredential? {
        let space = challenge.protectionSpace
        let alert = NSAlert()
        alert.messageText = "Se connecter à \(space.host)"
        var details = [space.receivesCredentialSecurely ? "La connexion à ce site est chiffrée."
                       : "Attention : ce site envoie l'identifiant sans chiffrement."]
        if let realm = space.realm, !realm.isEmpty { details.append("« \(realm) »") }
        if challenge.previousFailureCount > 0 { details.insert("Identifiant ou mot de passe refusé, réessaie.", at: 0) }
        alert.informativeText = details.joined(separator: "\n")

        let user = NSTextField(frame: NSRect(x: 0, y: 58, width: 280, height: 24))
        user.placeholderString = "Nom d'utilisateur (si le site en demande un)"
        user.stringValue = challenge.proposedCredential?.user ?? ""
        let password = NSSecureTextField(frame: NSRect(x: 0, y: 28, width: 280, height: 24))
        password.placeholderString = "Mot de passe"
        let remember = NSButton(checkboxWithTitle: "Mémoriser dans le trousseau", target: nil, action: nil)
        remember.frame = NSRect(x: 0, y: 0, width: 280, height: 20)
        remember.isHidden = tab.isPrivate
        let fields = NSView(frame: NSRect(x: 0, y: 0, width: 280, height: 84))
        fields.addSubview(user)
        fields.addSubview(password)
        fields.addSubview(remember)
        alert.accessoryView = fields

        alert.addButton(withTitle: "Se connecter")
        alert.addButton(withTitle: "Annuler")
        // 1Password : un identifiant enregistré pour ce site (liste gardée sur le Mac, sans Touch ID ici).
        let siteURL = URL(string: "https://\(space.host)")
        var match: OnePassword.Item?
        if OnePassword.isEnabled, OnePassword.executable != nil,
           let items = try? await OnePassword.shared.items(for: siteURL, preferring: tab.store?.onePasswordPreference) {
            match = items.first
        }
        if let match { alert.addButton(withTitle: "1Password : \(match.username.isEmpty ? match.title : match.username)") }
        alert.window.initialFirstResponder = password

        let response: NSApplication.ModalResponse
        if let window = webView.window {
            response = await withCheckedContinuation { continuation in
                alert.beginSheetModal(for: window) { response in continuation.resume(returning: response) }
            }
        } else {
            response = alert.runModal()
        }
        let persistence: URLCredential.Persistence = remember.state == .on && !tab.isPrivate ? .permanent : .forSession
        switch response {
        case .alertFirstButtonReturn:
            // Certains sites ne vérifient que le mot de passe : le nom d'utilisateur peut rester vide.
            guard !user.stringValue.isEmpty || !password.stringValue.isEmpty else { return nil }
            return URLCredential(user: user.stringValue, password: password.stringValue, persistence: persistence)
        case .alertThirdButtonReturn:
            // Touch ID demandé par 1Password au moment de remplir.
            guard let match, let credentials = try? await OnePassword.shared.credentials(for: match),
                  let secret = credentials.password else { return nil }
            let name = credentials.username ?? ""
            OnePassword.shared.remember(match, tab: tab.id, url: siteURL)
            return URLCredential(user: name, password: secret, persistence: .forSession)
        default:
            return nil
        }
    }
}
