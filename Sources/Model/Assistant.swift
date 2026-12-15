import AppKit
import SwiftUI
import WebKit

/// Un message de la conversation avec l'assistant.
struct AssistantMessage: Identifiable, Equatable, Codable {
    enum Role: String, Codable { case user, assistant }

    var id = UUID()
    let role: Role
    var text: String
    /// Onglets lus pour répondre (« Source : cet onglet »).
    var sources: [String] = []
    /// Durée de la réponse, affichée sous le message (« 1,8 s · local »).
    var duration: TimeInterval?
    var failed = false
    /// Surlignage dans la page (comme la maquette) : en cours, puis nombre d'éléments surlignés.
    var highlighting = false
    var highlighted: Int?
    /// La réponse s'appuie sur la page affichée : on peut y surligner les éléments cités.
    var readsCurrentPage = false
    /// Pages trouvées par la recherche web, citées [1], [2]… dans la réponse.
    var webSources: [WebSource] = []
    /// Actions proposées sur la page (remplir, cocher, cliquer…), à confirmer avant exécution.
    var plan: PageActionPlan?
    /// Page affichée quand la question a été posée : l'échange n'est rappelé au modèle que sur cette même page.
    var page: String?

    enum CodingKeys: String, CodingKey {
        case id, role, text, sources, duration, failed, highlighting, highlighted, readsCurrentPage, webSources, plan, page
    }

    init(role: Role, text: String, sources: [String] = []) {
        self.role = role
        self.text = text
        self.sources = sources
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        role = try container.decode(Role.self, forKey: .role)
        text = try container.decode(String.self, forKey: .text)
        sources = try container.decodeIfPresent([String].self, forKey: .sources) ?? []
        duration = try container.decodeIfPresent(TimeInterval.self, forKey: .duration)
        failed = try container.decodeIfPresent(Bool.self, forKey: .failed) ?? false
        page = try container.decodeIfPresent(String.self, forKey: .page)
        highlighted = try container.decodeIfPresent(Int.self, forKey: .highlighted)
        readsCurrentPage = try container.decodeIfPresent(Bool.self, forKey: .readsCurrentPage) ?? false
        webSources = try container.decodeIfPresent([WebSource].self, forKey: .webSources) ?? []
        plan = try container.decodeIfPresent(PageActionPlan.self, forKey: .plan)
    }
}

/// Assistant IA à droite (⌘J) : discute de la page ouverte, ou d'autres onglets cités avec @.
/// Fournisseurs (`AssistantProvider`) : Apple Intelligence et Ollama sur ce Mac, un serveur à toi (protocole
/// « compatible OpenAI »), ou un service cloud avec ta clé d'API (Claude, ChatGPT, Gemini, Mistral, OpenRouter).
@MainActor
final class Assistant: ObservableObject {
    enum Key {
        static let provider = "assistant.provider"
        /// Adresse du serveur perso (et ancienne adresse unique, avant le choix du fournisseur).
        static let baseURL = "assistant.baseURL"
        /// Ancienne clé d'API en clair : passée dans le trousseau au premier lancement.
        static let legacyAPIKey = "assistant.apiKey"
        static let legacyModel = "assistant.model"
        static func model(_ provider: AssistantProvider) -> String { "assistant.model.\(provider.rawValue)" }
    }

    /// Ancienne adresse par défaut (Ollama).
    static let defaultBaseURL = AssistantProvider.ollama.defaultBaseURL
    /// Texte lu par onglet : au-delà, la page est coupée (les petits modèles ont un contexte limité).
    var maxPageCharacters: Int { provider?.pageCharacters ?? 24_000 }

    @Published var isOpen = false
    @Published private(set) var messages: [AssistantMessage] = []
    /// Texte de la zone de saisie (pré-rempli par « Demander à l'assistant » sur une sélection).
    @Published var draft = ""
    /// Lire l'onglet affiché avec chaque question (pastille « Cet onglet »).
    @Published var includePage = true
    /// Agir sur la page à chaque demande (pastille « Agir ») ; sinon seulement quand la demande le dit
    /// (« remplis… », « clique… », « coche… »). Le plan est toujours montré avant d'être exécuté.
    @Published var actOnPage = false
    /// Chercher sur le web à chaque question (pastille « Web ») ; sinon seulement quand la question le demande.
    @Published var webSearch = UserDefaults.standard.bool(forKey: WebSearch.enabledKey) {
        didSet { UserDefaults.standard.set(webSearch, forKey: WebSearch.enabledKey) }
    }
    /// Autres onglets cités avec @.
    @Published private(set) var mentions: [BrowserTab] = []
    @Published private(set) var models: [String] = []
    /// nil : rien de choisi (premier lancement) — le panneau propose de configurer l'assistant.
    @Published var provider: AssistantProvider? {
        didSet {
            guard provider != oldValue else { return }
            UserDefaults.standard.set(provider?.rawValue, forKey: Key.provider)
            models = []
            serverReachable = nil
            model = provider.flatMap { provider in UserDefaults.standard.string(forKey: Key.model(provider)) } ?? ""
            Task { await refreshModels() }
        }
    }
    @Published var model: String {
        didSet {
            if let provider { UserDefaults.standard.set(model, forKey: Key.model(provider)) }
        }
    }
    /// Conversations passées, gardées sur ce Mac.
    let history = AssistantHistory()
    /// Tokens consommés (conversation, jour, mois) et coût estimé.
    let usage = AssistantUsage()
    /// Identifiant de la conversation affichée, pour la mettre à jour dans l'historique.
    private var conversationID = UUID()
    /// nil : pas encore vérifié ; false : serveur injoignable.
    @Published private(set) var serverReachable: Bool?
    /// Réponse en cours : « Lecture de 2 onglets… », puis « Réflexion… ».
    @Published private(set) var status: String?

    private var task: Task<Void, Never>?
    /// Change à chaque nouvelle conversation : une réponse d'avant ne touche plus à l'état du panneau.
    private var generation = 0

