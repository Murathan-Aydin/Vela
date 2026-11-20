import AppKit
import Combine
import WebKit
import SecurityInterface
import os

enum WebConfig {
    /// Ajouté au user-agent de WebKit : les sites (dont la connexion Google) nous voient comme Safari.
    /// La version doit être celle du Safari installé : Google refuse la connexion (« navigateur pas sécurisé »)
    /// si la version annoncée ne correspond pas au moteur WebKit du Mac. On la lit donc dans Safari.app,
    /// ce qui suit aussi les mises à jour de macOS.
    static let safariSuffix: String = {
        let safari = URL(fileURLWithPath: "/Applications/Safari.app")
        let full = Bundle(url: safari)?.infoDictionary?["CFBundleShortVersionString"] as? String ?? "27.2"
        // Safari n'annonce que « majeure.mineure » (27.2 pour 27.2.1).
        let version = full.split(separator: ".").prefix(2).joined(separator: ".")
        return "Version/\(version) Safari/605.1.15"
    }()

    /// Première ouverture de l'inspecteur : dans sa propre fenêtre. Ensuite, WebKit retient où on l'a mis
    /// (boutons en haut à gauche de l'inspecteur : fenêtre séparée, en bas, à gauche, à droite).
    private static let inspectorDetached: Void = {
        UserDefaults.standard.register(defaults: [
            "__WebInspectorPageGroupLevel1__.WebKit2InspectorStartsAttached": false
        ])
    }()

    /// `dataStore` : cookies et connexions, partagés (.default) ou propres à un espace.
    @MainActor
    static func make(dataStore: WKWebsiteDataStore = .default()) -> WKWebViewConfiguration {
        _ = inspectorDetached
        let config = WKWebViewConfiguration()
        config.websiteDataStore = dataStore   // conservés entre les lancements
        ContentBlocker.shared.install(in: config.userContentController)
        ExtensionManager.shared.attach(to: config)
        Autofill.install(in: config.userContentController)
        SelectionActions.install(in: config.userContentController)
        WebNotifications.install(in: config.userContentController)
        config.applicationNameForUserAgent = safariSuffix
        config.preferences.isElementFullscreenEnabled = true
        // Image dans l'image pour les vidéos (réglage interne de WebKit, activé dans Safari).
        if config.preferences.responds(to: Selector(("_setAllowsPictureInPictureMediaPlayback:"))) {
            config.preferences.setValue(true, forKey: "allowsPictureInPictureMediaPlayback")
        }
        // Mode développeur : ajoute « Inspecter l'élément » au clic droit (réglage interne de WebKit,
        // sans équivalent public ; sans risque pour une app perso).
        if config.preferences.responds(to: Selector(("_setDeveloperExtrasEnabled:"))) {
            config.preferences.setValue(true, forKey: "developerExtrasEnabled")
        }
        return config
    }
}

/// WKWebView avec nos entrées dans le menu du clic droit sur un lien.
final class VelaWebView: WKWebView {
    weak var owner: BrowserTab?

    // Glisser un onglet de la barre latérale sur la page : écran partagé (comme Arc).
    // Les autres glisser (texte, fichiers, liens) restent à la page.

    private func splitSide(_ sender: NSDraggingInfo) -> SplitSide {
        convert(sender.draggingLocation, from: nil).x < bounds.midX ? .left : .right
    }

