import AppKit
import WebKit

/// Extensions web (API WKWebExtension de WebKit, macOS 15.4+) : le même format que les extensions
/// Safari, Chrome et Firefox (manifest.json).
///
/// Sources possibles :
/// - un dossier d'extension décompressée, un .zip ou un .crx (Chrome) : copié dans
///   ~/Library/Application Support/Vela/Extensions ;
/// - l'extension Safari d'une app installée (Bitwarden, Dark Reader…) : chargée depuis l'app.
///
/// - une extension installée dans Arc, Dia ou Chrome, ou téléchargée depuis le Chrome Web Store.
///
/// Les extensions Chrome sont adaptées à WebKit (ExtensionSupport.patch) et gardent leur identifiant Chrome.
/// La messagerie native est reliée comme dans Chrome (NativeMessaging) : 1Password parle à son app.
@MainActor
final class ExtensionManager: NSObject, ObservableObject {
    static let shared = ExtensionManager()

    struct Installed: Codable, Identifiable {
        var id: String
        var name: String
        /// Dossier copié dans Vela, ou bundle .appex d'une app.
        var path: String
        var isAppExtension: Bool
        var enabled: Bool
        /// Identifiant Chrome (calculé depuis la clé du manifeste) : sert d'identifiant à l'extension
        /// et d'origine « chrome-extension://<id>/ » pour la messagerie native.
        var chromeID: String? = nil
    }

    /// Extension Safari trouvée dans une app installée.
    struct Available: Identifiable {
        var id: String { path }
        var name: String
        var appName: String
        var path: String
    }

    let controller = WKWebExtensionController(configuration: .default())
    weak var store: BrowserStore?

    @Published private(set) var installed: [Installed] = []
    @Published private(set) var contexts: [String: WKWebExtensionContext] = [:]
    @Published private(set) var errors: [String: String] = [:]
    /// Change quand une icône ou un badge d'extension change.
    @Published private(set) var actionsVersion = 0

    /// Vues des boutons d'extension, pour y accrocher les popups.
    var anchors: [String: NSView] = [:]
    /// Connexions ouvertes avec des programmes natifs (1Password…).
    private var nativeConnections: [ObjectIdentifier: NativeMessaging.Connection] = [:]
    private lazy var window = ExtensionWindow(manager: self)

