import AppKit
import SwiftUI

/// Bouton « Contrôles du site » de la barre d'adresse (comme Arc).
struct SiteControlsButton: View {
    @EnvironmentObject private var store: BrowserStore
    @ObservedObject var tab: BrowserTab
    @State private var open = false

    var body: some View {
        Button {
            open.toggle()
        } label: {
            Image(systemName: "slider.horizontal.3")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Contrôles du site : partager, capturer, bloqueur, extensions…")
        .popover(isPresented: $open, arrowEdge: .bottom) {
            SiteControlsPanel(tab: tab) { open = false }
                .environmentObject(store)
                .opaquePopoverBackground()
        }
    }
}

struct SiteControlsPanel: View {
    @EnvironmentObject private var store: BrowserStore
    @ObservedObject var tab: BrowserTab
    @ObservedObject private var blocker = ContentBlocker.shared
    @ObservedObject private var extensions = ExtensionManager.shared
    let close: () -> Void

    @State private var zoom: CGFloat = 1
    @State private var shareAnchor: NSView?
    /// Technologies du site : nil tant qu'on n'a pas lancé l'analyse.
    @State private var techs: [SiteTech.Finding]?
    @State private var detecting = false

    private var secure: Bool { tab.url?.scheme == "https" }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Actions rapides
            HStack(spacing: 8) {
                ActionTile(symbol: "square.and.arrow.up", label: "Partager") { share() }
                    .background(ViewGrabber(view: $shareAnchor))
                ActionTile(symbol: "camera", label: "Capture (⇧⌘1)") {
                    close()
                    store.capture(fullPage: false)
                }
                ActionTile(symbol: "rectangle.and.arrow.up.right.and.arrow.down.left", label: "Page entière (⇧⌘2)") {
                    close()
                    store.capture(fullPage: true)
                }
                ActionTile(symbol: "link", label: "Copier le lien") {
                    store.copyURL(of: tab)
                    close()
                }
            }

            // Extensions
            VStack(alignment: .leading, spacing: 8) {
                Text("Extensions").font(.system(size: 13, weight: .semibold))
                HStack(spacing: 8) {
                    ForEach(extensions.enabledContexts, id: \.0.id) { item, _ in
                        Button {
                            close()
                            extensions.performAction(item.id)
                        } label: {
                            Group {
                                if let icon = extensions.icon(for: item.id, tab: tab) {
                                    Image(nsImage: icon).resizable()
                                } else {
                                    Image(systemName: "puzzlepiece.extension")
                                }
                            }
                            .frame(width: 18, height: 18)
                            .frame(width: 40, height: 34)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.07)))
                        }
                        .buttonStyle(.plain)
                        .help(item.name)
                    }
                    Button {
                        close()
                        SettingsWindow.open(tab: .extensions)
                    } label: {
                        Image(systemName: "plus")
                            .frame(width: 40, height: 34)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.07)))
                    }
                    .buttonStyle(.plain)
                    .help("Ajouter une extension")
                }
            }

            // Réglages du site
            VStack(alignment: .leading, spacing: 8) {
                Text("Réglages du site").font(.system(size: 13, weight: .semibold))
                if blocker.enabled, tab.url != nil {
                    let allowed = blocker.isAllowed(tab.url)
                    SettingRow(symbol: allowed ? "shield.slash" : "shield.lefthalf.filled",
                               title: "Bloqueur de pubs",
                               value: allowed ? "Désactivé sur ce site" : "Activé",
                               active: !allowed) {
                        Task {
                            await blocker.toggleSite(tab.url)
                            tab.reload()
                        }
                    }
                }
                HStack(spacing: 10) {
                    Image(systemName: "plus.magnifyingglass")
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(Color.primary.opacity(0.08)))
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Zoom").font(.system(size: 13, weight: .medium))
                        Text("\(Int((zoom * 100).rounded())) %").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button { change(zoom: -0.1) } label: { Image(systemName: "minus") }
                    Button { change(zoom: 0) } label: { Text("100 %") }
                    Button { change(zoom: 0.1) } label: { Image(systemName: "plus") }
                }
                .buttonStyle(.borderless)
                if let url = tab.url, url.scheme?.hasPrefix("http") == true, !tab.isPrivate {
                    SiteNotificationRow(origin: WebNotifications.origin(of: url)) { tab.reload() }
                }
                SettingRow(symbol: "hammer", title: "Inspecteur web", value: "⌥⌘I", active: false) {
                    close()
                    tab.showInspector()
                }
            }

            // Technologies (comme Wappalyzer, lancé seulement à la demande)
            VStack(alignment: .leading, spacing: 6) {
                SettingRow(symbol: "cpu", title: "Technologies du site",
                           value: detecting ? "Analyse…" : techs.map { list in
                               list.isEmpty ? "Rien de reconnu" : "\(list.count) trouvée\(list.count > 1 ? "s" : "")"
                           } ?? "Analyser", active: false) {
                    guard !detecting, let webView = tab.webView else { return }
                    detecting = true
                    Task {
                        techs = await SiteTech.detect(in: webView)
                        detecting = false
                    }
                }
                if let techs, !techs.isEmpty {
                    SiteTechList(techs: techs)
                        .padding(.leading, 40)
                }
            }

            Divider()

            // Sécurité et plus
            HStack {
                // Clic : le certificat du site (émetteur, validité), comme le cadenas de Safari.
                Button {
                    close()
                    tab.showCertificate()
                } label: {
                    Label(secure ? "Sécurisé" : "Non sécurisé", systemImage: secure ? "lock.fill" : "lock.open")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(secure ? Color.secondary : Color.orange)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.06)))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(secure ? "Voir le certificat du site" : "Connexion non chiffrée : ce que tu tapes peut être lu")
                Spacer()
                Menu {
                    Button("Effacer le cache du site") { store.clearSiteData(cookies: false); close() }
                    Button("Effacer les cookies du site") { store.clearSiteData(cookies: true); close() }
                    Button("Recharger sans le cache") { tab.webView?.reloadFromOrigin(); close() }
                    Divider()
                    Button("Gérer les extensions…") { close(); SettingsWindow.open(tab: .extensions) }
                    Button("Réglages du bloqueur…") { close(); SettingsWindow.open(tab: .blocker) }
                    Button("Tous les réglages…") { close(); SettingsWindow.open(tab: .general) }
                } label: {
                    Image(systemName: "ellipsis")
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(Color.primary.opacity(0.08)))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
        }
        .padding(14)
        .frame(width: 300)
        .onAppear { zoom = tab.webView?.pageZoom ?? 1 }
    }

    private func change(zoom delta: CGFloat) {
        if delta == 0 { tab.resetZoom() } else { tab.zoom(by: delta) }
        zoom = tab.webView?.pageZoom ?? 1
    }

    /// Partage macOS (Messages, Mail, AirDrop, Notes…).
    private func share() {
        guard let url = tab.url, let anchor = shareAnchor else { return }
        let picker = NSSharingServicePicker(items: [url])
        picker.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
    }
}

