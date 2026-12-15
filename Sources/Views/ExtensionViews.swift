import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// Boutons des extensions (icône + badge), dans la barre latérale ou la barre du haut.
struct ExtensionButtons: View {
    @ObservedObject var manager = ExtensionManager.shared
    @EnvironmentObject private var store: BrowserStore

    var body: some View {
        let items = manager.enabledContexts
        if !items.isEmpty {
            HStack(spacing: 2) {
                ForEach(items, id: \.0.id) { item, _ in
                    ExtensionButton(id: item.id, name: item.name)
                }
            }
            // Icônes et badges mis à jour par les extensions
            .id(manager.actionsVersion)
        }
    }
}

private struct ExtensionButton: View {
    @ObservedObject var manager = ExtensionManager.shared
    @EnvironmentObject private var store: BrowserStore
    let id: String
    let name: String

    var body: some View {
        let badge = manager.badge(for: id, tab: store.currentTab)
        Button {
            manager.performAction(id)
        } label: {
            Group {
                if let icon = manager.icon(for: id, tab: store.currentTab) {
                    Image(nsImage: icon).resizable().interpolation(.high)
                } else {
                    Image(systemName: "puzzlepiece.extension")
                }
            }
            .frame(width: 16, height: 16)
            .frame(width: 26, height: 26)
            .overlay(alignment: .topTrailing) {
                if !badge.isEmpty {
                    Text(badge)
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 3)
                        .background(Capsule().fill(Color.red))
                        .offset(x: 2, y: -1)
                }
            }
            .contentShape(Rectangle())
            .background(AnchorView(id: id))
        }
        .buttonStyle(.plain)
        .help(name)
        .contextMenu {
            Button("Options de l'extension") { manager.openOptions(id) }
                .disabled(manager.contexts[id]?.optionsPageURL == nil)
            Button("Désactiver") { Task { await manager.setEnabled(false, id: id) } }
        }
    }
}

/// Retient la vue du bouton : la popup de l'extension s'y accroche.
private struct AnchorView: NSViewRepresentable {
    let id: String

    func makeNSView(context: Context) -> Anchor {
        let view = Anchor()
        view.id = id
        return view
    }

    func updateNSView(_ view: Anchor, context: Context) {
        view.id = id
    }

    /// Ne se déclare que lorsqu'il est affiché : la popup s'accroche toujours à un bouton visible.
    final class Anchor: NSView {
        var id = ""

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            MainActor.assumeIsolated {
                let manager = ExtensionManager.shared
                if window != nil {
                    manager.anchors[id] = self
                } else if manager.anchors[id] === self {
                    manager.anchors[id] = nil
                }
            }
        }
    }
}

/// Réglages > Extensions, comme dans Safari : la liste à gauche (« Ajouter des extensions », puis les
/// extensions installées, chacune avec sa case), le détail de la sélection à droite.
struct ExtensionSettings: View {
    @ObservedObject private var manager = ExtensionManager.shared
    /// nil : « Ajouter des extensions » ; sinon l'identifiant d'une extension installée.
    @State private var selection: String?

    var body: some View {
        HStack(spacing: 12) {
            sidebar
                .frame(width: 210)
            Group {
                if let id = selection, let item = manager.installed.first(where: { $0.id == id }) {
                    ExtensionDetail(item: item) { selection = nil }
                } else {
                    AddExtensionsPane()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 8).fill(.background.opacity(0.5)))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
        }
        .padding(16)
    }

