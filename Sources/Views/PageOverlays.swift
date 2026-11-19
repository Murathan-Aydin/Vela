import AppKit
import SwiftUI

// MARK: - Rechercher dans la page (⌘F)

struct FindBar: View {
    @EnvironmentObject private var store: BrowserStore
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            TextField("Rechercher dans la page", text: $store.findQuery)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .frame(width: 190)
                .focused($focused)
                .onSubmit { store.findNext() }
                .onExitCommand { store.hideFind() }
            if let count = store.findMatches, !store.findQuery.isEmpty {
                Text(count == 0 ? "Aucun résultat"
                     : store.findIndex.map { index in "\(index + 1) sur \(count)" }
                     ?? (count == 1 ? "1 résultat" : "\(count) résultats"))
                    .monospacedDigit()
                    .font(.system(size: 11))
                    .foregroundStyle(count == 0 ? Color.red : Color.secondary)
                    .fixedSize()
            }
            IconButton(symbol: "chevron.up", help: "Précédent (⇧⌘G)") { store.findNext(backwards: true) }
            IconButton(symbol: "chevron.down", help: "Suivant (⌘G ou Entrée)") { store.findNext() }
            IconButton(symbol: "xmark", help: "Fermer (Échap)") { store.hideFind() }
        }
        .padding(.leading, 10)
        .padding(.trailing, 4)
        .frame(height: 36)
        .cardBackground(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Color.primary.opacity(0.1)))
        .shadow(color: .black.opacity(0.18), radius: 10, y: 3)
        .onAppear { focused = true }
        .onChange(of: store.findFocusToken) { focused = true }
        // On cherche pendant la frappe, avec un court délai.
        .task(id: store.findQuery) {
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            await store.findAsYouType()
        }
    }
}

// MARK: - Adresse du lien survolé

struct LinkStatus: View {
    let url: URL

    var body: some View {
        Text(Self.display(url))
            .font(.system(size: 11))
            .lineLimit(1)
            .truncationMode(.middle)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .cardBackground(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(Color.primary.opacity(0.08)))
            .frame(maxWidth: 560, alignment: .leading)
            .padding(6)
            .allowsHitTesting(false)
    }

    static func display(_ url: URL) -> String {
        var text = url.absoluteString
        for prefix in ["https://", "http://"] where text.hasPrefix(prefix) {
            text.removeFirst(prefix.count)
        }
        if text.hasPrefix("www.") { text.removeFirst(4) }
        return text
    }
}

// MARK: - Aperçu flottant (Peek d'Arc)

/// Comme Arc : la page surgit du point de clic dans une grande carte, au-dessus de la fenêtre assombrie, avec à
/// droite trois boutons ronds (fermer, ouvrir dans un onglet, écran partagé). Clic à côté ou Échap : fermer.
struct PeekOverlay: View {
    @EnvironmentObject private var store: BrowserStore
    @EnvironmentObject private var layout: SidebarLayout
    @ObservedObject var tab: BrowserTab
    @State private var appeared = false

    /// Mesures d'Arc : carte large de 69 % de la zone de la page, à 10 pt du haut et du bas.
    private static let widthRatio: CGFloat = 0.69
    private static let verticalInset: CGFloat = 10
    private static let buttonSide: CGFloat = 28
    private static let buttonGap: CGFloat = 12

