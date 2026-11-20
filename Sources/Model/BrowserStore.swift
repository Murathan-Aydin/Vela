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
    /// Fenêtre supplémentaire (⌘N) : son store reprend les espaces, favoris et épinglés de la fenêtre principale,
    /// avec ses propres onglets. Elle n'enregistre pas de session (comme une nouvelle fenêtre d'Arc, elle repart
    /// de zéro) ; l'historique va dans celui de la fenêtre principale.
    let primary: BrowserStore?
    var isSecondary: Bool { primary != nil }

    @Published var spaces: [Space]
    @Published var spaceIndex: Int
    @Published var commandBar: CommandBarRequest?
    @Published var spaceEditor: SpaceEditorRequest?
    /// Sens du dernier changement d'espace (+1 : vers la droite), pour l'animation.
    @Published var spaceDirection = 1
    @Published var history: [HistoryEntry] { didSet { historyChanged = true } }
    /// L'historique pèse plusieurs Mo en JSON : on ne le réencode que s'il a changé
    /// (l'encoder chaque minute pour comparer coûtait du processeur et des dizaines de Mo de mémoire).
    var historyChanged = false
    /// Aperçu flottant d'un lien (⌥-clic, ou lien ouvert dans une nouvelle fenêtre depuis un favori ou un onglet
    /// épinglé, comme Arc) : un onglet qui n'appartient encore à aucun espace.
    @Published var peek: BrowserTab?
    /// Point de la fenêtre d'où l'aperçu surgit (là où on a cliqué), comme dans Arc.
    @Published var peekAnchor: UnitPoint = .center
    /// Barre « Rechercher dans la page » (⌘F).
    @Published var findVisible = false
    @Published var findQuery = ""
    /// Nombre d'occurrences trouvées (nil : pas encore cherché).
    @Published var findMatches: Int?
    /// Occurrence sélectionnée, à partir de 0 (« 3 sur 12 »).
    @Published var findIndex: Int?
    /// Change à chaque ⌘F, pour redonner le focus au champ s'il est déjà ouvert.
    @Published var findFocusToken = 0
    /// Onglets fermés ou archivés automatiquement, du plus récent au plus ancien.
    @Published var archive: [ArchivedTab]
    @Published var showArchive = false
    /// Règles de liens : site → espace pour les liens venus d'autres apps (Réglages > Onglets).
    @Published var linkRules: [LinkRule] = LinkRules.load() { didSet { LinkRules.save(linkRules) } }
    /// Onglet ouvert dans la fenêtre Historique & archives (⌘Y : historique, ⇧⌘A : archives).
    @Published var historyWindowShowsArchive = true
    /// Premier lancement : écran d'accueil (bienvenue, import, réglages).
    @Published var showOnboarding = !UserDefaults.standard.bool(forKey: "onboarding.done")
    /// Fichier > Importer depuis un navigateur…
    @Published var showImport = false
    /// Panneau 1Password (bouton clé de la barre d'adresse, ⇧⌘L)
    @Published var showPasswords = false
    /// Message bref en bas de la fenêtre (« Rempli avec 1Password »…)
    @Published var toast: String?
    var toastTask: Task<Void, Never>?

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
    /// Sessions des espaces, communes à toutes les fenêtres (une seule par identifiant).
    static var dataStores: [UUID: WKWebsiteDataStore] = [:]
    /// Même limite que Zen.
    static let maxEssentials = 12

    var recentlyClosed: [URL] = []
    var bag: [AnyCancellable] = []

    // Propriétés utilisées par les extensions (BrowserStore+….swift) : une extension ne peut pas en déclarer.
    /// Augmente à chaque lien copié : le bouton lien de la barre du haut s'anime (coche et « Lien copié »).
    @Published var linkCopies = 0
    /// Carte affichée à côté de la barre latérale quand la souris reste sur un onglet.
    @Published var tabPreview: TabPreviewRequest?
    /// Moitié éclairée pendant qu'on glisse un onglet sur la page.
    @Published var splitDropTarget: SplitDropTarget?
    /// Onglet en train d'être glissé depuis la barre latérale (retenu au début du geste).
    weak var draggingTab: BrowserTab?
    /// Surveillance de la mémoire du Mac (gardée en vie tant que le store existe).
    var memoryPressure: DispatchSourceMemoryPressure?

    init(primary: BrowserStore? = nil) {
        self.primary = primary
        UserDefaults.standard.register(defaults: [Self.hibernateMinutesKey: 10, Self.archiveHoursKey: 24,
                                                  BrowserTab.autoPictureInPictureKey: true])
        let makeTab = { (t: TabSnap) in
            BrowserTab(id: t.id, url: t.url, title: t.title, isPinned: t.pinned, state: t.state, lastActive: t.lastActive)
        }
        if let primary {
            // Mêmes espaces (et sessions) ; favoris et épinglés copiés, pas d'onglets ouverts.
            let copy = { (tab: BrowserTab) in BrowserTab(url: tab.url, title: tab.title, isPinned: tab.isPinned) }
            spaces = primary.spaces.map { s in
                Space(id: s.id, name: s.name, symbol: s.symbol, color: s.color,
                      tabs: s.tabs.filter(\.isPinned).map(copy), selectedTabID: nil,
                      pinnedCollapsed: s.pinnedCollapsed, profileID: s.profileID,
                      essentials: s.essentials.map(copy), split: nil)
            }
            spaceIndex = primary.spaceIndex
        } else if let snap: SessionSnap = SessionStore.read("session.json"), !snap.spaces.isEmpty {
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
        history = primary?.history ?? SessionStore.read("history.json") ?? []
        archive = primary == nil ? SessionStore.read("archive.json") ?? [] : []
        downloads = DownloadManager()

        for tab in allTabs { tab.store = self }

        // Prépare le bloqueur tout de suite (liste déjà compilée lors d'un lancement précédent).
        _ = ContentBlocker.shared
        // Extensions : elles voient la fenêtre principale et ses onglets.
        if primary == nil {
            ExtensionManager.shared.store = self
            ExtensionManager.shared.windowOpened()
            // Les onglets restaurés existent aussi pour les extensions (sinon : « Tab not found »).
            for tab in allTabs { ExtensionManager.shared.tabOpened(tab) }
            if let tab = currentTab { ExtensionManager.shared.tabActivated(tab, previous: nil) }
        }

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
        // Nouvelle fenêtre : on tape tout de suite l'adresse, comme dans Arc.
        if primary != nil { commandBar = CommandBarRequest(mode: .newTab, initial: "") }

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
    func essentialLocation(of tab: BrowserTab) -> (space: Int, index: Int)? {
        for (si, space) in spaces.enumerated() {
            if let i = space.essentials.firstIndex(where: { other in other === tab }) {
                return (si, i)
            }
        }
        return nil
    }

    func location(of tab: BrowserTab) -> (space: Int, index: Int)? {
        for (si, space) in spaces.enumerated() {
            if let ti = space.tabs.firstIndex(where: { other in other === tab }) {
                return (si, ti)
            }
        }
        return nil
    }

    // MARK: - Veille et sauvegarde

    /// Manque de mémoire : tous les onglets cachés passent en veille, sans attendre leur délai
    /// (sauf ceux qui jouent un son, une vidéo, ou utilisent la caméra ou le micro).
    func relieveMemoryPressure() {
        let visible = Set([currentTab?.id, splitTabs?.left.id, splitTabs?.right.id].compactMap { $0 })
        for tab in allTabs where !visible.contains(tab.id) && !tab.isHibernated {
            Task { await tab.hibernateIfIdle() }
        }
    }

    func tick() {
        let now = Date()
        // Pages à l'écran : l'onglet affiché, et l'autre moitié de l'écran partagé.
        let visible = Set([currentTab?.id, splitTabs?.left.id, splitTabs?.right.id].compactMap { $0 })
        // Sites autorisés à notifier (Gmail, Chat…) : éveillés, sinon plus de notifications.
        for tab in allTabs where !visible.contains(tab.id) && !tab.isHibernated
            && now.timeIntervalSince(tab.lastActive) > hibernateAfter && !WebNotifications.shared.keepsAwake(tab)
            && !((tab.isPinned || isEssential(tab)) && tab.tracksUnread) {
            Task { await tab.hibernateIfIdle() }
        }
        archiveIdleTabs(now: now)
        save()
        saveHistory()
    }

    func saveHistory() {
        guard !isSecondary, historyChanged else { return }
        historyChanged = false
        SessionStore.write(history, "history.json")
    }

    func save() {
        guard !isSecondary else { return }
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

    func inform(_ message: String, detail: String) {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = detail
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    func confirm(_ message: String, detail: String, action: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = detail
        alert.addButton(withTitle: action)
        alert.addButton(withTitle: "Annuler")
        return alert.runModal() == .alertFirstButtonReturn
    }
}