    private var sidebar: some View {
        List(selection: Binding(get: { selection ?? "" }, set: { selection = $0 == "" ? nil : $0 })) {
            Label("Ajouter des extensions", systemImage: "puzzlepiece.extension.fill")
                .tag("")
            if !manager.installed.isEmpty {
                Section("Installées") {
                    ForEach(manager.installed) { item in
                        HStack(spacing: 8) {
                            Toggle("", isOn: Binding(
                                get: { item.enabled },
                                set: { on in Task { await manager.setEnabled(on, id: item.id) } }))
                                .labelsHidden()
                                .toggleStyle(.checkbox)
                            ExtensionIcon(id: item.id, size: 20)
                            Text(item.name).lineLimit(1)
                            if manager.errors[item.id] != nil {
                                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                            }
                        }
                        .tag(item.id)
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

private struct ExtensionIcon: View {
    @ObservedObject private var manager = ExtensionManager.shared
    let id: String
    let size: CGFloat

    var body: some View {
        Group {
            if let icon = manager.icon(for: id, tab: nil) {
                Image(nsImage: icon).resizable().interpolation(.high)
            } else {
                Image(systemName: "puzzlepiece.extension").resizable().scaledToFit().foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
    }
}

/// Détail d'une extension installée : nom, version, description, autorisations, options, suppression.
private struct ExtensionDetail: View {
    @ObservedObject private var manager = ExtensionManager.shared
    let item: ExtensionManager.Installed
    let onRemove: () -> Void

    private var webExtension: WKWebExtension? { manager.contexts[item.id]?.webExtension }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 14) {
                    ExtensionIcon(id: item.id, size: 48)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.name).font(.title3.weight(.semibold))
                        if let version = webExtension?.displayVersion {
                            Text("Version \(version)").font(.caption).foregroundStyle(.secondary)
                        }
                        Text(item.isAppExtension ? "Extension Safari d'une app" : "Extension web")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                Toggle("Activer \(item.name)", isOn: Binding(
                    get: { item.enabled },
                    set: { on in Task { await manager.setEnabled(on, id: item.id) } }))
                if let error = manager.errors[item.id] {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let text = webExtension?.displayDescription, !text.isEmpty {
                    Text(text).fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    if manager.contexts[item.id]?.optionsPageURL != nil {
                        Button("Réglages…") { manager.openOptions(item.id) }
                    }
                    Button("Désinstaller", role: .destructive) {
                        manager.remove(item.id)
                        onRemove()
                    }
                }
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    Text("Autorisations").font(.headline)
                    let permissions = permissionLines
                    if permissions.isEmpty {
                        Text("Aucune autorisation particulière.").foregroundStyle(.secondary)
                    }
                    ForEach(permissions, id: \.self) { line in
                        Label(line, systemImage: "checkmark.shield").font(.callout)
                    }
                }
                if manager.usesNativeMessaging(item.id) {
                    Divider()
                    VStack(alignment: .leading, spacing: 6) {
                        Text("App du Mac associée").font(.headline)
                        Text("Cette extension parle à une app installée sur ce Mac. Si l'app refuse la connexion, "
                             + "ajoute Vela à la liste des navigateurs autorisés dans ses réglages.")
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Montrer Vela dans le Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                        }
                    }
                }
            }
            .padding(20)
        }
    }

    /// Ce que l'extension demande à faire, en clair.
    private var permissionLines: [String] {
        guard let ext = webExtension else { return [] }
        var lines: [String] = []
        let patterns = ext.requestedPermissionMatchPatterns.union(ext.optionalPermissionMatchPatterns)
        if patterns.contains(where: { $0.matchesAllHosts }) {
            lines.append("Lire et modifier les pages de tous les sites")
        } else if !patterns.isEmpty {
            let hosts = patterns.compactMap(\.host).filter { !$0.isEmpty }.sorted()
            lines.append("Lire et modifier les pages de : " + hosts.prefix(5).joined(separator: ", ")
                         + (hosts.count > 5 ? "…" : ""))
        }
        let known: [(WKWebExtension.Permission, String)] = [
            (.tabs, "Voir les onglets ouverts"),
            (.storage, "Enregistrer des données"),
            (.cookies, "Lire les cookies"),
            (.contextMenus, "Ajouter des entrées au clic droit"),
            (.nativeMessaging, "Communiquer avec une app du Mac"),
            (.declarativeNetRequest, "Bloquer ou modifier des requêtes"),
            (.webNavigation, "Suivre la navigation"),
            (.scripting, "Exécuter du code dans les pages"),
            (.alarms, "Programmer des tâches"),
        ]
        let requested = ext.requestedPermissions.union(ext.optionalPermissions)
        lines += known.filter { requested.contains($0.0) }.map(\.1)
        return lines
    }
}

/// « Ajouter des extensions » : Chrome Web Store, fichier, autres navigateurs, extensions Safari des apps.
private struct AddExtensionsPane: View {
    @ObservedObject private var manager = ExtensionManager.shared
    @State private var available: [ExtensionManager.Available] = []
    @State private var foreign: [ExtensionSupport.Foreign] = []
    @State private var storeLink = ""
    @State private var busy = false

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                Image(systemName: "puzzlepiece.extension.fill")
                    .font(.system(size: 44))
                    .foregroundStyle(.tint)
                    .padding(.top, 8)
                Text("Optimisez votre navigation avec des extensions : bloqueurs de publicité, gestionnaires de mots "
                     + "de passe, traducteurs et bien plus encore.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button {
                        NSWorkspace.shared.open(URL(string: "https://chromewebstore.google.com")!)
                    } label: {
                        Label("Parcourir le Chrome Web Store", systemImage: "safari")
                    }
                    .buttonStyle(.borderedProminent)
                    Button("Depuis un fichier…", action: chooseFile)
                }
                HStack {
                    TextField("Coller le lien d'une extension du Chrome Web Store", text: $storeLink)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(installFromStore)
                    Button("Installer", action: installFromStore)
                        .disabled(storeLink.trimmingCharacters(in: .whitespaces).isEmpty || busy)
                }

                let installedIDs = Set(manager.installed.compactMap(\.chromeID))
                let others = foreign.filter { !installedIDs.contains($0.chromeID) }
                if !others.isEmpty {
                    group("Depuis tes autres navigateurs") {
                        ForEach(others) { item in
                            row(item.name, detail: "\(item.browser) · \(item.version)") {
                                busy = true
                                Task { await manager.install(item); busy = false }
                            }
                        }
                    }
                }
                let installedPaths = Set(manager.installed.map(\.path))
                let apps = available.filter { !installedPaths.contains($0.path) }
                if !apps.isEmpty {
                    group("Extensions Safari de tes apps") {
                        ForEach(apps) { item in
                            row(item.name, detail: item.appName) { Task { await manager.install(item) } }
                        }
                    }
                }
                Text("Format des extensions Chrome, Firefox et Safari (manifest.json). Vela les adapte à WebKit : "
                     + "certaines fonctions propres à Chrome peuvent manquer.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(20)
        }
        .task {
            available = await Task.detached { ExtensionManager.availableAppExtensions() }.value
            foreign = await Task.detached { ExtensionSupport.scanOtherBrowsers() }.value
        }
    }

    private func group<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row(_ name: String, detail: String, action: @escaping () -> Void) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(name)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Ajouter", action: action).disabled(busy)
        }
    }

    private func installFromStore() {
        let link = storeLink
        busy = true
        Task {
            await manager.installFromWebStore(link)
            busy = false
            storeLink = ""
        }
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.message = "Choisis le dossier d'une extension (avec manifest.json), ou un fichier .zip ou .crx"
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.folder, .zip, UTType(filenameExtension: "crx") ?? .data]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await manager.install(from: url) }
    }
}

