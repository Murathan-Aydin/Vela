import Foundation
import WebKit

/// Bloqueur de pubs et de pisteurs, avec le filtrage natif de WebKit (comme les bloqueurs de Safari).
/// WebKit compile la liste une fois, puis filtre les requêtes lui-même, sans JavaScript ni extension :
/// les pages chargent moins de scripts, donc moins de calcul et de batterie.
///
/// - Liste : domaines publicitaires et pisteurs de Peter Lowe (pgl.yoyo.org), environ 3 500 domaines,
///   téléchargée puis rafraîchie chaque semaine ; une courte liste intégrée sert en attendant.
/// - Seules les requêtes vers un AUTRE site sont bloquées (« third-party ») : aller sur doubleclick.net
///   lui-même reste possible.
/// - Sites autorisés : bouclier dans la barre d'adresse, ou Réglages > Bloqueur.
@MainActor
final class ContentBlocker: ObservableObject {
    static let shared = ContentBlocker()

    @Published var enabled: Bool {
        didSet {
            defaults.set(enabled, forKey: Key.enabled)
            applyToAll()
        }
    }
    @Published private(set) var allowedSites: [String]
    @Published private(set) var domainCount = 0
    @Published private(set) var listDate: Date?
    @Published private(set) var updating = false

    private var ruleList: WKContentRuleList?
    /// Contrôleurs des pages ouvertes, pour leur passer la nouvelle liste quand elle change.
    private let controllers = NSHashTable<WKUserContentController>.weakObjects()
    private let defaults = UserDefaults.standard

    private enum Key {
        static let enabled = "blocker.enabled"
        static let allowed = "blocker.allowed"
        static let compiledHash = "blocker.compiledHash"
    }

    private static let identifier = "nav-blocker"
    private static let listURL = URL(string:
        "https://pgl.yoyo.org/adservers/serverlist.php?hostformat=nohtml&showintro=0&mimetype=plaintext")!
    private static let refreshAfter: TimeInterval = 7 * 24 * 3600
    private static var listFile: URL { SessionStore.directory.appendingPathComponent("blocklist.txt") }

    /// En attendant le premier téléchargement.
    private static let builtin = [
        "doubleclick.net", "googlesyndication.com", "googleadservices.com", "google-analytics.com",
        "adservice.google.com", "scorecardresearch.com", "taboola.com", "outbrain.com", "criteo.com",
        "criteo.net", "adnxs.com", "amazon-adsystem.com", "moatads.com", "pubmatic.com",
        "rubiconproject.com", "casalemedia.com", "openx.net", "quantserve.com", "hotjar.com",
        "adsrvr.org", "smartadserver.com", "teads.tv", "3lift.com", "sharethrough.com", "yieldmo.com"
    ]

    private init() {
        defaults.register(defaults: [Key.enabled: true])
        enabled = defaults.bool(forKey: Key.enabled)
        allowedSites = defaults.stringArray(forKey: Key.allowed) ?? []
        Task { await start() }
    }

    // MARK: - Pages

    /// Appelé pour chaque nouvelle page : elle reçoit la liste actuelle, et les suivantes.
    func install(in controller: WKUserContentController) {
        controllers.add(controller)
        apply(to: controller)
    }

    func isAllowed(_ url: URL?) -> Bool {
        guard let key = FaviconStore.key(for: url) else { return false }
        return allowedSites.contains(key)
    }

    /// Désactive (ou réactive) le bloqueur sur ce site. Recompile la liste : compte une seconde.
    func toggleSite(_ url: URL?) async {
        guard let key = FaviconStore.key(for: url) else { return }
        if let i = allowedSites.firstIndex(of: key) {
            allowedSites.remove(at: i)
        } else {
            allowedSites.append(key)
            allowedSites.sort()
        }
        defaults.set(allowedSites, forKey: Key.allowed)
        await compile()
    }

    func removeAllowed(_ site: String) async {
        allowedSites.removeAll { s in s == site }
        defaults.set(allowedSites, forKey: Key.allowed)
        await compile()
    }