    init() {
        let defaults = UserDefaults.standard
        var chosen = defaults.string(forKey: Key.provider).flatMap(AssistantProvider.init(rawValue:))
        // Avant le choix du fournisseur, il n'y avait qu'une adresse (Ollama par défaut) : on la reprend.
        if chosen == nil, defaults.object(forKey: Key.baseURL) != nil || defaults.object(forKey: Key.legacyModel) != nil {
            let legacy = defaults.string(forKey: Key.baseURL) ?? Self.defaultBaseURL
            chosen = legacy == Self.defaultBaseURL ? .ollama : .custom
            if let chosen {
                defaults.set(chosen.rawValue, forKey: Key.provider)
                if let model = defaults.string(forKey: Key.legacyModel) { defaults.set(model, forKey: Key.model(chosen)) }
            }
            if let key = defaults.string(forKey: Key.legacyAPIKey), !key.isEmpty {
                AssistantKeychain.setKey(key, for: .custom)
            }
            defaults.removeObject(forKey: Key.legacyAPIKey)
        }
        provider = chosen
        model = chosen.flatMap { provider in defaults.string(forKey: Key.model(provider)) } ?? ""
        // Ollama prévient l'assistant quand il démarre (ou que ses modèles changent) : une seule liste à jour.
        OllamaManager.shared.assistant = self
        // Le `didSet` de `provider` ne joue pas dans `init` : la liste des modèles est chargée ici au lancement,
        // sinon les Réglages affichaient « Aucun modèle trouvé » tant que le panneau ⌘J n'avait pas été ouvert.
        if chosen != nil { Task { await refreshModels() } }
    }

    var isConfigured: Bool { provider != nil }
    var isBusy: Bool { status != nil }

    /// Adresse de l'API du fournisseur choisi.
    var baseURL: String {
        guard let provider else { return "" }
        if provider == .custom {
            return UserDefaults.standard.string(forKey: Key.baseURL) ?? provider.defaultBaseURL
        }
        return provider.defaultBaseURL
    }

    private var apiKey: String { provider.map(AssistantKeychain.key(for:)) ?? "" }

    // MARK: - Panneau

    func toggle() {
        // Sans animation de mise en page : faire varier la largeur de la page à chaque image oblige le moteur web
        // à tout remettre en page (jusqu'à 5 images/s sur un gros site). Le panneau apparaît seul en fondu.
        isOpen.toggle()
        if isOpen && models.isEmpty { Task { await refreshModels() } }
        // Panneau fermé : le modèle local est libéré peu après (s'il ne sert pas entre-temps).
        if !isOpen { scheduleModelUnload(after: 30) }
    }

    // MARK: - Mémoire du modèle local

    /// Ollama garde le modèle en mémoire (plusieurs Go) tant qu'on ne lui dit pas de le libérer. Vela le fait après
    /// ce délai sans s'en servir (minutes ; 0 : jamais). Il se recharge tout seul à la question suivante.
    static let unloadMinutesKey = "assistant.unloadMinutes"
    private var unloadTask: Task<Void, Never>?

    private var unloadDelay: Double? {
        UserDefaults.standard.register(defaults: [Self.unloadMinutesKey: 2.0])
        let minutes = UserDefaults.standard.double(forKey: Self.unloadMinutesKey)
        return minutes > 0 ? minutes * 60 : nil
    }

