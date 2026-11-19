import AppKit
import SwiftUI

/// « Little Arc » : un lien ouvert depuis une autre app (Mail, Slack, Teams…) arrive dans une petite fenêtre légère,
/// au lieu d'ajouter un onglet. « Ouvrir dans Vela » l'envoie dans la fenêtre principale, sans recharger la page.
@MainActor
final class LittleVela: NSObject, NSWindowDelegate {
    static let enabledKey = "littleVela.enabled"
    static let size = NSSize(width: 960, height: 680)

    /// Fenêtres ouvertes : elles vivent tant qu'on ne les ferme pas.
    private static var open: [LittleVela] = []

    let tab: BrowserTab
    private weak var store: BrowserStore?
    private let window: NSWindow

    /// Menu du Dock : afficher ou fermer les petites fenêtres ouvertes.
    static var count: Int { open.count }

    static func showAll() {
        NSApp.activate()
        for little in open { little.window.makeKeyAndOrderFront(nil) }
    }

    static func closeAll() {
        for little in open { little.close() }
    }

    static var isEnabled: Bool {
        UserDefaults.standard.register(defaults: [enabledKey: true])
        return UserDefaults.standard.bool(forKey: enabledKey)
    }

    /// Ouvre `url` dans une nouvelle petite fenêtre, au premier plan.
    static func open(_ url: URL, store: BrowserStore) {
        let tab = BrowserTab(url: url)
        tab.store = store
        let little = LittleVela(tab: tab, store: store)
        open.append(little)
        little.show()
        tab.ensureWebView()
    }

    private init(tab: BrowserTab, store: BrowserStore) {
        self.tab = tab
        self.store = store
        window = NSWindow(contentRect: NSRect(origin: .zero, size: Self.size),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        super.init()
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 520, height: 360)
        window.delegate = self
        window.contentView = NSHostingView(rootView: LittleVelaView(tab: tab, little: self)
            .environmentObject(store)
            .environmentObject(store.layout))
    }

    private func show() {
        // En cascade, à partir du centre de l'écran : plusieurs liens ne s'empilent pas exactement.
        window.center()
        if let previous = Self.open.dropLast().last?.window {
            window.setFrameTopLeftPoint(previous.cascadeTopLeft(from: NSPoint(x: previous.frame.minX,
                                                                               y: previous.frame.maxY)))
        }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    /// « Ouvrir dans Vela » : la page devient un onglet de l'espace affiché, la fenêtre principale passe devant.
    func moveToBrowser() {
        guard let store else { return }
        store.adopt(tab)
        tab.ensureWebView()
        detachAndClose(keepPage: true)
        if let main = NSApp.windows.first(where: { other in
            other !== window && other.identifier?.rawValue.hasPrefix("browser") == true
        }) {
            main.makeKeyAndOrderFront(nil)
        }
    }

    func close() {
        detachAndClose(keepPage: false)
    }

    private func detachAndClose(keepPage: Bool) {
        // La page part dans la fenêtre principale : on la retire d'ici avant de fermer, sinon elle partirait avec.
        if !keepPage { tab.hibernate() }
        window.delegate = nil
        window.close()
        window.contentView = nil
        Self.open.removeAll { other in other === self }
    }

    func windowWillClose(_ notification: Notification) {
        tab.hibernate()
        Self.open.removeAll { other in other === self }
    }
}

/// Contenu de la petite fenêtre : une barre fine (site, « Ouvrir dans Vela », fermer) et la page.
private struct LittleVelaView: View {
    @EnvironmentObject private var store: BrowserStore
    @ObservedObject var tab: BrowserTab
    let little: LittleVela

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                // Place des boutons de la fenêtre (rouge, jaune, vert) de macOS.
                Color.clear.frame(width: 64, height: 1)
                NavButtons(tab: tab, side: 24, arrows: true)
                Spacer(minLength: 8)
                HStack(spacing: 6) {
                    Favicon(url: tab.url, size: 14)
                    Text(tab.url.map(AddressLabel.short) ?? "Nouvel onglet")
                        .font(.system(size: 12.5, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .help(tab.url?.absoluteString ?? "")
                Spacer(minLength: 8)
                Button {
                    if let url = tab.url {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(url.absoluteString, forType: .string)
                    }
                } label: {
                    Image(systemName: "link").frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .help("Copier le lien")
                Button {
                    little.moveToBrowser()
                } label: {
                    Label("Ouvrir dans Vela", systemImage: "arrow.up.forward.app")
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 10)
                        .frame(height: 24)
                        .background(Capsule().fill(Color.primary.opacity(0.08)))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("Envoyer la page dans la fenêtre principale")
            }
            .padding(.horizontal, 10)
            .frame(height: 38)

            TabContent(tab: tab)
                .background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .shadow(color: .black.opacity(0.18), radius: 4, y: 1)
                .padding([.horizontal, .bottom], 6)
        }
        .background {
            ZStack {
                VisualEffect()
                Color(hex: store.space.color).opacity(0.22)
            }
            .ignoresSafeArea()
        }
        .ignoresSafeArea()
    }
}