    var body: some View {
        GeometryReader { geo in
            let card = cardFrame(in: geo.size)
            // Point de clic, rapporté à la carte : c'est de là qu'elle grandit.
            let anchor = UnitPoint(
                x: (store.peekAnchor.x * geo.size.width - card.minX) / max(card.width, 1),
                y: (store.peekAnchor.y * geo.size.height - card.minY) / max(card.height, 1))
            ZStack(alignment: .topLeading) {
                Color.black.opacity(0.3)
                    .contentShape(Rectangle())
                    .onTapGesture { store.closePeek() }
                    .opacity(appeared ? 1 : 0)

                TabContent(tab: tab)
                    .background(Color(nsColor: .textBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Color.primary.opacity(0.1)))
                    .shadow(color: .black.opacity(0.35), radius: 30, y: 10)
                    .frame(width: card.width, height: card.height)
                    .scaleEffect(appeared ? 1 : 0.06, anchor: anchor)
                    .opacity(appeared ? 1 : 0)
                    .offset(x: card.minX, y: card.minY)

                VStack(spacing: 8) {
                    PeekButton(symbol: "xmark", help: "Fermer (Échap)") { store.closePeek() }
                    PeekButton(symbol: "arrow.up.left.and.arrow.down.right", help: "Ouvrir dans un onglet") {
                        store.expandPeek()
                    }
                    PeekButton(symbol: "rectangle.split.2x1", help: "Ouvrir en écran partagé") { store.splitPeek() }
                }
                .opacity(appeared ? 1 : 0)
                .offset(x: card.maxX + Self.buttonGap, y: card.minY + 2)
            }
        }
        .onAppear {
            withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) { appeared = true }
        }
        .background(KeyMonitor { event in
            // Échap ferme l'aperçu (sauf si la barre ⌘T ou la recherche sont ouvertes : elles passent avant).
            guard event.keyCode == 53, store.commandBar == nil, !store.findVisible else { return false }
            store.closePeek()
            return true
        })
    }

    /// Carte centrée sur la zone de la page (à côté de la barre latérale ancrée), boutons à sa droite.
    private func cardFrame(in size: CGSize) -> CGRect {
        let docked = !layout.compact
        let leading = docked && !layout.onRight ? layout.currentWidth : 0
        let trailing = docked && layout.onRight ? layout.currentWidth : 0
        let pageWidth = max(0, size.width - leading - trailing)
        let room = Self.buttonGap + Self.buttonSide + 16   // place des boutons, des deux côtés pour rester centré
        let width = min(max(pageWidth * Self.widthRatio, 420), max(0, pageWidth - 2 * room))
        return CGRect(x: leading + (pageWidth - width) / 2, y: Self.verticalInset,
                      width: width, height: max(0, size.height - 2 * Self.verticalInset))
    }
}

/// Bouton rond sombre à côté de l'aperçu, comme ceux d'Arc.
private struct PeekButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(Circle().fill(Color.black.opacity(hover ? 0.9 : 0.72)))
                .overlay(Circle().stroke(Color.white.opacity(0.15)))
                .shadow(color: .black.opacity(0.25), radius: 4, y: 1)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
        .onHover { hover = $0 }
    }
}

/// Intercepte des touches dans la fenêtre tant que la vue est affichée.
/// `handler` renvoie true si la touche est traitée (elle n'arrive alors pas à la page).
struct KeyMonitor: NSViewRepresentable {
    let handler: (NSEvent) -> Bool

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        view.handler = handler
        return view
    }

    func updateNSView(_ view: MonitorView, context: Context) {
        view.handler = handler
    }

    final class MonitorView: NSView {
        var handler: ((NSEvent) -> Bool)?
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, event.window === self.window, let handler = self.handler else { return event }
                return handler(event) ? nil : event
            }
        }
    }
}

// MARK: - Onglets archivés

struct ArchiveView: View {
    @EnvironmentObject private var store: BrowserStore
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @AppStorage(BrowserStore.archiveHoursKey) private var archiveHours = 24

    private var items: [ArchivedTab] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return q.isEmpty ? store.archive : store.searchArchive(q)
    }

    private var explanation: String {
        let delay: String
        switch archiveHours {
        case 0: return "Les onglets que tu fermes sont gardés ici. Archivage automatique désactivé (Réglages, ⌘,)."
        case 168: delay = "7 jours"
        case 720: delay = "30 jours"
        default: delay = "\(archiveHours) h"
        }
        return "Les onglets fermés, et ceux non épinglés que tu n'as pas ouverts depuis \(delay), sont rangés ici."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("", selection: $store.historyWindowShowsArchive) {
                Text("Historique").tag(false)
                Text("Onglets archivés").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 300)
            .frame(maxWidth: .infinity)
            if store.historyWindowShowsArchive {
                archiveContent
            } else {
                HistoryContent()
            }
        }
        .padding(20)
        .frame(width: 620, height: 580)
    }

    @ViewBuilder private var archiveContent: some View {
            Text(explanation)
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField("Rechercher dans les archives", text: $query)
                .textFieldStyle(.roundedBorder)

            if items.isEmpty {
                Text(store.archive.isEmpty ? "Aucun onglet archivé" : "Aucun résultat")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(items) { item in
                    ArchiveRow(item: item, spaceName: spaceName(item.spaceID))
                        .contentShape(Rectangle())
                        .onTapGesture { store.restore(item) }
                        .contextMenu {
                            Button("Rouvrir") { store.restore(item) }
                            Button("Ouvrir dans un aperçu") {
                                store.showArchive = false
                                store.openPeek(item.url)
                            }
                            Divider()
                            Button("Supprimer des archives") { store.removeFromArchive(item) }
                        }
                }
                .listStyle(.inset)
            }

            HStack {
                Button("Tout effacer") { store.clearArchive() }
                    .disabled(store.archive.isEmpty)
                Spacer()
                Button("Fermer") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
    }

    private func spaceName(_ id: UUID?) -> String? {
        store.spaces.first { s in s.id == id }?.name
    }
}