    private func scheduleModelUnload(after seconds: Double? = nil) {
        guard provider == .ollama, let delay = unloadDelay else { return }
        unloadTask?.cancel()
        unloadTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(min(seconds ?? delay, delay)))
            guard !Task.isCancelled, let self, !self.isBusy else { return }
            await self.unloadModel()
        }
    }

    /// Ollama : `keep_alive: 0` décharge le modèle tout de suite (API native, pas la partie compatible OpenAI).
    func unloadModel() async {
        guard provider == .ollama, !model.isEmpty,
              let url = URL(string: "http://localhost:11434/api/generate") else { return }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["model": model, "keep_alive": 0])
        _ = try? await URLSession.shared.data(for: request)
    }

    func open() {
        if !isOpen { toggle() }
    }

    func newConversation() {
        // La réponse en cours s'arrête ; ses derniers morceaux ne trouveront plus leur message (voir `update`).
        task?.cancel()
        task = nil
        generation += 1
        conversationID = UUID()
        usage.resetConversation()
        status = nil
        messages = []
        mentions = []
        draft = ""
    }

    func mention(_ tab: BrowserTab) {
        guard !mentions.contains(where: { other in other === tab }) else { return }
        mentions.append(tab)
    }

    func removeMention(_ tab: BrowserTab) {
        mentions.removeAll { other in other === tab }
    }

    /// Clic droit sur un texte sélectionné > « Demander à l'assistant ».
    func ask(about selection: String) {
        open()
        let quoted = selection.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !quoted.isEmpty else { return }
        draft = "« \(quoted.prefix(2_000)) »\n\n"
    }

    /// Rouvre une conversation de l'historique.
    func restore(_ conversation: AssistantConversation) {
        newConversation()
        conversationID = conversation.id
        messages = conversation.messages.map { message in
            var message = message
            message.highlighting = false
            message.highlighted = nil
            return message
        }
        open()
    }

    private func saveToHistory() {
        history.save(id: conversationID, messages: messages, provider: provider, model: model)
    }

    // MARK: - Modèles

    /// Chargement de la liste en cours, et pour quel fournisseur : un deuxième appel attend celui-là au lieu de
    /// relancer une requête (lancement, Réglages, panneau et démarrage d'Ollama peuvent tomber en même temps).
    private var refreshing: (provider: AssistantProvider?, task: Task<Void, Never>)?

    /// Liste des modèles du fournisseur ; garde le modèle choisi s'il existe encore, sinon le modèle conseillé.
    func refreshModels() async {
        if let refreshing, refreshing.provider == provider {
            await refreshing.task.value
            return
        }
        let task = Task { await loadModels() }
        refreshing = (provider, task)
        await task.value
        if refreshing?.task == task { refreshing = nil }
    }

    private func loadModels() async {
        guard let provider else {
            models = []
            serverReachable = nil
            return
        }
        if provider == .apple {
            let available = AppleIntelligence.isAvailable
            models = available ? ["Apple Intelligence"] : []
            model = available ? "Apple Intelligence" : ""
            serverReachable = available
            return
        }
        if provider.needsKey && apiKey.isEmpty {
            models = []
            serverReachable = false
            return
        }
        guard let url = endpoint("models") else {
            serverReachable = false
            return
        }
        var request = URLRequest(url: url, timeoutInterval: 8)
        authorize(&request)
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            let list = try JSONDecoder().decode(ModelList.self, from: data)
            guard self.provider == provider else { return }
            models = provider.chatModels(list.data.map(\.id))
            serverReachable = true
            if model.isEmpty || !models.contains(model) {
                model = provider.preferredModels.first(where: models.contains) ?? models.first ?? ""
            }
        } catch {
            guard self.provider == provider else { return }
            serverReachable = false
        }
    }

    // MARK: - Questions

    /// Envoie une question. `store` donne l'onglet affiché et les onglets cités, lus avant d'interroger le modèle.
    /// L'intention est devinée d'après la demande (agir sur la page, chercher sur le web, répondre), sans bouton à
    /// presser. Une commande « / » (« /remplir », « /chercher »…) force le mode.
    func send(_ text: String, store: BrowserStore) {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty, !isBusy else { return }
        draft = ""
        var asked = AssistantMessage(role: .user, text: typed)
        asked.page = store.activeTab?.url?.absoluteString
        messages.append(asked)
        var question = typed
        let command = AssistantCommand.parse(typed)
        if let command {
            switch command.command {
            case .resumer: question = "Résume cette page en quelques points. " + command.rest
            case .espace:
                question = "Fais le point sur ces onglets : pour chacun, une ligne avec l'essentiel, puis ce qu'ils "
                    + "ont en commun ou ce qu'il reste à faire. " + command.rest
            case .traduire: question = "Traduis le contenu principal de cette page en français. " + command.rest
            case .tableau:
                task = Task { await copyFirstTable(from: store.activeTab) }
                return
            default: question = command.rest.isEmpty ? typed : command.rest
            }
        }
        var tabs: [BrowserTab] = []
        if includePage, let current = store.activeTab, current.url != nil { tabs.append(current) }
        // Onglets mentionnés fermés depuis : retirés.
        mentions.removeAll { tab in !store.allTabs.contains { other in other === tab } }
        for tab in mentions where !tabs.contains(where: { other in other === tab }) { tabs.append(tab) }
        // Tout l'espace (« /espace », « résume mes onglets ») : les 12 onglets les plus récents, favoris compris.
        let wholeSpace = command?.command == .espace || (command == nil && AssistantCommand.wantsSpace(question))
        if wholeSpace {
            let all = (store.essentials + store.space.tabs).filter { tab in tab.url != nil }
                .sorted { a, b in a.lastActive > b.lastActive }
            for tab in all.prefix(12) where !tabs.contains(where: { other in other === tab }) { tabs.append(tab) }
        }
        let current = store.activeTab
        // Relance juste après un plan (« tu n'as pas saisi ? ») : on reste dans l'action.
        let followsPlan = messages.dropLast().last(where: { message in message.role == .assistant })?.plan != nil
        let acting = command?.command == .remplir
            || (command == nil && (actOnPage || PageAgent.wanted(by: question) || followsPlan))
        if let current, current.url != nil, acting, !wholeSpace {
            task = Task { await planActions(question, on: current) }
            return
        }
        // Question de développeur sur la page : relevé technique (polices, couleurs, code…), pas de recherche web
        // sauf demande explicite.
        let developer = current?.url != nil && !wholeSpace
            && (command?.command == .dev || (command == nil && AssistantCommand.wantsDev(question)))
        if command?.command == .dev, command?.rest.isEmpty == true {
            question = "Analyse technique de ce site : outils et technologies, typographie, palette de couleurs, "
                + "structure, performances, puis 3 idées concrètes à reprendre ou à améliorer sur mes propres sites."
        }
        let search = command?.command == .chercher
            || (command?.command != .page && (webSearch || (!developer && WebSearch.wanted(by: question))))
        task = Task { await answer(question, reading: tabs, current: current, searching: search, developer: developer) }
    }

    /// Consigne du mode développeur : répondre comme un développeur qui inspecte le site, avec les vraies valeurs.
    static let developerPrompt = """
        Tu es un développeur web senior qui aide un autre développeur à comprendre comment un site est fait, pour \
        s'en inspirer et optimiser ses propres sites. Tu reçois un relevé technique de la page (styles calculés, \
        polices chargées, couleurs les plus utilisées, variables CSS, balises meta, structure, scripts, ressources, \
        temps de chargement, indices d'outil de création). Règles :
        1. Réponds seulement à la question posée, sans tout réciter.
        2. Recopie les valeurs du relevé telles quelles (noms de police, tailles, codes hexadécimaux, ms, Ko) ; \
        n'en invente aucune et ne fais pas de calcul. Si une information manque, dis-le.
        3. Site fait par une IA ? Next.js, React, Tailwind, des variables CSS ou des balises meta sont du code \
        classique écrit par des développeurs : ce ne sont PAS des indices d'IA. Ne conclus « probablement fait avec \
        un outil IA » que si « Indices d'outil de création » cite Lovable, Bolt, v0, Durable, 10Web ou Hostinger ; \
        sinon dis qu'aucun indice technique ne le montre (le texte a pu être écrit avec une IA, cela ne se voit pas \
        dans le code). Une seule conclusion, sans te contredire.
        4. Pour reproduire un style : la police (et où la trouver, ex. Google Fonts), les variables de couleur, puis \
        un court exemple CSS avec ces valeurs exactes.
        5. Conseils d'optimisation seulement s'ils découlent du relevé (images sans alt, poids, nombre de scripts…).
        6. Français, titres courts et listes, réponse brève.
        """

    /// « /tableau » : premier tableau de la page copié en CSV, sans passer par le modèle.
    private func copyFirstTable(from tab: BrowserTab?) async {
        let generation = self.generation
        status = "Lecture des tableaux…"
        var text = "Aucun tableau trouvé sur cette page."
        if let tab, let table = await PageAgent.tables(in: tab).max(by: { a, b in a.rows < b.rows }),
           let csv = await PageAgent.csv(table: table.id, in: tab) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(csv, forType: .string)
            text = "Tableau « \(table.title) » copié en CSV (\(table.rows) lignes, \(table.columns) colonnes)."
        }
        guard generation == self.generation else { return finish(generation) }
        messages.append(AssistantMessage(role: .assistant, text: text, sources: ["cet onglet"]))
        finish(generation)
    }

    /// Agir sans confirmation (sauf envoi, paiement, suppression) : réglage, activé par défaut.
    static let autoActKey = "assistant.autoAct"
    private var autoAct: Bool {
        UserDefaults.standard.register(defaults: [Self.autoActKey: true])
        return UserDefaults.standard.bool(forKey: Self.autoActKey)
    }

    /// Raccourcis sous la conversation.
    func quickAction(_ prompt: String, store: BrowserStore) {
        includePage = true
        send(prompt, store: store)
    }

    func stop() {
        task?.cancel()
    }

    private func answer(_ question: String, reading tabs: [BrowserTab], current: BrowserTab?, searching: Bool,
                        developer: Bool = false) async {
        let start = Date()
        let generation = self.generation
        status = tabs.count > 1 ? "Lecture de \(tabs.count) onglets…" : tabs.isEmpty ? "Réflexion…" : "Lecture de la page…"
        var context: [String] = []
        var sources: [String] = []
        let readsCurrentPage = tabs.contains { tab in tab === current }
        // Plusieurs onglets : la place du modèle est partagée entre eux. Mode développeur : le relevé technique
        // prend la plus grande part, le texte de la page n'en garde qu'un extrait.
        var limit = tabs.count > 1 ? max(800, maxPageCharacters / tabs.count) : maxPageCharacters
        if developer, let current {
            status = "Analyse technique de la page…"
            if let report = await DevInspector.report(for: current, limit: max(3_000, maxPageCharacters * 2 / 3)) {
                context.append("### Relevé technique de « \(current.displayTitle) » (styles calculés, DOM, réseau)\n"
                               + report)
                if !sources.contains("cet onglet") { sources.append("cet onglet") }
            }
            limit = min(limit, max(800, maxPageCharacters / 4))
        }
        for tab in tabs {
            var text = await tab.readableText(limit: limit)
            var note = ""
            // Onglet en veille : on télécharge la page (sans les cookies, donc la version publique).
            if text == nil, let url = tab.url, let page = await LinkPreviewer.fetch(url), !page.text.isEmpty {
                text = String(page.text.prefix(limit))
                note = " — version publique, l'onglet est en veille"
            }
            let name = tab === current ? "cet onglet" : tab.displayTitle
            sources.append(name)
            context.append("""
                ### Onglet « \(tab.displayTitle) » (\(tab.url?.absoluteString ?? "")\(note))
                \(text ?? "(page en veille : seul le titre est connu)")
                """)
        }
        guard !Task.isCancelled, generation == self.generation else { return finish(generation) }

        // Recherche web : requête courte formulée par le modèle, résultats, puis lecture des premières pages.
        var found: [WebSource] = []
        if searching {
            status = "Recherche sur le web…"
            let query = await searchQuery(for: question, pageTitle: current?.displayTitle)
            guard !Task.isCancelled, generation == self.generation else { return finish(generation) }
            status = "Recherche : « \(query) »…"
            found = (try? await WebSearch.search(query)) ?? []
            let reading = Array(found.prefix(3))
            if !reading.isEmpty {
                status = "Lecture de \(reading.count) page\(reading.count > 1 ? "s" : "")…"
                let perPage = max(1_500, min(5_000, maxPageCharacters / 4))
                let pages = await withTaskGroup(of: (Int, String?).self) { group in
                    for (index, source) in reading.enumerated() {
                        group.addTask { (index, await LinkPreviewer.fetch(source.url)?.text) }
                    }
                    var texts = [String?](repeating: nil, count: reading.count)
                    for await (index, text) in group { texts[index] = text }
                    return texts
                }
                var lines = ["Résultats de recherche web pour « \(query) » :"]
                for (index, source) in found.enumerated() {
                    var entry = "[\(index + 1)] \(source.title) — \(source.url.absoluteString)\n\(source.snippet)"
                    if index < pages.count, let text = pages[index], !text.isEmpty {
                        entry += "\nContenu : " + String(text.prefix(perPage))
                    }
                    lines.append(entry)
                }
                context.append(lines.joined(separator: "\n\n"))
                sources.append("le web")
            } else {
                context.append("Recherche web pour « \(query) » : aucun résultat.")
            }
            guard !Task.isCancelled, generation == self.generation else { return finish(generation) }
        }

        var payload: [[String: String]] = [[
            "role": "system",
            "content": developer ? Self.developerPrompt : """
                Tu es l'assistant du navigateur Vela. Réponds en français, de façon concise, en t'appuyant sur le \
                contenu des onglets et des résultats web fournis quand il y en a. Cite les résultats web avec leur \
                numéro entre crochets, comme [1]. Si l'information n'y est pas, dis-le. Réponds toujours d'après le \
                contenu des onglets fourni avec la question, même si les messages précédents parlaient d'une autre page.
                """
        ]]
        // Historique de la conversation (sans le contenu des pages, relu à chaque question). Seuls les échanges
        // faits sur la page affichée : sinon un petit modèle répète sa réponse sur l'ancienne page (« le stage… »
        // alors qu'on est passé sur un autre site).
        let here = current?.url?.absoluteString
        for message in messages.dropLast() where !message.failed
            && (!readsCurrentPage || message.page == here) {
            payload.append(["role": message.role == .user ? "user" : "assistant", "content": message.text])
        }
        let pages = context.isEmpty ? "" : "Contenu des onglets :\n\n" + context.joined(separator: "\n\n") + "\n\n"
        payload.append(["role": "user", "content": pages + "Question : " + question])

        status = "Réflexion…"
        var reply = AssistantMessage(role: .assistant, text: "", sources: sources)
        reply.readsCurrentPage = readsCurrentPage
        reply.page = here
        reply.webSources = found
        messages.append(reply)
        do {
            try await stream(payload, inConversation: true) { [weak self] chunk in
                self?.update(reply.id) { message in message.text += chunk }
                if let self, generation == self.generation, self.status != nil { self.status = nil }
            }
            update(reply.id) { message in
                if message.text.isEmpty { message.text = "(réponse vide)" }
                message.duration = Date().timeIntervalSince(start)
            }
        } catch where Self.isCancellation(error) {
            update(reply.id) { message in if message.text.isEmpty { message.text = "(arrêté)" } }
        } catch {
            update(reply.id) { message in
                message.failed = true
                message.text = Self.failure(error, provider: provider)
            }
            serverReachable = false
        }
        finish(generation)
        if generation == self.generation { saveToHistory() }
    }

    static func failure(_ error: Error, provider: AssistantProvider?) -> String {
        let name = provider?.name ?? "l'assistant"
        return "Impossible d'obtenir une réponse de \(name) : \(error.localizedDescription). "
            + "Vérifie le réglage dans Réglages > Assistant."
    }

    // MARK: - Agir sur la page

    /// Demande d'action : le modèle propose un plan à partir des éléments interactifs de la page.
    /// Rien n'est exécuté ici : le plan apparaît dans le panneau avec « Exécuter » et « Annuler ».
    private func planActions(_ request: String, on tab: BrowserTab) async {
        let start = Date()
        let generation = self.generation
        status = "Lecture des champs et boutons de la page…"
        let token = UUID().uuidString
        let elements = await PageAgent.snapshot(of: tab, token: token)
        guard !Task.isCancelled, generation == self.generation else { return finish(generation) }
        guard !elements.isEmpty else {
            var reply = AssistantMessage(role: .assistant, text: "Je ne trouve aucun champ ni bouton utilisable sur cette page.")
            reply.duration = Date().timeIntervalSince(start)
            messages.append(reply)
            return finish(generation)
        }
        let page = await tab.readableText(limit: min(3_000, maxPageCharacters / 3)) ?? ""
        let payload = PageAgent.planPrompt(request: request, title: tab.displayTitle,
                                           url: tab.url?.absoluteString ?? "", page: page, elements: elements)
        status = "Préparation des actions…"
        var raw = ""
        do {
            try await stream(payload, inConversation: true) { chunk in raw += chunk }
        } catch {
            guard generation == self.generation, !Self.isCancellation(error) else { return finish(generation) }
            var reply = AssistantMessage(role: .assistant, text: Self.failure(error, provider: provider))
            reply.failed = true
            messages.append(reply)
            return finish(generation)
        }
        guard generation == self.generation else { return finish(generation) }
        let decoded = PageAgent.decodePlan(raw, elements: elements)
        let actions = PageAgent.completing(decoded.actions, request: request, elements: elements,
                                           message: decoded.message)
        var reply = AssistantMessage(role: .assistant,
                                     text: decoded.message ?? (actions.isEmpty
                                        ? "Je n'ai pas trouvé quoi faire sur cette page pour cette demande."
                                        : "C'est fait :"),
                                     sources: ["cet onglet"])
        if !actions.isEmpty { reply.plan = PageActionPlan(actions: actions, tabID: tab.id, snapshot: token) }
        reply.duration = Date().timeIntervalSince(start)
        messages.append(reply)
        // Mode automatique : tout sauf les clics qui engagent (envoi, paiement, suppression) est fait tout de suite.
        if autoAct, !actions.isEmpty {
            status = "Je remplis la page…"
            await run(reply.id, on: tab, only: { action in !PageAgent.isRisky(action) })
        }
        finish(generation)
        saveToHistory()
    }

    /// Exécute les actions encore à faire (filtrées par `only`), puis note leur résultat. Le plan reste « à
    /// confirmer » tant qu'il reste des actions (clics qui engagent).
    private func run(_ messageID: UUID, on tab: BrowserTab, only include: (PageAction) -> Bool) async {
        guard let plan = messages.first(where: { message in message.id == messageID })?.plan else { return }
        let pending = plan.actions.filter { action in action.outcome == nil && include(action) }
        guard !pending.isEmpty else { return }
        update(messageID) { message in message.plan?.state = .running }
        let results = await PageAgent.execute(pending, in: tab, token: plan.snapshot)
        update(messageID) { message in
            guard var actions = message.plan?.actions else { return }
            for result in results {
                if let index = actions.firstIndex(where: { action in action.id == result.id }) { actions[index] = result }
            }
            message.plan?.actions = actions
            message.plan?.state = actions.contains { action in action.outcome == nil } ? .proposed : .executed
        }
    }

    /// « Exécuter » : les actions du plan sont faites dans la page affichée, une par une.
    func executePlan(_ messageID: UUID, store: BrowserStore) {
        guard let plan = messages.first(where: { message in message.id == messageID })?.plan,
              plan.state == .proposed else { return }
        // Toujours sur l'onglet où le plan a été préparé, même si un autre est affiché entre-temps.
        guard let tab = plan.tabID.flatMap({ id in store.allTabs.first { tab in tab.id == id } }) ?? store.activeTab else {
            return
        }
        Task {
            await run(messageID, on: tab, only: { _ in true })
            saveToHistory()
        }
    }

    /// Arrêt demandé (bouton Stop, nouvelle conversation) : `URLSession` lève `URLError.cancelled`, pas
    /// `CancellationError`. Ce n'est pas une panne du serveur.
    static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled || Task.isCancelled
    }

    func cancelPlan(_ messageID: UUID) {
        update(messageID) { message in message.plan?.state = .cancelled }
        saveToHistory()
    }

    /// Requête de recherche courte, formulée par le modèle à partir de la question (la question elle-même en secours).
    private func searchQuery(for question: String, pageTitle: String?) async -> String {
        let payload: [[String: String]] = [
            ["role": "system", "content": """
                Écris UNIQUEMENT une requête de recherche web courte (2 à 8 mots), sans guillemets ni explication, \
                pour répondre à la demande de l'utilisateur.
                """],
            ["role": "user", "content": (pageTitle.map { "Page ouverte : « \($0) »\n" } ?? "") + "Demande : \(question)"]
        ]
        var raw = ""
        try? await stream(payload) { chunk in raw += chunk }
        if let end = raw.range(of: "</think>") { raw = String(raw[end.upperBound...]) }
        let line = raw.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let query = line.trimmingCharacters(in: CharacterSet(charactersIn: " \"'«»“”`*"))
        return query.isEmpty || query.count > 120 ? String(question.prefix(120)) : query
    }

    // MARK: - Surligner dans la page

    /// « Surligner dans la page » sous une réponse : le modèle donne les passages exacts de la page qui correspondent
    /// aux éléments de sa réponse, Vela les retrouve et les surligne.
    func highlight(_ messageID: UUID, store: BrowserStore) {
        guard let message = messages.first(where: { message in message.id == messageID }),
              !message.highlighting, let tab = store.activeTab else { return }
        update(messageID) { message in message.highlighting = true }
        let generation = self.generation
        Task {
            var count = 0
            if let page = await tab.readableText(limit: maxPageCharacters) {
                let payload: [[String: String]] = [
                    ["role": "system", "content": """
                        Tu reçois le texte d'une page web et une réponse qui parle de certains de ses éléments. \
                        Renvoie UNIQUEMENT un tableau JSON de chaînes : pour chaque élément cité dans la réponse, un \
                        extrait court (3 à 10 mots) recopié MOT POUR MOT depuis le texte de la page. Rien d'autre.
                        """],
                    ["role": "user", "content": "Texte de la page :\n\(page)\n\nRéponse :\n\(message.text)"]
                ]
                var raw = ""
                try? await stream(payload) { chunk in raw += chunk }
                let quotes = Self.quotes(in: raw)
                if !quotes.isEmpty { count = await tab.highlight(quotes) }
            }
            guard generation == self.generation else { return }
            update(messageID) { message in
                message.highlighting = false
                message.highlighted = count
            }
        }
    }

    func clearHighlights(store: BrowserStore) {
        Task { await store.activeTab?.clearHighlights() }
        for index in messages.indices { messages[index].highlighted = nil }
    }

    /// Premier tableau JSON de chaînes dans la réponse du modèle (il ajoute parfois du texte ou des balises autour).
    private static func quotes(in raw: String) -> [String] {
        var text = raw
        if let end = text.range(of: "</think>") { text = String(text[end.upperBound...]) }
        guard let open = text.firstIndex(of: "["), let close = text.lastIndex(of: "]"), open < close,
              let data = String(text[open...close]).data(using: .utf8),
              let list = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return list.map { quote in quote.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { quote in quote.count >= 3 }
    }

    /// Modifie un message s'il est encore là : « Nouvelle conversation » pendant une réponse vide la liste.
    private func update(_ id: UUID, _ change: (inout AssistantMessage) -> Void) {
        guard let index = messages.firstIndex(where: { message in message.id == id }) else { return }
        change(&messages[index])
    }

    private func finish(_ generation: Int) {
        guard generation == self.generation else { return }
        status = nil
        task = nil
    }

    // MARK: - Barre d'actions sur la sélection

    /// Réponse rapide pour la barre d'actions (sans toucher à la conversation du panneau).
    func quickAnswer(_ instruction: String, about selection: String, in tab: BrowserTab?,
                     onChunk: @escaping (String) -> Void) async throws {
        if models.isEmpty || model.isEmpty { await refreshModels() }
        var context = ""
        if let tab {
            context = "Page : « \(tab.displayTitle) » (\(tab.url?.absoluteString ?? ""))\n"
            if let page = await tab.readableText(limit: min(6_000, maxPageCharacters)) {
                context += "Extrait de la page :\n\(page)\n\n"
            }
        }
        let payload: [[String: String]] = [
            ["role": "system", "content": """
                Tu es l'assistant du navigateur Vela. On te donne un passage sélectionné dans une page web. \
                Réponds en français (sauf pour une traduction), de façon courte et directe, sans préambule.
                """],
            ["role": "user", "content": context + "Passage sélectionné :\n« \(selection) »\n\nDemande : \(instruction)"]
        ]
        try await stream(payload, onChunk: onChunk)
    }

    /// Résumé d'une page visée par un lien survolé (2 ou 3 phrases), sans toucher à la conversation du panneau.
    func summarizeLink(title: String?, url: URL, text: String, onChunk: @escaping (String) -> Void) async throws {
        if models.isEmpty || model.isEmpty { await refreshModels() }
        let page = String(text.prefix(min(12_000, maxPageCharacters)))
        let payload: [[String: String]] = [
            ["role": "system", "content": """
                Tu résumes une page web pour quelqu'un qui hésite à cliquer sur le lien. En français, en deux ou \
                trois phrases courtes : de quoi parle la page et ce qu'on y trouve. Pas de préambule, pas de titre.
                """],
            ["role": "user", "content": "Titre : \(title ?? "(sans titre)")\nAdresse : \(url.absoluteString)\n\n\(page)"]
        ]
        try await stream(payload, onChunk: onChunk)
    }

    /// « Continuer dans le chat » : l'échange de la barre d'actions passe dans le panneau, pour poser la suite.
    func continueInChat(question: String, answer: String, source: String) {
        newConversation()
        messages.append(AssistantMessage(role: .user, text: question))
        var reply = AssistantMessage(role: .assistant, text: answer, sources: [source])
        reply.readsCurrentPage = true
        reply.duration = 0
        messages.append(reply)
        includePage = true
        saveToHistory()
        open()
    }

    // MARK: - Fournisseurs

    /// Une réponse en flux, auprès du fournisseur choisi. `messages` : rôles « system », « user », « assistant ».
    /// Les tokens consommés sont comptés (`usage`) : chiffre renvoyé par le service, sinon estimé.
    /// `inConversation` : la requête compte aussi dans l'usage de la conversation affichée.
    private func stream(_ messages: [[String: String]], inConversation: Bool = false,
                        onChunk: @escaping (String) -> Void) async throws {
        guard let provider else {
            throw NSError(domain: "Assistant", code: 0,
                          userInfo: [NSLocalizedDescriptionKey: "aucun assistant n'est configuré"])
        }
        let usedModel = model
        // Le modèle sert : pas de libération pendant la réponse ; le délai repart à la fin.
        unloadTask?.cancel()
        defer { scheduleModelUnload() }
        var output = ""
        let collect: (String) -> Void = { chunk in
            output += chunk
            onChunk(chunk)
        }
        var reported: TokenUsage?
        switch provider {
        case .apple:
            try await AppleIntelligence.stream(messages, onChunk: collect)
        case .anthropic:
            reported = try await streamClaude(messages, onChunk: collect)
        default:
            reported = try await streamOpenAICompatible(messages, onChunk: collect)
        }
        let input = messages.map { message in message["content"] ?? "" }.joined()
        let counted = reported ?? TokenUsage.estimate(input: input, output: output)
        usage.record(counted, provider: provider, model: usedModel, inConversation: inConversation)
    }

    /// Claude : API Messages d'Anthropic (POST /v1/messages), en flux.
    /// Repli côté serveur activé (`fallbacks: "default"`) sur les modèles qui l'acceptent : si un filtre de sécurité
    /// refuse la demande, Anthropic la relance d'office sur un autre modèle au lieu de renvoyer un refus.
    private func streamClaude(_ messages: [[String: String]], onChunk: @escaping (String) -> Void) async throws -> TokenUsage? {
        guard let url = endpoint("messages") else { throw URLError(.badURL) }
        let system = messages.first { message in message["role"] == "system" }?["content"] ?? ""
        // Tours alternés user / assistant, en commençant par user (deux messages de suite du même rôle sont fusionnés).
        var turns: [[String: String]] = []
        for message in messages where message["role"] != "system" {
            let role = message["role"] == "assistant" ? "assistant" : "user"
            let text = message["content"] ?? ""
            if turns.last?["role"] == role {
                turns[turns.count - 1]["content"]! += "\n\n" + text
            } else if !(turns.isEmpty && role == "assistant") {
                turns.append(["role": role, "content": text])
            }
        }
        let chosen = model.isEmpty ? "claude-opus-5-5" : model
        var request = URLRequest(url: url, timeoutInterval: 600)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        var body: [String: Any] = ["model": chosen, "max_tokens": 64_000, "stream": true,
                                   "system": system, "messages": turns]
        let fallbackModels = ["claude-opus-5-5", "claude-opus-5", "claude-fable-5-1", "claude-sonnet-5-5"]
        if fallbackModels.contains(chosen) {
            request.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
            body["fallbacks"] = "default"
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        try await Self.check(response, bytes: bytes)
        var counted: TokenUsage?
        for try await line in bytes.lines {
            try Task.checkCancellation()
            guard line.hasPrefix("data:"),
                  let json = line.dropFirst(5).trimmingCharacters(in: .whitespaces).data(using: .utf8),
                  let event = try? JSONDecoder().decode(ClaudeEvent.self, from: json) else { continue }
            // Tokens : entrée (cache compris) au début, sortie cumulée à la fin.
            if let start = event.message?.usage {
                counted = TokenUsage(input: (start.input_tokens ?? 0) + (start.cache_read_input_tokens ?? 0)
                                     + (start.cache_creation_input_tokens ?? 0),
                                     output: start.output_tokens ?? 0)
            }
            if let end = event.usage?.output_tokens { counted?.output = end }
            switch event.type {
            case "content_block_delta":
                if event.delta?.type == "text_delta", let text = event.delta?.text { onChunk(text) }
            case "message_delta":
                if event.delta?.stop_reason == "refusal" {
                    onChunk("\n\n_(Claude a refusé de répondre à cette demande.)_")
                }
            case "error":
                throw NSError(domain: "Claude", code: 0,
                              userInfo: [NSLocalizedDescriptionKey: event.error?.message ?? "erreur de l'API"])
            default:
                break
            }
        }
        return counted
    }

    private struct ClaudeEvent: Decodable {
        struct Delta: Decodable {
            let type: String?
            let text: String?
            let stop_reason: String?
        }
        struct Failure: Decodable { let message: String? }
        struct Usage: Decodable {
            let input_tokens: Int?
            let output_tokens: Int?
            let cache_read_input_tokens: Int?
            let cache_creation_input_tokens: Int?
        }
        struct Start: Decodable { let usage: Usage? }
        let type: String
        let delta: Delta?
        let error: Failure?
        let message: Start?
        let usage: Usage?
    }

    /// Erreur HTTP lisible : le corps de la réponse donne souvent la raison (clé invalide, crédit épuisé…).
    private static func check(_ response: URLResponse, bytes: URLSession.AsyncBytes) async throws {
        guard let http = response as? HTTPURLResponse, http.statusCode != 200 else { return }
        var body = ""
        for try await line in bytes.lines {
            body += line
            if body.count > 2_000 { break }
        }
        var reason = "erreur HTTP \(http.statusCode)"
        if let data = body.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let error = json["error"]
            if let message = (error as? [String: Any])?["message"] as? String {
                reason += " — \(message)"
            } else if let message = error as? String {
                reason += " — \(message)"
            }
        }
        if http.statusCode == 401 || http.statusCode == 403 { reason += " (clé d'API refusée)" }
        throw NSError(domain: "Assistant", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: reason])
    }

    /// POST /chat/completions en flux (server-sent events) : chaque morceau de texte arrive dès qu'il est produit.
    private func streamOpenAICompatible(_ messages: [[String: String]],
                                        onChunk: @escaping (String) -> Void) async throws -> TokenUsage? {
        guard let url = endpoint("chat/completions") else { throw URLError(.badURL) }
        var request = URLRequest(url: url, timeoutInterval: 300)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        authorize(&request)
        var body: [String: Any] = ["messages": messages, "stream": true]
        if !model.isEmpty { body["model"] = model }
        // Tokens consommés dans le dernier morceau du flux (Mistral les envoie d'office et refuse ce champ).
        if provider != .mistral { body["stream_options"] = ["include_usage": true] }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        try await Self.check(response, bytes: bytes)
        var counted: TokenUsage?
        for try await line in bytes.lines {
            try Task.checkCancellation()
            guard line.hasPrefix("data:") else { continue }
            let data = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if data == "[DONE]" { break }
            guard let json = data.data(using: .utf8),
                  let chunk = try? JSONDecoder().decode(StreamChunk.self, from: json) else { continue }
            if let usage = chunk.usage {
                counted = TokenUsage(input: usage.prompt_tokens ?? 0, output: usage.completion_tokens ?? 0)
            }
            if let text = chunk.choices?.first?.delta.content, !text.isEmpty { onChunk(text) }
        }
        return counted
    }

    private func endpoint(_ path: String) -> URL? {
        var base = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        return URL(string: base + "/" + path)
    }

    private func authorize(_ request: inout URLRequest) {
        guard !apiKey.isEmpty else { return }
        if provider == .anthropic {
            request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        } else {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
    }

    private struct ModelList: Decodable {
        struct Model: Decodable { let id: String }
        let data: [Model]
    }

    private struct StreamChunk: Decodable {
        struct Choice: Decodable {
            struct Delta: Decodable { let content: String? }
            let delta: Delta
        }
        struct Usage: Decodable {
            let prompt_tokens: Int?
            let completion_tokens: Int?
        }
        let choices: [Choice]?
        let usage: Usage?
    }
}

