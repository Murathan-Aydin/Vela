import AppKit
import SwiftUI

/// Barre d'actions au-dessus du texte sélectionné, puis carte de réponse sous le passage.
/// « Continuer dans le chat » passe l'échange dans le panneau de l'assistant (⌘J).
struct SelectionPopup: View {
    @EnvironmentObject private var store: BrowserStore
    @ObservedObject var tab: BrowserTab
    let selection: SelectionActions.Selection
    @StateObject private var ask = SelectionAsk()
    @AppStorage(CustomSelectionAction.key) private var customData = Data()
    @AppStorage(SelectionActions.compactKey) private var compact = true
    /// Icône ✦ cliquée : la barre complète s'ouvre à sa place.
    @State private var expanded = false
    @FocusState private var questionFocused: Bool

    private static let barHeight: CGFloat = 32
    private static let cardWidth: CGFloat = 380
    private static let margin: CGFloat = 8

    var body: some View {
        GeometryReader { geo in
            let rect = selection.rect
            ZStack(alignment: .topLeading) {
                // Repère invisible en haut à gauche de la page : les guides d'alignement ci-dessous placent la barre
                // et la carte par rapport à lui. Sans lui, la vue est seule dans la pile et reste collée en haut à gauche.
                Color.clear.frame(width: 0, height: 0)
                if ask.action == nil && compact && !expanded {
                    // Juste l'icône, à droite de la fin du passage : la page garde ses propres outils
                    // (barre de mise en forme de Gmail…) et rien ne masque le texte.
                    let end = selection.end
                    sparkle
                        .alignmentGuide(.leading) { size in
                            -clamp(end.maxX + 10, size.width, in: geo.size.width)
                        }
                        .alignmentGuide(.top) { size in
                            -min(max(Self.margin, end.midY - size.height / 2), geo.size.height - size.height - Self.margin)
                        }
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                } else if ask.action == nil && compact {
                    // Ouverte depuis l'icône : la barre part de l'icône, sur la même ligne.
                    let end = selection.end
                    bar
                        .fixedSize()
                        .alignmentGuide(.leading) { size in
                            -clamp(end.maxX + 10, size.width, in: geo.size.width)
                        }
                        .alignmentGuide(.top) { size in
                            -min(max(Self.margin, end.midY - size.height / 2), geo.size.height - size.height - Self.margin)
                        }
                        .transition(.scale(scale: 0.9, anchor: .leading).combined(with: .opacity))
                } else if ask.action == nil {
                    bar
                        .fixedSize()
                        .alignmentGuide(.leading) { size in
                            -clamp(rect.midX - size.width / 2, size.width, in: geo.size.width)
                        }
                        .alignmentGuide(.top) { size in
                            let above = rect.minY - size.height - Self.margin
                            return -(above >= Self.margin ? above : rect.maxY + Self.margin)
                        }
                        .transition(.scale(scale: 0.9, anchor: .bottom).combined(with: .opacity))
                } else {
                    // La carte est une bulle macOS accrochée au passage (comme les Outils d'écriture d'Apple) :
                    // posée sur la page, son champ de saisie passait sous la page web et ne recevait pas le clic.
                    Color.clear
                        .frame(width: max(rect.width, 1), height: max(rect.height, 1))
                        .alignmentGuide(.leading) { _ in -rect.minX }
                        .alignmentGuide(.top) { _ in -rect.minY }
                        .popover(isPresented: cardShown, arrowEdge: .bottom) {
                            card(maxHeight: geo.size.height)
                                .frame(width: Self.cardWidth)
                                .opaquePopoverBackground()
                        }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
        }
        .animation(.spring(duration: 0.25), value: ask.action)
        .animation(.spring(duration: 0.25), value: expanded)
        // Bulle ouverte : la page ne la ferme plus en perdant sa sélection (le champ de saisie prend la main).
        .onChange(of: ask.action) { tab.pinSelection(ask.action != nil) }
        .onDisappear {
            tab.pinSelection(false)
            ask.cancel()   // bulle disparue (autre onglet…) : la réponse en cours n'est plus attendue
        }
        .background(KeyMonitor { event in
            // ⌘C deux fois de suite : « Reformuler » s'ouvre directement (le premier ⌘C copie, comme d'habitude).
            if event.keyCode == 8, event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
               !event.isARepeat, ask.action == nil {
                if ask.copiedTwice(at: event.timestamp) {
                    expanded = true
                    ask.run(.rephrase, on: selection.text, tab: tab, store: store)
                    return true
                }
                return false
            }
            // Échap : la barre d'adresse et la recherche dans la page passent d'abord.
            guard event.keyCode == 53, store.commandBar == nil, !store.findVisible else { return false }
            // Bulle ouverte : elle se ferme, le passage reste sélectionné (⌘C ⌘C la rouvre). Sinon tout se ferme.
            if ask.action != nil {
                closeCard()
                return true
            }
            ask.cancel()
            tab.updateSelection(nil, force: true)
            return false   // simple barre : la page reçoit aussi Échap (fermer sa propre fenêtre)
        })
    }

    /// Bulle ouverte tant qu'une action est choisie ; la fermer (clic à côté, Échap) ferme tout.
    private var cardShown: Binding<Bool> {
        Binding(get: { ask.action != nil }, set: { shown in
            guard !shown else { return }
            closeCard()
        })
    }

    /// Ferme la bulle sans oublier la sélection : le texte est toujours sélectionné dans la page, l'icône ✦ et
    /// ⌘C ⌘C restent disponibles sans tout resélectionner.
    private func closeCard() {
        ask.dismiss()
        expanded = false
    }

    private func clamp(_ x: CGFloat, _ width: CGFloat, in total: CGFloat) -> CGFloat {
        min(max(Self.margin, x), max(Self.margin, total - width - Self.margin))
    }

    // MARK: - Barre

    /// Icône seule (mode compact) : un clic ouvre la barre.
    private var sparkle: some View {
        Button {
            expanded = true
        } label: {
            Image(systemName: "sparkles")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(AssistantPanel.violet)
                .frame(width: 26, height: 26)
                .cardBackground(Circle())
                .overlay(Circle().stroke(Color.primary.opacity(0.12)))
                .shadow(color: .black.opacity(0.2), radius: 6, y: 2)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("Actions de l'assistant sur ce passage")
    }

    private var bar: some View {
        HStack(spacing: 2) {
            Image(systemName: "sparkles")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(AssistantPanel.violet)
                .padding(.horizontal, 8)
            ForEach(SelectionAsk.Action.quick, id: \.self) { action in
                BarButton(title: action.title) { ask.run(action, on: selection.text, tab: tab, store: store) }
            }
            customActions
            Divider().frame(height: 16).padding(.horizontal, 2)
            BarButton(title: "Demander…") { ask.startQuestion() }
            BarButton(symbol: "bubble.left.and.text.bubble.right", help: "Ouvrir dans le chat (⌘J)") {
                store.assistant.ask(about: selection.text)
                tab.updateSelection(nil, force: true)
            }
        }
        .padding(.horizontal, 4)
        .frame(height: Self.barHeight)
        .cardBackground(Capsule())
        .overlay(Capsule().stroke(Color.primary.opacity(0.12)))
        .shadow(color: .black.opacity(0.22), radius: 10, y: 3)
    }

    /// Actions personnelles (Réglages > Assistant) : deux dans la barre, les autres dans un menu.
    @ViewBuilder private var customActions: some View {
        let custom = CustomSelectionAction.decode(customData).filter { action in
            !action.title.trimmingCharacters(in: .whitespaces).isEmpty
                && !action.prompt.trimmingCharacters(in: .whitespaces).isEmpty
        }
        if !custom.isEmpty {
            Divider().frame(height: 16).padding(.horizontal, 2)
            ForEach(custom.prefix(custom.count > 2 ? 1 : 2)) { action in
                BarButton(title: action.title) { run(action) }
            }
            if custom.count > 2 {
                Menu {
                    ForEach(custom.dropFirst()) { action in
                        Button(action.title) { run(action) }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .padding(.horizontal, 6)
                .help("Mes actions")
            }
        }
    }

    private func run(_ custom: CustomSelectionAction) {
        ask.run(.custom(title: custom.title, prompt: custom.prompt), on: selection.text, tab: tab, store: store)
    }

    // MARK: - Carte

    private func card(maxHeight: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles").foregroundStyle(AssistantPanel.violet)
                Text(ask.action?.title ?? "")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                Button {
                    closeCard()
                } label: {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).frame(width: 20, height: 20)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Fermer (Échap)")
            }

            Text("« \(selection.text) »")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .truncationMode(.tail)

            if ask.action == .ask && ask.question == nil {
                HStack(spacing: 6) {
                    TextField("Ta question sur ce passage…", text: $ask.draft)
                        .textFieldStyle(.plain)
                        .focused($questionFocused)
                        .font(.system(size: 13))
                        .onSubmit { ask.submitQuestion(on: selection.text, tab: tab, store: store) }
                    Button {
                        ask.submitQuestion(on: selection.text, tab: tab, store: store)
                    } label: {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 24, height: 24)
                            .background(Circle().fill(AssistantPanel.blue))
                    }
                    .buttonStyle(.plain)
                    .disabled(ask.draft.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(0.05)))
            } else {
                ScrollView {
                    Group {
                        if ask.answer.isEmpty && ask.busy {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.small)
                                Text("Réflexion…").foregroundStyle(.secondary)
                            }
                        } else {
                            Text(LocalizedStringKey(ask.answer))
                                .foregroundStyle(ask.failed ? Color.red : Color.primary)
                                .textSelection(.enabled)
                        }
                    }
                    .font(.system(size: 13))
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: min(320, maxHeight * 0.45))
                .fixedSize(horizontal: false, vertical: true)

                if !ask.busy && !ask.answer.isEmpty {
                    HStack(spacing: 8) {
                        CardButton(title: "Copier", symbol: "doc.on.doc") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(ask.answer, forType: .string)
                        }
                        Spacer()
                        CardButton(title: selection.editable ? "Chat" : "Continuer dans le chat",
                                   symbol: "bubble.left.and.text.bubble.right", prominent: !selection.editable) {
                            store.assistant.continueInChat(question: ask.chatQuestion(for: selection.text),
                                                           answer: ask.answer, source: "cet onglet")
                            tab.updateSelection(nil, force: true)
                        }
                        // Passage pris dans un champ : la réponse remplace le texte déjà saisi.
                        if selection.editable, let webView = tab.webView {
                            CardButton(title: "Remplacer", symbol: "text.insert", prominent: true) {
                                let text = SelectionAsk.insertable(ask.answer)
                                let selection = selection
                                tab.updateSelection(nil, force: true)
                                Task { _ = await SelectionActions.replace(selection, with: text, in: webView) }
                            }
                        }
                    }
                }
            }
        }
        .padding(14)
        .onAppear { questionFocused = ask.action == .ask }
    }
}