    private let defaultsKey = "extensions.installed"
    private static var directory: URL {
        let dir = SessionStore.directory.appendingPathComponent("Extensions", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private override init() {
        super.init()
        controller.delegate = self
        if let data = UserDefaults.standard.data(forKey: defaultsKey),
           let saved = try? JSONDecoder().decode([Installed].self, from: data) {
            installed = saved
        }
        Task {
            for item in installed where item.enabled { await load(item) }
        }
    }

    // MARK: - Pages et onglets

    /// À relier à chaque configuration de page : scripts de contenu, API tabs…
    func attach(to configuration: WKWebViewConfiguration) {
        configuration.webExtensionController = controller
    }

    func windowOpened() { controller.didOpenWindow(window) }
    func tabOpened(_ tab: BrowserTab) { controller.didOpenTab(tab) }
    func tabClosed(_ tab: BrowserTab) { controller.didCloseTab(tab, windowIsClosing: false) }
    func tabActivated(_ tab: BrowserTab, previous: BrowserTab?) {
        controller.didActivateTab(tab, previousActiveTab: previous)
    }
    func tabChanged(_ tab: BrowserTab) {
        controller.didChangeTabProperties([.URL, .title, .loading], for: tab)
    }

    /// Entrées des extensions pour le clic droit (API contextMenus : 1Password, traducteurs…).
    func menuItems(for tab: BrowserTab) -> [NSMenuItem] {
        enabledContexts.flatMap { _, context in context.menuItems(for: tab) }
    }

    // MARK: - Boutons d'extension

    var enabledContexts: [(Installed, WKWebExtensionContext)] {
        installed.compactMap { item in
            guard item.enabled, let context = contexts[item.id] else { return nil }
            return (item, context)
        }
    }

    func icon(for id: String, tab: BrowserTab?) -> NSImage? {
        guard let context = contexts[id] else { return nil }
        let size = CGSize(width: 32, height: 32)
        return context.action(for: tab)?.icon(for: size) ?? context.webExtension.icon(for: size)
    }

    func badge(for id: String, tab: BrowserTab?) -> String {
        contexts[id]?.action(for: tab)?.badgeText ?? ""
    }

    /// Clic sur le bouton : popup de l'extension, ou son action.
    func performAction(_ id: String) {
        guard let context = contexts[id] else { return }
        context.performAction(for: store?.currentTab)
    }

    // MARK: - Installation

    /// Dossier, .zip ou .crx choisi par l'utilisateur (ou copié depuis un autre navigateur).
    func install(from source: URL) async {
        let id = UUID().uuidString
        let destination = Self.directory.appendingPathComponent(id, isDirectory: true)
        do {
            let crxID = try Self.unpack(source, to: destination)
            let root = Self.manifestRoot(in: destination) ?? destination
            // Manifeste (extensions reprises de Chrome, Arc…), sinon en-tête du .crx (Chrome Web Store).
            let chromeID = ExtensionSupport.chromeID(manifestAt: root) ?? crxID
            if let chromeID, let existing = installed.first(where: { item in item.chromeID == chromeID }) {
                try? FileManager.default.removeItem(at: destination)
                alert("« \(existing.name) » est déjà installée", detail: "Supprime-la d'abord pour la réinstaller.")
                return
            }
            // Adaptation à WebKit, sur la copie
            try ExtensionSupport.patch(root)
            let ext = try await WKWebExtension(resourceBaseURL: root)
            guard confirmPermissions(for: ext) else {
                try? FileManager.default.removeItem(at: destination)
                return
            }
            let item = Installed(id: id, name: ext.displayName ?? source.lastPathComponent,
                                 path: root.path, isAppExtension: false, enabled: true, chromeID: chromeID)
            installed.append(item)
            persist()
            await load(item, extensionObject: ext)
        } catch {
            try? FileManager.default.removeItem(at: destination)
            alert("Impossible d'installer l'extension", detail: error.localizedDescription)
        }
    }

    /// Extension trouvée dans Arc, Dia, Chrome…
    func install(_ foreign: ExtensionSupport.Foreign) async {
        await install(from: foreign.folder)
    }

    /// Lien ou identifiant du Chrome Web Store.
    func installFromWebStore(_ input: String) async {
        guard let id = ExtensionSupport.webStoreID(from: input) else {
            alert("Lien non reconnu", detail: "Colle le lien d'une extension du Chrome Web Store, ou son identifiant (32 lettres).")
            return
        }
        do {
            let file = try await ExtensionSupport.downloadFromWebStore(id: id)
            defer { try? FileManager.default.removeItem(at: file) }
            await install(from: file)
        } catch {
            alert("Téléchargement impossible", detail: error.localizedDescription)
        }
    }

    /// L'extension parle-t-elle à une app du Mac (1Password…) ?
    func usesNativeMessaging(_ id: String) -> Bool {
        contexts[id]?.webExtension.requestedPermissions.contains(.nativeMessaging) ?? false
    }

    /// Extension Safari d'une app installée.
    func install(_ available: Available) async {
        guard let bundle = Bundle(path: available.path) else { return }
        do {
            let ext = try await WKWebExtension(appExtensionBundle: bundle)
            guard confirmPermissions(for: ext) else { return }
            let item = Installed(id: UUID().uuidString, name: ext.displayName ?? available.name,
                                 path: available.path, isAppExtension: true, enabled: true)
            installed.append(item)
            persist()
            await load(item, extensionObject: ext)
        } catch {
            alert("Impossible de charger l'extension", detail: error.localizedDescription)
        }
    }

    func setEnabled(_ enabled: Bool, id: String) async {
        guard let i = installed.firstIndex(where: { item in item.id == id }) else { return }
        installed[i].enabled = enabled
        persist()
        if enabled {
            await load(installed[i])
        } else {
            unload(id)
        }
    }

    func remove(_ id: String) {
        guard let i = installed.firstIndex(where: { item in item.id == id }) else { return }
        let item = installed.remove(at: i)
        unload(id)
        persist()
        if !item.isAppExtension {
            let folder = Self.directory.appendingPathComponent(id, isDirectory: true)
            try? FileManager.default.removeItem(at: folder)
        }
    }

    /// Configuration à utiliser pour une page d'extension (webkit-extension://…), sinon nil.
    func configuration(forExtensionPage url: URL) -> WKWebViewConfiguration? {
        guard url.scheme == "webkit-extension" else { return nil }
        return controller.extensionContext(for: url)?.webViewConfiguration
    }

    func openOptions(_ id: String) {
        guard let context = contexts[id], let url = context.optionsPageURL else { return }
        openExtensionPage(url, context: context)
    }

    /// Extensions Safari livrées avec les apps de /Applications.
    static func availableAppExtensions() -> [Available] {
        let fm = FileManager.default
        var found: [Available] = []
        for folder in ["/Applications", fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path] {
            let apps = (try? fm.contentsOfDirectory(atPath: folder)) ?? []
            for app in apps where app.hasSuffix(".app") {
                let plugins = "\(folder)/\(app)/Contents/PlugIns"
                for appex in (try? fm.contentsOfDirectory(atPath: plugins)) ?? [] where appex.hasSuffix(".appex") {
                    let path = "\(plugins)/\(appex)"
                    guard let info = Bundle(path: path)?.infoDictionary,
                          let point = (info["NSExtension"] as? [String: Any])?["NSExtensionPointIdentifier"] as? String,
                          point == "com.apple.Safari.web-extension" else { continue }
                    let name = info["CFBundleDisplayName"] as? String ?? info["CFBundleName"] as? String
                        ?? (appex as NSString).deletingPathExtension
                    found.append(Available(name: name, appName: (app as NSString).deletingPathExtension, path: path))
                }
            }
        }
        return found.sorted { a, b in a.appName < b.appName }
    }

    // MARK: - Interne

    private func load(_ item: Installed, extensionObject: WKWebExtension? = nil) async {
        do {
            let ext: WKWebExtension
            if let extensionObject {
                ext = extensionObject
            } else if item.isAppExtension {
                guard let bundle = Bundle(path: item.path) else { throw CocoaError(.fileNoSuchFile) }
                ext = try await WKWebExtension(appExtensionBundle: bundle)
            } else {
                ext = try await WKWebExtension(resourceBaseURL: URL(fileURLWithPath: item.path, isDirectory: true))
            }
            let context = WKWebExtensionContext(for: ext)
            // Identifiant stable : l'extension retrouve ses données (réglages, connexion) à chaque lancement.
            // Extension Chrome : son identifiant Chrome, que les programmes natifs (1Password) vérifient.
            context.uniqueIdentifier = item.chromeID ?? item.id
            context.isInspectable = true
            // Autorisations acceptées à l'installation.
            for permission in ext.requestedPermissions {
                context.setPermissionStatus(.grantedExplicitly, for: permission)
            }
            for pattern in ext.allRequestedMatchPatterns {
                context.setPermissionStatus(.grantedExplicitly, for: pattern)
            }
            try controller.load(context)
            contexts[item.id] = context
            errors[item.id] = nil
            ExtensionLog.write("extension chargée : \(item.name) (\(context.uniqueIdentifier))")
            // Erreurs de démarrage (arrière-plan, scripts) quelques secondes plus tard
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
                let messages = context.errors.map(\.localizedDescription)
                ExtensionLog.write("erreurs de \(item.name) : " + (messages.isEmpty ? "aucune" : messages.joined(separator: " | ")))
            }
        } catch {
            errors[item.id] = error.localizedDescription
        }
    }

    private func unload(_ id: String) {
        if let context = contexts.removeValue(forKey: id) {
            try? controller.unload(context)
        }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(installed) {
            UserDefaults.standard.set(data, forKey: defaultsKey)
        }
    }

    private func confirmPermissions(for ext: WKWebExtension) -> Bool {
        var lines: [String] = []
        if !ext.allRequestedMatchPatterns.isEmpty {
            let all = ext.allRequestedMatchPatterns.contains { pattern in pattern.matchesAllHosts }
            lines.append(all ? "• Lire et modifier toutes les pages web"
                             : "• Lire et modifier : " + ext.allRequestedMatchPatterns.map(\.description).sorted().prefix(6)
                                .joined(separator: ", "))
        }
        let permissions = ext.requestedPermissions.map(\.rawValue).sorted()
        if !permissions.isEmpty {
            lines.append("• Autorisations : " + permissions.joined(separator: ", "))
        }
        return confirm("Ajouter « \(ext.displayName ?? "l'extension") » ?",
                       detail: (lines.isEmpty ? "Aucune autorisation particulière." : lines.joined(separator: "\n"))
                           + "\n\nN'installe que des extensions dont tu connais la provenance.",
                       action: "Ajouter")
    }

    /// Page de l'extension (options…) : elle doit utiliser la configuration de l'extension.
    private func openExtensionPage(_ url: URL, context: WKWebExtensionContext) {
        guard let store, let configuration = context.webViewConfiguration else { return }
        let webView = store.openPopup(configuration: configuration)
        webView.load(URLRequest(url: url))
    }

    /// Dossier, .zip ou .crx → dossier `destination`. Renvoie l'identifiant Chrome écrit dans l'en-tête du .crx.
    @discardableResult
    private static func unpack(_ source: URL, to destination: URL) throws -> String? {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        fm.fileExists(atPath: source.path, isDirectory: &isDirectory)
        if isDirectory.boolValue {
            try fm.copyItem(at: source, to: destination)
            return nil
        }
        var zip = source
        var crxID: String?
        if source.pathExtension.lowercased() == "crx" {
            // CRX3 : « Cr24 », version, taille de l'en-tête, en-tête, puis un .zip ordinaire.
            let data = try Data(contentsOf: source)
            guard data.count > 12, data.prefix(4) == Data("Cr24".utf8) else { throw CocoaError(.fileReadCorruptFile) }
            let headerSize = data.subdata(in: 8..<12).withUnsafeBytes { raw in raw.loadUnaligned(as: UInt32.self) }
            let start = 12 + Int(UInt32(littleEndian: headerSize))
            guard start < data.count else { throw CocoaError(.fileReadCorruptFile) }
            crxID = ExtensionSupport.chromeID(crxHeader: data.subdata(in: 12..<start))
            zip = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".zip")
            try data.subdata(in: start..<data.count).write(to: zip)
        }
        defer { if zip != source { try? fm.removeItem(at: zip) } }
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        unzip.arguments = ["-x", "-k", zip.path, destination.path]
        try unzip.run()
        unzip.waitUntilExit()
        guard unzip.terminationStatus == 0 else { throw CocoaError(.fileReadCorruptFile) }
        return crxID
    }

