import AppKit
import SwiftUI
import WebKit

struct BrowserView: View {
    @EnvironmentObject private var store: BrowserStore
    @EnvironmentObject private var layout: SidebarLayout
    @AppStorage(BrowserView.edgeToEdgeKey) private var edgeToEdge = false

    /// Mesures d'Arc : en-tête de la barre latérale centré à 23,5 pt du haut de la fenêtre (boutons de la fenêtre,
    /// bouton de la barre latérale, précédent / suivant / recharger), page en carte à 10 pt des bords.
    static let chromeCenter: CGFloat = 23.5
    /// Hauteur de la barre du haut (barre réduite aux icônes ou à droite) : la page commence dessous.
    static let stripHeight: CGFloat = 46
    /// Marge autour de la page (Arc : 10 pt en haut, à droite et en bas).
    static let pageInset: CGFloat = 10
    /// Barre flottante (barre latérale masquée) : écart avec les bords de la fenêtre (Arc : 5 pt).
    static let floatingInset: CGFloat = 5
    /// Réglage « Page bord à bord » : ni marge, ni coins arrondis, ni ombre autour de la page.
    static let edgeToEdgeKey = "page.edgeToEdge"
    /// Repère de la fenêtre, pour placer l'aperçu d'un onglet à côté de sa ligne.
    static let space = "browser"

    /// Comme Arc : la barre latérale étendue, à gauche, porte tout (boutons de la fenêtre, bouton de la barre,
    /// précédent / suivant / recharger, adresse) et la page monte jusqu'en haut. Pas de barre du haut, ni ancrée
    /// ni masquée (la barre flottante porte alors tout). Barre réduite aux icônes ou à droite : barre du haut.
    private var arcChrome: Bool { layout.expanded && !layout.onRight }
    /// En plein écran, comme Arc : les boutons restent à macOS (bande de la barre des menus), aucun support.
    private var sidebarHoldsLights: Bool { arcChrome && !layout.isFullScreen }
    private var stripHoldsLights: Bool { !arcChrome && !layout.isFullScreen && !layout.compact }

