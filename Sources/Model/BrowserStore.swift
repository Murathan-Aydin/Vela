import AppKit
import SwiftUI
import Combine
import WebKit

struct Space: Identifiable {
    let id: UUID
    var name: String
    var symbol: String
    var color: UInt32
    var tabs: [BrowserTab]
    var selectedTabID: UUID?
    /// Onglets épinglés repliés (clic sur l'en-tête de l'espace, comme dans Zen).
    var pinnedCollapsed = false
    /// Session séparée (cookies, connexions) : identifiant du WKWebsiteDataStore de l'espace.
    /// nil : session commune à tous les espaces.
    var profileID: UUID?
    /// Grille de favoris de l'espace (#zen-essentials), connectée avec la session de l'espace.
    var essentials: [BrowserTab] = []
    /// Écran partagé : deux onglets côte à côte.
    var split: SplitPair?

    static let palette: [UInt32] = [0xF5A524, 0x4C8DF6, 0x9B6BF2, 0x3DBE8B, 0xEF5B6B, 0xF472B6, 0x22B8CF, 0x8E8E93]

    static let symbols: [String] = [
        "circle.fill", "person.fill", "briefcase.fill", "house.fill", "graduationcap.fill",
        "star.fill", "heart.fill", "bolt.fill", "leaf.fill", "flame.fill",
        "book.fill", "cart.fill", "airplane", "hammer.fill", "chart.bar.fill",
        "terminal.fill", "gamecontroller.fill", "music.note", "globe", "moon.fill"
    ]

    /// Un seul espace au départ : les autres, tu les crées toi-même (« + » > Nouvel espace).
    static var initial: Space {
        Space(id: UUID(), name: "Espace 1", symbol: "circle.fill", color: palette[1], tabs: [], selectedTabID: nil)
    }
}

enum CommandBarMode {
    case newTab, editCurrent
    /// Ouvre l'adresse et l'ajoute directement aux favoris.
    case newFavorite
}

/// Où l'on dépose un onglet glissé : favoris, épinglés ou onglets de l'espace.
enum TabDropZone { case favorites, pinned, regular }

/// Aperçu d'un onglet survolé : l'onglet et la place de sa ligne dans la fenêtre (espace « browser »).
struct TabPreviewRequest: Equatable {
    let tab: BrowserTab
    let rowFrame: CGRect

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.tab === rhs.tab && lhs.rowFrame == rhs.rowFrame }
}

struct CommandBarRequest: Identifiable {
    let id = UUID()
    let mode: CommandBarMode
    let initial: String
}

/// Fenêtre de création / modification d'un espace.
struct SpaceEditorRequest: Identifiable {
    let id = UUID()
    /// nil : nouvel espace
    let spaceID: UUID?
    let name: String
    let symbol: String
    let color: UInt32
    let separateSession: Bool
}

@MainActor
final class BrowserStore: ObservableObject {
    @Published var spaces: [Space]
    @Published var spaceIndex: Int
    @Published var commandBar: CommandBarRequest?
    @Published var spaceEditor: SpaceEditorRequest?
    /// Sens du dernier changement d'espace (+1 : vers la droite), pour l'animation.
    @Published private(set) var spaceDirection = 1
    @Published private(set) var history: [HistoryEntry] { didSet { historyChanged = true } }
    /// L'historique pèse plusieurs Mo en JSON : on ne le réencode que s'il a changé
    /// (l'encoder chaque minute pour comparer coûtait du processeur et des dizaines de Mo de mémoire).
    private var historyChanged = false
    /// Aperçu flottant d'un lien (⌥-clic, ou lien ouvert dans une nouvelle fenêtre depuis un favori ou un onglet
    /// épinglé, comme Arc) : un onglet qui n'appartient encore à aucun espace.
    @Published private(set) var peek: BrowserTab?
    /// Point de la fenêtre d'où l'aperçu surgit (là où on a cliqué), comme dans Arc.
    @Published private(set) var peekAnchor: UnitPoint = .center
    /// Barre « Rechercher dans la page » (⌘F).
    @Published var findVisible = false
    @Published var findQuery = ""
    /// Nombre d'occurrences trouvées (nil : pas encore cherché).
    @Published private(set) var findMatches: Int?
    /// Change à chaque ⌘F, pour redonner le focus au champ s'il est déjà ouvert.
    @Published private(set) var findFocusToken = 0
    /// Onglets fermés ou archivés automatiquement, du plus récent au plus ancien.
    @Published private(set) var archive: [ArchivedTab]
    @Published var showArchive = false
    /// Premier lancement : écran d'accueil (bienvenue, import, réglages).
    @Published var showOnboarding = !UserDefaults.standard.bool(forKey: "onboarding.done")
    /// Fichier > Importer depuis un navigateur…
    @Published var showImport = false
    /// Panneau 1Password (bouton clé de la barre d'adresse, ⇧⌘L)
    @Published var showPasswords = false
    /// Message bref en bas de la fenêtre (« Rempli avec 1Password »…)
    @Published private(set) var toast: String?
    private var toastTask: Task<Void, Never>?

    let downloads: DownloadManager
    let layout = SidebarLayout()
    /// Assistant IA à droite (⌘J), branché sur ton LLM local.
    let assistant = Assistant()
    /// Résumé d'un lien au survol.
    lazy var linkPreviewer = LinkPreviewer(assistant: assistant)

    /// Réglages (fenêtre Réglages, ⌘,)
    static let hibernateMinutesKey = "tabs.hibernateMinutes"
    static let archiveHoursKey = "tabs.archiveHours"

    /// Un onglet non regardé depuis ce délai est mis en veille (sauf s'il joue un son ou une vidéo).
    var hibernateAfter: TimeInterval {
        TimeInterval(max(1, UserDefaults.standard.integer(forKey: Self.hibernateMinutesKey))) * 60
    }
    /// Un onglet non épinglé, pas ouvert depuis ce délai, part dans les archives (0 : jamais).
    var archiveAfter: TimeInterval {
        TimeInterval(UserDefaults.standard.integer(forKey: Self.archiveHoursKey)) * 3600
    }
    static let maxArchive = 1500
    static let maxHistory = 10_000
    private var dataStores: [UUID: WKWebsiteDataStore] = [:]
    /// Même limite que Zen.
    static let maxEssentials = 12

    private var recentlyClosed: [URL] = []
    private var bag: [AnyCancellable] = []

