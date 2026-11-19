import AppKit
import SwiftUI

/// Les trois boutons de la fenêtre (fermer, réduire, plein écran).
///
/// En fenêtre, comme Arc : chaque support (`WindowLights`) a ses propres boutons, créés par macOS
/// (`NSWindow.standardWindowButton(_:for:)`) : mêmes dessins, mêmes symboles au survol, même menu de disposition
/// sur le vert. Ils vivent dans l'en-tête de la barre latérale (ancrée ou flottante) et glissent avec elle.
/// Les boutons d'origine de la fenêtre restent masqués. Barre latérale cachée : aucun support, aucun bouton.
///
/// Avant, on déplaçait les boutons d'origine d'un support à l'autre : pendant les animations, SwiftUI crée le
/// nouveau support avant de retirer l'ancien, et macOS les replace à sa façon au redimensionnement. D'où des
/// boutons qui disparaissaient, sautaient ou restaient à moitié visibles. Ici, plus rien ne se déplace.
///
/// En plein écran, comme Arc : les boutons d'origine reviennent, macOS les montre dans la bande qui descend avec
/// la barre des menus. Aucun support n'est affiché (`SidebarLayout.isFullScreen`).
///
/// Rouge : confirmation, puis fermeture (Vela se ferme, les onglets reviennent au lancement suivant).
/// Jaune : réduit la fenêtre. Vert : celui de macOS (plein écran, et son menu au survol).
@MainActor
final class WindowButtons: NSObject {
    static let shared = WindowButtons()

    /// Pour compter les onglets dans la confirmation de fermeture, et signaler le plein écran à la mise en page.
    weak var store: BrowserStore?

    static let types: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
    /// Mesures d'Arc : boutons de 14 pt, 22 pt d'un centre à l'autre.
    static let diameter: CGFloat = 14
    static let spacing: CGFloat = 22
    /// Support : 63 × 30 pt, bouton rouge centré en (11, 15). Posé à 8 pt du bord de la barre latérale,
    /// le rouge tombe à 19 pt du bord, comme dans Arc.
    static let holderSize = NSSize(width: 63, height: 30)
    static let firstCenter = NSPoint(x: 11, y: 15)
    static let confirmCloseKey = "window.confirmClose"
    /// Plein écran au moment de quitter : rétabli au lancement suivant (macOS ne le fait pas toujours, par
    /// exemple après une mise à jour de l'app).
    static let fullScreenKey = "window.fullScreen"
    private var restoredFullScreen = false

    /// Fenêtre(s) du navigateur. Les autres (Réglages, code source, alertes) gardent leurs boutons normaux.
    private let managed = NSHashTable<NSWindow>.weakObjects()
    /// Store de chaque fenêtre du navigateur (fenêtre principale et fenêtres ouvertes avec ⌘N).
    private let stores = NSMapTable<NSWindow, BrowserStore>.weakToWeakObjects()

    func store(for window: NSWindow) -> BrowserStore? { stores.object(forKey: window) ?? store }
    private var observers: [NSObjectProtocol] = []