/// Sur une page d'extension du Chrome Web Store, qui grise son bouton hors de Chrome : bandeau « Ajouter à Vela ».
struct WebStoreBanner: View {
    @ObservedObject private var manager = ExtensionManager.shared
    let url: URL
    let id: String
    @State private var busy = false

    /// Identifiant de l'extension si `url` est une page d'extension du Chrome Web Store.
    static func extensionID(in url: URL?) -> String? {
        guard let url, let host = url.host?.lowercased() else { return nil }
        let isStore = host == "chromewebstore.google.com"
            || (host == "chrome.google.com" && url.path.hasPrefix("/webstore"))
        guard isStore, url.path.contains("/detail/") else { return nil }
        return url.pathComponents.first(where: ExtensionSupport.isChromeID)
    }

    var body: some View {
        let installed = manager.installed.contains { $0.chromeID == id }
        HStack(spacing: 10) {
            Image(systemName: "puzzlepiece.extension.fill").foregroundStyle(.tint)
            Text(installed ? "Cette extension est installée dans Vela." : "Cette extension peut s'installer dans Vela.")
                .font(.callout)
            Spacer()
            if installed {
                Label("Installée", systemImage: "checkmark").foregroundStyle(.green).font(.callout.weight(.medium))
            } else if busy {
                ProgressView().controlSize(.small)
            } else {
                Button("Ajouter à Vela") {
                    busy = true
                    Task {
                        await manager.installFromWebStore(id)
                        busy = false
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
        .padding(.top, 10)
        .padding(.horizontal, 60)
    }
}