    var body: some View {
        ZStack(alignment: layout.onRight ? .topTrailing : .topLeading) {
            // Fond : translucide, teinté par la couleur de l'espace (comme Zen et Arc)
            ZStack {
                VisualEffect()
                LinearGradient(colors: [Color(hex: store.space.color).opacity(0.30),
                                        Color(hex: store.space.color).opacity(0.12)],
                               startPoint: .top, endPoint: .bottom)
                WindowDragArea()
            }
            .animation(.easeInOut(duration: 0.3), value: store.space.color)

            HStack(spacing: 0) {
                if layout.onRight {
                    mainColumn
                    dockedSidebar
                } else {
                    dockedSidebar
                    mainColumn
                }
            }

            if layout.compact {
                compactSidebar
            }

            if let preview = store.tabPreview {
                TabPreviewCard(request: preview, onRight: layout.onRight)
                    .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: layout.onRight ? .trailing : .leading)))
                    .zIndex(4)
            }

            if let peek = store.peek {
                // L'aperçu anime lui-même son arrivée (depuis le point de clic) ; il s'efface en fondu.
                PeekOverlay(tab: peek)
                    .id(peek.id)
                    .transition(.asymmetric(insertion: .identity,
                                            removal: .opacity.combined(with: .scale(scale: 0.97))))
                    .zIndex(5)
            }

            if store.showOnboarding {
                OnboardingView()
                    .transition(.opacity)
                    .zIndex(50)
            }

            if let request = store.commandBar {
                CommandBar(request: request)
                    .id(request.id)
                    .transition(.opacity)
                    .zIndex(10)
            }
        }
        .coordinateSpace(name: Self.space)
        // Boutons de la fenêtre masqués tant qu'aucune barre ne les porte.
        .background(WindowChromeObserver(store: store))
        .onAppear { if !store.isSecondary { WindowButtons.shared.store = store } }
        // Titre de la fenêtre (masqué) : le nom de l'espace affiché. Le menu du Dock liste les fenêtres ainsi,
        // comme dans Arc.
        .navigationTitle(store.space.name)
        // Le contenu monte jusqu'en haut de la fenêtre, sous les feux (barre de titre masquée).
        .ignoresSafeArea()
        .frame(minWidth: 820, minHeight: 520)
        .animation(.spring(duration: 0.25), value: layout.compact)
        .animation(.spring(duration: 0.25), value: layout.expanded)
        .animation(.spring(duration: 0.25), value: layout.onRight)
        .overlay(alignment: .topTrailing) {
            if store.findVisible {
                FindBar()
                    .padding(.top, (arcChrome ? Self.pageInset : Self.stripHeight) + 10)
                    .padding(.trailing, 22)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        // Comme Arc : petite fenêtre « Lien copié » qui surgit en bas à droite de la page.
        .overlay(alignment: .bottomTrailing) {
            LinkCopiedPopup()
                .padding(.trailing, 24)
                .padding(.bottom, 24)
        }
        .overlay(alignment: .bottom) {
            if let toast = store.toast {
                Toast(text: toast)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.3), value: store.toast)
        .animation(.easeOut(duration: 0.12), value: store.commandBar?.id)
        .animation(.spring(duration: 0.28), value: store.peek?.id)
        .animation(.easeOut(duration: 0.15), value: store.findVisible)
        .sheet(item: $store.spaceEditor) { request in
            SpaceEditor(request: request)
                .environmentObject(store)
        }
        .sheet(isPresented: $store.showArchive) {
            ArchiveView()
                .environmentObject(store)
        }
        .sheet(isPresented: $store.showImport) {
            ImportPanel(onFinish: {})
                .environmentObject(store)
        }
        // Lien venu d'une autre app (Vela navigateur par défaut) : Little Vela, comme Little Arc.
    }

    private var sidebarEdge: Edge { layout.onRight ? .trailing : .leading }

    /// Barre du haut et page : la colonne que la barre latérale pousse en glissant.
    private var mainColumn: some View {
        VStack(spacing: 0) {
            if !arcChrome {
                TopStrip(holdsLights: stripHoldsLights)
                    .frame(height: Self.stripHeight)
            }
            webArea
        }
    }

    private var webArea: some View {
        let docked = !layout.compact
        let inset: CGFloat = edgeToEdge ? 0 : (arcChrome ? Self.pageInset : 8)
        // Assistant IA (⌘J) : un panneau à droite de la page, de la même hauteur.
        return HStack(spacing: 8) {
            WebArea()
            AssistantSlot(assistant: store.assistant)
        }
            .padding(.top, arcChrome ? inset : 0)
            .padding(.bottom, inset)
            .padding(.leading, docked && !layout.onRight ? 0 : inset)
            .padding(.trailing, docked && layout.onRight ? 0 : inset)
    }

    /// Barre ancrée à côté de la page, avec sa poignée de redimensionnement.
    @ViewBuilder
    private var dockedSidebar: some View {
        if !layout.compact {
            Sidebar(holdsLights: sidebarHoldsLights)
                // Barre réduite aux icônes : elle commence sous la ligne des feux.
                .padding(.top, layout.expanded ? 0 : Self.stripHeight)
                .frame(width: layout.currentWidth)
                .overlay(alignment: layout.onRight ? .leading : .trailing) {
                    if layout.expanded { SidebarSplitter() }
                }
                // Tirée sous le seuil : elle s'estompe, elle passera en mode compact au relâchement.
                .opacity(layout.collapseHint ? 0.45 : 1)
                .transition(.move(edge: sidebarEdge).combined(with: .opacity))
        }
    }

    /// Mode compact (ZenCompactMode) : la barre flotte au-dessus de la page quand la souris touche le bord.
    @ViewBuilder
    private var compactSidebar: some View {
        Color.clear
            .frame(width: 8)
            .frame(maxHeight: .infinity)
            .padding(.top, arcChrome ? 0 : Self.stripHeight)
            .contentShape(Rectangle())
            .onHover { inside in layout.pointer(inside: inside) }
            .zIndex(1)

        if layout.revealed {
            Sidebar(holdsLights: sidebarHoldsLights)
                .frame(width: layout.currentWidth)
                .frame(maxHeight: .infinity)
                .background {
                    ZStack {
                        VisualEffect(material: .popover)
                        Color(hex: store.space.color).opacity(0.18)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(Color.primary.opacity(0.1)))
                .overlay(alignment: layout.onRight ? .leading : .trailing) {
                    if layout.expanded { SidebarSplitter() }
                }
                .shadow(color: .black.opacity(0.3), radius: 18, x: layout.onRight ? -4 : 4)
                .padding(sidebarEdge == .leading ? .leading : .trailing, Self.floatingInset)
                // Comme Arc : la barre flottante monte jusqu'en haut, avec les boutons de la fenêtre.
                .padding(.top, Self.floatingInset)
                .padding(.bottom, Self.floatingInset)
                .onHover { inside in layout.pointer(inside: inside) }
                // Glisse hors de l'écran au lieu de disparaître d'un coup.
                .transition(.move(edge: sidebarEdge).combined(with: .opacity))
                // Sans zIndex explicite, SwiftUI n'anime pas la sortie d'une vue dans un ZStack.
                .zIndex(2)
        }
    }
}

/// Barre du haut, quand la barre latérale ne porte pas les commandes (réduite aux icônes ou à droite).
struct TopStrip: View {
    @EnvironmentObject private var store: BrowserStore
    @EnvironmentObject private var layout: SidebarLayout
    /// Les boutons de la fenêtre sont ici (sauf en plein écran et barre masquée).
    var holdsLights = false

    var body: some View {
        HStack(spacing: 2) {
            if holdsLights {
                WindowLights()
                    .frame(width: WindowButtons.holderSize.width, height: WindowButtons.holderSize.height)
            }
            IconButton(symbol: layout.onRight ? "sidebar.right" : "sidebar.left",
                       help: layout.compact ? "Ancrer la barre latérale (⌘S)" : "Masquer la barre latérale (⌘S)") {
                store.toggleSidebar()
            }
            if let tab = store.currentTab {
                NavButtons(tab: tab)
            }
            Spacer(minLength: 8)
            AddressPill()
            Spacer(minLength: 8)
            ExtensionButtons()
            PageQuickActions()
            CopyLinkButton()
            IconButton(symbol: "plus", help: "Nouvel onglet (⌘T)") {
                store.openCommandBar(.newTab)
            }
        }
        // Comme Arc : le bouton rouge à 19 pt du bord.
        .padding(.leading, holdsLights ? ExpandedSidebar.lightsLeading : 12)
        .padding(.trailing, 8)
        // Rangée centrée sur la ligne de l'en-tête, à la hauteur du support des boutons.
        .frame(height: WindowButtons.holderSize.height)
        .padding(.top, BrowserView.chromeCenter - WindowButtons.holderSize.height / 2)
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

/// La « carte » arrondie qui contient la page.
struct WebArea: View {
    @EnvironmentObject private var store: BrowserStore

    var body: some View {
        if let pair = store.splitTabs {
            SplitWebArea(left: pair.left, right: pair.right)
        } else if let tab = store.currentTab {
            PageCard(tab: tab).id(tab.id)
        } else {
            PageCard(tab: nil)
        }
    }
}

/// La « carte » arrondie qui contient une page.
struct PageCard: View {
    @EnvironmentObject private var store: BrowserStore
    @AppStorage(BrowserView.edgeToEdgeKey) private var edgeToEdge = false
    let tab: BrowserTab?
    /// Écran partagé : liseré de la couleur de l'espace autour de la page active (comme Arc).
    var focused = false

    var body: some View {
        // Pas de page ouverte : la carte est transparente, on voit le fond de l'app (comme Arc).
        let showsPage = tab?.url != nil
        Group {
            if let tab {
                TabContent(tab: tab)
            } else {
                StartPage()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Arrondi : la page est découpée par son propre calque (WebContainerView, cas rapide de Core Animation).
        // Un clipShape SwiftUI ici forçait un rendu hors écran de la page à chaque image.
        .modifier(RoundedClip(enabled: !showsPage && !edgeToEdge))
        // Ombre portée par une forme simple derrière la page, pas par la page elle-même : sinon Core Animation
        // recalcule la silhouette de la page à chaque image (saccades sur les vidéos, animations, défilement).
        .background {
            RoundedRectangle(cornerRadius: edgeToEdge ? 0 : 10, style: .continuous)
                .fill(showsPage ? Color(nsColor: .textBackgroundColor) : Color.primary.opacity(0.03))
                .shadow(color: .black.opacity(showsPage && !edgeToEdge ? 0.2 : 0), radius: 5, y: 1)
        }
        .overlay {
            if focused {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color(hex: store.space.color).opacity(0.9), lineWidth: 2)
                    .allowsHitTesting(false)
            } else if !showsPage {
                RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Color.primary.opacity(0.06))
            }
        }
        .overlay {
            if let tab, let target = store.splitDropTarget, target.paneID == tab.id {
                SplitDropHighlight(side: target.side, color: Color(hex: store.space.color))
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: store.splitDropTarget)
    }
}

/// Aperçu du dépôt, comme Arc : la moitié visée devient un emplacement vide, avec au centre une carte sombre
/// (icône et titre de l'onglet glissé). En écran partagé, c'est la page entière qui sera remplacée.
private struct SplitDropHighlight: View {
    @EnvironmentObject private var store: BrowserStore
    let side: SplitSide?
    let color: Color

    var body: some View {
        GeometryReader { geo in
            let width = side == nil ? geo.size.width : geo.size.width / 2
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(nsColor: .underPageBackgroundColor))
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(color.opacity(0.12))
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(color.opacity(0.7), style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                DraggedTabCard(tab: store.tabBeingDragged, replacing: side == nil)
            }
            .padding(side == nil ? 0 : 4)
            .frame(width: width, height: geo.size.height)
            .offset(x: side == .right ? geo.size.width / 2 : 0)
            .animation(.spring(duration: 0.22), value: side)
        }
        .allowsHitTesting(false)
    }
}

/// Carte sombre au centre de l'emplacement : l'onglet qui va s'y ouvrir.
private struct DraggedTabCard: View {
    let tab: BrowserTab?
    let replacing: Bool

    var body: some View {
        VStack(spacing: 8) {
            Favicon(url: tab?.url, size: 22)
            Text(tab?.displayTitle ?? "Onglet")
                .font(.system(size: 12, weight: .semibold))
                .multilineTextAlignment(.center)
                .lineLimit(2)
            Text(replacing ? "Remplacer cette page" : "Écran partagé")
                .font(.system(size: 10.5))
                .opacity(0.65)
        }
        .foregroundStyle(.white)
        .padding(14)
        .frame(width: 150)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.black.opacity(0.85)))
        .shadow(color: .black.opacity(0.3), radius: 12, y: 4)
    }
}

/// Écran partagé (comme Arc) : deux pages côte à côte, séparées par une poignée qu'on tire pour changer les
/// largeurs (double-clic : moitié-moitié). Un clic dans une page la rend active.
struct SplitWebArea: View {
    @EnvironmentObject private var store: BrowserStore
    @ObservedObject var left: BrowserTab
    @ObservedObject var right: BrowserTab
    @State private var dragStart: Double?

    private static let gap: CGFloat = 8

    var body: some View {
        GeometryReader { geo in
            let ratio = store.space.split?.ratio ?? 0.5
            let usable = max(0, geo.size.width - Self.gap)
            HStack(spacing: 0) {
                pane(left).frame(width: usable * ratio)
                SplitHandle()
                    .frame(width: Self.gap)
                    .gesture(DragGesture(minimumDistance: 1)
                        .onChanged { value in
                            let start = dragStart ?? ratio
                            if dragStart == nil { dragStart = start }
                            store.setSplitRatio(start + Double(value.translation.width / max(usable, 1)))
                        }
                        .onEnded { _ in
                            dragStart = nil
                            store.save()
                        })
                    .onTapGesture(count: 2) {
                        withAnimation(.spring(duration: 0.25)) { store.setSplitRatio(0.5) }
                        store.save()
                    }
                pane(right)
            }
        }
    }

    private func pane(_ tab: BrowserTab) -> some View {
        let focused = store.currentTab === tab
        return PageCard(tab: tab, focused: focused)
            .id(tab.id)
            // Un clic dans la page la rend active : `VelaWebView` prévient quand elle prend la main.
            .overlay(alignment: .top) {
                if focused { SplitPaneMenu() }
            }
    }
}

/// Poignée entre les deux pages.
private struct SplitHandle: View {
    @State private var hover = false

    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .overlay {
                Capsule()
                    .fill(Color.primary.opacity(hover ? 0.35 : 0.12))
                    .frame(width: 3, height: 44)
            }
            .onHover { inside in
                guard inside != hover else { return }
                hover = inside
                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
            .onDisappear { if hover { NSCursor.pop() } }
            .help("Glisser pour changer les largeurs · double-clic : moitié-moitié")
    }
}

/// Petit menu au-dessus de la page active : inverser les pages, défaire l'écran partagé.
private struct SplitPaneMenu: View {
    @EnvironmentObject private var store: BrowserStore
    @State private var hover = false

    var body: some View {
        HStack(spacing: 2) {
            Button {
                withAnimation(.spring(duration: 0.25)) { store.swapSplit() }
            } label: {
                Image(systemName: "arrow.left.arrow.right").frame(width: 24, height: 20)
            }
            .help("Inverser les deux pages")
            Button {
                withAnimation(.spring(duration: 0.25)) { store.unsplit() }
            } label: {
                Image(systemName: "rectangle").frame(width: 24, height: 20)
            }
            .help("Quitter l'écran partagé (⌃⇧=)")
        }
        .buttonStyle(.plain)
        .font(.system(size: 10, weight: .semibold))
        .foregroundStyle(.white)
        .padding(.horizontal, 4)
        .background(Capsule().fill(Color.black.opacity(0.62)))
        .opacity(hover ? 1 : 0.35)
        .onHover { hover = $0 }
        .padding(.top, 6)
    }
}

struct TabContent: View {
    @AppStorage(BrowserView.edgeToEdgeKey) private var edgeToEdge = false
    @EnvironmentObject private var store: BrowserStore
    @ObservedObject var tab: BrowserTab

    var body: some View {
        ZStack(alignment: .top) {
            if let webView = tab.webView {
                WebContainer(webView: webView, cornerRadius: edgeToEdge ? 0 : 10)
            } else if tab.url != nil {
                Color.clear.onAppear { tab.ensureWebView() }
            } else {
                StartPage()
            }

            if tab.isLoading {
                LoadingBar(progress: tab.progress)
            }
        }
        // Précédent / suivant : voile de verre dépoli le temps du changement de page
        .overlay {
            if tab.navigationVeil {
                Rectangle().fill(.ultraThinMaterial)
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }
        }
        // Geste ← → : cercle fléché au bord de la page (comme Arc)
        .overlay { SwipeIndicator(tab: tab) }
        // Chrome Web Store : son bouton est grisé hors de Chrome, Vela propose le sien
        .overlay(alignment: .top) {
            if let id = WebStoreBanner.extensionID(in: tab.url), let url = tab.url {
                WebStoreBanner(url: url, id: id)
                    .id(id)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        // Résumé du lien survolé (la souris reste un moment dessus)
        .overlay(alignment: .topLeading) {
            LinkPreviewOverlay(previewer: store.linkPreviewer, tab: tab)
        }
        .onChange(of: tab.hoveredLink) { store.linkPreviewer.hover(tab.hoveredLink, in: tab) }
        .overlay(alignment: .bottomLeading) {
            if let link = tab.hoveredLink {
                LinkStatus(url: link)
                    .transition(.opacity)
            }
        }
        // Texte sélectionné : barre d'actions de l'assistant (Expliquer, Résumer, Traduire…)
        .overlay(alignment: .topLeading) {
            if let selection = tab.selection {
                SelectionPopup(tab: tab, selection: selection)
                    .id(selection.id)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.12), value: tab.selection?.id)
        .animation(.easeOut(duration: 0.12), value: tab.hoveredLink)
    }
}

struct LoadingBar: View {
    let progress: Double

    var body: some View {
        GeometryReader { geo in
            Rectangle()
                .fill(Color.accentColor)
                .frame(width: geo.size.width * max(0.05, progress), height: 2)
        }
        .frame(height: 2)
        .animation(.easeOut(duration: 0.2), value: progress)
    }
}

/// Insère la WKWebView de l'onglet dans SwiftUI.
///
/// Pas de contraintes Auto Layout : quand on accroche l'inspecteur web (en bas, à gauche, à droite),
/// WebKit le pose à côté de la page, dans ce même conteneur, et rétrécit lui-même le cadre de la page.
/// Des contraintes remettaient la page sur toute la surface, par-dessus l'inspecteur.
struct WebContainer: NSViewRepresentable {
    let webView: WKWebView
    /// Coins de la page (0 : page bord à bord).
    var cornerRadius: CGFloat = 10

    func makeNSView(context: Context) -> WebContainerView {
        let container = WebContainerView()
        container.autoresizesSubviews = true
        // Le dernier conteneur créé garde la page : pendant un fondu (aperçu ouvert dans un onglet), l'ancien
        // conteneur reste un instant à l'écran et ne doit pas la reprendre, ni l'emporter en disparaissant.
        WebContainerView.holders.setObject(container, forKey: webView)
        return container
    }

    func updateNSView(_ container: WebContainerView, context: Context) {
        container.webView = webView
        if container.cornerRadius != cornerRadius { container.cornerRadius = cornerRadius }
        // Un conteneur plus récent existe (l'aperçu s'efface pendant que l'onglet s'affiche) : on n'y touche pas,
        // même s'il n'est pas encore à l'écran.
        if let holder = WebContainerView.holders.object(forKey: webView), holder !== container { return }
        WebContainerView.holders.setObject(container, forKey: webView)
        container.adopt()
    }
}

final class WebContainerView: NSView {
    /// Page → conteneur qui doit l'afficher.
    static let holders = NSMapTable<WKWebView, WebContainerView>.weakToWeakObjects()
    weak var webView: WKWebView?

    /// Coins arrondis de la page, découpés par le calque (rapide) plutôt que par SwiftUI (rendu hors écran).
    var cornerRadius: CGFloat = 10 {
        didSet { applyCorners() }
    }

    private func applyCorners() {
        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = cornerRadius > 0
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        applyCorners()
    }

    func adopt() {
        guard let webView, webView.superview !== self else { return }
        defer { webView.needsDisplay = true }
        // L'inspecteur accroché vit à côté de la page : il la suit d'un conteneur à l'autre.
        let inspectorViews = webView.superview?.subviews.filter { view in view !== webView } ?? []
        subviews.forEach { $0.removeFromSuperview() }
        webView.removeFromSuperview()
        webView.translatesAutoresizingMaskIntoConstraints = true
        webView.autoresizingMask = [.width, .height]
        addSubview(webView)
        for view in inspectorViews {
            view.removeFromSuperview()
            addSubview(view, positioned: .below, relativeTo: webView)
        }
        // Change le cadre de la page : si l'inspecteur est accroché, WebKit refait le partage de la place.
        webView.frame = bounds
    }

    /// Filet de sécurité : le conteneur qui doit afficher la page la récupère dès qu'il est mis en place.
    override func layout() {
        super.layout()
        guard let webView, webView.superview !== self, Self.holders.object(forKey: webView) === self else { return }
        adopt()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let webView else { return }
        let holder = Self.holders.object(forKey: webView)
        if window == nil {
            // On quitte l'écran avec la page : on la rend au conteneur qui doit l'afficher.
            if webView.superview === self, let holder, holder !== self { holder.adopt() }
        } else if holder === self || holder == nil {
            Self.holders.setObject(self, forKey: webView)
            adopt()
        }
    }
}

struct StartPage: View {
    @EnvironmentObject private var store: BrowserStore

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: store.space.symbol)
                .font(.system(size: 30))
                .foregroundStyle(Color(hex: store.space.color))
            Text(store.space.name)
                .font(.system(size: 28, weight: .semibold))
            Button {
                store.openCommandBar(.newTab)
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                    Text("Rechercher sur Google ou saisir une adresse")
                    Spacer()
                    Text("⌘T").foregroundStyle(.secondary)
                }
                .font(.system(size: 14))
                .padding(.horizontal, 16)
                .frame(width: 480, height: 46)
                .cardBackground(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.primary.opacity(0.08)))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Confirmation de copie du lien (⇧⌘C, bouton lien) : surgit en bas à droite de la page, puis s'efface.
struct LinkCopiedPopup: View {
    @EnvironmentObject private var store: BrowserStore
    @State private var shown = false
    @State private var host = ""
    @State private var hideTask: Task<Void, Never>?

    var body: some View {
        ZStack {
            if shown {
                HStack(spacing: 10) {
                    Image(systemName: "link")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(Color.accentColor))
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Lien copié")
                            .font(.system(size: 13, weight: .semibold))
                        if !host.isEmpty {
                            Text(host)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                }
                .padding(.leading, 10)
                .padding(.trailing, 16)
                .padding(.vertical, 9)
                .frame(maxWidth: 280, alignment: .leading)
                .cardBackground(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.primary.opacity(0.1)))
                .shadow(color: .black.opacity(0.25), radius: 14, y: 4)
                .transition(.asymmetric(
                    insertion: .scale(scale: 0.85, anchor: .bottomTrailing)
                        .combined(with: .offset(y: 12))
                        .combined(with: .opacity),
                    removal: .opacity.combined(with: .scale(scale: 0.95, anchor: .bottomTrailing))))
            }
        }
        .allowsHitTesting(false)
        .onChange(of: store.linkCopies) {
            host = store.currentTab?.url.map(AddressLabel.short) ?? ""
            withAnimation(.spring(response: 0.32, dampingFraction: 0.72)) { shown = true }
            hideTask?.cancel()
            hideTask = Task {
                try? await Task.sleep(for: .seconds(1.8))
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.25)) { shown = false }
            }
        }
    }
}