    private override init() {
        super.init()
        UserDefaults.standard.register(defaults: [Self.confirmCloseKey: true])
        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            NSWindow.willEnterFullScreenNotification,
            NSWindow.didEnterFullScreenNotification,
            NSWindow.willExitFullScreenNotification,
            NSWindow.didExitFullScreenNotification,
            NSWindow.didBecomeKeyNotification,
            NSWindow.didResizeNotification
        ]
        for name in names {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self, let window = note.object as? NSWindow, self.managed.contains(window) else { return }
                    switch name {
                    case NSWindow.willEnterFullScreenNotification, NSWindow.didEnterFullScreenNotification:
                        self.setFullScreen(true, window)
                        if name == NSWindow.didEnterFullScreenNotification {
                            UserDefaults.standard.set(true, forKey: Self.fullScreenKey)
                        }
                    case NSWindow.willExitFullScreenNotification:
                        // Pendant l'animation de sortie, macOS montrerait ses boutons par-dessus l'en-tête.
                        // La mise en page ne change qu'à la fin (didExit) : la changer pendant la transition
                        // faisait planter AppKit (« _postWindowNeedsUpdateConstraints »).
                        self.hideOriginals(of: window)
                        return
                    case NSWindow.didExitFullScreenNotification:
                        self.setFullScreen(false, window)
                        UserDefaults.standard.set(false, forKey: Self.fullScreenKey)
                    default:
                        break
                    }
                    self.settle(window)
                    // macOS finit sa mise en place un peu après la notification : on repasse.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self, weak window] in
                        if let window { self?.settle(window) }
                    }
                }
            })
        }
    }

    /// Fenêtre du navigateur : ses boutons d'origine sont gérés ici.
    func manage(_ window: NSWindow, store: BrowserStore?) {
        let isNew = !managed.contains(window)
        managed.add(window)
        if let store { stores.setObject(store, forKey: window) }
        // macOS restaure la fenêtre telle qu'on l'a laissée : réduite dans le Dock, Vela semblait ne pas s'ouvrir.
        if isNew && window.isMiniaturized { window.deminiaturize(nil) }
        settle(window)
        // Première fenêtre du lancement : de nouveau en plein écran si on l'avait quittée ainsi.
        if isNew, !restoredFullScreen {
            restoredFullScreen = true
            if UserDefaults.standard.bool(forKey: Self.fullScreenKey) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak window] in
                    guard let window, window.isVisible, !window.styleMask.contains(.fullScreen) else { return }
                    window.toggleFullScreen(nil)
                }
            }
        }
    }

    /// Plein écran : boutons d'origine visibles (macOS les montre avec la barre des menus). Sinon masqués.
    private func settle(_ window: NSWindow) {
        let isFullScreen = window.styleMask.contains(.fullScreen)
        setFullScreen(isFullScreen, window)
        if isFullScreen {
            for button in originals(of: window) { button.isHidden = false }
        } else {
            hideOriginals(of: window)
        }
    }

    private func hideOriginals(of window: NSWindow) {
        for button in originals(of: window) where !button.isHidden { button.isHidden = true }
    }

    private func originals(of window: NSWindow) -> [NSButton] {
        Self.types.compactMap { type in window.standardWindowButton(type) }
    }

    /// Au tour suivant de la boucle, hors de la mise en page d'AppKit : SwiftUI ne doit pas redemander une mise en
    /// page pendant que la fenêtre calcule la sienne (transition de plein écran), sinon AppKit lève une exception.
    private func setFullScreen(_ on: Bool, _ window: NSWindow) {
        guard let layout = store(for: window)?.layout, layout.isFullScreen != on else { return }
        DispatchQueue.main.async {
            guard layout.isFullScreen != on else { return }
            withAnimation(.easeInOut(duration: 0.25)) { layout.isFullScreen = on }
        }
    }

    // MARK: - Actions

    /// Rouge : confirmation avec le nombre d'onglets par espace (« Ne plus demander » possible).
    @objc func closeWindow(_ sender: Any?) {
        guard let window = (sender as? NSView)?.window ?? NSApp.keyWindow else { return }
        let windowStore = store(for: window)
        let spaces = (windowStore?.spaces ?? []).filter { space in !space.tabs.isEmpty }
        let total = spaces.reduce(0) { sum, space in sum + space.tabs.count }
        // Une autre fenêtre du navigateur reste ouverte : Vela ne se ferme pas.
        let others = managed.allObjects.contains { other in other !== window && other.isVisible }
        guard UserDefaults.standard.bool(forKey: Self.confirmCloseKey), total > 0 else {
            window.close()
            return
        }
        let alert = NSAlert()
        alert.messageText = "Fermer la fenêtre ?"
        let lines = spaces.map { space in
            "• \(space.tabs.count) onglet\(space.tabs.count > 1 ? "s" : "") dans \(space.name)"
        }
        if windowStore?.isSecondary == true {
            alert.informativeText = "Ses \(total) onglet\(total > 1 ? "s" : "") seront fermés :\n"
                + lines.joined(separator: "\n")
        } else if others {
            alert.informativeText = "Ses \(total) onglet\(total > 1 ? "s" : "") seront rouverts au prochain "
                + "lancement :\n" + lines.joined(separator: "\n")
        } else {
            alert.informativeText = "Vela se ferme avec ses \(total) onglet\(total > 1 ? "s" : ""), "
                + "qui seront rouverts au prochain lancement :\n" + lines.joined(separator: "\n")
        }
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Ne plus demander"
        let close = alert.addButton(withTitle: "Fermer")
        close.hasDestructiveAction = true
        alert.addButton(withTitle: "Annuler")
        alert.beginSheetModal(for: window) { response in
            MainActor.assumeIsolated {
                if alert.suppressionButton?.state == .on {
                    UserDefaults.standard.set(false, forKey: Self.confirmCloseKey)
                }
                if response == .alertFirstButtonReturn { window.close() }
            }
        }
    }

    /// Jaune : réduit la fenêtre.
    @objc func minimize(_ sender: Any?) {
        ((sender as? NSView)?.window ?? NSApp.keyWindow)?.miniaturize(nil)
    }
}