    private func draggedTab(_ sender: NSDraggingInfo, dropping: Bool = false) -> BrowserTab? {
        owner?.store?.draggedTab(for: sender)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        Self.dragLog.notice("entrée : onglet=\(self.draggedTab(sender) != nil) source=\(String(describing: sender.draggingSource.map { type(of: $0) }), privacy: .public) masque=\(sender.draggingSourceOperationMask.rawValue)")
        guard let owner, let dragged = draggedTab(sender) else {
            return Self.superHandles(#selector(NSDraggingDestination.draggingEntered(_:))) ? super.draggingEntered(sender) : []
        }
        owner.store?.hoverSplitDrop(dragged, over: owner, side: splitSide(sender))
        return dragged === owner ? [] : Self.operation(for: sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard let owner, let dragged = draggedTab(sender) else {
            return Self.superHandles(#selector(NSDraggingDestination.draggingUpdated(_:))) ? super.draggingUpdated(sender) : []
        }
        owner.store?.hoverSplitDrop(dragged, over: owner, side: splitSide(sender))
        return dragged === owner ? [] : Self.operation(for: sender)
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        if let sender, draggedTab(sender) != nil {
            owner?.store?.endSplitDrop()
            return
        }
        if Self.superHandles(#selector(NSDraggingDestination.draggingExited(_:))) { super.draggingExited(sender) }
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        Self.dragLog.notice("préparation : onglet=\(self.draggedTab(sender, dropping: true) != nil)")
        if draggedTab(sender, dropping: true) != nil { return true }
        return Self.superHandles(#selector(NSDraggingDestination.prepareForDragOperation(_:)))
            ? super.prepareForDragOperation(sender) : true
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        Self.dragLog.notice("dépôt : onglet=\(self.draggedTab(sender, dropping: true) != nil)")
        guard let owner, let dragged = draggedTab(sender, dropping: true) else {
            return Self.superHandles(#selector(NSDraggingDestination.performDragOperation(_:)))
                ? super.performDragOperation(sender) : false
        }
        owner.store?.performSplitDrop(dragged, onto: owner, side: splitSide(sender))
        return true
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) {
        if let sender, draggedTab(sender, dropping: true) != nil { return }
        if Self.superHandles(#selector(NSDraggingDestination.concludeDragOperation(_:))) { super.concludeDragOperation(sender) }
    }

    /// Journal du glisser d'onglets : `log show --last 5m --predicate 'subsystem == "fr.madev.vela" AND category == "glisser"'`
    private static let dragLog = Logger(subsystem: "fr.madev.vela", category: "glisser")

    /// Opération proposée pour un onglet déposé : l'une de celles que la source autorise (le glisser de SwiftUI
    /// n'autorise pas forcément « déplacer » ; proposer une opération non autorisée fait annuler le dépôt).
    private static func operation(for sender: NSDraggingInfo) -> NSDragOperation {
        let allowed = sender.draggingSourceOperationMask
        for candidate: NSDragOperation in [.move, .copy, .generic, .link] where allowed.contains(candidate) {
            return candidate
        }
        return .copy
    }

    // WKWebView n'implémente pas toutes les méthodes (facultatives) de destination de glisser : les appeler sur
    // `super` sans vérifier lève « unrecognized selector » et fait planter Vela (draggingEnded à la fin d'un glisser).
    private static func superHandles(_ selector: Selector) -> Bool {
        WKWebView.instancesRespond(to: selector)
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        // Fin du glisser au-dessus de la page (déposé ou annulé) : on oublie l'onglet glissé.
        owner?.store?.endTabDrag()
        if Self.superHandles(#selector(NSDraggingDestination.draggingEnded(_:))) { super.draggingEnded(sender) }
    }

    /// Écran partagé : la page dans laquelle on clique devient l'onglet actif.
    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted, let owner { owner.store?.focusSplitPane(owner) }
        return accepted
    }

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        addPageItems(to: menu, at: convert(event.locationInWindow, from: nil))
        guard let owner, let link = owner.hoveredLink,
              let index = menu.items.firstIndex(where: { item in
                  item.identifier?.rawValue == "WKMenuItemIdentifierOpenLinkInNewWindow"
              }) else { return }
        // Dans Vela, « nouvelle fenêtre » ouvre en fait un onglet.
        menu.items[index].title = "Ouvrir le lien dans un nouvel onglet"
        let peek = MenuAction(title: "Ouvrir dans un aperçu") { [weak owner] in
            owner?.store?.openPeek(link)
        }
        menu.insertItem(peek.item, at: index + 1)
    }
}

/// Entrée de menu qui appelle une closure (NSMenuItem a besoin d'une cible Objective-C).
final class MenuAction: NSObject {
    let item: NSMenuItem
    private let handler: () -> Void

    init(title: String, handler: @escaping () -> Void) {
        self.handler = handler
        item = NSMenuItem(title: title, action: #selector(run), keyEquivalent: "")
        super.init()
        item.target = self
        item.representedObject = self   // le menu garde l'action en vie
    }

    @objc private func run() { handler() }
}

/// Un onglet. Sa WKWebView peut être libérée (« mise en veille ») : l'onglet garde son URL
/// et son titre, et la page est rechargée quand on y revient.
@MainActor
final class BrowserTab: NSObject, ObservableObject, Identifiable {
    let id: UUID
    @Published var title: String
    @Published var url: URL?
    @Published var isPinned: Bool
    @Published private(set) var webView: WKWebView?
    @Published private(set) var isLoading = false
    @Published private(set) var progress: Double = 0
    @Published private(set) var canGoBack = false
    @Published private(set) var canGoForward = false
    /// Texte sélectionné dans la page : la barre d'actions (Expliquer, Résumer…) apparaît au-dessus.
    @Published private(set) var selection: SelectionActions.Selection?
    /// Miniature de la page (aperçu au survol, comme Zen), prise quand on quitte l'onglet.
    @Published private(set) var thumbnail: NSImage?

    /// Lien sous la souris : affiché en bas de la page, comme dans Safari et Arc.
    @Published private(set) var hoveredLink: URL?
    /// Champ de connexion actif : la carte de suggestions 1Password s'affiche dessous.
    @Published private(set) var autofillField: Autofill.Field?
    private var autofillHide: DispatchWorkItem?

    var lastActive = Date()
    /// Historique ← → et position, gardés pendant la veille (et entre deux lancements).
    var savedState: Data?
    weak var store: BrowserStore?
    private var bag: [AnyCancellable] = []

    /// Adresses ouvertes dans Vela ; les autres (mailto:, zoommtg:…) partent vers l'app concernée.
    /// webkit-extension : pages des extensions (options, résultats…).
    private static let webSchemes: Set<String> = ["http", "https", "about", "blob", "data", "file", "javascript",
                                                  "webkit-extension"]

    init(id: UUID = UUID(), url: URL?, title: String = "", isPinned: Bool = false,
         state: Data? = nil, lastActive: Date? = nil) {
        self.id = id
        self.url = url
        self.title = title
        self.isPinned = isPinned
        self.savedState = state
        self.lastActive = lastActive ?? Date()
        super.init()
    }

    /// État à sauvegarder : celui de la page ouverte, ou celui gardé pendant la veille.
    var currentState: Data? {
        (webView?.interactionState as? Data) ?? savedState
    }

    var displayTitle: String {
        if !title.isEmpty { return title }
        return url?.host ?? "Nouvel onglet"
    }

    var isHibernated: Bool { webView == nil }

    // MARK: - Cycle de vie

    /// Crée la WKWebView si besoin (premier affichage ou réveil après la veille).
    // MARK: - Nouveautés (point rouge, comme Arc)

    /// Dernière notification du site (expéditeur, message), montrée au survol de l'onglet.
    struct News: Equatable {
        var title: String
        var body: String
        var date: Date
    }

    /// Point rouge sur l'icône : le site a reçu quelque chose (notification, compteur du titre qui monte) pendant
    /// qu'on regardait ailleurs. Il disparaît quand on ouvre l'onglet.
    @Published var hasNews = false
    @Published var lastNews: News?
    private var unreadCount: Int?

    /// Onglet à l'écran, Vela au premier plan : la nouveauté est vue tout de suite, pas de point.
    private var isWatched: Bool {
        NSApp.isActive && store?.currentTab === self && webView?.window?.isKeyWindow == true
    }

    func noteUnread(in title: String) {
        let count = Omnibox.unreadCount(inTitle: title)
        defer { unreadCount = count }
        guard let count, count > (unreadCount ?? 0), unreadCount != nil, !isWatched else { return }
        hasNews = true
    }

    func noteNotification(title: String, body: String) {
        lastNews = News(title: title, body: body, date: Date())
        if !isWatched { hasNews = true }
    }

    /// Le titre affiche un compteur de non-lus (messagerie) : à garder éveillé s'il est en favori ou épinglé.
    var tracksUnread: Bool { unreadCount != nil }

    func clearNews() {
        if hasNews { hasNews = false }
    }

    /// Cadenas « Sécurisé » : le certificat du site dans la fenêtre de macOS (émetteur, validité, chaîne).
    func showCertificate() {
        guard let webView, let window = webView.window else { return }
        guard let trust = webView.serverTrust else {
            let alert = NSAlert()
            alert.messageText = "Connexion non chiffrée"
            alert.informativeText = "Ce site n'utilise pas HTTPS : ce que tu y tapes (mots de passe compris) peut être lu "
                + "sur le réseau."
            alert.beginSheetModal(for: window)
            return
        }
        SFCertificateTrustPanel.shared().beginSheet(for: window, modalDelegate: nil, didEnd: nil, contextInfo: nil,
                                                     trust: trust,
                                                     message: "Certificat de \(url?.host ?? "ce site")")
    }

    /// Navigation privée (PrivateWindow) : session en mémoire seulement, rien d'enregistré.
    var privateDataStore: WKWebsiteDataStore?
    var isPrivate: Bool { privateDataStore != nil }

    @discardableResult
    func ensureWebView() -> WKWebView? {
        if let webView { return webView }
        guard let url else { return nil }
        let dataStore = privateDataStore ?? store?.dataStore(for: self) ?? .default()
        // Page d'une extension : elle doit s'ouvrir avec la configuration de son extension.
        let configuration = ExtensionManager.shared.configuration(forExtensionPage: url)
            ?? WebConfig.make(dataStore: dataStore)
        let wv = VelaWebView(frame: .zero, configuration: configuration)
        attach(wv)
        if let state = savedState {
            // Retrouve l'historique ← → et la page où on en était.
            savedState = nil
            wv.interactionState = state
            DispatchQueue.main.async {
                // État illisible (autre version de WebKit…) : on recharge simplement l'adresse.
                if wv.url == nil && !wv.isLoading { wv.load(URLRequest(url: url)) }
            }
        } else {
            wv.load(URLRequest(url: url))
        }
        return wv
    }

    func attach(_ wv: WKWebView) {
        (wv as? VelaWebView)?.owner = self
        wv.navigationDelegate = self
        wv.uiDelegate = self
        wv.allowsBackForwardNavigationGestures = true
        wv.allowsMagnification = true
        wv.isInspectable = true   // clic droit > Inspecter l'élément

        bag = [
            wv.publisher(for: \.title).receive(on: DispatchQueue.main).sink { [weak self] value in
                guard let self, let value, !value.isEmpty else { return }
                self.title = value
                self.noteUnread(in: value)
            },
            wv.publisher(for: \.url).receive(on: DispatchQueue.main).sink { [weak self] value in
                if let value { self?.url = value }
            },
            wv.publisher(for: \.isLoading).receive(on: DispatchQueue.main).sink { [weak self] value in
                self?.isLoading = value
            },
            wv.publisher(for: \.estimatedProgress).receive(on: DispatchQueue.main).sink { [weak self] value in
                self?.progress = value
            },
            wv.publisher(for: \.canGoBack).receive(on: DispatchQueue.main).sink { [weak self] value in
                self?.canGoBack = value
            },
            wv.publisher(for: \.canGoForward).receive(on: DispatchQueue.main).sink { [weak self] value in
                self?.canGoForward = value
            }
        ]
        webView = wv
    }

    /// Carte de réponse ouverte : les « sélection effacée » de la page sont ignorées jusqu'à sa fermeture.
    private var selectionPinned = false

    func pinSelection(_ pinned: Bool) {
        selectionPinned = pinned
    }

    /// Position exacte d'une sélection faite dans une page intégrée (voir SelectionActions).
    func placeSelection(rect: CGRect, end: CGRect) {
        guard selection != nil else { return }
        selection?.rect = rect
        selection?.end = end
    }

    func placeSelection(positionID: String?) {
        selection?.positionID = positionID
    }

    func updateSelection(_ new: SelectionActions.Selection?, force: Bool = false) {
        if selectionPinned && !force { return }
        if force { selectionPinned = false }
        // Même passage, page défilée : on garde l'identifiant (la carte ouverte reste ouverte et suit le texte).
        if let new, let current = selection, current.text == new.text {
            if current.rect != new.rect || current.end != new.end {
                selection?.rect = new.rect
                selection?.end = new.end
            }
            selection?.positionID = new.positionID
            return
        }
        if selection != new { selection = new }
    }

    /// Prend la miniature de la page pendant qu'elle est encore affichée (WebKit ne dessine pas une page hors écran).
    func captureThumbnail() {
        guard let wv = webView, wv.window != nil, wv.bounds.width > 0, url != nil else { return }
        let configuration = WKSnapshotConfiguration()
        configuration.snapshotWidth = 480
        wv.takeSnapshot(with: configuration) { [weak self] image, _ in
            if let image { self?.thumbnail = image }
        }
    }

    /// Libère la page : WebKit arrête le processus de l'onglet, donc plus de CPU ni de RAM.
    func hibernate() {
        guard let wv = webView else { return }
        savedState = wv.interactionState as? Data
        wv.stopLoading()
        wv.navigationDelegate = nil
        wv.uiDelegate = nil
        wv.removeFromSuperview()
        bag.removeAll()
        webView = nil
        isLoading = false
        progress = 0
        hoveredLink = nil
        autofillField = nil
        selection = nil
    }

    /// Met en veille, sauf si une vidéo ou de la musique joue, ou si la caméra ou le micro sont utilisés
    /// (visio Meet ou Teams laissée en arrière-plan).
    func hibernateIfIdle() async {
        guard let wv = webView else { return }
        let inCall = wv.cameraCaptureState != .none || wv.microphoneCaptureState != .none
        let state = await wv.requestMediaPlaybackState()
        guard state != .playing && !inCall else {
            lastActive = Date()
            return
        }
        guard store?.currentTab !== self, store?.splitTabs.map({ $0.left === self || $0.right === self }) != true else {
            return
        }
        hibernate()
    }

    // MARK: - Actions

    func load(_ newURL: URL) {
        url = newURL
        lastActive = Date()
        if let webView {
            webView.load(URLRequest(url: newURL))
        } else {
            ensureWebView()
        }
    }

    func reload() { webView?.reload() }
    func stop() { webView?.stopLoading() }
    func goBack() { webView?.goBack() }
    func goForward() { webView?.goForward() }

    func zoom(by delta: CGFloat) {
        guard let wv = webView else { return }
        wv.pageZoom = min(3, max(0.5, wv.pageZoom + delta))
    }

    func resetZoom() { webView?.pageZoom = 1 }

    // MARK: - Rechercher dans la page

    /// Recherche de WebKit, celle de Safari (`_findString:options:maxCount:`) : elle donne le nombre d'occurrences
    /// ET la position de celle qui est sélectionnée, sur le même ensemble (texte caché exclu, cadres compris).
    /// Le compte en JavaScript sur innerText pouvait différer de la navigation.
    private static let findSelector = NSSelectorFromString("_findString:options:maxCount:")
    private static var hasWebKitFind: Bool {
        WKWebView.instancesRespond(to: findSelector)
            && WKWebView.instancesRespond(to: NSSelectorFromString("_setFindDelegate:"))
    }
    private lazy var findDelegate = FindDelegate(tab: self)

    /// Résultat de WebKit : `index` à partir de 0 (nil : aucune occurrence).
    fileprivate func findResult(count: Int, index: Int?) {
        store?.setFindResult(count: count, index: index)
    }

    /// Sélectionne l'occurrence suivante (ou précédente) et fait défiler la page jusqu'à elle.
    /// Avec la recherche de WebKit, le nombre et la position arrivent ensuite par `findResult`.
    func find(_ text: String, backwards: Bool = false, completion: @escaping (Bool) -> Void) {
        guard let wv = webView, !text.isEmpty else { return completion(false) }
        if Self.hasWebKitFind {
            wv.perform(NSSelectorFromString("_setFindDelegate:"), with: findDelegate)
            // Insensible à la casse, recommence au début, indicateur jaune, position de l'occurrence.
            var options: UInt = (1 << 0) | (1 << 4) | (1 << 6) | (1 << 9)
            if backwards { options |= 1 << 3 }
            typealias Find = @convention(c) (AnyObject, Selector, NSString, UInt, UInt) -> Void
            let implementation = unsafeBitCast(wv.method(for: Self.findSelector), to: Find.self)
            implementation(wv, Self.findSelector, text as NSString, options, 1_000)
            return completion(true)
        }
        let config = WKFindConfiguration()
        config.backwards = backwards
        config.caseSensitive = false
        config.wraps = true
        wv.find(text, configuration: config) { result in completion(result.matchFound) }
    }

    /// Nombre d'occurrences dans le texte visible de la page (secours, si la recherche de WebKit n'est pas là).
    func countMatches(_ text: String) async -> Int {
        guard let wv = webView, !text.isEmpty else { return 0 }
        let script = """
        const t = (document.body ? document.body.innerText : '').toLowerCase();
        const s = q.toLowerCase();
        let n = 0, i = 0;
        while ((i = t.indexOf(s, i)) !== -1) { n++; i += s.length; }
        return n;
        """
        let result = try? await wv.callAsyncJavaScript(script, arguments: ["q": text], contentWorld: .defaultClient)
        return (result as? NSNumber)?.intValue ?? 0
    }

    // MARK: - Suggestions 1Password

    /// Appelé par le script de la page : champ de connexion actif (ou nil quand on en sort).
    /// La liste s'ouvre d'elle-même en entrant dans un nouveau champ.
    /// À la sortie, on attend un peu : le clic sur la liste doit avoir le temps d'agir.
    func autofillFocus(_ field: Autofill.Field?) {
        autofillHide?.cancel()
        if let field {
            let isNew = autofillField?.kind != field.kind || autofillField == nil
            if autofillField != field { autofillField = field }
            if isNew { setAutofillMenu(true) }
        } else {
            let hide = DispatchWorkItem { [weak self] in
                self?.autofillField = nil
                self?.setAutofillMenu(false)
            }
            autofillHide = hide
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: hide)
        }
    }

    /// Liste de suggestions ouverte (sous le champ actif).
    @Published private(set) var autofillMenuOpen = false
    /// Ligne choisie au clavier.
    @Published var autofillSelection = 0
    /// Dernière touche reçue (↓ ↑ Entrée Échap), avec un compteur pour la voir même répétée.
    @Published private(set) var autofillKeyEvent: (key: String, count: Int) = ("", 0)

    func setAutofillMenu(_ open: Bool) {
        if autofillMenuOpen != open { autofillMenuOpen = open }
        autofillSelection = 0
        Autofill.setMenuOpen(open, in: webView)
    }

    func autofillKey(_ key: String) {
        autofillKeyEvent = (key, autofillKeyEvent.count + 1)
    }

    func dismissAutofill() {
        autofillHide?.cancel()
        setAutofillMenu(false)
    }

    // MARK: - Captures

    /// Zone visible de la page.
    func captureVisible() async throws -> NSBitmapImageRep {
        guard let wv = webView else { throw CocoaError(.featureUnsupported) }
        let image: NSImage = try await withCheckedThrowingContinuation { continuation in
            wv.takeSnapshot(with: nil) { image, error in
                if let image { continuation.resume(returning: image) }
                else { continuation.resume(throwing: error ?? CocoaError(.featureUnsupported)) }
            }
        }
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            throw CocoaError(.featureUnsupported)
        }
        return NSBitmapImageRep(cgImage: cgImage)
    }

    /// Page entière, de tout en haut à tout en bas : WebKit en fait un PDF, converti en image.
    /// On fait d'abord défiler la page pour charger les images « paresseuses ».
    func captureFullPage() async throws -> NSBitmapImageRep {
        guard let wv = webView else { throw CocoaError(.featureUnsupported) }
        let scroll = """
        const start = window.scrollY;
        const step = Math.max(200, window.innerHeight * 0.9);
        for (let i = 0; i < 60 && window.innerHeight + window.scrollY < document.documentElement.scrollHeight - 2; i++) {
          window.scrollBy(0, step);
          await new Promise((r) => setTimeout(r, 120));
        }
        window.scrollTo(0, 0);
        await new Promise((r) => setTimeout(r, 350));
        return start;
        """
        let start = (try? await wv.callAsyncJavaScript(scroll, arguments: [:], contentWorld: .defaultClient)) as? Double
        let data: Data = try await withCheckedThrowingContinuation { continuation in
            wv.createPDF(configuration: WKPDFConfiguration()) { result in
                continuation.resume(with: result)
            }
        }
        if let start {
            _ = try? await wv.callAsyncJavaScript("window.scrollTo(0, y)", arguments: ["y": start], contentWorld: .defaultClient)
        }
        guard let pdf = NSPDFImageRep(data: data) else { throw CocoaError(.fileReadCorruptFile) }
        let size = pdf.bounds.size
        // Image nette (×2) sans dépasser les limites d'une image (environ 30 000 px de haut),
        // ni 40 millions de pixels : l'image brute pèse 4 octets par pixel (160 Mo au plus, contre 450 avant).
        let pixelCap = (40_000_000 / max(size.width * size.height, 1)).squareRoot()
        let scale = max(0.5, min(2, 30_000 / max(size.height, 1), 8_000 / max(size.width, 1), pixelCap))
        let pixels = NSSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(pixels.width),
                                            pixelsHigh: Int(pixels.height), bitsPerSample: 8, samplesPerPixel: 4,
                                            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                            bytesPerRow: 0, bitsPerPixel: 0) else { throw CocoaError(.fileWriteUnknown) }
        bitmap.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        NSColor.white.setFill()
        NSRect(origin: .zero, size: size).fill()
        pdf.draw(in: NSRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        return bitmap
    }

    // MARK: - Remplissage (1Password)

    /// Remplit l'identifiant, le mot de passe et le code 2FA dans les champs visibles de la page.
    /// Renvoie ce qui a été rempli (« identifiant », « mot de passe », « code »).
    func fillLogin(username: String?, password: String?, totp: String?) async -> [String] {
        guard let wv = webView else { return [] }
        let script = """
        const visible = (el) => {
          const r = el.getBoundingClientRect();
          const s = getComputedStyle(el);
          return r.width > 0 && r.height > 0 && s.visibility !== 'hidden' && s.display !== 'none';
        };
        const editable = (el) => visible(el) && !el.disabled && !el.readOnly;
        const inputs = Array.from(document.querySelectorAll('input')).filter(editable);
        const textLike = (i) => ['text', 'email', 'tel', ''].includes((i.type || '').toLowerCase());
        // Le libellé compte aussi (« Authenticator Code » au-dessus du champ, sans name ni id parlant).
        const labelText = (i) => [...(i.labels || [])].map((l) => l.textContent).join(' ');
        const hint = (i) => [i.name, i.id, i.autocomplete, i.placeholder, i.getAttribute('aria-label'), labelText(i)].join(' ').toLowerCase();
        // Saisie « comme au clavier » : les sites en React, Angular… voient la nouvelle valeur.
        const setValue = (el, value) => {
          el.focus();
          const setter = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set;
          setter.call(el, value);
          el.dispatchEvent(new Event('input', { bubbles: true }));
          el.dispatchEvent(new Event('change', { bubbles: true }));
        };
        const filled = [];
        const pass = inputs.find((i) => i.type === 'password');
        const otpHint = /otp|totp|2fa|mfa|one.?time|verification|authenticat|token|code|à usage unique|a usage unique/;
        const otpField = inputs.find((i) => i.type !== 'password' && !/email/.test(i.type || '') &&
          (i.autocomplete === 'one-time-code' || otpHint.test(hint(i))));
        // Code en cases séparées (une case par chiffre, maxlength=1) : chaque chiffre dans sa case.
        const otpBoxes = otpField && otpField.maxLength === 1
          ? inputs.filter((i) => i.maxLength === 1 && i.type !== 'password') : [];
        let user = inputs.find((i) => textLike(i) && /username|email/.test(i.autocomplete || ''));
        if (!user && pass) {
          const before = inputs.slice(0, inputs.indexOf(pass)).filter(textLike);
          user = before[before.length - 1];
        }
        if (!user && !pass && !otpField) {
          user = inputs.find((i) => textLike(i) && /user|login|mail|identifiant|account/.test(hint(i)))
            || inputs.find((i) => i.type === 'email');
        }
        if (username && user && user !== otpField) { setValue(user, username); filled.push('identifiant'); }
        if (password && pass) { setValue(pass, password); filled.push('mot de passe'); }
        // Code à usage unique : aussi sur la page du mot de passe (Teleport, GitLab… demandent tout d'un coup).
        if (totp && otpField && otpField !== user) {
          if (otpBoxes.length >= totp.length) {
            [...totp].forEach((digit, index) => setValue(otpBoxes[index], digit));
          } else {
            setValue(otpField, totp);
          }
          filled.push('code');
        }
        return filled;
        """
        var arguments: [String: Any] = [:]
        arguments["username"] = username ?? NSNull()
        arguments["password"] = password ?? NSNull()
        arguments["totp"] = totp ?? NSNull()
        let result = try? await wv.callAsyncJavaScript(script, arguments: arguments, contentWorld: .page)
        return result as? [String] ?? []
    }

    /// Fermeture de la barre de recherche : on retire la sélection laissée sur la page.
    func clearFindSelection() {
        webView?.evaluateJavaScript("window.getSelection().removeAllRanges()", in: nil, in: .defaultClient)
    }

    /// ⌥⌘I : ouvre l'inspecteur web de Safari pour cette page (API interne _WKInspector).
    func showInspector() {
        guard let wv = webView else { return }
        let getter = Selector(("_inspector"))
        guard wv.responds(to: getter),
              let inspector = wv.perform(getter)?.takeUnretainedValue() as? NSObject else { return }
        // WebKit retient où tu l'as mis : fenêtre séparée, en bas, à gauche ou à droite.
        let show = Selector(("show"))
        if inspector.responds(to: show) {
            inspector.perform(show)
        }
    }
}

// MARK: - Navigation

extension BrowserTab: WKNavigationDelegate {
    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if navigationAction.shouldPerformDownload {
            decisionHandler(.download)
            return
        }

        guard let url = navigationAction.request.url else {
            decisionHandler(.allow)
            return
        }

        // mailto:, zoommtg:, slack:… → l'app concernée
        if let scheme = url.scheme?.lowercased(), !Self.webSchemes.contains(scheme) {
            NSWorkspace.shared.open(url)
            decisionHandler(.cancel)
            return
        }

        // ⌥-clic → aperçu flottant (Peek d'Arc, Glance de Zen), au lieu du téléchargement de Safari
        if navigationAction.navigationType == .linkActivated,
           navigationAction.modifierFlags.contains(.option) {
            if isPrivate, let store { PrivateWindow.open(url, store: store) } else { store?.openPeek(url) }
            decisionHandler(.cancel)
            return
        }

        // ⌘-clic ou clic molette → nouvel onglet en arrière-plan
        if navigationAction.navigationType == .linkActivated,
           navigationAction.modifierFlags.contains(.command) || navigationAction.buttonNumber == 2 {
            // Page privée : le lien reste privé (nouvelle fenêtre privée), il n'arrive pas dans la session normale.
            if isPrivate, let store { PrivateWindow.open(url, store: store) } else { store?.openTab(url: url, select: false) }
            decisionHandler(.cancel)
            return
        }

        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        decisionHandler(navigationResponse.canShowMIMEType ? .allow : .download)
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        store?.downloads.track(download)
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        store?.downloads.track(download)
    }

    /// Authentification HTTP (Basic, Digest, NTLM) : le serveur demande un identifiant avant d'envoyer la page.
    /// Sans réponse, WebKit continue sans identifiant et la page reste blanche (401). Vela affiche la fenêtre de
    /// connexion, comme Safari et Arc, avec 1Password si un identifiant correspond au site.
    func webView(_ webView: WKWebView, respondTo challenge: URLAuthenticationChallenge) async
        -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let method = challenge.protectionSpace.authenticationMethod
        guard [NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodHTTPDigest,
               NSURLAuthenticationMethodNTLM, NSURLAuthenticationMethodNegotiate].contains(method) else {
            return (.performDefaultHandling, nil)
        }
        // Identifiant déjà connu (mémorisé, ou tapé pour cette session) et pas encore refusé.
        if challenge.previousFailureCount == 0, let known = challenge.proposedCredential, known.hasPassword {
            return (.useCredential, known)
        }
        guard let credential = await HTTPAuthPrompt.credential(for: challenge, in: webView, tab: self) else {
            return (.cancelAuthenticationChallenge, nil)
        }
        return (.useCredential, credential)
    }

    /// Nouvelle page : la clé 1Password de l'ancienne disparaît (le script de la nouvelle la remettra si besoin).
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        if autofillField != nil { autofillFocus(nil) }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // Navigation privée : ni historique, ni icônes enregistrées, ni extensions.
        guard !isPrivate else { return }
        if let url = webView.url {
            store?.recordVisit(url: url, title: webView.title ?? "", from: self)
        }
        FaviconStore.shared.readIcon(from: webView)
        ExtensionManager.shared.tabChanged(self)
    }

    /// Si le processus de la page plante (trop de mémoire…), on recharge.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        webView.reload()
    }
}

// MARK: - Fenêtres, fichiers, alertes

extension BrowserTab: WKUIDelegate {
    /// target="_blank" et window.open (ex. connexion Google en popup) → nouvel onglet, ou aperçu flottant
    /// depuis un favori ou un onglet épinglé (comme Arc).
    func webView(_ webView: WKWebView,
                 createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        if isPrivate, let store { return PrivateWindow.openPopup(configuration: configuration, store: store) }
        return store?.openPopup(configuration: configuration, from: self)
    }