    /// Le manifest.json peut être dans un sous-dossier de l'archive.
    private static func manifestRoot(in folder: URL) -> URL? {
        let fm = FileManager.default
        if fm.fileExists(atPath: folder.appendingPathComponent("manifest.json").path) { return folder }
        let enumerator = fm.enumerator(at: folder, includingPropertiesForKeys: nil)
        while let url = enumerator?.nextObject() as? URL {
            if url.lastPathComponent == "manifest.json" { return url.deletingLastPathComponent() }
        }
        return nil
    }

    private func confirm(_ message: String, detail: String, action: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = detail
        alert.addButton(withTitle: action)
        alert.addButton(withTitle: "Annuler")
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func alert(_ message: String, detail: String) {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = detail
        alert.runModal()
    }
}

// MARK: - Délégué du contrôleur

extension ExtensionManager: WKWebExtensionControllerDelegate {
    func webExtensionController(_ controller: WKWebExtensionController,
                                openWindowsFor extensionContext: WKWebExtensionContext) -> [any WKWebExtensionWindow] {
        [window]
    }

    func webExtensionController(_ controller: WKWebExtensionController,
                                focusedWindowFor extensionContext: WKWebExtensionContext) -> (any WKWebExtensionWindow)? {
        window
    }

    func webExtensionController(_ controller: WKWebExtensionController,
                                openNewTabUsing configuration: WKWebExtension.TabConfiguration,
                                for extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping ((any WKWebExtensionTab)?, (any Error)?) -> Void) {
        guard let store else { return completionHandler(nil, nil) }
        if let url = configuration.url, url.scheme == "webkit-extension" {
            // Page de l'extension : configuration de l'extension obligatoire.
            guard let config = extensionContext.webViewConfiguration else { return completionHandler(nil, nil) }
            let webView = store.openPopup(configuration: config)
            webView.load(URLRequest(url: url))
            completionHandler(store.currentTab, nil)
            return
        }
        let tab = store.openTab(url: configuration.url, select: configuration.shouldBeActive)
        if configuration.shouldBePinned { store.togglePin(tab) }
        completionHandler(tab, nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController,
                                openNewWindowUsing configuration: WKWebExtension.WindowConfiguration,
                                for extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping ((any WKWebExtensionWindow)?, (any Error)?) -> Void) {
        // Une seule fenêtre dans Vela : les pages demandées s'ouvrent en onglets.
        for url in configuration.tabURLs { store?.openTab(url: url) }
        completionHandler(window, nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController,
                                openOptionsPageFor extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping ((any Error)?) -> Void) {
        if let url = extensionContext.optionsPageURL { openExtensionPage(url, context: extensionContext) }
        completionHandler(nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController,
                                promptForPermissions permissions: Set<WKWebExtension.Permission>,
                                in tab: (any WKWebExtensionTab)?,
                                for extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping (Set<WKWebExtension.Permission>, Date?) -> Void) {
        let name = extensionContext.webExtension.displayName ?? "L'extension"
        let ok = confirm("\(name) demande des autorisations",
                         detail: permissions.map(\.rawValue).sorted().joined(separator: ", "), action: "Autoriser")
        completionHandler(ok ? permissions : [], nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController,
                                promptForPermissionToAccess urls: Set<URL>,
                                in tab: (any WKWebExtensionTab)?,
                                for extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping (Set<URL>, Date?) -> Void) {
        let name = extensionContext.webExtension.displayName ?? "L'extension"
        let hosts = urls.compactMap(\.host).sorted().joined(separator: ", ")
        let ok = confirm("\(name) veut accéder à ces sites", detail: hosts, action: "Autoriser")
        completionHandler(ok ? urls : [], nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController,
                                promptForPermissionMatchPatterns matchPatterns: Set<WKWebExtension.MatchPattern>,
                                in tab: (any WKWebExtensionTab)?,
                                for extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping (Set<WKWebExtension.MatchPattern>, Date?) -> Void) {
        let name = extensionContext.webExtension.displayName ?? "L'extension"
        let list = matchPatterns.map(\.description).sorted().joined(separator: ", ")
        let ok = confirm("\(name) veut accéder à ces sites", detail: list, action: "Autoriser")
        completionHandler(ok ? matchPatterns : [], nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController,
                                didUpdate action: WKWebExtension.Action,
                                forExtensionContext context: WKWebExtensionContext) {
        actionsVersion += 1
    }

    /// Popup de l'extension, accroché à son bouton.
    func webExtensionController(_ controller: WKWebExtensionController,
                                presentActionPopup action: WKWebExtension.Action,
                                for context: WKWebExtensionContext,
                                completionHandler: @escaping ((any Error)?) -> Void) {
        guard let popover = action.popupPopover else { return completionHandler(nil) }
        // Les boutons sont rangés par identifiant d'installation ; le contexte peut porter l'identifiant Chrome.
        let itemID = installed.first { item in (item.chromeID ?? item.id) == context.uniqueIdentifier }?.id
        popover.behavior = .transient
        if let id = itemID, let anchor = anchors[id], anchor.window != nil {
            popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
        } else if let content = NSApp.keyWindow?.contentView ?? NSApp.mainWindow?.contentView {
            // Bouton caché (barre repliée) : en haut à droite de la fenêtre.
            let corner = NSRect(x: content.bounds.maxX - 60, y: content.isFlipped ? 40 : content.bounds.maxY - 40,
                                width: 1, height: 1)
            popover.show(relativeTo: corner, of: content, preferredEdge: .minY)
        }
        completionHandler(nil)
    }

    /// Origine vue par le programme natif, comme dans Chrome.
    private func origin(of context: WKWebExtensionContext) -> String {
        "chrome-extension://\(context.uniqueIdentifier)/"
    }

    private func nativeHostError(_ name: String?) -> NSError {
        NSError(domain: "Vela", code: 2, userInfo: [NSLocalizedDescriptionKey:
            "Aucun programme natif « \(name ?? "?") » n'autorise cette extension."])
    }

    /// chrome.runtime.sendNativeMessage : un message, une réponse.
    func webExtensionController(_ controller: WKWebExtensionController,
                                sendMessage message: Any,
                                toApplicationWithIdentifier applicationIdentifier: String?,
                                for extensionContext: WKWebExtensionContext,
                                replyHandler: @escaping (Any?, (any Error)?) -> Void) {
        let origin = origin(of: extensionContext)
        guard let name = applicationIdentifier, let host = NativeMessaging.host(named: name, origin: origin) else {
            ExtensionLog.write("sendNativeMessage refusé : aucun programme « \(applicationIdentifier ?? "?") » pour \(origin)")
            return replyHandler(nil, nativeHostError(applicationIdentifier))
        }
        let connection = NativeMessaging.Connection(host: host, origin: origin)
        let key = ObjectIdentifier(connection)
        var answered = false
        let finish = { [weak self] (reply: Any?, error: (any Error)?) in
            guard !answered else { return }
            answered = true
            replyHandler(reply, error)
            connection.close()
            self?.nativeConnections[key] = nil
        }
        connection.onMessage = { reply in finish(reply, nil) }
        connection.onExit = { _ in finish(nil, CocoaError(.fileReadUnknown)) }
        nativeConnections[key] = connection
        do {
            try connection.start()
            connection.send(message)
            DispatchQueue.main.asyncAfter(deadline: .now() + 30) { finish(nil, CocoaError(.userCancelled)) }
        } catch {
            finish(nil, error)
        }
    }

    /// chrome.runtime.connectNative : connexion durable (c'est ce qu'utilise 1Password).
    func webExtensionController(_ controller: WKWebExtensionController,
                                connectUsing port: WKWebExtension.MessagePort,
                                for extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping ((any Error)?) -> Void) {
        let origin = origin(of: extensionContext)
        guard let name = port.applicationIdentifier, let host = NativeMessaging.host(named: name, origin: origin) else {
            ExtensionLog.write("connectNative refusé : aucun programme « \(port.applicationIdentifier ?? "?") » pour \(origin)")
            return completionHandler(nativeHostError(port.applicationIdentifier))
        }
        let connection = NativeMessaging.Connection(host: host, origin: origin)
        let key = ObjectIdentifier(connection)
        connection.onMessage = { [weak port] message in port?.sendMessage(message, completionHandler: nil) }
        connection.onExit = { [weak self, weak port] _ in
            port?.disconnect()
            self?.nativeConnections[key] = nil
        }
        port.messageHandler = { message, _ in
            if let message { connection.send(message) }
        }
        port.disconnectHandler = { [weak self] _ in
            connection.close()
            self?.nativeConnections[key] = nil
        }
        nativeConnections[key] = connection
        do {
            try connection.start()
            completionHandler(nil)
        } catch {
            nativeConnections[key] = nil
            completionHandler(error)
        }
    }
}

// MARK: - La fenêtre de Vela, vue par les extensions

final class ExtensionWindow: NSObject, WKWebExtensionWindow {
    private weak var manager: ExtensionManager?

    init(manager: ExtensionManager) {
        self.manager = manager
    }

    @MainActor private var store: BrowserStore? { manager?.store }

    /// Tous les onglets de tous les espaces : une seule fenêtre pour les extensions.
    func tabs(for context: WKWebExtensionContext) -> [any WKWebExtensionTab] {
        store?.allTabs ?? []
    }

    func activeTab(for context: WKWebExtensionContext) -> (any WKWebExtensionTab)? {
        store?.currentTab
    }

    func windowType(for context: WKWebExtensionContext) -> WKWebExtension.WindowType { .normal }

    func windowState(for context: WKWebExtensionContext) -> WKWebExtension.WindowState {
        NSApp.mainWindow?.isZoomed == true ? .maximized : .normal
    }

    func isPrivate(for context: WKWebExtensionContext) -> Bool { false }

    func frame(for context: WKWebExtensionContext) -> CGRect {
        NSApp.mainWindow?.frame ?? .null
    }

    func screenFrame(for context: WKWebExtensionContext) -> CGRect {
        NSApp.mainWindow?.screen?.frame ?? NSScreen.main?.frame ?? .null
    }

    func focus(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        NSApp.activate()
        NSApp.mainWindow?.makeKeyAndOrderFront(nil)
        completionHandler(nil)
    }
}

// MARK: - Un onglet de Vela, vu par les extensions

extension BrowserTab: WKWebExtensionTab {
    func window(for context: WKWebExtensionContext) -> (any WKWebExtensionWindow)? {
        ExtensionManager.shared.windowForTabs
    }

    func indexInWindow(for context: WKWebExtensionContext) -> Int {
        store?.allTabs.firstIndex { other in other === self } ?? 0
    }

    func webView(for context: WKWebExtensionContext) -> WKWebView? { webView }
    func title(for context: WKWebExtensionContext) -> String? { displayTitle }
    func url(for context: WKWebExtensionContext) -> URL? { url }
    func isPinned(for context: WKWebExtensionContext) -> Bool { isPinned }
    func isSelected(for context: WKWebExtensionContext) -> Bool { store?.currentTab === self }
    func isLoadingComplete(for context: WKWebExtensionContext) -> Bool { !isLoading }

    func loadURL(_ url: URL, for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        load(url)
        completionHandler(nil)
    }

    func reload(fromOrigin: Bool, for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        if fromOrigin { webView?.reloadFromOrigin() } else { reload() }
        completionHandler(nil)
    }

    func goBack(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        goBack()
        completionHandler(nil)
    }

    func goForward(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        goForward()
        completionHandler(nil)
    }

    func activate(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        store?.select(self)
        completionHandler(nil)
    }

    func close(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        store?.close(self)
        completionHandler(nil)
    }
}

extension ExtensionManager {
    var windowForTabs: any WKWebExtensionWindow { window }
}