    /// Télécharge la dernière version de la liste.
    func refresh() async {
        guard !updating else { return }
        updating = true
        defer { updating = false }
        guard let (data, response) = try? await URLSession.shared.data(from: Self.listURL),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let text = String(data: data, encoding: .utf8),
              Self.parse(text).count > 100 else { return }
        try? data.write(to: Self.listFile, options: .atomic)
        await compile()
    }

    // MARK: - Interne

    private func start() async {
        await compile()
        let modified = (try? Self.listFile.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        if modified == nil || Date().timeIntervalSince(modified!) > Self.refreshAfter {
            await refresh()
        }
    }

    private func domains() -> [String] {
        if let text = try? String(contentsOf: Self.listFile, encoding: .utf8) {
            let parsed = Self.parse(text)
            if !parsed.isEmpty { return parsed }
        }
        return Self.builtin
    }

    /// Une ligne = un domaine ; on ignore les commentaires et tout ce qui n'est pas un nom de domaine.
    private static func parse(_ text: String) -> [String] {
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789.-")
        return text.split(whereSeparator: \.isNewline).compactMap { line in
            let domain = line.trimmingCharacters(in: .whitespaces).lowercased()
            guard !domain.isEmpty, !domain.hasPrefix("#"), domain.contains("."),
                  domain.allSatisfy(allowed.contains) else { return nil }
            return domain
        }
    }

    private func compile() async {
        let blocked = domains()
        let modified = (try? Self.listFile.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        var rules: [[String: Any]] = blocked.map { domain in
            [
                "trigger": [
                    // Le domaine et ses sous-domaines, sur n'importe quel protocole.
                    "url-filter": "^[^:]+://+([^:/]+\\.)?" + domain.replacingOccurrences(of: ".", with: "\\.") + "[:/]",
                    "load-type": ["third-party"]
                ],
                "action": ["type": "block"]
            ]
        }
        if !allowedSites.isEmpty {
            // Sur les sites autorisés, on annule les règles précédentes.
            rules.append([
                "trigger": ["url-filter": ".*", "if-domain": allowedSites.map { site in "*" + site }],
                "action": ["type": "ignore-previous-rules"]
            ])
        }
        guard let data = try? JSONSerialization.data(withJSONObject: rules),
              let json = String(data: data, encoding: .utf8) else { return }

        // Déjà compilée lors d'un lancement précédent ? WebKit la garde sur disque : pas besoin de recompiler.
        let fingerprint = "\(blocked.count)-\(allowedSites.joined(separator: ","))-\(modified?.timeIntervalSince1970 ?? 0)"
        if ruleList == nil, defaults.string(forKey: Key.compiledHash) == fingerprint,
           let cached = await Self.lookUp() {
            ruleList = cached
        } else if let compiled = await Self.compile(json) {
            ruleList = compiled
            defaults.set(fingerprint, forKey: Key.compiledHash)
        }
        domainCount = blocked.count
        listDate = modified
        applyToAll()
    }

    private static func lookUp() async -> WKContentRuleList? {
        await withCheckedContinuation { continuation in
            WKContentRuleListStore.default().lookUpContentRuleList(forIdentifier: identifier) { list, _ in
                continuation.resume(returning: list)
            }
        }
    }

    private static func compile(_ json: String) async -> WKContentRuleList? {
        await withCheckedContinuation { continuation in
            WKContentRuleListStore.default().compileContentRuleList(forIdentifier: identifier,
                                                                   encodedContentRuleList: json) { list, error in
                if let error { NSLog("Vela – bloqueur : %@", error.localizedDescription) }
                continuation.resume(returning: list)
            }
        }
    }

    private func applyToAll() {
        for controller in controllers.allObjects { apply(to: controller) }
    }

    private func apply(to controller: WKUserContentController) {
        controller.removeAllContentRuleLists()
        if enabled, let ruleList { controller.add(ruleList) }
    }
}