    func webViewDidClose(_ webView: WKWebView) {
        if isPrivate { webView.window?.close(); return }
        store?.close(self)
    }

    /// Survol d'un lien (méthode interne de WebKit, celle qu'utilise Safari pour sa barre d'état).
    @objc(_webView:mouseDidMoveOverElement:withFlags:userInfo:)
    func _webView(_ webView: WKWebView, mouseDidMoveOverElement element: NSObject?,
                  withFlags flags: UInt, userInfo: NSObject?) {
        var link: URL?
        if let element, element.responds(to: Selector(("absoluteLinkURL"))) {
            link = element.value(forKey: "absoluteLinkURL") as? URL
        }
        if hoveredLink != link { hoveredLink = link }
    }

    /// window.prompt() : une question avec un champ de saisie.
    func webView(_ webView: WKWebView,
                 runJavaScriptTextInputPanelWithPrompt prompt: String,
                 defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping (String?) -> Void) {
        let alert = NSAlert()
        alert.messageText = frame.request.url?.host ?? "Question de la page"
        alert.informativeText = prompt
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.stringValue = defaultText ?? ""
        alert.accessoryView = field
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Annuler")
        alert.window.initialFirstResponder = field
        completionHandler(alert.runModal() == .alertFirstButtonReturn ? field.stringValue : nil)
    }

