import SwiftUI

/// Premier lancement de l'assistant : choisir où il tourne (dans le panneau ⌘J tant que rien n'est choisi).
struct AssistantOnboarding: View {
    @ObservedObject var assistant: Assistant
    @AppStorage(SettingsView.tabKey) private var settingsTab = SettingsView.Tab.general.rawValue

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Choisis ton assistant").font(.system(size: 15, weight: .bold))
            Text("Il lit la page ouverte pour répondre à tes questions. Tu peux changer à tout moment dans Réglages > Assistant.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            SetupCard(symbol: "apple.logo", title: "Apple Intelligence",
                      detail: AppleIntelligence.unavailableReason ?? "Déjà sur ton Mac · rien à installer · rien ne quitte ton Mac") {
                Button("Utiliser") { assistant.provider = .apple }
                    .disabled(!AppleIntelligence.isAvailable)
            }

            SetupCard(symbol: "desktopcomputer", title: "IA locale avec Ollama",
                      detail: "Gratuit · tourne sur ce Mac · \(OllamaManager.recommendation.model) conseillé "
                        + "(\(OllamaManager.recommendation.size), \(OllamaManager.recommendation.reason))") {
                EmptyView()
            } footer: {
                OllamaSetup(assistant: assistant, compact: true)
            }

            SetupCard(symbol: "cloud", title: "IA dans le cloud",
                      detail: "Claude, ChatGPT, Gemini, Mistral, OpenRouter · avec ta clé d'API · les pages lues sont envoyées au service") {
                SettingsLink { Text("Connecter…") }
                    .simultaneousGesture(TapGesture().onEnded { settingsTab = SettingsView.Tab.assistant.rawValue })
            }
        }
    }
}

private struct SetupCard<Action: View, Footer: View>: View {
    let symbol: String
    let title: String
    let detail: String
    @ViewBuilder let action: () -> Action
    @ViewBuilder var footer: () -> Footer

    init(symbol: String, title: String, detail: String, @ViewBuilder action: @escaping () -> Action,
         @ViewBuilder footer: @escaping () -> Footer = { EmptyView() }) {
        self.symbol = symbol
        self.title = title
        self.detail = detail
        self.action = action
        self.footer = footer
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 15))
                    .frame(width: 22)
                    .foregroundStyle(AssistantPanel.violet)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 13, weight: .semibold))
                    Text(detail)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                action().controlSize(.small)
            }
            footer()
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.04)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Color.primary.opacity(0.08)))
    }
}

/// Installation d'Ollama et de son modèle, avec la progression. `compact` : version courte pour le panneau.
struct OllamaSetup: View {
    @ObservedObject var assistant: Assistant
    var compact = false
    @ObservedObject private var ollama = OllamaManager.shared
    @State private var otherModel = ""

