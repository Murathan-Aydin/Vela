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
                // Point rouge : nouveau message, notification (comme Arc).
                .overlay(alignment: .center) {
                    if tab.hasNews && !selected { NewsDot().offset(x: 13, y: 9) }
                }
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
        Button("Historique…") { store.showHistoryWindow(archive: false) }
        Button("Onglets archivés…") { store.showHistoryWindow(archive: true) }
        Button("Fermer les onglets en double") { store.closeDuplicateTabs() }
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
