import SwiftUI

struct OmniItem: Identifiable {
    enum Kind {
        case go(URL)
        case search(String)
        case switchTo(BrowserTab)
    }

    let id: String
    let kind: Kind
    let icon: String
    let title: String
    let subtitle: String?
    var favicon: URL? = nil

    // Sous-titres : d'où vient la proposition, puis l'adresse complète (sans « https:// »).

    @MainActor
    static func tab(_ tab: BrowserTab) -> OmniItem {
        OmniItem(id: "t:\(tab.id)", kind: .switchTo(tab), icon: "square.on.square",
                 title: tab.displayTitle, subtitle: source("Onglet ouvert", tab.url), favicon: tab.url)
    }

    static func history(_ entry: HistoryEntry) -> OmniItem {
        OmniItem(id: "h:\(entry.url.absoluteString)", kind: .go(entry.url), icon: "clock",
                 title: entry.title.isEmpty ? entry.url.absoluteString : entry.title,
                 subtitle: source("Historique", entry.url), favicon: entry.url)
    }

    static func archived(_ item: ArchivedTab) -> OmniItem {
        OmniItem(id: "a:\(item.id)", kind: .go(item.url), icon: "archivebox",
                 title: item.title.isEmpty ? item.url.absoluteString : item.title,
                 subtitle: source("Archive", item.url), favicon: item.url)
    }

    static func suggestion(_ text: String) -> OmniItem {
        OmniItem(id: "s:\(text)", kind: .search(text), icon: "magnifyingglass", title: text,
                 subtitle: "Suggestion Google")
    }

    /// « Historique · github.com/madev/Vela/pulls »
    private static func source(_ label: String, _ url: URL?) -> String {
        guard let url else { return label }
        return label + " · " + LinkStatus.display(url)
    }
}

/// Barre ⌘T / ⌘L : adresse, recherche Google, onglets ouverts, historique.
struct CommandBar: View {
    @EnvironmentObject private var store: BrowserStore
    let request: CommandBarRequest

    @State private var query: String
    @State private var suggestions: [String] = []
    @State private var selection = 0
    @FocusState private var focused: Bool

    init(request: CommandBarRequest) {
        self.request = request
        _query = State(initialValue: request.initial)
    }

    var body: some View {
        let list = items
        ZStack(alignment: .top) {
            Color.black.opacity(0.18)
                .contentShape(Rectangle())
                .onTapGesture { store.commandBar = nil }

            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 16))
                        .foregroundStyle(.secondary)
                    TextField(placeholder, text: $query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 18))
                        .focused($focused)
                        .onSubmit { run(list) }
                        .onKeyPress(.downArrow) { move(1, count: list.count); return .handled }
                        .onKeyPress(.upArrow) { move(-1, count: list.count); return .handled }
                        .onExitCommand { store.commandBar = nil }
                }
                .padding(.horizontal, 18)
                .frame(height: 56)

                if !list.isEmpty {
                    Divider()
                    VStack(spacing: 2) {
                        ForEach(Array(list.enumerated()), id: \.element.id) { index, item in
                            OmniRow(item: item, selected: index == selection)
                                .onTapGesture {
                                    selection = index
                                    run(list)
                                }
                                .onHover { inside in
                                    if inside { selection = index }
                                }
                        }
                    }
                    .padding(6)
                }
            }
            .frame(width: 640)
            .cardBackground(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.primary.opacity(0.08)))
            .shadow(color: .black.opacity(0.3), radius: 30, y: 12)
            .padding(.top, 110)
        }
        .task {
            try? await Task.sleep(for: .milliseconds(30))
            focused = true
        }
        .task(id: query) { await loadSuggestions() }
        .onChange(of: query) { selection = 0 }
    }

    private var placeholder: String {
        switch request.mode {
        case .newTab: "Rechercher sur Google ou saisir une adresse"
        case .editCurrent: "Adresse"
        case .newFavorite: "Adresse du site à ajouter aux favoris"
        }
    }

    // MARK: - Résultats

    private var items: [OmniItem] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let currentID = store.currentTab?.id

        // Rien de tapé : les derniers onglets utilisés
        if q.isEmpty {
            return store.allTabs
                .filter { tab in tab.url != nil && tab.id != currentID }
                .sorted { a, b in a.lastActive > b.lastActive }
                .prefix(6)
                .map { tab in OmniItem.tab(tab) }
        }

        var out: [OmniItem] = []
        switch Omnibox.interpret(q) {
        case .url(let url):
            out.append(OmniItem(id: "primary", kind: .go(url), icon: "arrow.up.right",
                                title: url.absoluteString, subtitle: "Ouvrir"))
        case .search(let text):
            out.append(OmniItem(id: "primary", kind: .search(text), icon: "magnifyingglass",
                                title: text, subtitle: "Rechercher sur Google"))
        }

        let lower = q.lowercased()
        out += store.allTabs
            .filter { tab in
                tab.id != currentID
                    && (tab.displayTitle.lowercased().contains(lower)
                        || (tab.url?.absoluteString.lowercased().contains(lower) ?? false))
            }
            .prefix(3)
            .map { tab in OmniItem.tab(tab) }

        out += store.searchHistory(lower).prefix(4).map { entry in OmniItem.history(entry) }

        out += store.searchArchive(lower).prefix(2).map { item in OmniItem.archived(item) }

        out += suggestions
            .filter { s in s.lowercased() != lower }
            .prefix(5)
            .map { s in OmniItem.suggestion(s) }

        // Pas de doublons d'identifiant
        var seen = Set<String>()
        return out.filter { item in seen.insert(item.id).inserted }
    }

    private func move(_ delta: Int, count: Int) {
        guard count > 0 else { return }
        selection = min(max(0, selection + delta), count - 1)
    }

    private func run(_ list: [OmniItem]) {
        guard !list.isEmpty else { return }
        store.perform(list[min(selection, list.count - 1)].kind, mode: request.mode)
    }

    private func loadSuggestions() async {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, case .search = Omnibox.interpret(q) else {
            suggestions = []
            return
        }
        try? await Task.sleep(for: .milliseconds(120))   // évite une requête par touche
        if Task.isCancelled { return }
        let result = await GoogleSuggest.fetch(q)
        if !Task.isCancelled { suggestions = result }
    }
}

struct OmniRow: View {
    let item: OmniItem
    let selected: Bool

    var body: some View {
        HStack(spacing: 12) {
            if let favicon = item.favicon {
                Favicon(url: favicon, size: 18)
            } else {
                Image(systemName: item.icon)
                    .frame(width: 18)
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title).lineLimit(1)
                if let subtitle = item.subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer()
            if case .switchTo = item.kind {
                // Comme Arc : l'onglet est déjà ouvert, on y va.
                HStack(spacing: 8) {
                    Text("Aller à l'onglet")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(selected ? .primary : .secondary)
                    Image(systemName: "arrow.right")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 24, height: 24)
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(selected ? Color.primary.opacity(0.9) : Color.primary.opacity(0.08)))
                        .foregroundStyle(selected ? Color(nsColor: .windowBackgroundColor) : .secondary)
                }
            } else if selected {
                Image(systemName: "return").foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 14))
        .padding(.horizontal, 12)
        .frame(height: 44)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(selected ? Color.accentColor.opacity(0.22) : .clear))
        .contentShape(Rectangle())
    }
}