/// Aperçu d'un onglet survolé dans la barre latérale (comme Zen) : miniature, titre, adresse.
struct TabPreviewCard: View {
    let request: TabPreviewRequest
    let onRight: Bool
    @ObservedObject private var tab: BrowserTab

    private static let width: CGFloat = 260
    private static let gap: CGFloat = 10

    init(request: TabPreviewRequest, onRight: Bool) {
        self.request = request
        self.onRight = onRight
        _tab = ObservedObject(wrappedValue: request.tab)
    }

    var body: some View {
        GeometryReader { geo in
            let row = request.rowFrame
            let x = onRight ? row.minX - Self.gap - Self.width : row.maxX + Self.gap
            let height: CGFloat = (tab.thumbnail == nil ? 64 : 64 + Self.width * 0.62) + (news == nil ? 0 : 64)
            let y = min(max(8, row.midY - height / 2), max(8, geo.size.height - height - 8))
            card
                .frame(width: Self.width)
                .offset(x: max(8, x), y: y)
        }
        .allowsHitTesting(false)
    }

    /// Dernière notification de moins d'un jour : montrée en haut de l'aperçu (comme Arc).
    private var news: BrowserTab.News? {
        guard let news = tab.lastNews, Date().timeIntervalSince(news.date) < 86_400 else { return nil }
        return news
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let news {
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(news.title)
                            .font(.system(size: 12, weight: .semibold))
                            .lineLimit(1)
                        Spacer(minLength: 6)
                        Text(news.date, format: .relative(presentation: .numeric, unitsStyle: .narrow))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                    Text(news.body)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.06)))
            }
            if let image = tab.thumbnail {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: Self.width - 16, height: (Self.width - 16) * 0.62, alignment: .top)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(Color.primary.opacity(0.08)))
            }
            HStack(spacing: 8) {
                Favicon(url: tab.url, size: 16)
                VStack(alignment: .leading, spacing: 1) {
                    Text(tab.displayTitle)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                    Text(tab.url.map(AddressLabel.short) ?? "Nouvel onglet")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if tab.isHibernated {
                    Image(systemName: "moon.zzz.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .help("En veille")
                }
            }
        }
        .padding(8)
        .cardBackground(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.primary.opacity(0.1)))
        .shadow(color: .black.opacity(0.25), radius: 14, y: 4)
    }
}

