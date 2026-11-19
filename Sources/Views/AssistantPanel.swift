import SwiftUI

/// Panneau de l'assistant IA, à droite de la page (⌘J), d'après la maquette « Assistant IA à droite ».
struct AssistantPanel: View {
    @EnvironmentObject private var store: BrowserStore
    @ObservedObject var assistant: Assistant
    @FocusState private var inputFocused: Bool
    @AppStorage(SettingsView.tabKey) private var settingsTab = SettingsView.Tab.general.rawValue

    static let width: CGFloat = 340
    static let violet = Color(red: 0.42, green: 0.31, blue: 0.88)
    static let blue = Color(red: 0.30, green: 0.55, blue: 0.96)

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(0.5)
            if assistant.isConfigured {
                contextBar
                Divider().opacity(0.5)
            }
            conversation
            if assistant.isConfigured {
                quickActions
                input
            }
            Label(assistant.provider?.privacyNote ?? "Choisis où tourne l'assistant",
                  systemImage: assistant.provider?.isCloud == true ? "cloud" : "lock")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.bottom, 10)
        }
        .frame(width: Self.width)
        .frame(maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Color.primary.opacity(0.08)))
        .shadow(color: .black.opacity(0.2), radius: 5, y: 1)
        .onAppear { inputFocused = true }
        .onChange(of: assistant.draft) { inputFocused = true }
    }

    // MARK: - En-tête

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkles")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Self.violet)
            Text("Assistant").font(.system(size: 14, weight: .bold))
            Text("⌘J").font(.system(size: 11)).foregroundStyle(.secondary)
            Spacer()
            AssistantHistoryButton(assistant: assistant, history: assistant.history)
            IconButton(symbol: "square.and.pencil", help: "Nouvelle conversation") { assistant.newConversation() }
            IconButton(symbol: "xmark", help: "Fermer (⌘J)") { assistant.toggle() }
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .frame(height: 44)
    }

    // MARK: - Modèle et contexte

    private var contextBar: some View {
        HStack(spacing: 6) {
            Menu {
                if assistant.models.isEmpty {
                    Text(assistant.serverReachable == false ? "Serveur injoignable" : "Aucun modèle")
                } else {
                    Picker("Modèle", selection: $assistant.model) {
                        ForEach(assistant.models, id: \.self) { name in Text(name).tag(name) }
                    }
                    .pickerStyle(.inline)
                }
                Divider()
                Button("Actualiser la liste") { Task { await assistant.refreshModels() } }
                SettingsLink { Text("Changer d'assistant…") }
                    .simultaneousGesture(TapGesture().onEnded { settingsTab = SettingsView.Tab.assistant.rawValue })
            } label: {
                HStack(spacing: 6) {
                    Circle()
                        .fill(assistant.serverReachable == false ? Color.red : assistant.serverReachable == true ? .green : .gray)
                        .frame(width: 7, height: 7)
                    Text(assistant.model.isEmpty ? "Choisir un modèle" : assistant.model)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
                }
                .font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(Capsule().strokeBorder(Color.primary.opacity(0.12)))
                .contentShape(Capsule())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Modèle utilisé")

            ContextChip(title: "Cet onglet", symbol: "doc.text", active: assistant.includePage) {
                assistant.includePage.toggle()
            }
            .help(assistant.includePage ? "La page affichée est lue avec chaque question" : "La page n'est pas lue")

            ContextChip(title: "Web", symbol: "globe", active: assistant.webSearch) {
                assistant.webSearch.toggle()
            }
            .help(assistant.webSearch ? "Recherche sur le web à chaque question"
                  : "Recherche sur le web seulement quand tu le demandes (« cherche… »)")

            ForEach(assistant.mentions, id: \.id) { tab in
                ContextChip(title: tab.displayTitle, symbol: "at", active: true) { assistant.removeMention(tab) }
                    .help("Retirer cet onglet")
            }
            Spacer(minLength: 0)
            AssistantUsageChip(assistant: assistant, usage: assistant.usage)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    // MARK: - Conversation

    private var conversation: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if !assistant.isConfigured {
                        AssistantOnboarding(assistant: assistant)
                    } else if assistant.messages.isEmpty {
                        EmptyAssistant(provider: assistant.provider, serverReachable: assistant.serverReachable)
                    }
                    ForEach(assistant.messages) { message in
                        MessageView(message: message,
                                    open: { url in store.openTab(url: url) },
                                    execute: { assistant.executePlan(message.id, store: store) },
                                    cancel: { assistant.cancelPlan(message.id) },
                                    canHighlight: message.readsCurrentPage && !assistant.isBusy,
                                    highlight: { assistant.highlight(message.id, store: store) },
                                    clear: { assistant.clearHighlights(store: store) })
                            .id(message.id)
                    }
                    if let status = assistant.status {
                        ThinkingRow(text: status)
                            .id("status")
                    }
                }
                .padding(14)
            }
            .onChange(of: assistant.messages) {
                if let last = assistant.messages.last {
                    withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    private var quickActions: some View {
        ScrollView(.horizontal, showsIndicators: false) { quickActionButtons }
            .disabled(assistant.isBusy)
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
    }

    private var quickActionButtons: some View {
        HStack(spacing: 6) {
            QuickAction(title: "Résumer la page") {
                assistant.quickAction("Résume cette page en quelques points.", store: store)
            }
            QuickAction(title: "Point sur l'espace") {
                assistant.quickAction("/espace", store: store)
            }
            QuickAction(title: "Analyse technique") {
                assistant.quickAction("/dev", store: store)
            }
            QuickAction(title: "Traduire") {
                assistant.quickAction("Traduis le contenu principal de cette page en français.", store: store)
            }
            TableExportButton()
        }
    }

    // MARK: - Saisie

    private var input: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Commandes « / » : la liste apparaît dès qu'on tape « / ».
            let commands = AssistantCommand.suggestions(for: assistant.draft)
            if !commands.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(commands) { command in
                        Button {
                            assistant.draft = "/" + command.rawValue + " "
                        } label: {
                            HStack(spacing: 8) {
                                Text("/" + command.rawValue)
                                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(AssistantPanel.violet)
                                Text(command.title).font(.system(size: 11.5)).foregroundStyle(.secondary)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.bottom, 2)
            }
            TextField("Demande quelque chose sur cette page, ou @ pour un autre onglet",
                      text: $assistant.draft, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .lineLimit(1...6)
                .focused($inputFocused)
                .onSubmit { assistant.send(assistant.draft, store: store) }
            HStack(spacing: 6) {
                Menu {
                    ForEach(store.orderedTabs.filter { tab in tab !== store.activeTab && tab.url != nil }, id: \.id) { tab in
                        Button(tab.displayTitle) { assistant.mention(tab) }
                    }
                } label: {
                    Text("@ Onglet")
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 8)
                        .frame(height: 24)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Ajouter un autre onglet à la question")

                Button {
                    Task {
                        if let text = await store.activeTab?.selectedText(), !text.isEmpty {
                            assistant.ask(about: text)
                        }
                    }
                } label: {
                    Image(systemName: "text.viewfinder")
                        .font(.system(size: 12))
                        .frame(width: 26, height: 24)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
                }
                .buttonStyle(.plain)
                .help("Citer le texte sélectionné dans la page")

                Spacer()
                Button {
                    if assistant.isBusy { assistant.stop() } else { assistant.send(assistant.draft, store: store) }
                } label: {
                    Image(systemName: assistant.isBusy ? "stop.fill" : "arrow.up")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(Self.blue))
                }
                .buttonStyle(.plain)
                .disabled(!assistant.isBusy && assistant.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                // Pas de ⌘↩ ici : déjà pris par « Ouvrir l'aperçu dans un onglet ». Entrée envoie (onSubmit).
                .help(assistant.isBusy ? "Arrêter" : "Envoyer (Entrée)")
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.03)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.primary.opacity(0.1)))
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }
}

private struct ContextChip: View {
    let title: String
    let symbol: String
    let active: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .lineLimit(1)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(active ? AssistantPanel.blue : Color.secondary)
                .padding(.horizontal, 9)
                .frame(height: 26)
                .frame(maxWidth: 140)
                .background(Capsule().fill(active ? AssistantPanel.blue.opacity(0.1) : Color.primary.opacity(0.05)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

private struct QuickAction: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(Capsule().strokeBorder(Color.primary.opacity(0.14)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

private struct MessageView: View {
    let message: AssistantMessage
    /// Ouvre une source web dans un nouvel onglet.
    let open: (URL) -> Void
    /// Plan d'actions sur la page : l'exécuter ou l'abandonner.
    let execute: () -> Void
    let cancel: () -> Void
    /// La réponse parle de la page affichée : « Surligner dans la page » (comme la maquette).
    let canHighlight: Bool
    let highlight: () -> Void
    let clear: () -> Void

    var body: some View {
        switch message.role {
        case .user:
            HStack {
                Spacer(minLength: 40)
                Text(message.text)
                    .font(.system(size: 13))
                    .foregroundStyle(.white)
                    .textSelection(.enabled)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(AssistantPanel.blue))
            }
        case .assistant:
            VStack(alignment: .leading, spacing: 8) {
                Text(LocalizedStringKey(message.text))
                    .font(.system(size: 13))
                    .foregroundStyle(message.failed ? Color.red : Color.primary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if !message.sources.isEmpty || message.duration != nil {
                    HStack(spacing: 6) {
                        if !message.sources.isEmpty {
                            MetaChip(text: "Source : " + message.sources.joined(separator: ", "))
                        }
                        if let duration = message.duration, duration > 0 {
                            MetaChip(text: duration.formatted(.number.precision(.fractionLength(1))) + " s · local")
                        }
                    }
                }
                if let plan = message.plan {
                    PlanCard(plan: plan, execute: execute, cancel: cancel)
                }
                if !message.webSources.isEmpty {
                    WebSourcesList(sources: message.webSources, open: open)
                }
                if canHighlight && !message.failed && message.duration != nil {
                    highlightRow
                }
            }
        }
    }
}

extension MessageView {
    @ViewBuilder
    fileprivate var highlightRow: some View {
        if message.highlighting {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text("Recherche dans la page…").font(.system(size: 12)).foregroundStyle(.secondary)
            }
        } else if let count = message.highlighted {
            HStack(spacing: 8) {
                Label(count == 0 ? "Rien trouvé dans la page"
                      : "\(count) élément\(count > 1 ? "s" : "") surligné\(count > 1 ? "s" : "")",
                      systemImage: count == 0 ? "questionmark.circle" : "highlighter")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(count == 0 ? Color.secondary : Color.orange)
                if count > 0 {
                    Button("Retirer", action: clear)
                        .buttonStyle(.plain)
                        .font(.system(size: 12))
                        .foregroundStyle(AssistantPanel.blue)
                }
            }
        } else {
            Button(action: highlight) {
                Label("Surligner dans la page", systemImage: "highlighter")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(AssistantPanel.violet)
                    .padding(.horizontal, 10)
                    .frame(height: 26)
                    .background(Capsule().fill(AssistantPanel.violet.opacity(0.1)))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("Le modèle retrouve les éléments de sa réponse dans la page, Vela les surligne")
        }
    }
}

/// Plan d'actions sur la page : chaque action, puis « Exécuter » / « Annuler ». Après exécution, le résultat
/// de chaque action (faite, élément introuvable, refusée).
private struct PlanCard: View {
    let plan: PageActionPlan
    let execute: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(plan.actions) { action in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: symbol(for: action))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(color(for: action))
                        .frame(width: 14)
                    Text(action.summary)
                        .font(.system(size: 12.5))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            switch plan.state {
            case .proposed:
                let started = plan.actions.contains { action in action.outcome != nil }
                HStack(spacing: 8) {
                    Button(action: execute) {
                        Label(started ? "Confirmer" : "Exécuter", systemImage: started ? "checkmark" : "play.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .frame(height: 26)
                            .background(Capsule().fill(AssistantPanel.violet))
                    }
                    .buttonStyle(.plain)
                    Button("Annuler", action: cancel)
                        .buttonStyle(.plain)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(started ? "Envoi, paiement ou suppression : ton accord d'abord" : "Rien n'est fait sans ton accord")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
            case .running:
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text("Actions en cours…").font(.system(size: 12)).foregroundStyle(.secondary)
                }
            case .executed:
                let done = plan.actions.filter { action in action.outcome == .done }.count
                Label(done == plan.actions.count ? "Fait" : "\(done) sur \(plan.actions.count) faites",
                      systemImage: done == plan.actions.count ? "checkmark.circle.fill" : "exclamationmark.triangle")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(done == plan.actions.count ? Color.green : Color.orange)
            case .cancelled:
                Text("Annulé").font(.system(size: 12)).foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(AssistantPanel.violet.opacity(0.07)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(AssistantPanel.violet.opacity(0.25)))
    }

    private func symbol(for action: PageAction) -> String {
        switch action.outcome {
        case .done?: return "checkmark"
        case .notFound?: return "questionmark"
        case .refused?: return "nosign"
        case nil where PageAgent.isRisky(action):
            return "hand.raised"
        case nil:
            switch action.kind {
            case .fill: return "character.cursor.ibeam"
            case .select: return "list.bullet"
            case .check, .uncheck: return "checkmark.square"
            case .click: return "cursorarrow.click"
            }
        }
    }

    private func color(for action: PageAction) -> Color {
        switch action.outcome {
        case .done?: .green
        case .notFound?, .refused?: .orange
        case nil: AssistantPanel.violet
        }
    }
}

/// « Tableaux » : les tableaux de la page, à copier ou enregistrer en CSV (sans passer par le modèle : exact).
private struct TableExportButton: View {
    @EnvironmentObject private var store: BrowserStore
    @State private var open = false
    @State private var tables: [PageAgent.Table]?
    @State private var copied: Int?

    var body: some View {
        QuickAction(title: "Tableaux → CSV") {
            tables = nil
            open = true
            Task {
                if let tab = store.activeTab { tables = await PageAgent.tables(in: tab) } else { tables = [] }
            }
        }
        .popover(isPresented: $open, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Tableaux de la page").font(.system(size: 13, weight: .semibold))
                if let tables {
                    if tables.isEmpty {
                        Text("Aucun tableau trouvé sur cette page.")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    ForEach(tables) { table in
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(table.title).font(.system(size: 12, weight: .medium)).lineLimit(1)
                                Text("\(table.rows) lignes · \(table.columns) colonnes")
                                    .font(.system(size: 10.5)).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 8)
                            Button(copied == table.id ? "Copié" : "Copier") { Task { await copy(table) } }
                                .controlSize(.small)
                            Button("Enregistrer…") { Task { await save(table) } }
                                .controlSize(.small)
                        }
                    }
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .padding(12)
            .frame(width: 340)
            .opaquePopoverBackground()
        }
    }

    private func copy(_ table: PageAgent.Table) async {
        guard let tab = store.activeTab, let csv = await PageAgent.csv(table: table.id, in: tab) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(csv, forType: .string)
        copied = table.id
    }

    private func save(_ table: PageAgent.Table) async {
        guard let tab = store.activeTab, let csv = await PageAgent.csv(table: table.id, in: tab) else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = (table.title.isEmpty ? "tableau" : table.title)
            .replacingOccurrences(of: "/", with: "-") + ".csv"
        open = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        // BOM UTF-8 : Excel reconnaît alors les accents.
        try? (Data([0xEF, 0xBB, 0xBF]) + Data(csv.utf8)).write(to: url)
    }
}

/// Pages trouvées sur le web, numérotées comme dans la réponse ([1], [2]…) ; un clic les ouvre dans un onglet.
private struct WebSourcesList: View {
    let sources: [WebSource]
    let open: (URL) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(sources.prefix(6).enumerated()), id: \.element.id) { index, source in
                Button { open(source.url) } label: {
                    HStack(spacing: 6) {
                        Text("\(index + 1)")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 16, height: 16)
                            .background(Circle().fill(AssistantPanel.blue))
                        Favicon(url: source.url, size: 12)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(source.title).font(.system(size: 11.5, weight: .medium)).lineLimit(1)
                            Text(AddressLabel.short(source.url)).font(.system(size: 10.5)).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.04)))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(source.url.absoluteString)
            }
        }
    }
}

private struct MetaChip: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.06)))
    }
}

