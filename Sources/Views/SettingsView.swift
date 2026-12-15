import SwiftUI

/// Réglages (⌘,).
struct SettingsView: View {
    /// Onglet ouvert : le panneau de l'assistant peut ouvrir directement « Assistant ».
    static let tabKey = "settings.tab"
    enum Tab: String { case general, appearance, tabs, blocker, extensions, assistant }

    @AppStorage(Self.tabKey) private var tab = Tab.general.rawValue

    var body: some View {
        TabView(selection: $tab) {
            GeneralSettings()
                .tabItem { Label("Général", systemImage: "gearshape") }
                .tag(Tab.general.rawValue)
            AppearanceSettings()
                .tabItem { Label("Apparence", systemImage: "sidebar.left") }
                .tag(Tab.appearance.rawValue)
            TabsSettings()
                .tabItem { Label("Onglets", systemImage: "square.on.square") }
                .tag(Tab.tabs.rawValue)
            BlockerSettings()
                .tabItem { Label("Bloqueur", systemImage: "shield.lefthalf.filled") }
                .tag(Tab.blocker.rawValue)
            ExtensionSettings()
                .tabItem { Label("Extensions", systemImage: "puzzlepiece.extension") }
                .tag(Tab.extensions.rawValue)
            AssistantSettings()
                .tabItem { Label("Assistant", systemImage: "sparkles") }
                .tag(Tab.assistant.rawValue)
        }
        .frame(width: tab == Tab.extensions.rawValue ? 780 : 600,
               height: tab == Tab.assistant.rawValue ? 620 : (tab == Tab.extensions.rawValue ? 540 : 460))
    }
}

private struct GeneralSettings: View {
    @EnvironmentObject private var store: BrowserStore
    @State private var isDefault = DefaultBrowser.isVela
    @AppStorage(LittleVela.enabledKey) private var littleVela = true

    var body: some View {
        Form {
            Section {
                LabeledContent("Navigateur par défaut") {
                    if isDefault {
                        Label("Vela", systemImage: "checkmark").foregroundStyle(.green)
                    } else {
                        Button("Choisir Vela") { DefaultBrowser.makeVela { isDefault = DefaultBrowser.isVela } }
                    }
                }
                Toggle("Ouvrir les liens des autres apps dans une petite fenêtre (Little Vela)",
                       isOn: $littleVela)
            } footer: {
                Text("Les liens ouverts depuis les autres apps (Mail, Slack, Teams…) arrivent dans Vela, dans une petite "
                     + "fenêtre comme Little Arc : « Ouvrir dans Vela » l'envoie dans la fenêtre principale.")
            }
            SiteNotificationsSection()
            SiteLocationSection()
            PrivateBrowsingSection()
            UpdatesSection()
            Section {
                LabeledContent("Importer depuis un navigateur") {
                    Button("Importer…") { store.showImport = true }
                }
                LabeledContent("Écran d'accueil") {
                    Button("Revoir") { store.showOnboarding = true }
                }
            } footer: {
                Text("Arc : espaces, grilles de favoris, épinglés. Dia : épinglés, onglets, archives "
                     + "(sa grille d'icônes est chiffrée). Chrome, Edge, Brave, Vivaldi : favoris et historique.")
            }
        }
        .formStyle(.grouped)
        .onAppear { isDefault = DefaultBrowser.isVela }
    }
}

/// Notifications des sites : ceux qu'on a autorisés ou refusés (la question est posée par le site).
private struct SiteNotificationsSection: View {
    @State private var decisions = WebNotifications.shared.decisions

    var body: some View {
        Section {
            if decisions.isEmpty {
                Text("Aucun site pour l'instant").foregroundStyle(.secondary)
            }
            ForEach(decisions.keys.sorted(), id: \.self) { origin in
                HStack {
                    Text(URL(string: origin)?.host ?? origin)
                    Spacer()
                    Text(decisions[origin] == true ? "Autorisé" : "Refusé")
                        .foregroundStyle(decisions[origin] == true ? .green : .secondary)
                    Button {
                        WebNotifications.shared.forget(origin)
                        decisions = WebNotifications.shared.decisions
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .help("Oublier : le site redemandera")
                }
            }
        } header: {
            Text("Notifications des sites")
        } footer: {
            Text("Gmail, Google Chat… demandent la permission la première fois. Leurs notifications arrivent dans le "
                 + "centre de notifications de macOS tant que le site est ouvert dans un onglet (il n'est alors pas "
                 + "mis en veille). Un clic ouvre l'onglet.")
        }
        .onAppear { decisions = WebNotifications.shared.decisions }
    }
}

/// Sites autorisés ou non à connaître ta position.
private struct SiteLocationSection: View {
    @State private var decisions = SiteLocation.shared.decisions

