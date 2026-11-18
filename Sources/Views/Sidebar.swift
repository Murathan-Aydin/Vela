import AppKit
import SwiftUI

/// Barre latérale, organisée comme celles d'Arc et de Zen :
///
///   haut      feux de la fenêtre, précédent / suivant / recharger, adresse
///   favoris   grille d'apps favorites, propre à chaque espace       (#zen-essentials)
///   espace    en-tête (icône + nom) → épinglés (repliables)              (<zen-workspace>)
///             → séparateur « Effacer » → nouvel onglet → onglets
///   pied      téléchargements, espaces, « + »                            (#zen-sidebar-foot-buttons)
///
/// Les onglets se glissent d'une zone à l'autre : vers les favoris, au-dessus du séparateur
/// pour les épingler, ou dans la liste pour les réordonner.
struct Sidebar: View {
    @EnvironmentObject private var store: BrowserStore
    @EnvironmentObject private var layout: SidebarLayout
    /// Barre au bord gauche de la fenêtre (ancrée ou flottante) : comme Dia, elle porte les feux dans son en-tête.
    var holdsLights = false

    var body: some View {
        Group {
            if layout.expanded {
                ExpandedSidebar(holdsLights: holdsLights)
            } else {
                CollapsedSidebar()
            }
        }
        // Glisser à deux doigts sur la barre : espace suivant / précédent (ZenSpacesSwipe).
        .background(SpaceSwipeArea { offset in
            withAnimation(.spring(duration: 0.3)) { store.selectSpace(offset: offset) }
        })
    }
}

// MARK: - Barre étendue

struct ExpandedSidebar: View {
    @EnvironmentObject private var store: BrowserStore
    @EnvironmentObject private var layout: SidebarLayout
    /// Barre au bord gauche de la fenêtre : son en-tête porte les boutons de la fenêtre (comme Arc).
    let holdsLights: Bool

    /// Mesures d'Arc, depuis le bord de la barre (ancrée ou flottante) : marge de 8 pt, bouton rouge à 19 pt
    /// du bord et à 23,5 pt du haut, boutons de l'en-tête de 31 pt, champ d'adresse de 34 pt.
    static let padding: CGFloat = 8
    /// Support des boutons de la fenêtre : à 8 pt du bord, son bouton rouge tombe à 19 pt.
    static let lightsLeading: CGFloat = padding
    static let headerHeight: CGFloat = 2 * BrowserView.chromeCenter
    static let headerButtonSide: CGFloat = 31

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // En-tête : boutons de la fenêtre, bouton de la barre latérale, puis précédent / suivant / recharger
            // à droite. Sans les boutons de la fenêtre (plein écran), le bouton de la barre prend leur place.
            HStack(spacing: 0) {
                if holdsLights {
                    WindowLights()
                        .frame(width: WindowButtons.holderSize.width, height: WindowButtons.holderSize.height)
                }
                IconButton(symbol: layout.onRight ? "sidebar.right" : "sidebar.left",
                           help: layout.compact ? "Ancrer la barre latérale (⌘S)" : "Masquer la barre latérale (⌘S)",
                           side: Self.headerButtonSide, cornerRadius: 8, iconSize: 15, weight: .regular) {
                    store.toggleSidebar()
                }
                Spacer(minLength: 0)
                if let tab = store.currentTab {
                    // Barre étroite : boutons plus petits, puis sans « recharger ». L'en-tête n'élargit jamais la barre.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 3) {
                            NavButtons(tab: tab, side: Self.headerButtonSide, cornerRadius: 8, arrows: true)
                        }
                        HStack(spacing: 0) { NavButtons(tab: tab, side: 24, arrows: true) }
                        HStack(spacing: 0) { NavButtons(tab: tab, side: 24, showsReload: false, arrows: true) }
                    }
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .frame(height: Self.headerHeight)

            AddressPill(fillsWidth: true)

            FavoritesGrid()
                .padding(.top, 9)

            SpaceSection()
                .id(store.space.id)
                .transition(.asymmetric(
                    insertion: .offset(x: CGFloat(store.spaceDirection) * 24).combined(with: .opacity),
                    removal: .opacity))
                .padding(.top, 15)