    init() {
        UserDefaults.standard.register(defaults: [Self.hibernateMinutesKey: 10, Self.archiveHoursKey: 24,
                                                  BrowserTab.autoPictureInPictureKey: true])
        let makeTab = { (t: TabSnap) in
            BrowserTab(id: t.id, url: t.url, title: t.title, isPinned: t.pinned, state: t.state, lastActive: t.lastActive)
        }
        if let snap: SessionSnap = SessionStore.read("session.json"), !snap.spaces.isEmpty {
            var loaded = snap.spaces.map { s in
                Space(id: s.id, name: s.name, symbol: s.symbol, color: s.color,
                      tabs: s.tabs.map(makeTab),
                      selectedTabID: s.selected,
                      pinnedCollapsed: s.pinnedCollapsed ?? false,
                      profileID: s.profile,
                      essentials: (s.essentials ?? []).map(makeTab),
                      split: s.split)
            }
            let index = min(max(0, snap.spaceIndex), snap.spaces.count - 1)
            // Ancienne grille commune : elle va dans l'espace affiché.
            loaded[index].essentials += (snap.essentials ?? []).map(makeTab)
            spaces = loaded
            spaceIndex = index
        } else {
            spaces = [Space.initial]
            spaceIndex = 0
        }
        history = SessionStore.read("history.json") ?? []
        archive = SessionStore.read("archive.json") ?? []
        downloads = DownloadManager()

        for tab in allTabs { tab.store = self }

        // Prépare le bloqueur tout de suite (liste déjà compilée lors d'un lancement précédent).
        _ = ContentBlocker.shared
        // Extensions : elles voient la fenêtre et les onglets de Vela.
        ExtensionManager.shared.store = self
        ExtensionManager.shared.windowOpened()
        // Les onglets restaurés existent aussi pour les extensions (sinon : « Tab not found »).
        for tab in allTabs { ExtensionManager.shared.tabOpened(tab) }
        if let tab = currentTab { ExtensionManager.shared.tabActivated(tab, previous: nil) }

        // Au lancement, seuls les onglets affichés chargent leur page : les autres restent en veille.
        currentTab?.ensureWebView()

        Timer.publish(every: 60, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in self?.tick() }
            .store(in: &bag)

        // Comme Safari : quand macOS manque de mémoire, les onglets cachés sont mis en veille tout de suite.
        let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        pressure.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.relieveMemoryPressure() }
        }
        pressure.resume()
        memoryPressure = pressure

        NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)
            .sink { [weak self] _ in
                self?.save()
                self?.saveHistory()
            }
            .store(in: &bag)
    }

    // MARK: - Lecture

    var space: Space { spaces[spaceIndex] }

    var currentTab: BrowserTab? {
        guard let id = space.selectedTabID else { return nil }
        return space.tabs.first { tab in tab.id == id } ?? essentials.first { tab in tab.id == id }
    }

    /// Grille de favoris de l'espace affiché.
    var essentials: [BrowserTab] {
        get { space.essentials }
        set { spaces[spaceIndex].essentials = newValue }
    }

    var allTabs: [BrowserTab] { spaces.flatMap { s in s.essentials + s.tabs } }

    /// Onglet visé par les commandes (⌘R, ⌘F, zoom…) : l'aperçu s'il est ouvert, sinon l'onglet affiché.
    var activeTab: BrowserTab? { peek ?? currentTab }

    var pinnedTabs: [BrowserTab] { space.tabs.filter { tab in tab.isPinned } }
    var regularTabs: [BrowserTab] { space.tabs.filter { tab in !tab.isPinned } }
    /// Ordre de ⌘1…⌘9 et ⌃⇥ : Essentials, épinglés, puis les autres.
    var orderedTabs: [BrowserTab] {
        essentials + (space.pinnedCollapsed ? [] : pinnedTabs) + regularTabs
    }

    func isEssential(_ tab: BrowserTab) -> Bool {
        essentialLocation(of: tab) != nil
    }

    /// Place d'un onglet dans la grille d'un espace.
    private func essentialLocation(of tab: BrowserTab) -> (space: Int, index: Int)? {
        for (si, space) in spaces.enumerated() {
            if let i = space.essentials.firstIndex(where: { other in other === tab }) {
                return (si, i)
            }
        }
        return nil
    }

    private func location(of tab: BrowserTab) -> (space: Int, index: Int)? {
        for (si, space) in spaces.enumerated() {
            if let ti = space.tabs.firstIndex(where: { other in other === tab }) {
                return (si, ti)
            }
        }
        return nil
    }

    // MARK: - Onglets

    func select(_ tab: BrowserTab) {
        if peek != nil && tab !== peek { closePeek() }
        if tab !== currentTab { findVisible = false }
        let previous = currentTab
        previous?.lastActive = Date()
        if previous !== tab { previous?.captureThumbnail() }
        tabPreview = nil
        if let loc = essentialLocation(of: tab) {
            // Un favori s'ouvre dans son espace (avec la session de l'espace).
            if loc.space != spaceIndex { spaceDirection = loc.space > spaceIndex ? 1 : -1 }
            spaceIndex = loc.space
            spaces[loc.space].selectedTabID = tab.id
        } else {
            guard let loc = location(of: tab) else { return }
            if loc.space != spaceIndex { spaceDirection = loc.space > spaceIndex ? 1 : -1 }
            spaceIndex = loc.space
            spaces[loc.space].selectedTabID = tab.id
        }
        tab.lastActive = Date()
        tab.ensureWebView()
        if previous !== tab {
            ExtensionManager.shared.tabActivated(tab, previous: previous)
            // Comme Arc : la vidéo de l'onglet qu'on quitte continue en image dans l'image,
            // et revient dans sa page quand on y retourne.
            if UserDefaults.standard.bool(forKey: BrowserTab.autoPictureInPictureKey) {
                if let previous, !previous.isHibernated {
                    Task { await previous.togglePictureInPicture(onlyIfPlaying: true) }
                }
                tab.exitPictureInPicture()
            }
        }
    }

    @discardableResult
    func openTab(url: URL?, select shouldSelect: Bool = true) -> BrowserTab {
        let tab = BrowserTab(url: url)
        tab.store = self
        spaces[spaceIndex].tabs.insert(tab, at: 0)
        ExtensionManager.shared.tabOpened(tab)
        if shouldSelect {
            select(tab)
        } else {
            tab.ensureWebView()
            // Mode compact : on montre brièvement la barre pour voir le nouvel onglet (comme Zen).
            layout.flash()
        }
        save()
        return tab
    }

    /// Popup (window.open) : WebKit impose de créer la vue avec SA configuration.
    /// Nouvelle fenêtre demandée par une page (target="_blank", window.open).
    /// Comme Arc : depuis un favori ou un onglet épinglé, elle s'ouvre dans l'aperçu flottant ; sinon, nouvel onglet.
    func openPopup(configuration: WKWebViewConfiguration, from opener: BrowserTab? = nil) -> WKWebView {
        let tab = BrowserTab(url: nil)
        tab.store = self
        let wv = VelaWebView(frame: .zero, configuration: configuration)
        tab.attach(wv)
        if let opener, opener !== peek, isEssential(opener) || opener.isPinned {
            showPeek(tab)
            return wv
        }
        spaces[spaceIndex].tabs.insert(tab, at: 0)
        ExtensionManager.shared.tabOpened(tab)
        select(tab)
        return wv
    }

    func close(_ tab: BrowserTab) {
        if tab === peek {
            closePeek()
            return
        }
        if isEssential(tab) {
            // Comme les onglets épinglés de Zen : ⌘W décharge l'Essential et passe à un autre onglet,
            // mais il reste dans la grille.
            tab.hibernate()
            for i in spaces.indices where spaces[i].selectedTabID == tab.id {
                spaces[i].selectedTabID = spaces[i].tabs.first { other in !other.isPinned }?.id
            }
            currentTab?.ensureWebView()
            save()
            return
        }

        guard let loc = location(of: tab) else { return }
        // L'écran partagé se défait : l'autre page reste affichée seule.
        let partner = spaces[loc.space].split?.partner(of: tab.id)
        if partner != nil { spaces[loc.space].split = nil }
        if let url = tab.url { recentlyClosed.append(url) }
        addToArchive(tab, space: spaces[loc.space].id, automatic: false)
        ExtensionManager.shared.tabClosed(tab)
        let wasSelected = spaces[loc.space].selectedTabID == tab.id
        tab.hibernate()
        spaces[loc.space].tabs.remove(at: loc.index)

        if wasSelected, let partner, let other = self.tab(withID: partner, in: loc.space) {
            spaces[loc.space].selectedTabID = other.id
            if loc.space == spaceIndex { select(other) }
        } else if wasSelected {
            let remaining = spaces[loc.space].tabs.filter { other in !other.isPinned }
            let next = remaining.isEmpty ? nil : remaining[min(loc.index, remaining.count - 1)]
            spaces[loc.space].selectedTabID = next?.id
            if let next, loc.space == spaceIndex { select(next) }
        }
        save()
    }

    func closeCurrent() {
        if commandBar != nil {
            commandBar = nil
        } else if peek != nil {
            closePeek()
        } else if let tab = currentTab {
            close(tab)
        }
    }

    /// Bouton « Effacer » sous les épinglés (cmd_zenCloseUnpinnedTabs).
    func closeUnpinnedTabs() {
        let tabs = regularTabs
        guard !tabs.isEmpty else { return }
        // Zen demande confirmation quand il y a beaucoup d'onglets.
        if tabs.count >= 5,
           !confirm("Fermer les \(tabs.count) onglets non épinglés ?",
                    detail: "Les onglets épinglés et les Essentials sont conservés.", action: "Fermer") {
            return
        }
        for tab in tabs {
            if let url = tab.url { recentlyClosed.append(url) }
            addToArchive(tab, space: space.id, automatic: false)
            tab.hibernate()
        }
        let ids = Set(tabs.map(\.id))
        if let split = space.split, ids.contains(split.left) || ids.contains(split.right) {
            spaces[spaceIndex].split = nil
        }
        spaces[spaceIndex].tabs.removeAll { tab in ids.contains(tab.id) }
        if let selected = spaces[spaceIndex].selectedTabID, ids.contains(selected) {
            spaces[spaceIndex].selectedTabID = nil
        }
        save()
    }

    func reopenClosed() {
        guard let url = recentlyClosed.popLast() else { return }
        if let i = archive.firstIndex(where: { item in item.url == url && !item.automatic }) {
            archive.remove(at: i)
        }
        openTab(url: url)
    }

    func togglePin(_ tab: BrowserTab) {
        guard !isEssential(tab) else { return }
        objectWillChange.send()
        tab.isPinned.toggle()
        save()
    }

    /// Ajoute l'onglet à la grille des Essentials, ou l'en retire (il revient dans l'espace courant).
    func toggleEssential(_ tab: BrowserTab) {
        if let loc = essentialLocation(of: tab) {
            // Retiré de la grille : il redevient un onglet de son espace.
            spaces[loc.space].essentials.remove(at: loc.index)
            spaces[loc.space].tabs.insert(tab, at: 0)
        } else {
            guard let loc = location(of: tab), spaces[loc.space].essentials.count < Self.maxEssentials else { return }
            spaces[loc.space].tabs.remove(at: loc.index)
            tab.isPinned = false
            spaces[loc.space].essentials.append(tab)
        }
        reconcileSession(tab)
        save()
    }

    // MARK: - Glisser-déposer

    /// Dépose des onglets (identifiants) ou des liens (adresses glissées depuis une page) dans une zone.
    /// `before` : onglet devant lequel insérer ; sinon fin des favoris / des épinglés, ou haut de la liste.
    @discardableResult
    func drop(_ items: [String], into zone: TabDropZone, before target: BrowserTab? = nil, atEnd: Bool = false) -> Bool {
        endTabDrag()
        var changed = false
        for item in items {
            let tab: BrowserTab
            if let id = UUID(uuidString: item), let existing = allTabs.first(where: { other in other.id == id }) {
                tab = existing
            } else if let url = URL(string: item.trimmingCharacters(in: .whitespacesAndNewlines)),
                      let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
                tab = BrowserTab(url: url)
                tab.store = self
            } else {
                continue
            }
            if tab === target { continue }
            if zone == .favorites && !isEssential(tab) && essentials.count >= Self.maxEssentials { continue }

            // Retire l'onglet de là où il était
            if let loc = essentialLocation(of: tab) {
                spaces[loc.space].essentials.remove(at: loc.index)
                if loc.space != spaceIndex && spaces[loc.space].selectedTabID == tab.id {
                    spaces[loc.space].selectedTabID = nil
                }
            } else if let loc = location(of: tab) {
                spaces[loc.space].tabs.remove(at: loc.index)
                if loc.space != spaceIndex && spaces[loc.space].selectedTabID == tab.id {
                    spaces[loc.space].selectedTabID = spaces[loc.space].tabs.first { other in !other.isPinned }?.id
                }
            }

            // Et le range à sa nouvelle place
            switch zone {
            case .favorites:
                tab.isPinned = false
                let index = target.flatMap { t in essentials.firstIndex { other in other === t } } ?? essentials.count
                essentials.insert(tab, at: index)
            case .pinned, .regular:
                tab.isPinned = zone == .pinned
                let tabs = spaces[spaceIndex].tabs
                let index: Int
                if let target, let i = tabs.firstIndex(where: { other in other === target }) {
                    index = i
                } else if zone == .pinned || atEnd {
                    index = zone == .pinned ? (tabs.lastIndex { other in other.isPinned } ?? -1) + 1 : tabs.count
                } else {
                    index = tabs.firstIndex { other in !other.isPinned } ?? tabs.count
                }
                spaces[spaceIndex].tabs.insert(tab, at: index)
            }
            reconcileSession(tab)
            changed = true
        }
        if changed {
            objectWillChange.send()
            save()
        }
        return changed
    }

    func move(_ tab: BrowserTab, toSpace target: Int) {
        guard spaces.indices.contains(target), let loc = location(of: tab), loc.space != target else { return }
        if spaces[loc.space].split?.contains(tab.id) == true { spaces[loc.space].split = nil }
        spaces[loc.space].tabs.remove(at: loc.index)
        if spaces[loc.space].selectedTabID == tab.id {
            spaces[loc.space].selectedTabID = spaces[loc.space].tabs.first { other in !other.isPinned }?.id
        }
        spaces[target].tabs.insert(tab, at: 0)
        reconcileSession(tab)
        save()
    }

    func selectTab(at index: Int) {
        let list = orderedTabs
        guard list.indices.contains(index) else { return }
        select(list[index])
    }

    func cycleTab(by offset: Int) {
        let list = orderedTabs
        guard !list.isEmpty else { return }
        let current = list.firstIndex { tab in tab === currentTab } ?? 0
        select(list[(current + offset + list.count) % list.count])
    }

    /// Augmente à chaque lien copié : le bouton lien de la barre du haut s'anime (coche et « Lien copié »).
    @Published private(set) var linkCopies = 0

    func copyURL(of tab: BrowserTab) {
        guard let url = tab.url else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
        linkCopies += 1   // le bouton lien de la barre du haut l'affiche
    }

    // MARK: - Espaces

    func selectSpace(_ index: Int) {
        guard spaces.indices.contains(index), index != spaceIndex else { return }
        let previous = currentTab
        previous?.lastActive = Date()
        spaceDirection = index > spaceIndex ? 1 : -1
        spaceIndex = index
        if let tab = currentTab {
            tab.lastActive = Date()
            tab.ensureWebView()
            if tab !== previous { ExtensionManager.shared.tabActivated(tab, previous: previous) }
        }
    }

    /// Geste à deux doigts sur la barre latérale (ZenSpacesSwipe) : espace suivant ou précédent.
    func selectSpace(offset: Int) {
        selectSpace(spaceIndex + offset)
    }

    func newSpace() {
        let n = spaces.count
        // Un nouvel espace a sa propre session par défaut (cookies, connexions, historique).
        spaceEditor = SpaceEditorRequest(spaceID: nil, name: "", symbol: "circle.fill",
                                         color: Space.palette[n % Space.palette.count], separateSession: true)
    }

    func editSpace(at index: Int) {
        guard spaces.indices.contains(index) else { return }
        let s = spaces[index]
        spaceEditor = SpaceEditorRequest(spaceID: s.id, name: s.name, symbol: s.symbol, color: s.color,
                                         separateSession: s.profileID != nil)
    }

    /// Enregistre la fenêtre d'édition : modifie l'espace, ou le crée et l'ouvre.
    func saveSpace(id: UUID?, name: String, symbol: String, color: UInt32, separateSession: Bool) {
        if let id, let i = spaces.firstIndex(where: { s in s.id == id }) {
            spaces[i].name = name
            spaces[i].symbol = symbol
            spaces[i].color = color
            setSeparateSession(separateSession, at: i)
        } else {
            spaces.append(Space(id: UUID(), name: name, symbol: symbol, color: color, tabs: [], selectedTabID: nil,
                                profileID: separateSession ? UUID() : nil))
            selectSpace(spaces.count - 1)
        }
        save()
    }

    func removeSpace(at index: Int) {
        guard spaces.count > 1, spaces.indices.contains(index) else { return }
        let count = spaces[index].tabs.count
        if count > 0,
           !confirm("Supprimer l'espace « \(spaces[index].name) » ?",
                    detail: "Ses \(count) onglet(s) seront fermés.", action: "Supprimer") {
            return
        }
        for tab in spaces[index].tabs + spaces[index].essentials { tab.hibernate() }
        let profile = spaces[index].profileID
        spaces.remove(at: index)
        if let profile { deleteSession(profile) }
        let newIndex = index < spaceIndex ? spaceIndex - 1 : min(spaceIndex, spaces.count - 1)
        spaceIndex = newIndex
        currentTab?.ensureWebView()
        save()
    }

    // MARK: - Sessions par espace

    /// Active ou coupe la session séparée d'un espace (menu « … » ou fenêtre d'édition).
    func setSeparateSession(_ on: Bool, at index: Int) {
        guard spaces.indices.contains(index), on != (spaces[index].profileID != nil) else { return }
        let name = spaces[index].name
        if on {
            if !spaces[index].tabs.isEmpty,
               !confirm("Donner à « \(name) » sa propre session ?",
                        detail: "Ses onglets vont se recharger, déconnectés : tu pourras t'y connecter avec "
                            + "d'autres comptes. Les autres espaces gardent leurs connexions.",
                        action: "Séparer") {
                return
            }
        } else if !confirm("Revenir à la session commune pour « \(name) » ?",
                           detail: "Les connexions, cookies et l'historique propres à cet espace seront effacés.",
                           action: "Effacer et continuer") {
            return
        }
        let old = spaces[index].profileID
        spaces[index].profileID = on ? UUID() : nil
        // Les pages se rechargent dans la nouvelle session.
        for tab in spaces[index].tabs + spaces[index].essentials { reconcileSession(tab) }
        if let old {
            history.removeAll { entry in entry.profile == old }
            deleteSession(old)
        }
        save()
    }

    /// Session d'un onglet : celle de son espace, favoris compris (nil : session commune).
    func profileID(for tab: BrowserTab) -> UUID? {
        if tab === peek { return space.profileID }
        if let loc = location(of: tab) ?? essentialLocation(of: tab) { return spaces[loc.space].profileID }
        return nil
    }

    /// Cookies et connexions de l'onglet : ceux de son espace s'il a une session séparée.
    /// Les Essentials, communs à tous les espaces, restent dans la session commune.
    func dataStore(for tab: BrowserTab) -> WKWebsiteDataStore {
        guard let id = profileID(for: tab) else { return .default() }
        if let existing = dataStores[id] { return existing }
        let created = WKWebsiteDataStore(forIdentifier: id)
        dataStores[id] = created
        return created
    }

    /// Onglet changé de session (déplacé, ou espace modifié) : sa page est recréée dans la bonne session.
    private func reconcileSession(_ tab: BrowserTab) {
        guard let wv = tab.webView else { return }
        let expected = dataStore(for: tab).identifier
        guard wv.configuration.websiteDataStore.identifier != expected else { return }
        tab.hibernate()
        if tab === currentTab { tab.ensureWebView() }
    }

    private func deleteSession(_ id: UUID) {
        dataStores[id] = nil
        Task {
            // Laisse le temps aux pages de cette session de se fermer.
            try? await Task.sleep(for: .seconds(2))
            try? await WKWebsiteDataStore.remove(forIdentifier: id)
        }
    }

    // MARK: - Aperçu flottant (Peek d'Arc, Glance de Zen)

    func openPeek(_ url: URL) {
        let tab = BrowserTab(url: url)
        tab.store = self
        showPeek(tab)
        tab.ensureWebView()
    }

    private func showPeek(_ tab: BrowserTab) {
        peek?.hibernate()
        peekAnchor = Self.pointerAnchor()
        peek = tab
    }

    /// Position de la souris dans la fenêtre, de (0, 0) en haut à gauche à (1, 1) en bas à droite.
    private static func pointerAnchor() -> UnitPoint {
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow else { return .center }
        let frame = window.frame
        let mouse = NSEvent.mouseLocation
        guard frame.width > 0, frame.height > 0, frame.contains(mouse) else { return .center }
        return UnitPoint(x: (mouse.x - frame.minX) / frame.width, y: 1 - (mouse.y - frame.minY) / frame.height)
    }

    func closePeek() {
        guard let tab = peek else { return }
        peek = nil
        findVisible = false
        tab.hibernate()
    }

    /// « Ouvrir dans un onglet » : l'aperçu devient un vrai onglet, sans recharger la page.
    func expandPeek() {
        guard let tab = peek else { return }
        peek = nil
        findVisible = false
        spaces[spaceIndex].tabs.insert(tab, at: tab.isPinned ? 0 : (spaces[spaceIndex].tabs.firstIndex { other in !other.isPinned } ?? spaces[spaceIndex].tabs.count))
        select(tab)
        save()
    }

    /// Little Vela > « Ouvrir dans Vela » : la page devient un onglet de l'espace affiché, sans être rechargée.
    func adopt(_ tab: BrowserTab) {
        tab.store = self
        spaces[spaceIndex].tabs.insert(tab, at: spaces[spaceIndex].tabs.firstIndex { other in !other.isPinned }
                                       ?? spaces[spaceIndex].tabs.count)
        ExtensionManager.shared.tabOpened(tab)
        select(tab)
        save()
    }

    /// Lien venu d'une autre app : dans Little Vela (comme Little Arc), ou dans un nouvel onglet si c'est désactivé.
    func openExternal(_ url: URL) {
        if LittleVela.isEnabled, NSApp.windows.contains(where: { window in window.isVisible }) {
            LittleVela.open(url, store: self)
        } else {
            openTab(url: url)
        }
    }

    // MARK: - Aperçu de l'onglet au survol (comme Zen)

    /// Carte affichée à côté de la barre latérale quand la souris reste sur un onglet.
    @Published private(set) var tabPreview: TabPreviewRequest?

    func showTabPreview(_ tab: BrowserTab, rowFrame: CGRect) {
        guard tab !== currentTab, draggingTab == nil else { return }
        tabPreview = TabPreviewRequest(tab: tab, rowFrame: rowFrame)
    }

    func hideTabPreview(_ tab: BrowserTab? = nil) {
        guard let preview = tabPreview, tab == nil || preview.tab === tab else { return }
        tabPreview = nil
    }

    // MARK: - Écran partagé (comme Arc)

    /// Onglet d'un espace (liste ou favoris) d'après son identifiant.
    private func tab(withID id: UUID, in spaceIndex: Int) -> BrowserTab? {
        let space = spaces[spaceIndex]
        return space.tabs.first { tab in tab.id == id } ?? space.essentials.first { tab in tab.id == id }
    }

    /// Les deux pages affichées côte à côte (gauche, droite), si l'onglet affiché fait partie d'un écran partagé.
    var splitTabs: (left: BrowserTab, right: BrowserTab)? {
        guard let split = space.split, split.contains(space.selectedTabID),
              let left = tab(withID: split.left, in: spaceIndex),
              let right = tab(withID: split.right, in: spaceIndex) else { return nil }
        return (left, right)
    }

    /// L'onglet fait-il partie de l'écran partagé de son espace ?
    func isSplit(_ tab: BrowserTab) -> Bool { space.split?.contains(tab.id) == true }

    /// Met `tab` à droite de l'onglet affiché, et lui donne la main.
    func split(with tab: BrowserTab) {
        guard let current = currentTab, current !== tab else { return }
        spaces[spaceIndex].split = SplitPair(left: current.id, right: tab.id)
        select(tab)
        save()
    }

    /// Nouvel onglet à droite de l'onglet affiché : la barre ⌘T s'ouvre pour choisir la page.
    func splitWithNewTab() {
        guard currentTab != nil else { return }
        let tab = BrowserTab(url: nil)
        tab.store = self
        spaces[spaceIndex].tabs.insert(tab, at: spaces[spaceIndex].tabs.firstIndex { other in !other.isPinned }
                                       ?? spaces[spaceIndex].tabs.count)
        split(with: tab)
        openCommandBar(.editCurrent)
    }

    /// Défait l'écran partagé : chaque page redevient un onglet seul.
    func unsplit() {
        guard spaces[spaceIndex].split != nil else { return }
        spaces[spaceIndex].split = nil
        save()
    }

    /// Clic dans l'une des deux pages : elle devient l'onglet actif (adresse, ← → ↻, raccourcis).
    func focusSplitPane(_ tab: BrowserTab) {
        guard isSplit(tab), space.selectedTabID != tab.id else { return }
        spaces[spaceIndex].selectedTabID = tab.id
        tab.lastActive = Date()
    }

    /// Inverse les deux pages (gauche ↔ droite).
    func swapSplit() {
        guard let split = spaces[spaceIndex].split else { return }
        spaces[spaceIndex].split = SplitPair(left: split.right, right: split.left, ratio: 1 - split.ratio)
        save()
    }

    func setSplitRatio(_ ratio: Double) {
        guard spaces[spaceIndex].split != nil else { return }
        spaces[spaceIndex].split?.ratio = min(SplitPair.maxRatio, max(SplitPair.minRatio, ratio))
    }

    // Glisser un onglet sur la page (comme Arc) : une moitié s'éclaire, on lâche, l'écran se partage.

    /// Moitié éclairée pendant qu'on glisse un onglet sur la page.
    @Published private(set) var splitDropTarget: SplitDropTarget?

    /// Onglet en train d'être glissé depuis la barre latérale (retenu au début du geste).
    private weak var draggingTab: BrowserTab?

    func beginTabDrag(_ tab: BrowserTab) {
        draggingTab = tab
        tabPreview = nil
    }

    /// Onglet glissé en ce moment (pour l'aperçu de l'écran partagé).
    var tabBeingDragged: BrowserTab? { draggingTab }

    /// Onglet de l'espace affiché que l'on glisse en ce moment, s'il s'agit bien d'un glisser venu de Vela :
    /// source dans l'app (nil : autre app), et pas une page (texte, image…).
    /// Pas de test du bouton de la souris : à la dernière mise à jour du survol, juste avant le dépôt, il est déjà
    /// relâché ; la page refusait alors l'onglet et macOS annulait le dépôt (l'onglet repartait vers la barre).
    func draggedTab(for sender: NSDraggingInfo) -> BrowserTab? {
        guard let tab = draggingTab,
              let source = sender.draggingSource, !(source is WKWebView),
              self.tab(withID: tab.id, in: spaceIndex) === tab else { return nil }
        return tab
    }

    /// Survol d'une page avec un onglet : `side` est la moitié visée (en écran partagé, la page entière est remplacée).
    func hoverSplitDrop(_ dragged: BrowserTab?, over pane: BrowserTab, side: SplitSide) {
        let target = dragged.flatMap { dragged in
            dragged === pane ? nil : SplitDropTarget(paneID: pane.id, side: splitTabs == nil ? side : nil)
        }
        if splitDropTarget != target { splitDropTarget = target }
    }

    func endSplitDrop() {
        if splitDropTarget != nil { splitDropTarget = nil }
    }

    /// Fin du glisser (lâché quelque part, ou annulé).
    func endTabDrag() {
        draggingTab = nil
        endSplitDrop()
    }

    /// Lâcher : sans écran partagé, l'onglet glissé s'ouvre du côté visé ; en écran partagé, il remplace la page visée.
    func performSplitDrop(_ dragged: BrowserTab, onto pane: BrowserTab, side: SplitSide) {
        endTabDrag()
        guard dragged !== pane else { return }
        if var split = space.split, splitTabs != nil, split.contains(pane.id) {
            let other = split.partner(of: pane.id)
            if other == dragged.id {
                split = SplitPair(left: split.right, right: split.left, ratio: 1 - split.ratio)
            } else if split.left == pane.id {
                split.left = dragged.id
            } else {
                split.right = dragged.id
            }
            spaces[spaceIndex].split = split
        } else {
            spaces[spaceIndex].split = side == .left
                ? SplitPair(left: dragged.id, right: pane.id)
                : SplitPair(left: pane.id, right: dragged.id)
        }
        select(dragged)
        save()
    }

    /// Aperçu → écran partagé : la page de l'aperçu s'ouvre à droite de l'onglet affiché.
    func splitPeek() {
        guard let tab = peek, let current = currentTab else { return }
        expandPeek()
        spaces[spaceIndex].split = SplitPair(left: current.id, right: tab.id)
        save()
    }

    // MARK: - Archives (comme Arc)

    private func addToArchive(_ tab: BrowserTab, space: UUID?, automatic: Bool) {
        guard let url = tab.url, let scheme = url.scheme, scheme.hasPrefix("http") else { return }
        archive.removeAll { item in item.url == url }
        archive.insert(ArchivedTab(url: url, title: tab.displayTitle, spaceID: space,
                                   date: Date(), automatic: automatic), at: 0)
        if archive.count > Self.maxArchive { archive.removeLast(archive.count - Self.maxArchive) }
    }

    /// Range les onglets non épinglés qu'on n'a pas ouverts depuis longtemps.
    private func archiveIdleTabs(now: Date) {
        let limit = archiveAfter
        guard limit > 0 else { return }
        var changed = false
        for si in spaces.indices {
            let stale = spaces[si].tabs.filter { tab in
                !tab.isPinned && tab.id != spaces[si].selectedTabID
                    && now.timeIntervalSince(tab.lastActive) > limit
            }
            for tab in stale {
                addToArchive(tab, space: spaces[si].id, automatic: true)
                tab.hibernate()
            }
            if !stale.isEmpty {
                let ids = Set(stale.map(\.id))
                spaces[si].tabs.removeAll { tab in ids.contains(tab.id) }
                changed = true
            }
        }
        if changed { save() }
    }

    /// Rouvre un onglet archivé, dans son espace d'origine s'il existe encore.
    func restore(_ item: ArchivedTab) {
        if let i = spaces.firstIndex(where: { s in s.id == item.spaceID }) { selectSpace(i) }
        archive.removeAll { other in other.id == item.id }
        let tab = openTab(url: item.url)
        tab.title = item.title
        showArchive = false
    }

    func removeFromArchive(_ item: ArchivedTab) {
        archive.removeAll { other in other.id == item.id }
        SessionStore.write(archive, "archive.json")
    }

    func clearArchive() {
        archive.removeAll()
        SessionStore.write(archive, "archive.json")
    }

    func searchArchive(_ lowercasedQuery: String) -> [ArchivedTab] {
        archive.filter { item in
            item.title.lowercased().contains(lowercasedQuery)
                || item.url.absoluteString.lowercased().contains(lowercasedQuery)
        }
    }

    // MARK: - Contrôles du site (comme Arc)

    /// Capture de la page (visible ou entière) : enregistrée dans Téléchargements et copiée.
    func capture(fullPage: Bool) {
        guard let tab = activeTab, tab.webView != nil else { return }
        show(toast: fullPage ? "Capture de la page entière…" : "Capture…")
        Task {
            do {
                // PNG tiré directement de l'image : avant, un passage par TIFF en faisait deux copies brutes de plus
                // (jusqu'à 1,5 Go pour une longue page).
                let bitmap = fullPage ? try await tab.captureFullPage() : try await tab.captureVisible()
                guard let png = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
                let formatter = DateFormatter()
                formatter.dateFormat = "yyyy-MM-dd 'à' HH.mm.ss"
                let host = tab.url?.host.map { h in h.hasPrefix("www.") ? String(h.dropFirst(4)) : h } ?? "page"
                let name = "Capture \(host) \(formatter.string(from: Date())).png"
                let folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
                let file = folder.appendingPathComponent(name)
                try png.write(to: file, options: .atomic)
                // PNG compressé dans le presse-papiers (un NSImage y mettait un TIFF brut de plusieurs centaines de Mo,
                // gardé en mémoire tant que la capture restait copiée).
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setData(png, forType: .png)
                downloads.add(file)
                show(toast: "Capture enregistrée dans Téléchargements et copiée")
            } catch {
                show(toast: "Capture impossible : \(error.localizedDescription)")
            }
        }
    }

    /// Efface les données (cache ou cookies) du site de l'onglet affiché, dans la session de son espace.
    func clearSiteData(cookies: Bool) {
        guard let tab = activeTab, let site = OnePassword.site(of: tab.url) else { return }
        let dataStore = dataStore(for: tab)
        let types: Set<String> = cookies
            ? [WKWebsiteDataTypeCookies, WKWebsiteDataTypeLocalStorage, WKWebsiteDataTypeSessionStorage,
               WKWebsiteDataTypeIndexedDBDatabases]
            : [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache, WKWebsiteDataTypeFetchCache]
        dataStore.fetchDataRecords(ofTypes: types) { [weak self] records in
            let matching = records.filter { record in
                record.displayName == site || record.displayName.hasSuffix("." + site)
            }
            dataStore.removeData(ofTypes: types, for: matching) {
                tab.reload()
                self?.show(toast: cookies ? "Cookies de \(site) effacés" : "Cache de \(site) effacé")
            }
        }
    }

    // MARK: - 1Password

    /// ⇧⌘L : identifiant déjà choisi sur ce site (page suivante d'une connexion) → remplit tout de suite ;
    /// sinon, ouvre le panneau 1Password.
    func onePasswordShortcut() {
        guard let tab = activeTab else { return }
        if let item = OnePassword.shared.recentItem(tab: tab.id, url: tab.url) {
            Task { await fill(with: item) }
        } else {
            showPasswords = true
        }
    }

    /// Mot-clé du compte 1Password à proposer en premier : le nom de l'espace (« OID » → compte OID).
    var onePasswordPreference: String { space.name.lowercased() }

    /// Remplit la page avec cet identifiant. Renvoie un message d'erreur, ou nil si tout va bien.
    @discardableResult
    func fill(with item: OnePassword.Item) async -> String? {
        guard let tab = activeTab else { return "Aucune page ouverte." }
        do {
            let credentials = try await OnePassword.shared.credentials(for: item)
            let filled = await tab.fillLogin(username: credentials.username, password: credentials.password,
                                             totp: credentials.totp)
            OnePassword.shared.remember(item, tab: tab.id, url: tab.url)
            showPasswords = false
            if filled.isEmpty {
                show(toast: "Aucun champ de connexion trouvé sur la page")
            } else {
                show(toast: "1Password : " + filled.joined(separator: ", ") + " rempli" + (filled.count > 1 ? "s" : "")
                     + (filled.contains("mot de passe") ? "" : " — ⇧⌘L sur la page suivante"))
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func show(toast message: String) {
        toastTask?.cancel()
        toast = message
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }

    // MARK: - Rechercher dans la page

    func showFind() {
        findVisible = true
        findFocusToken += 1
    }

    func hideFind() {
        findVisible = false
        findMatches = nil
        activeTab?.clearFindSelection()
    }

    func findNext(backwards: Bool = false) {
        guard let tab = activeTab, !findQuery.isEmpty else { return }
        if !findVisible { showFind() }
        tab.find(findQuery, backwards: backwards) { _ in }
    }

    /// Pendant la frappe : compte les occurrences et va à la première.
    func findAsYouType() async {
        guard findVisible, let tab = activeTab else { return }
        guard !findQuery.isEmpty else {
            findMatches = nil
            tab.clearFindSelection()
            return
        }
        let query = findQuery
        let count = await tab.countMatches(query)
        guard query == findQuery else { return }
        findMatches = count
        if count > 0 { tab.find(query) { _ in } }
    }

    func togglePinnedCollapsed() {
        spaces[spaceIndex].pinnedCollapsed.toggle()
        save()
    }

    // MARK: - Barre de commande

    func openCommandBar(_ mode: CommandBarMode) {
        let initial = mode == .editCurrent ? (currentTab?.url?.absoluteString ?? "") : ""
        commandBar = CommandBarRequest(mode: mode, initial: initial)
    }

    func perform(_ kind: OmniItem.Kind, mode: CommandBarMode) {
        commandBar = nil
        if mode == .newFavorite {
            let tab: BrowserTab
            switch kind {
            case .go(let url): tab = openTab(url: url)
            case .search(let query): tab = openTab(url: Omnibox.searchURL(query))
            case .switchTo(let existing): tab = existing
            }
            if !isEssential(tab) { toggleEssential(tab) }
            select(tab)
            return
        }
        switch kind {
        case .go(let url):
            go(to: url, mode: mode)
        case .search(let query):
            go(to: Omnibox.searchURL(query), mode: mode)
        case .switchTo(let tab):
            select(tab)
        }
    }

    private func go(to url: URL, mode: CommandBarMode) {
        if let tab = currentTab, mode == .editCurrent || tab.url == nil {
            tab.load(url)
            save()
        } else {
            openTab(url: url)
        }
    }

    /// ⌘S : mode compact (barre masquée, visible au survol du bord).
    func toggleSidebar() { layout.toggleCompact() }

    // MARK: - Historique

    func recordVisit(url: URL, title: String, from tab: BrowserTab) {
        guard let scheme = url.scheme, scheme.hasPrefix("http") else { return }
        let profile = profileID(for: tab)
        if let i = history.firstIndex(where: { entry in entry.url == url && entry.profile == profile }) {
            history[i].visits += 1
            history[i].last = Date()
            if !title.isEmpty { history[i].title = title }
        } else {
            history.append(HistoryEntry(url: url, title: title, visits: 1, last: Date(), profile: profile))
            if history.count > Self.maxHistory {
                history.sort { a, b in a.last > b.last }
                history.removeLast(history.count - Self.maxHistory)
            }
        }
    }

    /// Historique de la session de l'espace affiché seulement.
    func searchHistory(_ lowercasedQuery: String) -> [HistoryEntry] {
        let profile = space.profileID
        return history
            .filter { e in
                e.profile == profile
            }
            .filter { e in
                e.title.lowercased().contains(lowercasedQuery)
                    || e.url.absoluteString.lowercased().contains(lowercasedQuery)
            }
            .sorted { a, b in (a.visits, a.last) > (b.visits, b.last) }
    }

    // MARK: - Import depuis un autre navigateur

    func finishOnboarding() {
        UserDefaults.standard.set(true, forKey: "onboarding.done")
        withAnimation(.easeOut(duration: 0.3)) { showOnboarding = false }
        currentTab?.ensureWebView()
    }

    struct ImportOptions {
        var favoritesAndPinned = true
        var openTabs = true
        var history = true
        var archived = true
    }

    /// Lit les navigateurs choisis (hors du fil principal), puis range tout dans Vela.
    /// Les espaces de même nom sont fusionnés : on peut prendre la grille d'Arc et les onglets de Dia.
    /// Renvoie un résumé à afficher.
    func importBrowsers(_ sources: [BrowserImport.Source], options: ImportOptions) async -> String {
        let profiles = await Task.detached(priority: .userInitiated) {
            sources.flatMap { source in BrowserImport.read(source) }
        }.value
        guard !profiles.isEmpty else { return "Rien n'a pu être lu." }

        // Premier lancement : l'espace vide de départ laisse la place aux espaces importés.
        let startedEmpty = spaces.count == 1 && spaces[0].tabs.isEmpty && spaces[0].essentials.isEmpty
        let initialID = spaces[0].id

        var lines: [String] = []
        for profile in profiles {
            let index: Int
            if let existing = spaces.firstIndex(where: { s in
                s.name.compare(profile.name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
            }) {
                index = existing
            } else {
                let symbol = profile.name.lowercased().contains("oid") ? "briefcase.fill" : "person.fill"
                spaces.append(Space(id: UUID(), name: profile.name, symbol: symbol,
                                    color: Space.palette[(spaces.count + 1) % Space.palette.count],
                                    tabs: [], selectedTabID: nil))
                index = spaces.count - 1
            }
            if spaces[index].profileID == nil {
                spaces[index].profileID = UUID()
                for tab in spaces[index].tabs + spaces[index].essentials { reconcileSession(tab) }
            }
            let profileID = spaces[index].profileID
            var counts: [String] = []

            var known = Set((spaces[index].tabs + spaces[index].essentials).compactMap(\.url))
            if options.favoritesAndPinned {
                let room = max(0, Self.maxEssentials - spaces[index].essentials.count)
                let favorites = profile.favorites.filter { page in known.insert(page.url).inserted }.prefix(room)
                    .map { page in BrowserTab(url: page.url, title: page.title) }
                let pinned = profile.pinned.filter { page in known.insert(page.url).inserted }
                    .map { page in BrowserTab(url: page.url, title: page.title, isPinned: true) }
                for tab in favorites + pinned { tab.store = self }
                spaces[index].essentials += favorites
                let firstRegular = spaces[index].tabs.firstIndex { tab in !tab.isPinned } ?? spaces[index].tabs.count
                spaces[index].tabs.insert(contentsOf: pinned, at: firstRegular)
                if !favorites.isEmpty { counts.append("\(favorites.count) favoris") }
                if !pinned.isEmpty { counts.append("\(pinned.count) épinglés") }
            }
            if options.openTabs {
                let open = profile.open.filter { page in known.insert(page.url).inserted }
                    .map { page in BrowserTab(url: page.url, title: page.title) }
                for tab in open { tab.store = self }
                spaces[index].tabs.append(contentsOf: open)
                if !open.isEmpty { counts.append("\(open.count) onglets") }
            }
            if options.history {
                var visited = Set(history.filter { e in e.profile == profileID }.map(\.url))
                let visits = profile.history.filter { v in visited.insert(v.url).inserted }
                history += visits.map { v in
                    HistoryEntry(url: v.url, title: v.title, visits: v.visits, last: v.last, profile: profileID)
                }
                if !visits.isEmpty { counts.append("\(visits.count) pages d'historique") }
            }
            if options.archived {
                var archivedURLs = Set(archive.map(\.url))
                let archived = profile.archived.filter { item in archivedURLs.insert(item.page.url).inserted }
                archive += archived.map { item in
                    ArchivedTab(url: item.page.url, title: item.page.title, spaceID: spaces[index].id,
                                date: item.date, automatic: true)
                }
                if !archived.isEmpty { counts.append("\(archived.count) archivés") }
            }
            lines.append("« \(spaces[index].name) » : " + (counts.isEmpty ? "déjà à jour" : counts.joined(separator: ", ")))
        }

        if startedEmpty, spaces.count > 1, let i = spaces.firstIndex(where: { s in s.id == initialID }),
           spaces[i].tabs.isEmpty, spaces[i].essentials.isEmpty {
            spaces.remove(at: i)
            spaceIndex = 0
        }
        spaceIndex = min(spaceIndex, spaces.count - 1)
        currentTab?.ensureWebView()

        archive.sort { a, b in a.date > b.date }
        if archive.count > Self.maxArchive { archive.removeLast(archive.count - Self.maxArchive) }
        if history.count > Self.maxHistory {
            history.sort { a, b in a.last > b.last }
            history.removeLast(history.count - Self.maxHistory)
        }
        save()
        saveHistory()
        return lines.joined(separator: "\n")
    }

    // MARK: - Veille et sauvegarde

    /// Surveillance de la mémoire du Mac (gardée en vie tant que le store existe).
    private var memoryPressure: DispatchSourceMemoryPressure?

    /// Manque de mémoire : tous les onglets cachés passent en veille, sans attendre leur délai
    /// (sauf ceux qui jouent un son, une vidéo, ou utilisent la caméra ou le micro).
    private func relieveMemoryPressure() {
        let visible = Set([currentTab?.id, splitTabs?.left.id, splitTabs?.right.id].compactMap { $0 })
        for tab in allTabs where !visible.contains(tab.id) && !tab.isHibernated {
            Task { await tab.hibernateIfIdle() }
        }
    }

    private func tick() {
        let now = Date()
        // Pages à l'écran : l'onglet affiché, et l'autre moitié de l'écran partagé.
        let visible = Set([currentTab?.id, splitTabs?.left.id, splitTabs?.right.id].compactMap { $0 })
        for tab in allTabs where !visible.contains(tab.id) && !tab.isHibernated
            && now.timeIntervalSince(tab.lastActive) > hibernateAfter {
            Task { await tab.hibernateIfIdle() }
        }
        archiveIdleTabs(now: now)
        save()
        saveHistory()
    }

    private func saveHistory() {
        guard historyChanged else { return }
        historyChanged = false
        SessionStore.write(history, "history.json")
    }

    func save() {
        let snapTab = { (t: BrowserTab) -> TabSnap? in
            t.url == nil ? nil : TabSnap(id: t.id, url: t.url, title: t.title, pinned: t.isPinned,
                                         state: t.currentState, lastActive: t.lastActive)
        }
        let snap = SessionSnap(
            spaces: spaces.map { s in
                SpaceSnap(id: s.id, name: s.name, symbol: s.symbol, color: s.color,
                          tabs: s.tabs.compactMap(snapTab),
                          selected: s.selectedTabID,
                          pinnedCollapsed: s.pinnedCollapsed,
                          profile: s.profileID,
                          essentials: s.essentials.compactMap(snapTab),
                          split: s.split)
            },
            spaceIndex: spaceIndex,
            essentials: nil)
        SessionStore.write(snap, "session.json")
        SessionStore.write(archive, "archive.json")
    }

    // MARK: - Utilitaires

    private func inform(_ message: String, detail: String) {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = detail
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    private func confirm(_ message: String, detail: String, action: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = detail
        alert.addButton(withTitle: action)
        alert.addButton(withTitle: "Annuler")
        return alert.runModal() == .alertFirstButtonReturn
    }
}
