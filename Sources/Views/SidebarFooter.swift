import AppKit
import SwiftUI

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