/// Support des trois boutons : il crée les siens, dessinés par macOS, et ne les partage avec personne.
final class LightsHolder: NSView {
    private var mouseInside = false
    private var buttons: [NSButton] = []
    private var observers: [NSObjectProtocol] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        let mask: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        for (index, type) in WindowButtons.types.enumerated() {
            guard let button = NSWindow.standardWindowButton(type, for: mask) else { continue }
            let origin = NSPoint(
                x: WindowButtons.firstCenter.x - WindowButtons.diameter / 2 + CGFloat(index) * WindowButtons.spacing,
                y: WindowButtons.firstCenter.y - WindowButtons.diameter / 2)
            button.setFrameOrigin(origin)
            button.autoresizingMask = []
            addSubview(button)
            buttons.append(button)
            // macOS masque parfois un bouton de lui-même (surtout le vert, après son survol ou son menu) :
            // on le remet visible dès que l'un de ces réglages change.
            for key in Self.visibilityKeys {
                button.addObserver(self, forKeyPath: key, options: [], context: nil)
            }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
        for button in buttons {
            for key in Self.visibilityKeys { button.removeObserver(self, forKeyPath: key) }
        }
    }

    /// `revealAmount` : visibilité du bouton entier, propre à macOS (à 0, il est transparent).
    private static let visibilityKeys = ["hidden", "alphaValue", "revealAmount"]

    override func observeValue(forKeyPath keyPath: String?, of object: Any?,
                               change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
        guard let button = object as? NSButton else { return }
        // Après coup : macOS finit d'abord ce qu'il était en train de faire.
        DispatchQueue.main.async { [weak self, weak button] in
            if let button { self?.reveal(button) }
        }
    }

    /// Rend le bouton pleinement visible, sans rien toucher s'il l'est déjà (évite de relancer l'observation).
    private func reveal(_ button: NSButton) {
        if button.isHidden { button.isHidden = false }
        if button.alphaValue < 1 { button.alphaValue = 1 }
        if let amount = button.value(forKey: "revealAmount") as? Double, amount < 1 {
            button.setValue(1.0, forKey: "revealAmount")
        }
    }

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { WindowButtons.holderSize }
    override var mouseDownCanMoveWindow: Bool { false }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        guard let window else { return }
        // Rouge et jaune : nos actions (confirmation). Vert : l'action de macOS, envoyée à la fenêtre.
        for (button, type) in zip(buttons, WindowButtons.types) {
            switch type {
            case .closeButton:
                button.target = WindowButtons.shared
                button.action = #selector(WindowButtons.closeWindow(_:))
            case .miniaturizeButton:
                button.target = WindowButtons.shared
                button.action = #selector(WindowButtons.minimize(_:))
            default:
                button.target = window
            }
        }
        // Gris quand la fenêtre n'est pas au premier plan, en couleur sinon : on redessine à chaque changement.
        let names: [Notification.Name] = [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
                                          NSWindow.didBecomeMainNotification, NSWindow.didResignMainNotification]
        for name in names {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.redraw() }
            })
        }
        redraw()
    }

    // Symboles au survol (×, –, flèches) : les boutons demandent à leur vue si la souris est sur le groupe.
    @objc(_mouseInGroup:) func mouseInGroup(_ button: NSButton) -> Bool { mouseInside }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self))
    }

    override func mouseEntered(with event: NSEvent) { setInside(true) }
    override func mouseExited(with event: NSEvent) { setInside(false) }

    private func setInside(_ inside: Bool) {
        mouseInside = inside
        redraw()
    }

    private func redraw() {
        for button in buttons {
            reveal(button)
            button.needsDisplay = true
        }
    }
}

/// Les trois boutons de la fenêtre, à poser dans une barre (voir `WindowButtons`).
struct WindowLights: NSViewRepresentable {
    func makeNSView(context: Context) -> LightsHolder { LightsHolder() }
    func updateNSView(_ view: LightsHolder, context: Context) {}

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: LightsHolder, context: Context) -> CGSize? {
        WindowButtons.holderSize
    }
}

/// À l'ouverture de la fenêtre : boutons d'origine masqués (les supports ont les leurs).
struct WindowChromeObserver: NSViewRepresentable {
    let store: BrowserStore

    func makeNSView(context: Context) -> ObserverView {
        let view = ObserverView()
        view.store = store
        return view
    }

    func updateNSView(_ view: ObserverView, context: Context) {}

    final class ObserverView: NSView {
        weak var store: BrowserStore?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            DispatchQueue.main.async { [weak window, weak self] in
                if let window { WindowButtons.shared.manage(window, store: self?.store) }
            }
        }
    }
}
