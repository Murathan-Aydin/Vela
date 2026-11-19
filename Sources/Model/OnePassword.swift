import AppKit
import Foundation

/// 1Password par sa ligne de commande officielle (`op`), reliée à l'app 1Password (Touch ID).
/// L'extension de navigateur de 1Password exige un navigateur signé « Developer ID » ;
/// la ligne de commande, elle, est faite pour les programmes du Mac.
///
/// À activer une fois : 1Password > Réglages > Développeur > « Intégrer à la CLI 1Password ».
///
/// Vela ne lit que la liste des identifiants (titre, nom d'utilisateur, adresses), gardée en mémoire.
/// Le mot de passe n'est demandé qu'au moment de remplir, puis passe directement dans la page.
@MainActor
final class OnePassword: ObservableObject {
    static let shared = OnePassword()

    /// Réglages > Général > 1Password. Désactivé pour une nouvelle installation ; activé d'office pour qui s'en
    /// servait déjà (un identifiant déjà utilisé sur un site).
    static let enabledKey = "onepassword.enabled"

    static var isEnabled: Bool {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: enabledKey) == nil {
            let alreadyUsed = defaults.dictionaryRepresentation().keys.contains { key in
                key.hasPrefix("onepassword.lastUsed.")
            }
            defaults.set(alreadyUsed, forKey: enabledKey)
        }
        return defaults.bool(forKey: enabledKey)
    }

    struct Account: Identifiable, Hashable, Codable {
        var id: String          // account_uuid
        var url: String
        var email: String
    }

    struct Item: Identifiable, Hashable, Codable {
        var id: String
        var title: String
        var username: String
        var urls: [String]
        var vault: String
        var account: Account
        var updated: String = ""
    }

    struct Credentials {
        var username: String?
        var password: String?
        var totp: String?
    }

    enum Failure: LocalizedError {
        case notInstalled
        case command(String)

        var errorDescription: String? {
            switch self {
            case .notInstalled:
                return "La ligne de commande 1Password n'est pas installée (brew install 1password-cli)."
            case .command(let message):
                return message
            }
        }
    }

    /// Dernier identifiant choisi par onglet : sur la page suivante d'une connexion (e-mail puis mot de passe),
    /// ⇧⌘L remplit directement.
    struct Recent {
        var item: Item
        var site: String
        var date: Date
    }
    private(set) var recent: [UUID: Recent] = [:]

    private var cache: [String: (items: [Item], date: Date)] = [:]
    private var accountsCache: [Account]?

    static var executable: String? {
        ["/opt/homebrew/bin/op", "/usr/local/bin/op", "/usr/bin/op"]
            .first { path in FileManager.default.isExecutableFile(atPath: path) }
    }

    // MARK: - Lecture

    func accounts() async throws -> [Account] {
        if let accountsCache { return accountsCache }
        let output = try await Self.run(["account", "list", "--format", "json"])
        let list = (try? JSONSerialization.jsonObject(with: output)) as? [[String: Any]] ?? []
        let accounts = list.compactMap { entry -> Account? in
            guard let id = entry["account_uuid"] as? String else { return nil }
            return Account(id: id, url: entry["url"] as? String ?? "", email: entry["email"] as? String ?? "")
        }
        accountsCache = accounts
        return accounts
    }

    // MARK: - Liste gardée sur le Mac

    /// Liste des identifiants (titre, nom d'utilisateur, adresses, jamais de mot de passe) gardée entre deux
    /// lancements : les suggestions s'affichent sans demander Touch ID. 1Password n'est appelé (et Touch ID
    /// demandé) qu'au moment de remplir, puis la liste est mise à jour.
    private struct Index: Codable {
        var items: [Item]
        var date: Date
    }

    nonisolated private static var indexURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Vela/1password-index.json")
    }

    /// Autorisé par Touch ID depuis le lancement : la liste peut être relue sans nouvelle demande.
    private var authorizedThisSession = false

    private func savedIndex() -> [Item]? {
        guard let data = try? Data(contentsOf: Self.indexURL),
              let index = try? JSONDecoder().decode(Index.self, from: data),
              Date().timeIntervalSince(index.date) < 30 * 86_400 else { return nil }
        return index.items
    }

    private func saveIndex(_ items: [Item]) {
        let url = Self.indexURL
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(Index(items: items, date: Date())) else { return }
        try? data.write(to: url, options: [.atomic])
        // Lisible par toi seul.
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// 1Password désactivé dans les Réglages : la liste gardée est effacée.
    func forget() {
        try? FileManager.default.removeItem(at: Self.indexURL)
        cache = [:]
        accountsCache = nil
        authorizedThisSession = false
        recent = [:]
    }

    /// Identifiants (catégorie « Login ») de tous les comptes. Gardés 5 minutes en mémoire.
    /// Avant la première autorisation du lancement : la liste gardée sur le Mac, sans Touch ID.
    func allItems(refresh: Bool = false) async throws -> [Item] {
        if !refresh, !authorizedThisSession, cache.isEmpty, let saved = savedIndex() { return saved }
        let items = try await fetchAllItems(refresh: refresh)
        authorizedThisSession = true
        saveIndex(items)
        return items
    }

    private func fetchAllItems(refresh: Bool) async throws -> [Item] {
        var result: [Item] = []
        for account in try await accounts() {
            if !refresh, let cached = cache[account.id], Date().timeIntervalSince(cached.date) < 60 {
                result += cached.items
                continue
            }
            let output = try await Self.run(["item", "list", "--categories", "Login", "--format", "json",
                                             "--account", account.id])
            let list = (try? JSONSerialization.jsonObject(with: output)) as? [[String: Any]] ?? []
            let items = list.compactMap { entry -> Item? in
                guard let id = entry["id"] as? String else { return nil }
                let urls = (entry["urls"] as? [[String: Any]] ?? []).compactMap { url in url["href"] as? String }
                return Item(id: id,
                            title: entry["title"] as? String ?? "",
                            username: entry["additional_information"] as? String ?? "",
                            urls: urls,
                            vault: (entry["vault"] as? [String: Any])?["name"] as? String ?? "",
                            account: account,
                            updated: entry["updated_at"] as? String ?? "")
            }
            cache[account.id] = (items, Date())
            result += items
        }
        return result
    }

    /// Identifiants enregistrés pour ce site : par leur adresse, ou à défaut par leur titre
    /// (« Google oid » pour google.com). `preferring` : mot-clé du compte à mettre en premier (ex. « oid »).
    func items(for url: URL?, preferring keyword: String?) async throws -> [Item] {
        Self.matching(try await allItems(), url: url, preferring: keyword)
    }

    nonisolated static func matching(_ items: [Item], url: URL?, preferring keyword: String?) -> [Item] {
        guard let site = site(of: url) else { return [] }
        let name = site.split(separator: ".").first.map(String.init) ?? site
        let byURL = items.filter { item in item.urls.contains { href in Self.site(of: URL(string: href)) == site } }
        let byTitle = name.count >= 4
            ? items.filter { item in item.urls.isEmpty && item.title.lowercased().contains(name) }
            : []
        var result = sorted(byURL + byTitle.filter { item in !byURL.contains(item) }, preferring: keyword)
        // Le dernier identifiant utilisé sur ce site passe en premier.
        if let last = UserDefaults.standard.string(forKey: lastUsedKey(site)),
           let index = result.firstIndex(where: { item in item.id == last }) {
            result.insert(result.remove(at: index), at: 0)
        }
        return result
    }

    /// Seul l'identifiant de l'élément est retenu (jamais de secret).
    nonisolated private static func lastUsedKey(_ site: String) -> String { "onepassword.lastUsed.\(site)" }

    /// « my.1password.com » → « Perso », « oidconsultants.1password.com » → « oidconsultants ».
    nonisolated static func accountLabel(_ account: Account) -> String {
        let host = account.url.replacingOccurrences(of: "https://", with: "")
        guard let first = host.split(separator: ".").first.map(String.init) else { return host }
        return first == "my" ? "Perso" : first
    }

    /// Copie dans le presse-papiers. Secret : marqué comme tel (les gestionnaires de presse-papiers l'ignorent)
    /// et effacé au bout de 90 secondes s'il est toujours là, comme dans 1Password.
    static func copy(_ text: String, secret: Bool) {
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(text, forType: .string)
        guard secret else { return }
        board.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        let count = board.changeCount
        DispatchQueue.main.asyncAfter(deadline: .now() + 90) {
            if board.changeCount == count { board.clearContents() }
        }
    }

    nonisolated static func sorted(_ items: [Item], preferring keyword: String?) -> [Item] {
        guard let keyword = keyword?.lowercased(), !keyword.isEmpty else { return items }
        let preferred = { (item: Item) in
            item.account.url.lowercased().contains(keyword) || item.account.email.lowercased().contains(keyword)
        }
        return items.filter(preferred) + items.filter { item in !preferred(item) }
    }

    /// Identifiant, mot de passe et code à usage unique d'un élément (l'app 1Password demande Touch ID).
    func credentials(for item: Item) async throws -> Credentials {
        let output = try await Self.run(["item", "get", item.id, "--account", item.account.id,
                                         "--reveal", "--format", "json"])
        guard let json = (try? JSONSerialization.jsonObject(with: output)) as? [String: Any] else {
            throw Failure.command("Réponse de 1Password illisible.")
        }
        var credentials = Credentials()
        // Touch ID vient d'être accepté : on en profite pour remettre la liste à jour, sans nouvelle demande.
        if !authorizedThisSession {
            authorizedThisSession = true
            Task { [weak self] in _ = try? await self?.allItems(refresh: true) }
        }
        for field in json["fields"] as? [[String: Any]] ?? [] {
            let purpose = field["purpose"] as? String
            let type = field["type"] as? String
            let value = field["value"] as? String
            if purpose == "USERNAME", credentials.username == nil { credentials.username = value }
            if purpose == "PASSWORD", credentials.password == nil { credentials.password = value }
            if type == "OTP", credentials.totp == nil { credentials.totp = field["totp"] as? String }
        }
        return credentials
    }

    func remember(_ item: Item, tab: UUID, url: URL?) {
        guard let site = Self.site(of: url) else { return }
        recent[tab] = Recent(item: item, site: site, date: Date())
        UserDefaults.standard.set(item.id, forKey: Self.lastUsedKey(site))
    }

    /// Identifiant choisi il y a moins de 5 minutes sur ce site, dans cet onglet.
    func recentItem(tab: UUID, url: URL?) -> Item? {
        guard let entry = recent[tab], entry.site == Self.site(of: url),
              Date().timeIntervalSince(entry.date) < 300 else { return nil }
        return entry.item
    }

    func clearCache() {
        cache.removeAll()
        accountsCache = nil
    }

    // MARK: - Utilitaires

    /// « accounts.google.com » → « google.com » (les deux derniers niveaux ; trois pour .co.uk, .com.au…).
    nonisolated static func site(of url: URL?) -> String? {
        guard var host = url?.host?.lowercased(), !host.isEmpty else { return nil }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        let parts = host.split(separator: ".")
        guard parts.count > 2 else { return host }
        let secondLevel = ["co", "com", "org", "net", "gouv", "ac", "gov", "edu"]
        let keep = secondLevel.contains(String(parts[parts.count - 2])) && parts.last!.count == 2 ? 3 : 2
        return parts.suffix(keep).joined(separator: ".")
    }

    /// Lancé depuis une app, `op` ne peut pas lire les réglages de 1Password (dossier protégé par macOS) :
    /// il croirait l'intégration désactivée. Cette variable officielle de `op` la force.
    nonisolated private static var environment: [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["OP_BIOMETRIC_UNLOCK_ENABLED"] = "true"
        return env
    }

    /// Lance `op` (hors du fil principal) et renvoie sa sortie.
    private static func run(_ arguments: [String]) async throws -> Data {
        guard let executable else { throw Failure.notInstalled }
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executable)
                process.arguments = arguments
                process.environment = Self.environment
                let output = Pipe()
                let errors = Pipe()
                process.standardOutput = output
                process.standardError = errors
                do {
                    try process.run()
                } catch {
                    continuation.resume(throwing: error)
                    return
                }
                let data = output.fileHandleForReading.readDataToEndOfFile()
                let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                process.waitUntilExit()
                if process.terminationStatus == 0 {
                    continuation.resume(returning: data)
                } else {
                    Self.writeDiagnostic(executable: executable, arguments: arguments)
                    continuation.resume(throwing: Failure.command(Self.explain(message)))
                }
            }
        }
    }

    /// Échec : relance la même commande avec --debug et garde le détail dans
    /// ~/Library/Application Support/Vela/op-debug.log (pas de mot de passe : seulement le dialogue avec l'app).
    nonisolated private static func writeDiagnostic(executable: String, arguments: [String]) {
        guard !arguments.contains("--reveal") else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments + ["--debug"]
        process.environment = environment
        let errors = Pipe()
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errors
        guard (try? process.run()) != nil else { return }
        let detail = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        let text = "=== \(Date()) op \(arguments.joined(separator: " ")) --debug\n\(detail)\n"
        let file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Vela/op-debug.log")
        if let handle = try? FileHandle(forWritingTo: file) {
            handle.seekToEndOfFile()
            handle.write(Data(text.utf8))
            try? handle.close()
        } else {
            try? Data(text.utf8).write(to: file)
        }
    }

    /// Message d'erreur de `op` → explication en français.
    nonisolated private static func explain(_ message: String) -> String {
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = text.lowercased()
        if lower.contains("no accounts configured") || lower.contains("connecting to desktop app")
            || lower.contains("app integration") || lower.contains("not currently signed in") {
            return "Active l'intégration : 1Password > Réglages > Développeur > « Intégrer à la CLI 1Password ». "
                + "Puis réessaie (\(text.prefix(160)))"
        }
        if lower.contains("authorization prompt dismissed") || lower.contains("cancel") {
            return "Autorisation refusée dans 1Password."
        }
        return text.isEmpty ? "La commande 1Password a échoué." : String(text.prefix(300))
    }
}