    func webView(_ webView: WKWebView,
                 runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping ([URL]?) -> Void) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = parameters.allowsDirectories
        panel.canChooseFiles = true
        panel.begin { response in
            completionHandler(response == .OK ? panel.urls : nil)
        }
    }

    func webView(_ webView: WKWebView,
                 runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping () -> Void) {
        let alert = NSAlert()
        alert.messageText = frame.request.url?.host ?? "Message de la page"
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.runModal()
        completionHandler()
    }

    func webView(_ webView: WKWebView,
                 runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping (Bool) -> Void) {
        let alert = NSAlert()
        alert.messageText = frame.request.url?.host ?? "Confirmation"
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Annuler")
        completionHandler(alert.runModal() == .alertFirstButtonReturn)
    }
}

/// Reçoit les résultats de la recherche de WebKit (`_WKFindDelegate`) et les transmet à l'onglet.
private final class FindDelegate: NSObject {
    weak var tab: BrowserTab?

    init(tab: BrowserTab) {
        self.tab = tab
    }

    @objc(_webView:didFindMatches:forString:withMatchIndex:)
    func didFind(_ webView: WKWebView, matches: UInt, string: String, matchIndex: Int) {
        MainActor.assumeIsolated { tab?.findResult(count: Int(matches), index: matchIndex >= 0 ? matchIndex : nil) }
    }

    @objc(_webView:didCountMatches:forString:)
    func didCount(_ webView: WKWebView, matches: UInt, string: String) {
        MainActor.assumeIsolated { tab?.findResult(count: Int(matches), index: nil) }
    }

    @objc(_webView:didFailToFindString:)
    func didFail(_ webView: WKWebView, string: String) {
        MainActor.assumeIsolated { tab?.findResult(count: 0, index: nil) }
    }
}