/// Découpe arrondie SwiftUI, seulement quand il n'y a pas de page (la page, elle, est découpée par son calque).
private struct RoundedClip: ViewModifier {
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled {
            content.clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        } else {
            content
        }
    }
}

/// Petit point rouge des nouveautés (favoris, onglets).
struct NewsDot: View {
    var body: some View {
        Circle()
            .fill(Color.red)
            .frame(width: 7, height: 7)
            .overlay(Circle().stroke(Color(nsColor: .windowBackgroundColor).opacity(0.9), lineWidth: 1.5))
            .accessibilityLabel("Nouveau")
    }
}

/// Place du panneau de l'assistant à côté de la page : il glisse depuis la droite.
struct AssistantSlot: View {
    @ObservedObject var assistant: Assistant

    var body: some View {
        if assistant.isOpen {
            AssistantPanel(assistant: assistant)
                .modifier(FadeInFromTrailing())
        }
    }
}

/// Apparition du panneau : léger glissement et fondu du panneau seul (décalage visuel, sans effet sur la mise en page).
private struct FadeInFromTrailing: ViewModifier {
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(x: shown ? 0 : 24)
            .onAppear { withAnimation(.easeOut(duration: 0.18)) { shown = true } }
    }
}

/// Indicateur du geste ← → (comme Arc) : un cercle sombre avec une flèche sort du bord gauche (précédent)
/// ou droit (suivant) en suivant le doigt ; il grossit quand relâcher changera de page.
/// Deux cercles distincts, chacun accroché à son bord : aucun ne traverse la page.
struct SwipeIndicator: View {
    @ObservedObject var tab: BrowserTab