private struct BarButton: View {
    var title: String?
    var symbol: String?
    var help: String?
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Group {
                if let title {
                    Text(title).font(.system(size: 12, weight: .medium))
                } else if let symbol {
                    Image(systemName: symbol).font(.system(size: 11, weight: .medium))
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(Capsule().fill(Color.primary.opacity(hover ? 0.1 : 0)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(help ?? title ?? "")
        .onHover { hover = $0 }
    }
}

private struct CardButton: View {
    let title: String
    let symbol: String
    var prominent = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(prominent ? Color.white : Color.primary)
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(Capsule().fill(prominent ? AssistantPanel.blue : Color.primary.opacity(0.07)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// Une demande de la barre d'actions : action choisie, réponse qui arrive au fil de l'eau.
@MainActor
final class SelectionAsk: ObservableObject {
    enum Action: Hashable {
        case explain, summarize, translate, rephrase, ask
        /// Action ajoutée dans les Réglages.
        case custom(title: String, prompt: String)

        static let quick: [Action] = [.explain, .summarize, .translate, .rephrase]

        var title: String {
            switch self {
            case .explain: "Expliquer"
            case .summarize: "Résumer"
            case .translate: "Traduire"
            case .rephrase: "Reformuler"
            case .ask: "Demander"
            case .custom(let title, _): title
            }
        }

        var instruction: String {
            switch self {
            case .explain: "Explique simplement ce passage, dans le contexte de la page."
            case .summarize: "Résume ce passage en deux ou trois phrases."
            case .translate: "Traduis ce passage en français ; s'il est déjà en français, traduis-le en anglais."
            case .rephrase: "Reformule ce passage de façon plus claire et plus concise, en corrigeant les fautes, "
                + "dans la même langue et le même ton. Réponds seulement avec le texte reformulé, sans guillemets."
            case .ask: ""
            case .custom(_, let prompt): prompt
            }
        }
    }

    @Published private(set) var action: Action?
    @Published private(set) var answer = ""
    @Published private(set) var busy = false
    @Published private(set) var failed = false
    @Published var draft = ""
    /// Question posée avec « Demander… » (nil : pas encore envoyée).
    @Published private(set) var question: String?

    private var task: Task<Void, Never>?

    func startQuestion() {
        action = .ask
    }

    func submitQuestion(on text: String, tab: BrowserTab, store: BrowserStore) {
        let question = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else { return }
        self.question = question
        start(question, text: text, tab: tab, store: store)
    }

    func run(_ action: Action, on text: String, tab: BrowserTab, store: BrowserStore) {
        self.action = action
        start(action.instruction, text: text, tab: tab, store: store)
    }

    /// Question à reprendre dans le panneau, pour garder le fil.
    func chatQuestion(for text: String) -> String {
        let quoted = "« \(text.prefix(500)) »"
        if let question { return quoted + "\n\n" + question }
        return (action?.title ?? "") + " : " + quoted
    }

    /// ⌘C : vrai si c'est un second appui en moins d'une demi-seconde (raccourci « Reformuler »).
    /// WebKit renvoie à l'app la touche qu'il a reçue : le même appui passe deux fois, avec le même horodatage
    /// (ou presque). Seuls deux appuis séparés d'au moins 80 ms comptent.
    private var lastCopy: TimeInterval?

    func copiedTwice(at timestamp: TimeInterval) -> Bool {
        if let lastCopy {
            let gap = timestamp - lastCopy
            if gap < 0.08 { return false }   // même appui, renvoyé par la page
            if gap < 0.5 {
                self.lastCopy = nil
                return true
            }
        }
        lastCopy = timestamp
        return false
    }

    /// Texte à insérer : sans les guillemets dont le modèle entoure parfois sa réponse.
    static func insertable(_ answer: String) -> String {
        var text = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        for (open, close) in [("\"", "\""), ("«", "»"), ("“", "”")]
        where text.hasPrefix(open) && text.hasSuffix(close) && text.count > 1 {
            text = String(text.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
        }
        return text
    }

    func cancel() {
        task?.cancel()
        task = nil
    }

    /// Bulle fermée : plus d'action en cours, prête pour la suivante sur le même passage.
    func dismiss() {
        cancel()
        action = nil
        question = nil
        answer = ""
        draft = ""
        busy = false
        failed = false
    }

    private func start(_ instruction: String, text: String, tab: BrowserTab, store: BrowserStore) {
        cancel()
        answer = ""
        failed = false
        busy = true
        let assistant = store.assistant
        task = Task { [weak self] in
            do {
                try await assistant.quickAnswer(instruction, about: text, in: tab) { chunk in
                    self?.answer += chunk
                }
            } catch where Assistant.isCancellation(error) {
            } catch {
                self?.failed = true
                self?.answer = "Impossible de joindre le modèle : \(error.localizedDescription). "
                    + "Vérifie le serveur dans Réglages > Assistant."
            }
            self?.busy = false
        }
    }
}
