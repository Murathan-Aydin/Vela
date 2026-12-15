import AppKit
import SwiftUI
import WebKit

/// Fenêtre de navigation privée (comme « New Incognito Window » d'Arc) : cookies, connexions et cache en mémoire
/// seulement, oubliés à la fermeture de la dernière fenêtre privée. Rien n'est ajouté à l'historique ni à la session
/// (onglets, archives), et les extensions ne voient pas ces pages.
@MainActor
final class PrivateWindow: NSObject, NSWindowDelegate {
    static let size = NSSize(width: 1100, height: 760)

    /// Fenêtres ouvertes ; elles partagent une même session privée (une connexion faite dans une popup sert aussi
    /// à la page qui l'a ouverte). La session disparaît avec la dernière fenêtre.
    private static var open: [PrivateWindow] = []
    private static var session: WKWebsiteDataStore?

    let tab: BrowserTab
    private let window: NSWindow

    static var dataStore: WKWebsiteDataStore {
        if let session { return session }
        let created = WKWebsiteDataStore.nonPersistent()
        session = created
        return created
    }

    /// Nouvelle fenêtre privée, sur une page vide (barre d'adresse prête) ou sur `url`.
    static func open(_ url: URL? = nil, store: BrowserStore) {
        let tab = BrowserTab(url: url)
        tab.store = store
        tab.privateDataStore = dataStore
        PrivateLock.shared.start()
        let window = PrivateWindow(tab: tab, store: store)
        open.append(window)
        window.show()
        tab.ensureWebView()
    }

    /// Popup demandée par une page privée (connexion Google…) : WebKit impose la configuration qu'il fournit.
    static func openPopup(configuration: WKWebViewConfiguration, store: BrowserStore) -> WKWebView {
        let tab = BrowserTab(url: nil)
        tab.store = store
        tab.privateDataStore = configuration.websiteDataStore
        let webView = VelaWebView(frame: .zero, configuration: configuration)
        tab.attach(webView)
        let window = PrivateWindow(tab: tab, store: store)
        open.append(window)
        window.show()
        return webView
    }

    private init(tab: BrowserTab, store: BrowserStore) {
        self.tab = tab
        window = NSWindow(contentRect: NSRect(origin: .zero, size: Self.size),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        super.init()
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.title = "Navigation privée"
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 520, height: 360)
        window.appearance = NSAppearance(named: .darkAqua)
        window.delegate = self
        window.contentView = NSHostingView(rootView: PrivateWindowView(tab: tab)
            .environmentObject(store)
            .environmentObject(store.layout))
    }

    private func show() {
        window.center()
        if let previous = Self.open.dropLast().last?.window {
            window.setFrameTopLeftPoint(previous.cascadeTopLeft(from: NSPoint(x: previous.frame.minX,
                                                                               y: previous.frame.maxY)))
        }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        tab.hibernate()
        Self.open.removeAll { other in other === self }
        // Dernière fenêtre privée fermée : cookies et cache privés oubliés.
        if Self.open.isEmpty {
            Self.session = nil
            PrivateLock.shared.reset()
        }
    }
}

/// Barre fine (← →, adresse modifiable, recharger) et la page, sur fond sombre : on voit qu'on est en privé.
private struct PrivateWindowView: View {
    @ObservedObject var tab: BrowserTab
    @ObservedObject private var lock = PrivateLock.shared
    @State private var address = ""
    @FocusState private var addressFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                // Place des boutons de la fenêtre (rouge, jaune, vert) de macOS.
                Color.clear.frame(width: 64, height: 1)
                NavButtons(tab: tab, side: 24, arrows: true)
                HStack(spacing: 6) {
                    Image(systemName: "eyeglasses")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.purple)
                    TextField("Rechercher ou saisir une adresse", text: $address)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5))
                        .focused($addressFocused)
                        .onSubmit(go)
                        .opacity(lock.isLocked ? 0 : 1)
                }
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.white.opacity(0.08)))
                Text("Navigation privée")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
            }
            .padding(.horizontal, 10)
            .frame(height: 38)

            Group {
                if tab.url == nil {
                    VStack(spacing: 10) {
                        Image(systemName: "eyeglasses")
                            .font(.system(size: 40, weight: .light))
                            .foregroundStyle(.purple)
                        Text("Navigation privée")
                            .font(.title2.weight(.semibold))
                        Text("Les sites visités, les cookies et les connexions de cette fenêtre sont oubliés quand tu "
                             + "fermes la dernière fenêtre privée. Rien n'est ajouté à l'historique de Vela.")
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: 420)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(white: 0.11))
                } else {
                    TabContent(tab: tab)
                        .background(Color(nsColor: .textBackgroundColor))
                }
            }
            // Verrouillée (Touch ID) : la page est masquée, pas seulement floutée.
            .overlay {
                if lock.isLocked {
                    LockedPrivateView()
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .padding([.horizontal, .bottom], 6)
        }
        .background(Color(red: 0.13, green: 0.10, blue: 0.20).ignoresSafeArea())
        .ignoresSafeArea()
        .onAppear {
            address = tab.url?.absoluteString ?? ""
            if tab.url == nil { addressFocused = true }
        }
        .onChange(of: tab.url) { address = tab.url?.absoluteString ?? "" }
    }

    private func go() {
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        switch Omnibox.interpret(text) {
        case .url(let url): tab.load(url)
        case .search(let query): tab.load(Omnibox.searchURL(query))
        }
        addressFocused = false
    }
}

/// Fenêtre privée verrouillée : un bouton Touch ID, proposé tout de suite quand la fenêtre revient au premier plan.
private struct LockedPrivateView: View {
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "lock.fill")
                .font(.system(size: 36, weight: .light))
                .foregroundStyle(.purple)
            Text("Navigation privée verrouillée")
                .font(.title3.weight(.semibold))
            Button {
                PrivateLock.shared.unlock()
            } label: {
                Label("Déverrouiller avec Touch ID", systemImage: "touchid")
            }
            .buttonStyle(.borderedProminent)
            .tint(.purple)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(white: 0.11))
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            PrivateLock.shared.unlock()
        }
    }
}