    var body: some View {
        ZStack {
            SwipeEdgeCircle(back: true, amount: max(tab.swipeProgress, 0))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            SwipeEdgeCircle(back: false, amount: max(-tab.swipeProgress, 0))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
        }
        // Coupé aux bords de la page (pas de la fenêtre) : la partie cachée du cercle ne déborde pas sur la marge.
        .clipped()
        .allowsHitTesting(false)
    }
}

private struct SwipeEdgeCircle: View {
    let back: Bool
    /// Avancée du geste de ce côté (0 : caché).
    let amount: CGFloat
    private let size: CGFloat = 100
    /// Part du cercle visible quand le seuil est atteint.
    private let shown: CGFloat = 0.62

    var body: some View {
        let reach = min(amount / BrowserTab.swipeThreshold, 1)
        let armed = amount >= BrowserTab.swipeThreshold
        // Partie visible du cercle, où se centre la flèche.
        let visible = size * shown
        ZStack {
            Circle().fill(Color(white: armed ? 0.2 : 0.3).opacity(0.92))
            Image(systemName: back ? "arrow.left" : "arrow.right")
                .font(.system(size: 30, weight: .bold))
                .foregroundStyle(.white)
                .offset(x: (back ? 1 : -1) * (size / 2 - visible / 2))
        }
        .frame(width: size, height: size)
        .scaleEffect(armed ? 1 : 0.88, anchor: back ? .leading : .trailing)
        // Caché derrière le bord, il sort jusqu'à montrer `shown` de lui-même.
        .offset(x: (back ? -1 : 1) * (size - visible * reach))
        .opacity(amount > 0 ? 1 : 0)
        .animation(.spring(duration: 0.18), value: armed)
    }
}