    var body: some View {
        Section {
            if decisions.isEmpty {
                Text("Aucun site pour l'instant").foregroundStyle(.secondary)
            }
            ForEach(decisions.keys.sorted(), id: \.self) { origin in
                HStack {
                    Text(URL(string: origin)?.host ?? origin)
                    Spacer()
                    Text(decisions[origin] == true ? "Autorisé" : "Refusé")
                        .foregroundStyle(decisions[origin] == true ? .green : .secondary)
                    Button {
                        SiteLocation.shared.forget(origin)
                        decisions = SiteLocation.shared.decisions
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .help("Oublier : le site redemandera")
                }
            }
        } header: {
            Text("Localisation des sites")
        } footer: {
            Text("Cartes, météo, magasins proches… demandent ta position la première fois. macOS demande aussi, une "
                 + "seule fois, d'autoriser Vela (Réglages Système > Confidentialité > Service de localisation).")
        }
        .onAppear { decisions = SiteLocation.shared.decisions }
    }
}

/// Navigation privée : verrouillage par Touch ID quand tu t'absentes.
private struct PrivateBrowsingSection: View {
    @AppStorage(PrivateLock.enabledKey) private var locked = false

    var body: some View {
        Section {
            Toggle("Exiger Touch ID pour revoir les fenêtres privées", isOn: $locked)
        } header: {
            Text("Navigation privée")
        } footer: {
            Text("Les fenêtres privées se verrouillent quand le Mac se verrouille ou se met en veille, ou après "
                 + "5 minutes passées dans une autre app. Touch ID (ou le mot de passe du Mac) les déverrouille.")
        }
    }
}

/// Mises à jour : recherche automatique (une fois par jour, au lancement) et bouton pour chercher tout de suite.
private struct UpdatesSection: View {
    @ObservedObject private var updater = Updater.shared
    @AppStorage(Updater.autoCheckKey) private var autoCheck = true
    @AppStorage(Updater.autoInstallKey) private var autoInstall = false

    var body: some View {
        Section {
            Toggle("Rechercher automatiquement les mises à jour", isOn: $autoCheck)
            Toggle("Installer automatiquement les mises à jour", isOn: $autoInstall)
                .disabled(!autoCheck)
            LabeledContent("Version \(Updater.currentVersion)") {
                HStack {
                    status
                    if case .available = updater.state {
                        Button("Installer") { Task { await updater.install() } }
                    }
                    Button("Rechercher maintenant") { Task { await updater.check(userInitiated: true) } }
                        .disabled(busy)
                }
            }
        } header: {
            Text("Mises à jour")
        } footer: {
            if let last = updater.lastCheck {
                Text("Dernière recherche : \(last.formatted(date: .abbreviated, time: .shortened)).")
            }
        }
    }

    private var busy: Bool {
        switch updater.state {
        case .checking, .downloading, .installing: true
        default: false
        }
    }

    @ViewBuilder private var status: some View {
        switch updater.state {
        case .checking: ProgressView().controlSize(.small)
        case .upToDate: Text("À jour").foregroundStyle(.secondary)
        case .available(let release): Text("\(release.version) disponible").foregroundStyle(.tint)
        case .downloading: Text("Téléchargement…").foregroundStyle(.secondary)
        case .installing: Text("Installation…").foregroundStyle(.secondary)
        case .failed: Text("Échec").foregroundStyle(.orange)
        case .idle: EmptyView()
        }
    }
}

private struct AppearanceSettings: View {
    @EnvironmentObject private var layout: SidebarLayout
    @AppStorage(VisualEffect.transparencyKey) private var transparency = true
    @AppStorage(BrowserView.edgeToEdgeKey) private var edgeToEdge = false