extension BrowserTab {
    /// Texte visible de la page (titre, adresse, puis le texte), coupé à `limit` caractères. nil : page en veille.
    func readableText(limit: Int) async -> String? {
        guard let webView else { return nil }
        let script = "return document.body ? document.body.innerText : ''"
        guard let text = try? await webView.callAsyncJavaScript(script, arguments: [:], contentWorld: .defaultClient)
                as? String else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count > limit ? String(trimmed.prefix(limit)) + "\n[…page coupée…]" : trimmed
    }

    /// Surligne dans la page les éléments qui contiennent ces extraits (ligne de liste, de tableau, paragraphe…),
    /// et fait défiler jusqu'au premier. Renvoie le nombre d'éléments surlignés.
    func highlight(_ quotes: [String]) async -> Int {
        guard let webView else { return 0 }
        let script = """
            const norm = s => s.toLowerCase().replace(/\\s+/g, ' ').trim();
            if (!document.getElementById('vela-highlight-style')) {
              const style = document.createElement('style');
              style.id = 'vela-highlight-style';
              style.textContent = '.vela-highlight{background:rgba(255,196,61,.22)!important;' +
                'outline:2px solid rgba(240,170,40,.85)!important;outline-offset:2px;border-radius:6px;' +
                'transition:background .3s}';
              document.head.appendChild(style);
            }
            document.querySelectorAll('.vela-highlight').forEach(e => e.classList.remove('vela-highlight'));
            const wanted = quotes.map(norm).filter(q => q.length >= 3);
            const found = [];
            const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
            const texts = [];
            while (walker.nextNode()) texts.push(walker.currentNode);
            for (const quote of wanted) {
              // Plus petit élément qui contient l'extrait : on part de chaque texte de la page et on remonte
              // de quelques niveaux (un extrait peut couvrir plusieurs nœuds : « #54 » + « Export… »).
              let element = null, best = Infinity;
              for (const node of texts) {
                if (!node.textContent.trim()) continue;
                let candidate = node.parentElement;
                for (let depth = 0; candidate && depth < 5; depth++, candidate = candidate.parentElement) {
                  const text = norm(candidate.textContent);
                  if (text.length > best) break;
                  if (text.includes(quote)) {
                    if (text.length < best) { best = text.length; element = candidate; }
                    break;
                  }
                }
              }
              if (!element) continue;
              // Remonte jusqu'à l'élément « ligne » le plus proche, sans prendre un bloc entier de la page.
              let target = element.closest('li,tr,[role=row],[role=listitem],article') || element;
              if ((target.innerText || '').length > 600) target = element;
              if (!found.includes(target)) found.push(target);
            }
            found.forEach(e => e.classList.add('vela-highlight'));
            if (found[0]) found[0].scrollIntoView({behavior: 'smooth', block: 'center'});
            return found.length;
            """
        let result = try? await webView.callAsyncJavaScript(script, arguments: ["quotes": quotes], contentWorld: .defaultClient)
        return (result as? Int) ?? (result as? NSNumber)?.intValue ?? 0
    }

    func clearHighlights() async {
        _ = try? await webView?.callAsyncJavaScript(
            "document.querySelectorAll('.vela-highlight').forEach(e => e.classList.remove('vela-highlight'))",
            arguments: [:], contentWorld: .defaultClient)
    }

    /// Texte sélectionné dans la page.
    func selectedText() async -> String? {
        guard let webView else { return nil }
        return try? await webView.callAsyncJavaScript("return window.getSelection().toString()",
                                                      arguments: [:], contentWorld: .defaultClient) as? String
    }
}