    private var recommended: String { OllamaManager.recommendation.model }
    private var hasRecommended: Bool {
        ollama.installedModels.contains { name in name == recommended || name.hasPrefix(recommended + ":") }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch ollama.state {
            case .checking:
                ProgressView().controlSize(.small)
            case .notInstalled:
                Button {
                    Task { await installAll() }
                } label: {
                    Label("Installer Ollama et \(recommended)", systemImage: "arrow.down.circle")
                }
                Text("Téléchargé depuis ollama.com (230 Mo), signature vérifiée, rangé dans Applications.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            case .stopped:
                Button("Démarrer Ollama") { Task { await ollama.start() } }
            case .downloading(let progress):
                ProgressView(value: progress) { Text("Téléchargement d'Ollama…").font(.system(size: 11)) }
            case .installing:
                Label("Vérification et installation…", systemImage: "checkmark.shield").font(.system(size: 12))
            case .starting:
                Label("Démarrage d'Ollama…", systemImage: "play.circle").font(.system(size: 12))
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.system(size: 11.5)).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Réessayer") { Task { await ollama.refresh() } }
            case .running:
                running
            }
        }
        .task { await ollama.refresh() }
    }

    @ViewBuilder
    private var running: some View {
        if let pull = ollama.pull {
            if let progress = pull.progress {
                ProgressView(value: progress) { Text("\(pull.model) · \(pull.status)").font(.system(size: 11)) }
            } else {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("\(pull.model) · \(pull.status)").font(.system(size: 11))
                }
            }
        } else if !hasRecommended && ollama.installedModels.isEmpty {
            Button {
                Task { await pullAndUse(recommended) }
            } label: {
                Label("Télécharger \(recommended) (\(OllamaManager.recommendation.size))", systemImage: "arrow.down.circle")
            }
        } else {
            HStack {
                Label("Ollama prêt · \(ollama.installedModels.count) modèle\(ollama.installedModels.count > 1 ? "s" : "")",
                      systemImage: "checkmark.circle.fill")
                    .font(.system(size: 12)).foregroundStyle(.green)
                Spacer()
                if assistant.provider != .ollama {
                    Button("Utiliser") { assistant.provider = .ollama }.controlSize(.small)
                }
            }
        }
        if let error = ollama.pullError {
            Text(error).font(.system(size: 11)).foregroundStyle(.orange)
        }
        if !compact && ollama.pull == nil {
            HStack {
                TextField("Autre modèle (ex. qwen3:8b, mistral, llama3.1:8b)", text: $otherModel)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { Task { await pullAndUse(otherModel) } }
                Button("Télécharger") { Task { await pullAndUse(otherModel) } }
                    .disabled(otherModel.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            Link("Catalogue des modèles Ollama", destination: URL(string: "https://ollama.com/library")!)
                .font(.system(size: 11))
        }
    }

    private func installAll() async {
        await ollama.install()
        if ollama.state == .running, !hasRecommended { await pullAndUse(recommended) }
        if ollama.state == .running { assistant.provider = .ollama }
    }

    private func pullAndUse(_ name: String) async {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        if await ollama.pullModel(name) {
            otherModel = ""
            assistant.provider = .ollama
            await assistant.refreshModels()
            if let installed = assistant.models.first(where: { model in model == name || model.hasPrefix(name + ":") }) {
                assistant.model = installed
            }
        }
    }
}

/// Bouton « historique » de l'en-tête du panneau : les conversations gardées sur ce Mac.
struct AssistantHistoryButton: View {
    @ObservedObject var assistant: Assistant
    @ObservedObject var history: AssistantHistory
    @State private var open = false

    var body: some View {
        IconButton(symbol: "clock.arrow.circlepath", help: "Historique des conversations") { open.toggle() }
            .popover(isPresented: $open, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Historique").font(.system(size: 13, weight: .semibold))
                        Spacer()
                        if !history.conversations.isEmpty {
                            Button("Tout effacer") { history.clear() }
                                .buttonStyle(.plain)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.bottom, 4)
                    if history.conversations.isEmpty {
                        Text(AssistantHistory.isEnabled ? "Aucune conversation pour l'instant."
                             : "L'historique est désactivé (Réglages > Assistant).")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 8)
                    } else {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 2) {
                                ForEach(history.conversations) { conversation in
                                    HistoryRow(conversation: conversation) {
                                        assistant.restore(conversation)
                                        open = false
                                    } delete: {
                                        history.delete(conversation.id)
                                    }
                                }
                            }
                        }
                        .frame(maxHeight: 360)
                    }
                    Label("Gardé sur ce Mac uniquement", systemImage: "lock")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .padding(.top, 4)
                }
                .padding(12)
                .frame(width: 320)
                .opaquePopoverBackground()
            }
    }
}

private struct HistoryRow: View {
    let conversation: AssistantConversation
    let select: () -> Void
    let delete: () -> Void
    @State private var hover = false

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(conversation.title).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                Text(conversation.date.formatted(.relative(presentation: .named)) + " · " + conversation.model)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if hover {
                Button(action: delete) {
                    Image(systemName: "trash").font(.system(size: 10))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Supprimer")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(hover ? 0.07 : 0)))
        .contentShape(Rectangle())
        .onTapGesture(perform: select)
        .onHover { hover = $0 }
    }
}