    var body: some View {
        Form {
            Section {
                Toggle("Page bord à bord", isOn: $edgeToEdge)
            } header: {
                Text("Page")
            } footer: {
                Text("La page occupe toute la fenêtre : plus de cadre coloré, de coins arrondis ni d'ombre autour. "
                     + "Avec le mode compact (⌘S), seule la page reste visible.")
            }
            Section {
                Picker("Position", selection: $layout.onRight) {
                    Text("À gauche").tag(false)
                    Text("À droite").tag(true)
                }
                .pickerStyle(.segmented)
                Toggle("Barre étendue (sinon : icônes seules)", isOn: $layout.expanded)
                Toggle("Mode compact", isOn: $layout.compact)
                LabeledContent("Largeur") {
                    HStack {
                        Text("\(Int(layout.width)) px").foregroundStyle(.secondary)
                        Button("Par défaut") { layout.resetWidth() }
                    }
                }
            } header: {
                Text("Barre latérale")
            } footer: {
                Text("Mode compact (⌘S) : la barre se cache et réapparaît quand la souris touche le bord de la fenêtre. "
                     + "⌥⌘S : barre étendue ou réduite. Tire le bord de la barre pour changer sa largeur.")
            }
            Section {
                Toggle("Effets de transparence", isOn: $transparency)
            } footer: {
                Text("Désactivés : fonds unis au lieu des flous derrière la fenêtre, un peu moins de travail pour le "
                     + "processeur graphique. macOS les retire déjà si « Réduire la transparence » est activé "
                     + "(Réglages Système > Accessibilité > Affichage).")
            }
        }
        .formStyle(.grouped)
    }
}

private struct TabsSettings: View {
    @AppStorage(BrowserStore.hibernateMinutesKey) private var hibernateMinutes = 10
    @AppStorage(BrowserStore.archiveHoursKey) private var archiveHours = 24
    @AppStorage(BrowserTab.autoPictureInPictureKey) private var autoPictureInPicture = true

    var body: some View {
        Form {
            Section {
                Picker("Mettre en veille après", selection: $hibernateMinutes) {
                    Text("3 min").tag(3)
                    Text("5 min").tag(5)
                    Text("10 min").tag(10)
                    Text("30 min").tag(30)
                    Text("1 h").tag(60)
                }
            } footer: {
                Text("Un onglet en veille ne consomme plus rien ; il se recharge quand tu cliques dessus, "
                     + "avec son historique. Les onglets qui jouent un son ou utilisent la caméra ne sont pas mis en veille.")
            }
            Section {
                Picker("Archiver après", selection: $archiveHours) {
                    Text("12 h").tag(12)
                    Text("24 h").tag(24)
                    Text("7 jours").tag(168)
                    Text("30 jours").tag(720)
                    Text("Jamais").tag(0)
                }
            } footer: {
                Text("Les onglets non épinglés que tu n'as pas ouverts depuis ce délai quittent la barre "
                     + "et vont dans les archives (⇧⌘A), d'où tu peux les rouvrir.")
            }
            Section {
                Toggle("Image dans l'image en changeant d'onglet", isOn: $autoPictureInPicture)
            } footer: {
                Text("La vidéo de l'onglet que tu quittes continue dans une petite fenêtre, et revient dans sa page "
                     + "quand tu y retournes. Sinon : ⌥⌘P, ou clic droit sur la vidéo > Image dans l'image.")
            }
            LinkRulesSection()
        }
        .formStyle(.grouped)
    }
}

/// Règles de liens : site → espace, pour les liens qui arrivent d'autres apps.
/// Mes actions de la barre de sélection : un nom (le bouton) et la consigne donnée à l'assistant.
private struct CustomSelectionActionsSection: View {
    @AppStorage(CustomSelectionAction.key) private var data = Data()

    private var actions: Binding<[CustomSelectionAction]> {
        Binding(get: { CustomSelectionAction.decode(data) },
                set: { actions in data = CustomSelectionAction.encode(actions) })
    }