            Footer()
        }
        .padding(.horizontal, Self.padding)
        .padding(.bottom, 8)
        .animation(.spring(duration: 0.3), value: store.spaceIndex)
    }
}

/// Grille des favoris (Essentials de Zen, Favorites d'Arc), propre à chaque espace.
/// Comme Arc : 3 colonnes, tuiles de 46 pt de haut, 8 pt d'écart.
struct FavoritesGrid: View {
    @EnvironmentObject private var store: BrowserStore
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 3)

    var body: some View {
        if store.essentials.isEmpty {
            FavoritesPlaceholder()
        } else {
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(store.essentials) { tab in
                    FavoriteTile(tab: tab)
                }
            }
            .tabDrop(.favorites)
            .animation(.spring(duration: 0.25), value: store.essentials.map(\.id))
        }
    }
}

/// Grille vide : on y glisse un onglet, ou on clique pour taper l'adresse d'un favori.
struct FavoritesPlaceholder: View {
    @EnvironmentObject private var store: BrowserStore
    @State private var targeted = false

    var body: some View {
        Button {
            store.openCommandBar(.newFavorite)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "star")
                Text("Glisse un onglet ici, ou clique pour ajouter une app favorite")
                    .multilineTextAlignment(.leading)
                    .lineLimit(2)
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 46)
            .background {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(targeted ? 0.1 : 0.03))
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(targeted ? 0.5 : 0.18),
                                  style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .dropDestination(for: String.self) { items, _ in
            withAnimation(.spring(duration: 0.25)) { store.drop(items, into: .favorites) }
        } isTargeted: { targeted = $0 }
    }
}

struct FavoriteTile: View {
    @EnvironmentObject private var store: BrowserStore
    @ObservedObject var tab: BrowserTab
    @State private var hover = false

    var body: some View {
        let selected = store.space.selectedTabID == tab.id
        let accent = Color(hex: store.space.color)
        Button {
            store.select(tab)
        } label: {
            // Comme Arc : tuile sélectionnée claire, bordée de la couleur de l'espace.
            Favicon(url: tab.url, size: 20)
                .opacity(tab.isHibernated && !selected ? 0.6 : 1)
                .frame(maxWidth: .infinity, minHeight: 46)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(selected ? Color.white.opacity(0.82) : Color.primary.opacity(hover ? 0.11 : 0.07)))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(selected ? accent.opacity(0.9) : Color.primary.opacity(0.04),
                                  lineWidth: selected ? 2 : 1))
                .shadow(color: selected ? .black.opacity(0.15) : .clear, radius: 3, y: 1)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(tab.displayTitle)
        .accessibilityLabel(tab.displayTitle)
        .contextMenu { TabMenu(tab: tab) }
        .tabDrag(tab)
        .tabPreviewOnHover(tab)
        .tabDrop(.favorites, before: tab, vertical: true)
    }
}

/// Contenu d'un espace : en-tête, épinglés, séparateur, nouvel onglet, onglets.
struct SpaceSection: View {
    @EnvironmentObject private var store: BrowserStore