private struct ActionTile: View {
    let symbol: String
    let label: String
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15))
                .frame(maxWidth: .infinity)
                .frame(height: 38)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.primary.opacity(hover ? 0.14 : 0.08)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(label)
        .accessibilityLabel(label)
    }
}

private struct SettingRow: View {
    let symbol: String
    let title: String
    let value: String
    let active: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(active ? Color.accentColor.opacity(0.25) : Color.primary.opacity(0.08)))
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: 13, weight: .medium))
                    Text(value).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Récupère la NSView d'une vue SwiftUI (pour y accrocher le menu de partage).
private struct ViewGrabber: NSViewRepresentable {
    @Binding var view: NSView?

    func makeNSView(context: Context) -> NSView {
        let nsView = NSView()
        DispatchQueue.main.async { view = nsView }
        return nsView
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

/// Ouvre la fenêtre Réglages sur un onglet donné.
/// `showSettingsWindow:` ne marche plus dans une app SwiftUI récente : la fenêtre s'ouvre avec l'action
/// `openSettings` de SwiftUI, fournie par la fenêtre du navigateur (BrowserWindowRoot).
enum SettingsWindow {
    typealias Tab = SettingsView.Tab
    @MainActor static var openAction: (() -> Void)?

    @MainActor
    static func open(tab: Tab) {
        UserDefaults.standard.set(tab.rawValue, forKey: SettingsView.tabKey)
        NSApp.activate()
        if let openAction {
            openAction()
        } else {
            NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
        }
    }
}

/// Notifications du site : autoriser, bloquer, ou laisser le site demander (comme Safari > Réglages des sites).
private struct SiteNotificationRow: View {
    let origin: String
    let changed: () -> Void
    @State private var decision: Bool?

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: decision == true ? "bell.badge.fill" : decision == false ? "bell.slash" : "bell")
                .frame(width: 30, height: 30)
                .background(Circle().fill(decision == true ? Color.accentColor.opacity(0.25) : Color.primary.opacity(0.08)))
            VStack(alignment: .leading, spacing: 1) {
                Text("Notifications").font(.system(size: 13, weight: .medium))
                Text(decision == true ? "Autorisées" : decision == false ? "Bloquées" : "Le site demande")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Picker("", selection: Binding(get: { decision }, set: { value in
                decision = value
                var all = WebNotifications.shared.decisions
                all[origin] = value
                WebNotifications.shared.decisions = all
                if value == true { WebNotifications.shared.prepareSystemPermission() }
                changed()
            })) {
                Text("Demander").tag(Bool?.none)
                Text("Autoriser").tag(Bool?.some(true))
                Text("Bloquer").tag(Bool?.some(false))
            }
            .labelsHidden()
            .fixedSize()
        }
        .help("Autorisées : le site peut t'envoyer des notifications (la page se recharge).")
        .onAppear { decision = WebNotifications.shared.decisions[origin] }
    }
}