    var body: some View {
        Section {
            ForEach(actions) { $action in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        TextField("Nom du bouton", text: $action.title)
                            .font(.headline)
                        Button {
                            actions.wrappedValue.removeAll { other in other.id == action.id }
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .help("Supprimer l'action")
                    }
                    TextField("Consigne pour l'assistant", text: $action.prompt, axis: .vertical)
                        .lineLimit(2...5)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
            }
            Button("Ajouter une action") {
                actions.wrappedValue.append(CustomSelectionAction(
                    title: actions.wrappedValue.isEmpty ? "Tâche" : "",
                    prompt: actions.wrappedValue.isEmpty
                        ? "Transforme ce passage en tâche : un titre court, une description en une phrase, "
                            + "l'échéance si elle est mentionnée."
                        : ""))
            }
        } header: {
            Text("Mes actions")
        } footer: {
            Text("Boutons ajoutés à la barre de sélection : le passage sélectionné est envoyé à l'assistant avec "
                 + "ta consigne (ex. « Tâche Vikunja », « Réponse polie », « Extraire les dates »).")
        }
    }
}

private struct LinkRulesSection: View {
    @EnvironmentObject private var store: BrowserStore
    @State private var newPattern = ""

    var body: some View {
        Section {
            ForEach($store.linkRules) { $rule in
                HStack {
                    Text(rule.pattern)
                    Spacer()
                    Picker("", selection: $rule.spaceID) {
                        ForEach(store.spaces) { space in Text(space.name).tag(space.id) }
                        if !store.spaces.contains(where: { space in space.id == rule.spaceID }) {
                            Text("Espace supprimé").tag(rule.spaceID)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                    Button {
                        store.linkRules.removeAll { other in other.id == rule.id }
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .help("Supprimer la règle")
                }
            }
            HStack {
                TextField("Site (ex. github.com, google.com/maps)", text: $newPattern)
                    .onSubmit(add)
                Button("Ajouter", action: add)
                    .disabled(LinkRules.normalized(newPattern).isEmpty)
            }
        } header: {
            Text("Règles de liens")
        } footer: {
            Text("Les liens de ces sites qui viennent d'autres apps (Mail, Slack, Notes…) s'ouvrent dans l'espace "
                 + "choisi, dans l'onglet déjà ouvert s'il y en a un. Aussi : clic droit sur un onglet > "
                 + "« Toujours ouvrir … dans ».")
        }
    }

    private func add() {
        // Nouvelle règle : l'espace affiché par défaut, à changer dans la liste.
        store.setLinkRule(newPattern, space: store.space.id)
        newPattern = ""
    }
}

private struct BlockerSettings: View {
    @ObservedObject private var blocker = ContentBlocker.shared

    var body: some View {
        Form {
            Section {
                Toggle("Bloquer les pubs et les pisteurs", isOn: $blocker.enabled)
                LabeledContent("Liste") {
                    Text(listDescription)
                        .foregroundStyle(.secondary)
                }
                Button(blocker.updating ? "Mise à jour…" : "Mettre à jour maintenant") {
                    Task { await blocker.refresh() }
                }
                .disabled(blocker.updating)
            } footer: {
                Text("Filtrage natif de WebKit, comme les bloqueurs de Safari : moins de scripts chargés, "
                     + "donc des pages plus rapides et moins de batterie.")
            }
            Section("Sites autorisés") {
                if blocker.allowedSites.isEmpty {
                    Text("Aucun. Clique sur le bouclier de la barre d'adresse si un site fonctionne mal.")
                        .foregroundStyle(.secondary)
                }
                ForEach(blocker.allowedSites, id: \.self) { site in
                    HStack {
                        Text(site)
                        Spacer()
                        Button("Retirer") { Task { await blocker.removeAllowed(site) } }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private var listDescription: String {
        guard let date = blocker.listDate else {
            return "\(blocker.domainCount) domaines (liste de départ)"
        }
        return "\(blocker.domainCount) domaines · \(date.formatted(date: .abbreviated, time: .omitted))"
    }
}

/// Assistant (⌘J) : où il tourne (sur ce Mac ou dans le cloud), historique, barre d'actions sur la sélection.
private struct AssistantSettings: View {
    @EnvironmentObject private var store: BrowserStore

    var body: some View {
        AssistantSettingsForm(assistant: store.assistant, history: store.assistant.history)
    }
}

private struct AssistantSettingsForm: View {
    @ObservedObject var assistant: Assistant
    @ObservedObject var history: AssistantHistory
    @AppStorage(Assistant.Key.baseURL) private var customURL = AssistantProvider.custom.defaultBaseURL
    @AppStorage(SelectionActions.enabledKey) private var selectionBar = true
    @AppStorage(SelectionActions.compactKey) private var selectionCompact = true
    @AppStorage(Assistant.unloadMinutesKey) private var unloadMinutes = 2.0
    @AppStorage(AssistantHistory.enabledKey) private var keepHistory = true
    @AppStorage(LinkPreviewer.enabledKey) private var linkPreview = true
    @AppStorage(Assistant.autoActKey) private var autoAct = true
    @AppStorage(LinkPreviewer.cloudKey) private var linkPreviewCloud = false
    @AppStorage(LinkPreviewer.delayKey) private var linkPreviewDelay = 1.5
    @AppStorage(LinkPreviewer.everywhereKey) private var linkPreviewEverywhere = false
    @State private var key = ""
    @State private var checking = false

    var body: some View {
        Form {
            Section("Où tourne l'assistant") {
                Picker("Assistant", selection: Binding(get: { assistant.provider }, set: { assistant.provider = $0 })) {
                    Text("Aucun").tag(AssistantProvider?.none)
                    Section("Sur ce Mac ou ton réseau") {
                        ForEach(AssistantProvider.local) { provider in
                            Label(provider.name, systemImage: provider.symbol).tag(AssistantProvider?.some(provider))
                        }
                    }
                    Section("Dans le cloud (clé d'API)") {
                        ForEach(AssistantProvider.cloud) { provider in
                            Label(provider.name, systemImage: provider.symbol).tag(AssistantProvider?.some(provider))
                        }
                    }
                }
                if let provider = assistant.provider {
                    details(for: provider)
                }
            }

            if let provider = assistant.provider, provider != .apple {
                Section("Modèle") {
                    if assistant.models.isEmpty {
                        Text(provider.needsKey && key.isEmpty ? "Colle ta clé d'API pour voir les modèles."
                             : "Aucun modèle trouvé.")
                            .foregroundStyle(.secondary)
                    } else {
                        Picker("Modèle", selection: $assistant.model) {
                            ForEach(assistant.models, id: \.self) { name in Text(name).tag(name) }
                        }
                    }
                    LabeledContent("Connexion") {
                        HStack {
                            AssistantStatus(assistant: assistant)
                            Button(checking ? "Vérification…" : "Tester") { test() }.disabled(checking)
                        }
                    }
                }
            }

            Section {
                Toggle("Garder l'historique des conversations", isOn: $keepHistory)
                LabeledContent("Conversations gardées") {
                    HStack {
                        Text("\(history.conversations.count)")
                        Button("Effacer l'historique") { history.clear() }
                            .disabled(history.conversations.isEmpty)
                    }
                }
            } header: {
                Text("Historique")
            } footer: {
                Text("Gardé sur ce Mac uniquement (Application Support/Vela), quel que soit l'assistant : les services "
                     + "cloud ne donnent pas accès, par leur API, à l'historique de leurs sites.")
            }

            Section {
                Toggle("Agir sur la page sans confirmation", isOn: $autoAct)
            } header: {
                Text("Actions sur la page")
            } footer: {
                Text("Remplir, choisir, cocher et les clics ordinaires se font tout de suite. Les clics qui engagent "
                     + "(envoyer, payer, commander, supprimer) attendent toujours ton accord. Commandes : /remplir, "
                     + "/chercher, /resumer, /traduire, /tableau, /page.")
            }

            Section {
                Toggle("Résumer un lien quand la souris reste dessus", isOn: $linkPreview)
                if linkPreview {
                    Picker("Où", selection: $linkPreviewEverywhere) {
                        Text("Résultats de recherche (Google, Bing, DuckDuckGo…)").tag(false)
                        Text("Sur tous les sites").tag(true)
                    }
                    LabeledContent("Délai") {
                        HStack {
                            Slider(value: $linkPreviewDelay, in: 0.8...4, step: 0.1)
                            Text(linkPreviewDelay.formatted(.number.precision(.fractionLength(1))) + " s")
                                .monospacedDigit()
                                .frame(width: 40, alignment: .trailing)
                        }
                    }
                    if assistant.provider?.isCloud == true {
                        Toggle("Autoriser avec \(assistant.provider?.name ?? "l'assistant cloud")", isOn: $linkPreviewCloud)
                    }
                }
            } header: {
                Text("Résumé des liens au survol")
            } footer: {
                Text("Vela lit la page visée sans l'ouvrir (sans tes cookies) et l'assistant la résume. Avec un assistant "
                     + "dans le cloud, chaque lien survolé envoie la page au service et consomme ta clé : désactivé "
                     + "tant que tu ne l'autorises pas.")
            }

            Section {
                Toggle("Barre d'actions sur le texte sélectionné", isOn: $selectionBar)
                Toggle("Seulement l'icône ✦ (la barre s'ouvre au clic)", isOn: $selectionCompact)
                    .disabled(!selectionBar)
            } footer: {
                Text("Sélectionne un passage dans une page : Expliquer, Résumer, Traduire, Reformuler ou Demander, "
                     + "puis « Continuer dans le chat » pour poursuivre dans le panneau (⌘J).")
            }
            CustomSelectionActionsSection()
                .disabled(!selectionBar)
        }
        .formStyle(.grouped)
        .onAppear { loadKey() }
        // À chaque ouverture des Réglages : la section Modèle et la ligne Connexion sont à jour.
        .task { await assistant.refreshModels() }
        .onChange(of: assistant.provider) { loadKey() }
    }

    @ViewBuilder
    private func details(for provider: AssistantProvider) -> some View {
        switch provider {
        case .apple:
            if let reason = AppleIntelligence.unavailableReason {
                Label(reason, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            } else {
                Label("Modèle d'Apple intégré à macOS · rien ne quitte ce Mac", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Text("Son contexte est court : les pages longues sont lues en partie.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        case .ollama:
            OllamaSetup(assistant: assistant)
            Picker("Libérer la mémoire du modèle", selection: $unloadMinutes) {
                Text("Après 30 s sans s'en servir").tag(0.5)
                Text("Après 2 min").tag(2.0)
                Text("Après 10 min").tag(10.0)
                Text("Jamais (réponses plus rapides)").tag(0.0)
            }
            Text("Un modèle local occupe plusieurs Go de mémoire tant qu'il est chargé. Vela le libère quand tu ne "
                 + "t'en sers plus (et 30 s après la fermeture du panneau) ; il se recharge en quelques secondes "
                 + "à la question suivante.")
                .font(.footnote).foregroundStyle(.secondary)
        case .custom:
            TextField("Adresse du serveur", text: $customURL, prompt: Text(AssistantProvider.custom.defaultBaseURL))
                .onSubmit { test() }
            SecureField("Clé d'API (facultative)", text: $key)
                .onSubmit { saveKey(provider) }
            Text("Tout serveur « compatible OpenAI » : vLLM ou llama.cpp (http://adresse:8000/v1), LM Studio "
                 + "(http://localhost:1234/v1). En http, utilise une adresse IP ou un nom en .local.")
                .font(.footnote).foregroundStyle(.secondary)
        default:
            SecureField("Clé d'API", text: $key)
                .onSubmit { saveKey(provider) }
            HStack {
                Button("Enregistrer la clé") { saveKey(provider) }
                    .disabled(key.trimmingCharacters(in: .whitespaces).isEmpty)
                if let page = provider.keyPage {
                    Link("Créer une clé…", destination: page)
                }
            }
            Text("La clé est rangée dans le trousseau macOS. Les questions et les pages lues sont envoyées à "
                 + "\(provider.name), facturées sur ton compte du service.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func loadKey() {
        key = assistant.provider.map(AssistantKeychain.key(for:)) ?? ""
    }

    private func saveKey(_ provider: AssistantProvider) {
        AssistantKeychain.setKey(key, for: provider)
        test()
    }

    private func test() {
        if let provider = assistant.provider, provider.needsKey || provider == .custom {
            AssistantKeychain.setKey(key, for: provider)
        }
        checking = true
        Task {
            await assistant.refreshModels()
            checking = false
        }
    }
}

private struct AssistantStatus: View {
    @ObservedObject var assistant: Assistant

    var body: some View {
        switch assistant.serverReachable {
        case true?:
            Label("\(assistant.models.count) modèle\(assistant.models.count > 1 ? "s" : "")", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case false?:
            Label("Injoignable", systemImage: "xmark.circle.fill").foregroundStyle(.red)
        case nil:
            Text("Pas encore vérifié").foregroundStyle(.secondary)
        }
    }
}