/// Historique de la session affichée, groupé par jour, avec recherche (⌘Y).
struct HistoryContent: View {
    @EnvironmentObject private var store: BrowserStore
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private var days: [(day: Date, entries: [HistoryEntry])] {
        let entries = store.recentHistory(matching: query.trimmingCharacters(in: .whitespaces).lowercased())
        let calendar = Calendar.current
        var result: [(day: Date, entries: [HistoryEntry])] = []
        for entry in entries.prefix(1_000) {
            let day = calendar.startOfDay(for: entry.last)
            if result.last?.day == day { result[result.count - 1].entries.append(entry) } else { result.append((day, [entry])) }
        }
        return result
    }

    var body: some View {
        Text(store.space.profileID == nil ? "Pages visitées (session commune)."
             : "Pages visitées dans la session de l'espace « \(store.space.name) ».")
            .font(.caption)
            .foregroundStyle(.secondary)
        TextField("Rechercher dans l'historique (titre ou adresse)", text: $query)
            .textFieldStyle(.roundedBorder)
        let days = days
        if days.isEmpty {
            Text(query.isEmpty ? "Historique vide" : "Aucun résultat")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List {
                ForEach(days, id: \.day) { group in
                    Section(Self.title(of: group.day)) {
                        ForEach(group.entries) { entry in
                            PageHistoryRow(entry: entry)
                                .contentShape(Rectangle())
                                .onTapGesture { open(entry) }
                                .contextMenu {
                                    Button("Ouvrir") { open(entry) }
                                    Button("Ouvrir dans un aperçu") {
                                        store.showArchive = false
                                        store.openPeek(entry.url)
                                    }
                                    Button("Copier l'adresse") {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(entry.url.absoluteString, forType: .string)
                                    }
                                    Divider()
                                    Button("Supprimer de l'historique") { store.removeFromHistory(entry) }
                                }
                        }
                    }
                }
            }
            .listStyle(.inset)
        }
        HStack {
            Menu("Effacer…") {
                Button("La dernière heure") { store.clearHistory(since: Date().addingTimeInterval(-3_600)) }
                Button("Aujourd'hui") { store.clearHistory(since: Calendar.current.startOfDay(for: Date())) }
                Button("Tout l'historique de cette session") { store.clearHistory(since: nil) }
            }
            .fixedSize()
            Spacer()
            Button("Fermer") { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
    }

    /// Ouvre la page : l'onglet existant si elle est déjà ouverte, sinon un nouvel onglet.
    private func open(_ entry: HistoryEntry) {
        store.showArchive = false
        store.go(to: entry.url, mode: .newTab)
    }

    private static func title(of day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return "Aujourd'hui" }
        if calendar.isDateInYesterday(day) { return "Hier" }
        return day.formatted(.dateTime.weekday(.wide).day().month(.wide))
    }
}

struct PageHistoryRow: View {
    let entry: HistoryEntry

    var body: some View {
        HStack(spacing: 10) {
            Favicon(url: entry.url, size: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.title.isEmpty ? LinkStatus.display(entry.url) : entry.title)
                    .lineLimit(1)
                Text(entry.url.host ?? entry.url.absoluteString)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 1) {
                Text(entry.last, format: .dateTime.hour().minute())
                if entry.visits > 1 { Text("\(entry.visits) visites") }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}

struct ArchiveRow: View {
    let item: ArchivedTab
    let spaceName: String?

    var body: some View {
        HStack(spacing: 10) {
            Favicon(url: item.url, size: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title.isEmpty ? LinkStatus.display(item.url) : item.title)
                    .lineLimit(1)
                Text([item.url.host, spaceName].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 1) {
                Text(item.date, format: .relative(presentation: .named))
                Text(item.automatic ? "archivé" : "fermé")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Bouclier du bloqueur (barre d'adresse)

struct BlockerShield: View {
    @ObservedObject var blocker = ContentBlocker.shared
    @ObservedObject var tab: BrowserTab

    var body: some View {
        if blocker.enabled, let url = tab.url, url.scheme?.hasPrefix("http") == true {
            let allowed = blocker.isAllowed(url)
            Button {
                Task {
                    await blocker.toggleSite(url)
                    tab.reload()
                }
            } label: {
                Image(systemName: allowed ? "shield.slash" : "shield.lefthalf.filled")
                    .font(.system(size: 11))
                    .foregroundStyle(allowed ? Color.orange : Color.secondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(allowed
                  ? "Bloqueur désactivé sur ce site : clic pour le réactiver"
                  : "Pubs et pisteurs bloqués : clic pour les autoriser sur ce site (si la page fonctionne mal)")
        }
    }
}