/// Technologies trouvées, rangées par catégorie.
struct SiteTechList: View {
    let techs: [SiteTech.Finding]

    var body: some View {
        let groups = SiteTech.categories.compactMap { category -> (String, [SiteTech.Finding])? in
            let items = techs.filter { $0.category == category }
            return items.isEmpty ? nil : (category, items)
        }
        VStack(alignment: .leading, spacing: 4) {
            ForEach(groups, id: \.0) { category, items in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(category)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(width: 92, alignment: .leading)
                    Text(items.map(\.label).joined(separator: ", "))
                        .font(.system(size: 12))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

/// Actions rapides de la barre (à côté des extensions) : capture de la page entière et technologies du site.
struct PageQuickActions: View {
    @EnvironmentObject private var store: BrowserStore
    @State private var techOpen = false

    var body: some View {
        if let tab = store.currentTab, tab.url != nil {
            HStack(spacing: 2) {
                IconButton(symbol: "rectangle.and.arrow.up.right.and.arrow.down.left",
                           help: "Capturer la page entière (⇧⌘2)") {
                    store.capture(fullPage: true)
                }
                IconButton(symbol: "cpu", help: "Technologies du site") { techOpen.toggle() }
                    .popover(isPresented: $techOpen, arrowEdge: .bottom) {
                        SiteTechPanel(tab: tab)
                            .opaquePopoverBackground()
                    }
            }
        }
    }
}

/// Fenêtre des technologies : l'analyse se lance à l'ouverture.
struct SiteTechPanel: View {
    @ObservedObject var tab: BrowserTab
    @State private var techs: [SiteTech.Finding]?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Technologies du site").font(.system(size: 13, weight: .semibold))
                Spacer()
                if techs == nil { ProgressView().controlSize(.small) }
            }
            if let techs {
                if techs.isEmpty {
                    Text("Rien de reconnu sur cette page.").font(.system(size: 12)).foregroundStyle(.secondary)
                } else {
                    SiteTechList(techs: techs)
                }
            }
            if let host = tab.url?.host {
                Text(host).font(.caption).foregroundStyle(.tertiary)
            }
        }
        .padding(14)
        .frame(width: 300)
        .task(id: tab.url) {
            techs = nil
            guard let webView = tab.webView else { techs = []; return }
            techs = await SiteTech.detect(in: webView)
        }
    }
}

/// Bouton « Copier le lien » de la barre du haut. À chaque copie (clic, ⇧⌘C, menus), l'icône devient
/// une coche verte qui rebondit et « Lien copié » glisse à côté, puis tout revient.
struct CopyLinkButton: View {
    @EnvironmentObject private var store: BrowserStore
    /// Côté du bouton : 26 pt dans la barre du haut, 22 pt dans le champ d'adresse de la barre latérale.
    var side: CGFloat = 26
    @State private var copied = false
    @State private var hover = false
    @State private var reset: Task<Void, Never>?

    var body: some View {
        // La confirmation s'affiche en bas de la page (`LinkCopiedPopup`) : ici, l'icône devient juste une coche.
        HStack(spacing: 4) {
            Button {
                if let tab = store.currentTab { store.copyURL(of: tab) }
            } label: {
                Image(systemName: copied ? "checkmark" : "link")
                    .font(.system(size: side < 26 ? 12 : 13, weight: copied ? .bold : .medium))
                    .foregroundStyle(copied ? Color.green : Color.primary)
                    .contentTransition(.symbolEffect(.replace))
                    .symbolEffect(.bounce, value: store.linkCopies)
                    .frame(width: side, height: side)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(hover ? Color.primary.opacity(0.1) : .clear))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Copier l'adresse (⇧⌘C)")
            .accessibilityLabel("Copier l'adresse")
            .onHover { hover = $0 }
        }
        .onChange(of: store.linkCopies) {
            withAnimation(.spring(duration: 0.3)) { copied = true }
            reset?.cancel()
            reset = Task {
                try? await Task.sleep(for: .seconds(1.6))
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.25)) { copied = false }
            }
        }
    }
}
