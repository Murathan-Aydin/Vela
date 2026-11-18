import AppKit
import SwiftUI

/// État de la barre latérale, repris de Zen (ZenVerticalTabsManager + ZenCompactMode) :
/// - `expanded` ↔ zen.view.sidebar-expanded : large, ou icônes seules
/// - `onRight`  ↔ zen.tabs.vertical.right-side
/// - `compact`  ↔ mode compact : masquée, elle réapparaît au survol du bord de la fenêtre
/// - `width`    ↔ largeur du #navigator-toolbox (persist="width")
///
/// Dans Zen, `_updateEvent()` déplace des éléments du DOM pour chaque combinaison de réglages.
/// En SwiftUI, la vue se recalcule toute seule à partir de cet état : pas besoin de cette mécanique.
@MainActor
final class SidebarLayout: ObservableObject {
    // Valeurs de Zen sur macOS
    static let defaultWidth: CGFloat = 211       // Arc : 211 (Dia : 190, Zen : 230). L'en-tête façon Arc tient en entier
    static let minWidth: CGFloat = 169           // getSidebarMinWidth()
    static let maxWidth: CGFloat = 500           // zen.view.sidebar-expanded.max-width
    static let collapsedWidth: CGFloat = 60      // --tab-min-width (48) + 2 × --zen-toolbox-padding (6)
    static let collapseThreshold: CGFloat = 60   // kCollapseSidebarWidth : tirée en dessous → mode compact
    static let keepHoverDelay: Duration = .milliseconds(150)  // zen.view.compact.sidebar-keep-hover.duration
    static let flashDuration: Duration = .milliseconds(800)   // zen.view.compact.toolbar-flash-popup.duration
    /// Fermeture de la barre flottante (mode compact) : glissement + fondu, en secondes.
    static let hideAnimation: Animation = .easeOut(duration: 0.35)

    private enum Key {
        static let expanded = "sidebar.expanded"
        static let onRight = "sidebar.onRight"
        static let compact = "sidebar.compact"
        static let width = "sidebar.width"
    }

    private let defaults = UserDefaults.standard

    /// Fenêtre en plein écran (signalé par `WindowButtons`) : les boutons de la fenêtre restent à macOS (comme Zen).
    @Published var isFullScreen = false

    @Published var expanded: Bool { didSet { defaults.set(expanded, forKey: Key.expanded) } }
    @Published var onRight: Bool { didSet { defaults.set(onRight, forKey: Key.onRight) } }
    @Published var width: CGFloat { didSet { defaults.set(Double(width), forKey: Key.width) } }
    @Published var compact: Bool {
        didSet {
            defaults.set(compact, forKey: Key.compact)
            if !compact {
                hideTask?.cancel()
                flashTask?.cancel()
                hovering = false
                flashing = false
            }
        }
    }

    /// Mode compact : barre affichée par-dessus la page (survol du bord ou « flash »).
    @Published private(set) var hovering = false
    @Published private(set) var flashing = false
    /// Pendant un redimensionnement, sous le seuil : la barre passera en mode compact au relâchement.
    @Published var collapseHint = false
    /// Redimensionnement en cours : on ne referme pas la barre flottante.
    var resizing = false {
        didSet { if !resizing { scheduleHide() } }
    }

    private var mouseInside = false
    private var menuOpen = false
    private var hideTask: Task<Void, Never>?
    private var flashTask: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []

