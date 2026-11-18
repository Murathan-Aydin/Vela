import AppKit
import SwiftUI
import UniformTypeIdentifiers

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

/// Réglages > Extensions
struct ExtensionSettings: View {
    @ObservedObject private var manager = ExtensionManager.shared
    @State private var available: [ExtensionManager.Available] = []
    @State private var foreign: [ExtensionSupport.Foreign] = []
    @State private var storeLink = ""
    @State private var busy = false

    var body: some View {
        Form {
            Section {
                if manager.installed.isEmpty {
                    Text("Aucune extension.")
                        .foregroundStyle(.secondary)
                }
                ForEach(manager.installed) { item in
                    HStack(spacing: 10) {
                        Group {
                            if let icon = manager.icon(for: item.id, tab: nil) {
                                Image(nsImage: icon).resizable()
                            } else {
                                Image(systemName: "puzzlepiece.extension")
                            }
                        }
                        .frame(width: 18, height: 18)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.name)
                            if let error = manager.errors[item.id] {
                                Text(error).font(.caption).foregroundStyle(.red)
                            } else if item.isAppExtension {
                                Text("Extension Safari d'une app").font(.caption).foregroundStyle(.secondary)
                            } else if manager.usesNativeMessaging(item.id) {
                                Text("Reliée à son app sur le Mac").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        if manager.contexts[item.id]?.optionsPageURL != nil {
                            Button("Options") { manager.openOptions(item.id) }
                        }
                        Toggle("", isOn: Binding(
                            get: { item.enabled },
                            set: { on in Task { await manager.setEnabled(on, id: item.id) } }))
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                        Button {
                            manager.remove(item.id)
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                        .help("Supprimer")
                    }
                }
                Button("Ajouter un dossier, un .zip ou un .crx…", action: chooseFile)
            } header: {
                Text("Installées")
            } footer: {
                Text("Format des extensions Chrome, Firefox et Safari (manifest.json). Vela les adapte à WebKit : "
                     + "certaines fonctions propres à Chrome peuvent manquer.")
            }

            if manager.installed.contains(where: { item in manager.usesNativeMessaging(item.id) }) {
                Section {
                    Text("1Password (et les extensions du même type) vérifie le navigateur avant de s'y connecter. "
                         + "Dans 1Password : Réglages > Navigateur > Ajouter un navigateur, puis choisis Vela.")
                        .fixedSize(horizontal: false, vertical: true)
                    LabeledContent("Vela se trouve ici") {
                        Button("Montrer dans le Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                        }
                    }
                    Text(Bundle.main.bundlePath)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                } header: {
                    Text("Autoriser Vela dans l'app")
                }
            }

            Section {
                HStack {
                    TextField("Lien ou identifiant d'une extension", text: $storeLink)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(installFromStore)
                    Button("Installer", action: installFromStore)
                        .disabled(storeLink.trimmingCharacters(in: .whitespaces).isEmpty || busy)
                }
            } header: {
                Text("Chrome Web Store")
            } footer: {
                Text("Copie le lien de la page de l'extension sur chromewebstore.google.com.")
            }

            Section("Depuis tes autres navigateurs") {
                let installedIDs = Set(manager.installed.compactMap(\.chromeID))
                let list = foreign.filter { f in !installedIDs.contains(f.chromeID) }
                if list.isEmpty {
                    Text("Aucune autre extension trouvée dans Arc, Dia ou Chrome.").foregroundStyle(.secondary)
                }
                ForEach(list) { item in
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.name)
                            Text("\(item.browser) · \(item.version)").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Ajouter") {
                            busy = true
                            Task {
                                await manager.install(item)
                                busy = false
                            }
                        }
                        .disabled(busy)
                    }
                }
            }

            Section("Extensions Safari de tes apps") {
                let installedPaths = Set(manager.installed.map(\.path))
                let list = available.filter { a in !installedPaths.contains(a.path) }
                if list.isEmpty {
                    Text("Aucune autre trouvée dans Applications.").foregroundStyle(.secondary)
                }
                ForEach(list) { item in
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.name)
                            Text(item.appName).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Ajouter") { Task { await manager.install(item) } }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .task {
            available = await Task.detached { ExtensionManager.availableAppExtensions() }.value
            foreign = await Task.detached { ExtensionSupport.scanOtherBrowsers() }.value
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