/// « ••• Lecture de 2 onglets… »
private struct ThinkingRow: View {
    let text: String

    var body: some View {
        HStack(spacing: 8) {
            TimelineView(.animation(minimumInterval: 0.3)) { context in
                let step = Int(context.date.timeIntervalSinceReferenceDate / 0.3) % 3
                HStack(spacing: 4) {
                    ForEach(0..<3, id: \.self) { index in
                        Circle()
                            .fill(AssistantPanel.violet.opacity(index == step ? 0.9 : 0.3))
                            .frame(width: 6, height: 6)
                    }
                }
            }
            Text(text).font(.system(size: 13)).foregroundStyle(.secondary)
        }
    }
}

private struct EmptyAssistant: View {
    let provider: AssistantProvider?
    let serverReachable: Bool?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Pose une question sur la page, ou cite un autre onglet avec @.")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
            if serverReachable == false {
                Label(provider?.needsKey == true
                      ? "\(provider?.name ?? "Le service") ne répond pas : vérifie ta clé d'API dans Réglages > Assistant."
                      : provider == .apple ? (AppleIntelligence.unavailableReason ?? "Apple Intelligence est indisponible.")
                      : "Ton serveur ne répond pas. Lance Ollama (ou ton serveur), ou change d'assistant dans "
                        + "Réglages > Assistant.", systemImage: "exclamationmark.triangle")
                    .font(.system(size: 12))
                    .foregroundStyle(.orange)
            }
        }
    }
}