    init() {
        defaults.register(defaults: [
            Key.expanded: true,
            Key.onRight: false,
            Key.compact: false,
            Key.width: Double(Self.defaultWidth)
        ])
        expanded = defaults.bool(forKey: Key.expanded)
        onRight = defaults.bool(forKey: Key.onRight)
        compact = defaults.bool(forKey: Key.compact)
        width = min(Self.maxWidth, max(Self.minWidth, CGFloat(defaults.double(forKey: Key.width))))
        // Une fois : l'ancienne largeur par défaut (230, celle de Zen) passe à celle de Dia.
        if !defaults.bool(forKey: "sidebar.diaMetrics") {
            defaults.set(true, forKey: "sidebar.diaMetrics")
            if width == 230 { width = Self.defaultWidth }
        }
        // Une fois : l'ancienne largeur par défaut (200, celle de Dia) passe à celle d'Arc.
        if !defaults.bool(forKey: "sidebar.arcMetrics") {
            defaults.set(true, forKey: "sidebar.arcMetrics")
            if width == 200 { width = Self.defaultWidth }
        }

        // Un menu ouvert depuis la barre (clic droit, « … ») ne doit pas la faire disparaître
        // (dans Zen : attribut has-popup-menu).
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.menuOpen = true
                    self?.hideTask?.cancel()
                }
            },
            center.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.menuOpen = false
                    self?.scheduleHide()
                }
            },
            // Même chose pour les panneaux (1Password, contrôles du site, téléchargements) : la souris y entre,
            // la barre ne doit pas se refermer et les laisser flotter seuls au-dessus de la page.
            center.addObserver(forName: NSPopover.willShowNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.hideTask?.cancel() }
            },
            center.addObserver(forName: NSPopover.didCloseNotification, object: nil, queue: .main) { [weak self] _ in
                // Sa fenêtre disparaît juste après la notification : on attend un peu avant de vérifier.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    MainActor.assumeIsolated { self?.scheduleHide() }
                }
            }
        ]
    }

    // MARK: - Lecture

    /// Largeur affichée : la largeur réglée, ou celle des icônes seules.
    var currentWidth: CGFloat { expanded ? width : Self.collapsedWidth }

    /// En mode compact, la barre est-elle visible en ce moment ?
    var revealed: Bool { compact && (hovering || flashing) }

    // MARK: - Réglages

    func toggleCompact() { compact.toggle() }
    func toggleExpanded() { expanded.toggle() }
    func toggleSide() { onRight.toggle() }

    func setWidth(_ value: CGFloat) {
        width = min(Self.maxWidth, max(Self.minWidth, value.rounded()))
    }

    /// Double-clic sur la poignée : largeur par défaut.
    func resetWidth() { width = Self.defaultWidth }

    // MARK: - Mode compact

    /// La souris entre ou sort du bord de la fenêtre, ou de la barre flottante.
    func pointer(inside: Bool) {
        mouseInside = inside
        if inside {
            hideTask?.cancel()
            if compact && !hovering {
                withAnimation(.spring(duration: 0.22)) { hovering = true }
            }
        } else {
            scheduleHide()
        }
    }

    /// Montre brièvement la barre, par exemple quand un onglet s'ouvre en arrière-plan.
    func flash() {
        guard compact else { return }
        flashTask?.cancel()
        if !flashing {
            withAnimation(.spring(duration: 0.22)) { flashing = true }
        }
        flashTask = Task { [weak self] in
            try? await Task.sleep(for: Self.flashDuration)
            guard !Task.isCancelled, let self else { return }
            withAnimation(Self.hideAnimation) { self.flashing = false }
        }
    }

    /// Referme la barre après un court délai, comme Zen : on peut sortir un instant sans qu'elle disparaisse.
    private func scheduleHide() {
        guard hovering, !mouseInside, !menuOpen, !popoverShown, !resizing else { return }
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: Self.keepHoverDelay)
            guard !Task.isCancelled, let self,
                  !self.mouseInside, !self.menuOpen, !self.popoverShown, !self.resizing else { return }
            withAnimation(Self.hideAnimation) { self.hovering = false }
        }
    }

    /// Un panneau est-il ouvert ? Sa fenêtre (`_NSPopoverWindow`) est alors visible.
    private var popoverShown: Bool {
        NSApp.windows.contains { window in
            window.isVisible && NSStringFromClass(type(of: window)).contains("Popover")
        }
    }
}