    var body: some View {
        let pinned = store.pinnedTabs
        let regular = store.regularTabs
        VStack(alignment: .leading, spacing: 2) {
            SpaceHeader(hasPinned: !pinned.isEmpty)
                .tabDrop(.pinned)

            ScrollView {
                // 35 pt + 6 pt : le pas des onglets d'Arc
                LazyVStack(spacing: 6) {
                    if !store.space.pinnedCollapsed {
                        ForEach(pinned) { tab in
                            TabRow(tab: tab)
                                .tabDrop(.pinned, before: tab)
                        }
                    }
                    // Déposer sur le séparateur : épingler (comme la ligne d'Arc).
                    TabsSeparator(canClear: !regular.isEmpty)
                        .tabDrop(.pinned)
                    NewTabRow()
                        .tabDrop(.regular)
                    ForEach(regular) { tab in
                        TabRow(tab: tab)
                            .tabDrop(.regular, before: tab)
                    }
                    // Zone vide sous les onglets : déposer en fin de liste
                    Color.clear
                        .frame(height: 80)
                        .contentShape(Rectangle())
                        .tabDrop(.regular, atEnd: true)
                }
                .animation(.spring(duration: 0.25), value: store.space.tabs.map(\.id))
            }
            .scrollIndicators(.never)
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

/// En-tête de l'espace : au survol, l'icône devient un chevron qui replie les épinglés (nsZenCollapsiblePins).
struct SpaceHeader: View {
    @EnvironmentObject private var store: BrowserStore
    let hasPinned: Bool
    @State private var hover = false

    var body: some View {
        let space = store.space
        let showChevron = hover && hasPinned
        HStack(spacing: 6) {
            Button {
                guard hasPinned else { return }
                withAnimation(.easeOut(duration: 0.2)) { store.togglePinnedCollapsed() }
            } label: {
                HStack(spacing: 8) {
                    ZStack {
                        Image(systemName: space.symbol)
                            .foregroundStyle(Color(hex: space.color))
                            .opacity(showChevron ? 0 : 1)
                        Image(systemName: "chevron.down")
                            .rotationEffect(.degrees(space.pinnedCollapsed ? -90 : 0))
                            .opacity(showChevron ? 1 : 0)
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 16)
                    Text(space.name)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    if space.profileID != nil {
                        Image(systemName: "person.crop.circle")
                            .font(.system(size: 10))
                            .help("Session séparée : comptes, cookies et historique propres à cet espace")
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(hasPinned ? (space.pinnedCollapsed ? "Déplier les onglets épinglés" : "Replier les onglets épinglés") : space.name)

            Menu {
                SpaceMenu(index: store.spaceIndex)
            } label: {
                Image(systemName: "ellipsis")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .opacity(hover ? 1 : 0)
            .help("Options de l'espace")
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 7)
        .frame(height: 30)
        .onHover { hover = $0 }
        .contextMenu { SpaceMenu(index: store.spaceIndex) }
    }
}

/// Séparateur entre épinglés et onglets, avec « Effacer » qui ferme les onglets non épinglés.
struct TabsSeparator: View {
    @EnvironmentObject private var store: BrowserStore
    let canClear: Bool

    var body: some View {
        HStack(spacing: 6) {
            Rectangle()
                .fill(Color.primary.opacity(0.12))
                .frame(height: 1)
            if canClear {
                Button {
                    withAnimation(.easeOut(duration: 0.2)) { store.closeUnpinnedTabs() }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "arrow.down")
                        Text("Effacer")
                    }
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Fermer les onglets non épinglés")
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 24)
        .contentShape(Rectangle())
    }
}

struct SpaceMenu: View {
    @EnvironmentObject private var store: BrowserStore
    let index: Int

    var body: some View {
        Button("Modifier l'espace…") { store.editSpace(at: index) }
        Toggle("Session séparée (comptes et cookies propres)", isOn: Binding(
            get: { store.spaces.indices.contains(index) && store.spaces[index].profileID != nil },
            set: { on in store.setSeparateSession(on, at: index) }))
        Button("Nouvel espace…") { store.newSpace() }
        Divider()
        Button("Onglets archivés…") { store.showArchive = true }
        if store.spaces.count > 1 {
            Divider()
            Button("Supprimer l'espace…") { store.removeSpace(at: index) }
        }
    }
}

/// Réglages de la barre (clic droit sur le pied, et menu Présentation).
struct SidebarLayoutMenu: View {
    @EnvironmentObject private var layout: SidebarLayout

    var body: some View {
        Toggle("Barre latérale étendue", isOn: $layout.expanded)
        Toggle("Mode compact", isOn: $layout.compact)
        Toggle("Barre latérale à droite", isOn: $layout.onRight)
    }
}

// MARK: - Glisser-déposer

/// Rend une vue « déposable » : un onglet ou un lien glissé dessus est rangé dans `zone`,
/// devant `before` s'il est donné. Un trait indique où il va s'insérer.
struct TabDropModifier: ViewModifier {
    @EnvironmentObject private var store: BrowserStore
    let zone: TabDropZone
    let before: BrowserTab?
    let atEnd: Bool
    let vertical: Bool
    @State private var targeted = false

    func body(content: Content) -> some View {
        content
            .overlay(alignment: vertical ? .leading : .top) {
                if targeted {
                    Capsule()
                        .fill(Color.accentColor)
                        .frame(width: vertical ? 3 : nil, height: vertical ? nil : 2)
                        .offset(x: vertical ? -4 : 0, y: vertical ? 0 : -1)
                        .allowsHitTesting(false)
                }
            }
            .dropDestination(for: String.self) { items, _ in
                withAnimation(.spring(duration: 0.25)) {
                    store.drop(items, into: zone, before: before, atEnd: atEnd)
                }
            } isTargeted: { targeted = $0 }
    }
}

extension View {
    /// Rend un onglet glissable (barre latérale, favoris, page pour l'écran partagé).
    /// Le store retient l'onglet glissé dès le début du geste : la page n'a pas à lire le presse-papiers du glisser
    /// (SwiftUI ne fournit son contenu qu'à la demande, sur le fil principal : le lire pendant le geste bloquait Vela).
    func tabDrag(_ tab: BrowserTab) -> some View {
        modifier(TabDragModifier(tab: tab))
    }

    func tabPreviewOnHover(_ tab: BrowserTab) -> some View {
        modifier(TabPreviewModifier(tab: tab))
    }

    func tabDrop(_ zone: TabDropZone, before: BrowserTab? = nil, atEnd: Bool = false, vertical: Bool = false) -> some View {
        modifier(TabDropModifier(zone: zone, before: before, atEnd: atEnd, vertical: vertical))
    }
}

/// Aperçu au survol (comme Zen) : la souris reste un instant sur l'onglet, sa carte apparaît à côté de la barre.
struct TabPreviewModifier: ViewModifier {
    @EnvironmentObject private var store: BrowserStore
    let tab: BrowserTab
    @State private var frame: CGRect = .zero
    @State private var task: Task<Void, Never>?

    /// Délai de Zen avant l'aperçu.
    static let delay: Duration = .milliseconds(550)

    func body(content: Content) -> some View {
        content
            .background(GeometryReader { geo in
                Color.clear
                    .onAppear { frame = geo.frame(in: .named(BrowserView.space)) }
                    .onChange(of: geo.frame(in: .named(BrowserView.space))) { _, value in frame = value }
            })
            .onHover { inside in
                task?.cancel()
                if inside {
                    task = Task {
                        try? await Task.sleep(for: Self.delay)
                        guard !Task.isCancelled else { return }
                        withAnimation(.easeOut(duration: 0.15)) { store.showTabPreview(tab, rowFrame: frame) }
                    }
                } else {
                    withAnimation(.easeOut(duration: 0.12)) { store.hideTabPreview(tab) }
                }
            }
            .onDisappear {
                task?.cancel()
                store.hideTabPreview(tab)
            }
    }
}

struct TabDragModifier: ViewModifier {
    @EnvironmentObject private var store: BrowserStore
    let tab: BrowserTab

    func body(content: Content) -> some View {
        content.onDrag {
            store.beginTabDrag(tab)
            return NSItemProvider(object: tab.id.uuidString as NSString)
        } preview: {
            DragPreview(tab: tab)
        }
    }
}

/// Aperçu affiché sous le curseur pendant qu'on glisse un onglet.
struct DragPreview: View {
    @ObservedObject var tab: BrowserTab

    var body: some View {
        HStack(spacing: 8) {
            Favicon(url: tab.url, size: 16)
            Text(tab.displayTitle)
                .font(.system(size: 13))
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .frame(width: 200, height: 32, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

// MARK: - Pied de la barre

struct Footer: View {
    @EnvironmentObject private var store: BrowserStore

    var body: some View {
        HStack(spacing: 2) {
            // Téléchargements en bas à gauche (toujours au même endroit, en fenêtre comme en plein écran).
            DownloadsButton(downloads: store.downloads)
            // Toutes les icônes d'espaces si elles tiennent, sinon un menu : la barre ne déborde jamais.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 2) {
                    Spacer(minLength: 0)
                    ForEach(Array(store.spaces.enumerated()), id: \.element.id) { index, space in
                        SpaceIcon(index: index, space: space)
                    }
                    Spacer(minLength: 0)
                }
                HStack {
                    Spacer(minLength: 0)
                    SpacePicker()
                    Spacer(minLength: 0)
                }
            }
            .frame(maxWidth: .infinity)
            CreateNewMenu()
        }
        .frame(height: 28)
        .contextMenu { SidebarLayoutMenu() }
    }
}

struct SpaceIcon: View {
    @EnvironmentObject private var store: BrowserStore
    let index: Int
    let space: Space

    var body: some View {
        let selected = index == store.spaceIndex
        Button {
            withAnimation(.spring(duration: 0.3)) { store.selectSpace(index) }
        } label: {
            Image(systemName: space.symbol)
                .font(.system(size: selected ? 12 : 10))
                .frame(width: 24, height: 26)
                .foregroundStyle(selected ? Color(hex: space.color) : Color.secondary.opacity(0.7))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help(index < 5 ? "\(space.name) (⌃\(index + 1))" : space.name)
        .accessibilityLabel(space.name)
        .contextMenu { SpaceMenu(index: index) }
        // Déposer un onglet sur l'icône d'un espace : il y part.
        .dropDestination(for: String.self) { items, _ in
            var moved = false
            for item in items {
                if let id = UUID(uuidString: item), let tab = store.allTabs.first(where: { other in other.id == id }) {
                    store.move(tab, toSpace: index)
                    moved = true
                }
            }
            return moved
        }
    }
}

/// Liste déroulante des espaces : quand les icônes ne tiennent pas, et dans la barre réduite.
struct SpacePicker: View {
    @EnvironmentObject private var store: BrowserStore

    var body: some View {
        Menu {
            ForEach(Array(store.spaces.enumerated()), id: \.element.id) { index, space in
                Button {
                    withAnimation(.spring(duration: 0.3)) { store.selectSpace(index) }
                } label: {
                    Label(space.name, systemImage: index == store.spaceIndex ? "checkmark" : space.symbol)
                }
            }
            Divider()
            Button("Nouvel espace…") { store.newSpace() }
        } label: {
            Image(systemName: store.space.symbol)
                .foregroundStyle(Color(hex: store.space.color))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Espaces")
    }
}

/// « + » : nouvel onglet, nouvelle app favorite ou nouvel espace (zen-create-new-button).
struct CreateNewMenu: View {
    @EnvironmentObject private var store: BrowserStore

    var body: some View {
        Menu {
            Button("Nouvel onglet") { store.openCommandBar(.newTab) }
            Button("Nouvelle app favorite…") { store.openCommandBar(.newFavorite) }
            Button("Nouvel espace…") { store.newSpace() }
        } label: {
            Image(systemName: "plus")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .frame(width: 26, height: 26)
        .help("Nouvel onglet, app favorite ou espace")
    }
}

// MARK: - Barre réduite (icônes seules)

struct CollapsedSidebar: View {
    @EnvironmentObject private var store: BrowserStore
    @EnvironmentObject private var layout: SidebarLayout

    var body: some View {
        let pinned = store.space.pinnedCollapsed ? [] : store.pinnedTabs
        VStack(spacing: 6) {
            ScrollView {
                VStack(spacing: 4) {
                    ForEach(store.essentials) { tab in IconTab(tab: tab) }
                    if !store.essentials.isEmpty { Divider().padding(.horizontal, 8) }
                    ForEach(pinned) { tab in IconTab(tab: tab) }
                    if !pinned.isEmpty { Divider().padding(.horizontal, 8) }
                    IconButton(symbol: "plus", help: "Nouvel onglet (⌘T)") {
                        store.openCommandBar(.newTab)
                    }
                    .frame(height: 34)
                    ForEach(store.regularTabs) { tab in IconTab(tab: tab) }
                }
                .padding(.top, 4)
            }
            .scrollIndicators(.never)

            VStack(spacing: 4) {
                SpacePicker()
                    .frame(width: 26, height: 26)
                IconButton(symbol: layout.onRight ? "sidebar.right" : "sidebar.left",
                           help: "Étendre la barre latérale (⌥⌘S)") {
                    withAnimation(.spring(duration: 0.25)) { layout.toggleExpanded() }
                }
            }
            .contextMenu { SidebarLayoutMenu() }
        }
        .padding(.horizontal, 6)
        .padding(.bottom, 10)
    }
}

struct IconTab: View {
    @EnvironmentObject private var store: BrowserStore
    @ObservedObject var tab: BrowserTab
    @State private var hover = false

    var body: some View {
        let selected = store.space.selectedTabID == tab.id
        Button {
            store.select(tab)
        } label: {
            Favicon(url: tab.url, size: 16)
                .opacity(tab.isHibernated && !selected ? 0.5 : 1)
                .frame(width: 42, height: 34)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(selected ? Color.primary.opacity(0.14) : hover ? Color.primary.opacity(0.06) : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(tab.displayTitle)
        .accessibilityLabel(tab.displayTitle)
        .contextMenu { TabMenu(tab: tab) }
        .tabDrag(tab)
    }
}

// MARK: - Éléments communs

struct NavButtons: View {
    @ObservedObject var tab: BrowserTab
    var side: CGFloat = 26
    var cornerRadius: CGFloat = 6
    var showsReload = true
    /// En-tête de la barre latérale : flèches d'Arc (← → ↻) ; barre du haut : chevrons.
    var arrows = false

    var body: some View {
        let iconSize: CGFloat = arrows ? 15 : 13
        let weight: Font.Weight = arrows ? .regular : .medium
        IconButton(symbol: arrows ? "arrow.left" : "chevron.left", help: "Précédent (⌘[)", disabled: !tab.canGoBack,
                   side: side, cornerRadius: cornerRadius, iconSize: iconSize, weight: weight) { tab.goBack() }
        IconButton(symbol: arrows ? "arrow.right" : "chevron.right", help: "Suivant (⌘])", disabled: !tab.canGoForward,
                   side: side, cornerRadius: cornerRadius, iconSize: iconSize, weight: weight) { tab.goForward() }
        if showsReload {
            if tab.isLoading {
                IconButton(symbol: "xmark", help: "Arrêter",
                           side: side, cornerRadius: cornerRadius, iconSize: iconSize, weight: weight) { tab.stop() }
            } else {
                IconButton(symbol: "arrow.clockwise", help: "Recharger (⌘R)",
                           side: side, cornerRadius: cornerRadius, iconSize: iconSize, weight: weight) { tab.reload() }
            }
        }
    }
}

/// L'adresse de l'onglet : en haut de la barre latérale (comme Arc), ou au centre de la barre du haut.
/// Clic ou ⌘L pour la modifier.
struct AddressPill: View {
    @EnvironmentObject private var store: BrowserStore
    /// Dans la barre latérale (Arc) : toute la largeur, 34 pt de haut, domaine seul, puis 1Password, copier le lien
    /// et les contrôles du site.
    var fillsWidth = false

    var body: some View {
        let hasPage = store.currentTab?.url != nil
        Button {
            store.openCommandBar(.editCurrent)
        } label: {
            Group {
                if let tab = store.currentTab {
                    AddressLabel(tab: tab, showsIcon: !fillsWidth)
                } else {
                    Text("Rechercher ou saisir une adresse").foregroundStyle(.secondary)
                }
            }
            .font(.system(size: fillsWidth ? 13.5 : 13, weight: .medium))
            .padding(.horizontal, 12)
            // Place des boutons posés à droite du champ
            .padding(.trailing, hasPage ? (fillsWidth ? 90 : 66) : 0)
            .frame(maxWidth: fillsWidth ? .infinity : nil, alignment: fillsWidth ? .leading : .center)
            .frame(width: fillsWidth ? nil : 520, height: fillsWidth ? 34 : 28)
            .background(Color.primary.opacity(fillsWidth ? 0.08 : 0.07),
                        in: RoundedRectangle(cornerRadius: fillsWidth ? 10 : 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Modifier l'adresse (⌘L)")
        .overlay(alignment: .trailing) {
            // Clé 1Password, copier le lien (Arc seulement) et contrôles du site (partager, capturer, bloqueur…)
            if let tab = store.currentTab, tab.url != nil {
                HStack(spacing: 0) {
                    PasswordsButton()
                    if fillsWidth { CopyLinkButton(side: 22) }
                    AssistantButton(assistant: store.assistant)
                    SiteControlsButton(tab: tab)
                }
                .padding(.trailing, 5)
            }
        }
    }
}

/// ✦ dans le champ d'adresse : ouvre ou ferme l'assistant (⌘J). Il s'allume quand le panneau est ouvert.
struct AssistantButton: View {
    @ObservedObject var assistant: Assistant

    var body: some View {
        Button {
            assistant.toggle()
        } label: {
            Image(systemName: "sparkles")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(assistant.isOpen ? Color.white : Color.secondary)
                .frame(width: 20, height: 20)
                .background(Circle().fill(assistant.isOpen ? AssistantPanel.violet : Color.clear))
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Ouvrir / fermer l'assistant (⌘J)")
    }
}

struct AddressLabel: View {
    @ObservedObject var tab: BrowserTab
    /// Cadenas ou globe devant l'adresse (barre du haut). Arc n'affiche que le domaine.
    var showsIcon = true

    var body: some View {
        HStack(spacing: 6) {
            if !showsIcon {
                EmptyView()
            } else if tab.isLoading {
                ProgressView().controlSize(.mini)
            } else {
                Image(systemName: tab.url?.scheme == "https" ? "lock.fill" : "globe")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            Text(tab.url.map(Self.short) ?? "Nouvel onglet")
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    static func short(_ url: URL) -> String {
        let host = url.host ?? url.absoluteString
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}

struct NewTabRow: View {
    @EnvironmentObject private var store: BrowserStore
    @State private var hover = false

    var body: some View {
        Button {
            store.openCommandBar(.newTab)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "plus").frame(width: 16)
                Text("Nouvel onglet")
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text("⌘T").foregroundStyle(.tertiary).opacity(hover ? 1 : 0)
            }
            .font(.system(size: 13.5, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 9)
            .frame(height: 35)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(hover ? Color.primary.opacity(0.06) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

struct TabRow: View {
    @EnvironmentObject private var store: BrowserStore
    @ObservedObject var tab: BrowserTab
    @State private var hover = false

    var body: some View {
        // Écran partagé affiché : les deux onglets sont en surbrillance, comme dans Arc.
        let selected = store.space.selectedTabID == tab.id
            || store.splitTabs.map { pair in pair.left === tab || pair.right === tab } == true
        HStack(spacing: 10) {
            Favicon(url: tab.url, size: 16)
                .opacity(tab.isHibernated && !selected ? 0.6 : 1)
            Text(tab.displayTitle)
                .font(.system(size: 13.5, weight: .medium))
                .lineLimit(1)
                // Onglet en veille : titre grisé
                .foregroundStyle(tab.isHibernated && !selected ? Color.secondary : Color.primary)
            Spacer(minLength: 4)
            if store.isSplit(tab) && !hover {
                Image(systemName: "rectangle.split.2x1")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .help("Écran partagé")
            }
            if hover || selected {
                Button {
                    store.close(tab)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Fermer l'onglet")
            }
        }
        .padding(.horizontal, 9)
        .frame(height: 35)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(selected ? Color.primary.opacity(0.14) : hover ? Color.primary.opacity(0.06) : .clear))
        .shadow(color: selected ? .black.opacity(0.12) : .clear, radius: 2, y: 1)
        .contentShape(Rectangle())
        .onTapGesture { store.select(tab) }
        .onHover { hover = $0 }
        .help(tab.url.map { url in "\(tab.displayTitle)\n\(AddressLabel.short(url))" } ?? tab.displayTitle)
        .accessibilityAddTraits(.isButton)
        .contextMenu { TabMenu(tab: tab) }
        .tabDrag(tab)
        .tabPreviewOnHover(tab)
    }
}

struct TabMenu: View {
    @EnvironmentObject private var store: BrowserStore
    let tab: BrowserTab

    var body: some View {
        let favorite = store.isEssential(tab)
        if favorite {
            Button("Retirer des favoris") { store.toggleEssential(tab) }
        } else {
            Button("Ajouter aux favoris") { store.toggleEssential(tab) }
                .disabled(tab.url == nil || store.essentials.count >= BrowserStore.maxEssentials)
            Button(tab.isPinned ? "Désépingler" : "Épingler") { store.togglePin(tab) }
        }
        Button("Copier le lien") { store.copyURL(of: tab) }
            .disabled(tab.url == nil)
        if store.isSplit(tab) {
            Button("Quitter l'écran partagé") { store.unsplit() }
        } else if let current = store.currentTab, current !== tab {
            Button("Ouvrir en écran partagé avec l'onglet affiché") { store.split(with: tab) }
        }
        Button("Mettre en veille") { tab.hibernate() }
            .disabled(tab.isHibernated || store.currentTab === tab)
        if !favorite && store.spaces.count > 1 {
            Menu("Déplacer vers") {
                ForEach(store.spaces.indices, id: \.self) { index in
                    if index != store.spaceIndex {
                        Button(store.spaces[index].name) { store.move(tab, toSpace: index) }
                    }
                }
            }
        }
        Divider()
        Button(favorite ? "Décharger l'onglet" : "Fermer l'onglet") { store.close(tab) }
    }
}

struct DownloadsButton: View {
    @ObservedObject var downloads: DownloadManager
    @State private var open = false

    var body: some View {
        IconButton(symbol: downloads.active > 0 ? "arrow.down.circle.fill" : "arrow.down.circle",
                   help: "Téléchargements") { open.toggle() }
            // Le bouton est en bas de la barre : la fenêtre s'ouvre au-dessus.
            .popover(isPresented: $open, arrowEdge: .top) {
                DownloadsPanel(downloads: downloads) { open = false }
                    .opaquePopoverBackground()
            }
    }
}

/// Téléchargements récents (comme Dia) : icône, nom, type, et loupe pour le montrer dans le Finder.
struct DownloadsPanel: View {
    @ObservedObject var downloads: DownloadManager
    let close: () -> Void

    private static var folder: URL { FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0] }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("TÉLÉCHARGEMENTS RÉCENTS")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if !downloads.finished.isEmpty {
                    Button("Effacer") { downloads.clear() }
                        .controlSize(.small)
                }
            }
            if downloads.active > 0 {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(downloads.active == 1 ? "1 téléchargement en cours" : "\(downloads.active) téléchargements en cours")
                        .font(.system(size: 12))
                }
                .padding(.vertical, 4)
            }
            if downloads.finished.isEmpty && downloads.active == 0 {
                Text("Aucun téléchargement récent")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            }
            ForEach(downloads.finished.prefix(6), id: \.self) { url in
                DownloadRow(url: url)
            }
            Divider().padding(.vertical, 2)
            Button {
                close()
                NSWorkspace.shared.open(Self.folder)
            } label: {
                HStack {
                    Text("Voir tous les téléchargements")
                    Spacer()
                    Image(systemName: "arrow.up.right")
                }
                .font(.system(size: 12))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(14)
        .frame(width: 300)
    }
}

private struct DownloadRow: View {
    let url: URL
    @State private var hover = false

    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                .resizable()
                .frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(url.lastPathComponent)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(url.pathExtension.isEmpty ? "fichier" : url.pathExtension.lowercased())
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } label: {
                Image(systemName: "magnifyingglass.circle.fill")
                    .font(.system(size: 16))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Afficher dans le Finder")
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(Color.primary.opacity(hover ? 0.08 : 0)))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        // Double-clic : ouvre le fichier
        .onTapGesture(count: 2) { NSWorkspace.shared.open(url) }
    }
}
