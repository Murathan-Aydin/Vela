import Foundation

/// Une action que l'assistant propose de faire sur la page. Rien n'est exécuté sans la confirmation de l'utilisateur.
struct PageAction: Codable, Equatable, Identifiable {
    enum Kind: String, Codable { case fill, select, check, uncheck, click }
    enum Outcome: String, Codable { case done, notFound, refused }

    var id = UUID()
    let kind: Kind
    /// Repère de l'élément dans la page (`data-vela-agent`), donné par `PageAgent.snapshot`.
    let element: String
    /// Libellé lisible de l'élément, pour la confirmation (« E-mail », « Envoyer »).
    var label: String
    var value: String?
    var outcome: Outcome?

    /// « Remplir « E-mail » : jean@exemple.fr »
    var summary: String {
        switch kind {
        case .fill: "Remplir « \(label) » : \(value ?? "")"
        case .select: "Choisir « \(value ?? "") » dans « \(label) »"
        case .check: "Cocher « \(label) »"
        case .uncheck: "Décocher « \(label) »"
        case .click: "Cliquer sur « \(label) »"
        }
    }
}

/// Plan d'actions proposé par l'assistant, en attente de confirmation puis exécuté.
struct PageActionPlan: Codable, Equatable {
    var actions: [PageAction]
    var state: State = .proposed
    /// Onglet et lecture de la page d'où viennent les repères `v1`, `v2`… : le plan n'est exécuté que là.
    var tabID: UUID? = nil
    var snapshot: String? = nil

    enum State: String, Codable { case proposed, running, executed, cancelled }
}

/// L'assistant qui agit sur la page (voir PageAgent.swift pour la lecture et l'exécution dans WebKit).
/// Ici, les parties sans WebKit : description des éléments, plan proposé par le modèle, CSV. Testées dans VelaTests.
enum PageAgent {
    /// Élément interactif de la page, tel qu'il est décrit au modèle.
    struct Element: Codable {
        let id: String
        let kind: String
        let label: String
        let value: String?
        let options: [String]?
        /// Champ obligatoire du formulaire (seul cas où l'assistant peut demander une information manquante).
        var required: Bool? = nil
        /// Texte d'exemple du champ (placeholder) : ce n'est PAS sa valeur.
        var hint: String? = nil
    }

    /// Demandes qui appellent une action sur la page (sinon l'assistant répond normalement).
    private static let triggers = ["remplis", "remplir", "rempli ", "complète", "complete le", "complète le",
                                   "saisis", "saisir", "saisi ", "écris", "ecris", "écrire", "ecrire", "tape ", "taper",
                                   "renseigne", "inscris", "mets ", "entre mon", "entre le", "entre l'",
                                   "clique", "cliquer", "appuie", "coche", "décoche", "sélectionne", "selectionne",
                                   "choisis", "envoie le formulaire", "valide le formulaire", "formulaire",
                                   "fill", "type ", "click", "check the", "select the", "submit"]

    static func wanted(by request: String) -> Bool {
        let lower = request.lowercased()
        return triggers.contains(where: lower.contains)
    }

    /// Clics qui engagent (envoi, paiement, suppression…) : ils attendent toujours un « OK », même en mode
    /// automatique. Le reste (remplir, choisir, cocher, clics ordinaires) se fait tout de suite.
    private static let riskyWords = ["envoy", "envoi", "soumettre", "valider", "confirmer", "payer", "paiement",
                                     "acheter", "commander", "réserver", "reserver", "supprimer", "effacer",
                                     "publier", "s'inscrire", "souscrire", "submit", "send", "pay", "buy", "order",
                                     "delete", "remove", "confirm", "publish", "sign up"]

    static func isRisky(_ action: PageAction) -> Bool {
        guard action.kind == .click else { return false }
        let label = action.label.lowercased()
        return riskyWords.contains(where: label.contains)
    }

    /// Petits modèles (Apple Intelligence) : ils oublient parfois l'évidence. Si la demande contient une adresse
    /// e-mail ou un numéro de téléphone et qu'un champ de ce type est vide et n'est pas rempli par le plan, on
    /// l'ajoute.
    static func completing(_ actions: [PageAction], request: String, elements: [Element],
                           message: String? = nil) -> [PageAction] {
        var result = actions
        // Champ de recherche : seulement si l'on demande de chercher (sinon Gmail cherche « Murathan AYDIN »).
        let lowered = request.lowercased()
        if !["cherch", "search", "trouve"].contains(where: lowered.contains) {
            let searchFields = Set(elements.filter(isSearchField).map(\.id))
            result.removeAll { action in action.kind == .fill && searchFields.contains(action.element) }
        }
        // Le modèle a mis le texte du mail dans sa réponse au lieu du champ : on le met dans le corps du message.
        if let message, ["bonjour", "hello", "salut", "madame", "monsieur", "cher ", "chère "]
            .contains(where: message.lowercased().hasPrefix),
           let body = elements.first(where: { element in
               element.kind == "champ texte riche" || element.kind == "champ textarea"
           }), !actions.contains(where: { $0.element == body.id }) {
            result.append(PageAction(kind: .fill, element: body.id, label: body.label, value: message))
        }
        func firstMatch(_ pattern: String) -> String? {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: request, range: NSRange(request.startIndex..., in: request)),
                  let range = Range(match.range, in: request) else { return nil }
            return String(request[range])
        }
        let email = firstMatch(#"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#)
        let phone = firstMatch(#"(?:\+33\s?|0)[1-9](?:[\s.-]?\d{2}){4}"#)
        let name = firstMatch(#"(?i)(?:je m'appelle|je m’appelle|mon nom est|mon nom :|mon nom|nom :|moi c'est)\s+([A-Za-zÀ-ÿ'’-]+(?:\s+[A-Za-zÀ-ÿ'’-]+)?)"#)
            .map { match in Self.name(in: match) } ?? nameBeforeEmail(in: request)
        // Nom qui ne vient pas de la demande (recopié de l'exemple ou du site) : remplacé, ou retiré.
        let folded = request.lowercased().folding(options: .diacriticInsensitive, locale: nil)
        result = result.compactMap { action in
            guard action.kind == .fill, let element = elements.first(where: { $0.id == action.element }),
                  isNameField(element), let value = action.value else { return action }
            let words = value.lowercased().folding(options: .diacriticInsensitive, locale: nil).split(separator: " ")
            if words.allSatisfy({ word in folded.contains(word) }) { return action }
            guard let name else { return nil }
            var copy = action
            copy.value = name
            return copy
        }
        // Trous laissés dans un texte rédigé (« Merci, [nom] ») : remplis avec le nom s'il est connu.
        if let name {
            for index in result.indices {
                for hole in ["[nom]", "[Nom]", "[votre nom]", "[Votre nom]", "[prénom nom]", "[name]"] {
                    result[index].value = result[index].value?.replacingOccurrences(of: hole, with: name)
                }
            }
        }
        // Le modèle a mis une autre adresse que celle de la demande : on prend celle de la demande.
        if let email {
            let emailFields = Set(elements.filter { element in
                element.kind.contains("email") || element.label.lowercased().contains("mail")
                    || isRecipient(element.label.lowercased())
            }.map(\.id))
            for index in result.indices where result[index].kind == .fill && emailFields.contains(result[index].element)
                && result[index].value?.lowercased() != email.lowercased() {
                result[index].value = email
            }
        }
        let targeted = Set(result.map(\.element))
        for element in elements where !targeted.contains(element.id) {
            let kind = element.kind.lowercased()
            let label = element.label.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " *:"))
            // Liste : l'option dont les mots se retrouvent dans la demande (« e-commerce » → « Site e-commerce »).
            if kind == "liste", let option = bestOption(element.options ?? [], for: request), option != element.value {
                result.append(PageAction(kind: .select, element: element.id, label: element.label, value: option))
                continue
            }
            guard (element.value ?? "").isEmpty, kind.hasPrefix("champ") else { continue }
            if let name, isNameField(element) {
                result.insert(PageAction(kind: .fill, element: element.id, label: element.label, value: name), at: 0)
            } else if let email, kind.contains("email") || label.contains("mail") || isRecipient(label) {
                result.insert(PageAction(kind: .fill, element: element.id, label: element.label, value: email), at: 0)
            } else if let phone, kind.contains("tel") || label.contains("téléphone") || label.contains("phone") {
                result.insert(PageAction(kind: .fill, element: element.id, label: element.label, value: phone), at: 0)
            }
        }
        return result
    }

    static func isSearchField(_ element: Element) -> Bool {
        let label = element.label.lowercased()
        return element.kind == "champ search" || label.contains("recherch") || label.hasPrefix("search")
    }

    /// Champ « À » d'un mail (Gmail : « Destinataires », Outlook : « À », en anglais « To »).
    private static func isRecipient(_ label: String) -> Bool {
        let label = label.trimmingCharacters(in: CharacterSet(charactersIn: " *:"))
        return label == "à" || label == "to" || label.hasPrefix("destinataire") || label.hasPrefix("recipient")
    }

    private static func isNameField(_ element: Element) -> Bool {
        let label = element.label.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " *:"))
        return element.kind.hasPrefix("champ") && (label == "nom" || label == "name" || label.contains("nom complet")
            || label.contains("full name") || label.contains("votre nom") || label.contains("prénom et nom"))
    }

    /// « je m'appelle Murathan Aydin, … » → « Murathan Aydin » (après le déclencheur, deux mots au plus).
    private static func name(in match: String) -> String {
        let words = match.split(separator: " ")
        let start = words.firstIndex { word in
            let lower = word.lowercased()
            return !["je", "m'appelle", "m’appelle", "mon", "nom", "est", "nom", ":", "moi", "c'est"].contains(lower)
        } ?? words.endIndex
        return words[start...].prefix(2).map { word in word.prefix(1).uppercased() + word.dropFirst() }
            .joined(separator: " ")
    }

    /// « … directement murathan aydin mails murathan@… » → « Murathan Aydin » : les deux mots juste avant
    /// « mail », « e-mail », « courriel » ou l'adresse elle-même, s'ils ressemblent à un prénom et un nom.
    static func nameBeforeEmail(in request: String) -> String? {
        let pattern = #"(?i)([a-zà-ÿ'’-]{2,})\s+([a-zà-ÿ'’-]{2,})\s*[,:]?\s*(?:(?:mon|mes|son|par)\s+)?(?:e-?mails?\b|mails?\b|courriel\b|adresse\b|[a-z0-9._%+-]+@)"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: request, range: NSRange(request.startIndex..., in: request)),
              let first = Range(match.range(at: 1), in: request), let last = Range(match.range(at: 2), in: request)
        else { return nil }
        let words = [String(request[first]), String(request[last])]
        let common: Set<String> = [
            "le", "la", "les", "de", "des", "du", "un", "une", "et", "ou", "à", "au", "aux", "en", "par", "pour", "sur",
            "mon", "ma", "mes", "son", "sa", "ses", "leur", "votre", "vos", "notre", "je", "tu", "il", "me", "moi",
            "est", "c'est", "voici", "avec", "mais", "directement", "directmeent", "contact", "contacte", "contacter",
            "recontacter", "conact", "info", "infos", "information", "informations", "personnel", "personnelles",
            "nom", "prénom", "adresse", "téléphone", "numéro", "via", "sous", "dans", "que", "qui", "qu'il", "quil"
        ]
        guard words.allSatisfy({ word in !common.contains(word.lowercased()) }) else { return nil }
        return words.map { word in word.prefix(1).uppercased() + word.dropFirst().lowercased() }.joined(separator: " ")
    }

    /// Option dont le plus de mots (4 lettres et plus) apparaissent dans la demande ; nil si aucune. Les mots
    /// présents dans plusieurs options (« site ») ne départagent rien et sont ignorés.
    static func bestOption(_ options: [String], for request: String) -> String? {
        func words(_ text: String) -> [String] {
            text.lowercased().folding(options: .diacriticInsensitive, locale: nil)
                .split(whereSeparator: { !$0.isLetter }).map(String.init).filter { $0.count >= 4 }
        }
        let asked = Set(words(request))
        let perOption = options.map { option in Set(words(option)) }
        var seen: [String: Int] = [:]
        for set in perOption { for word in set { seen[word, default: 0] += 1 } }
        var best: (option: String, score: Int)?
        for (option, set) in zip(options, perOption) {
            let score = set.filter { word in seen[word] == 1 && asked.contains(word) }.count
            if score > 0, score > (best?.score ?? 0) { best = (option, score) }
        }
        return best?.option
    }

    /// Consigne donnée au modèle pour préparer les actions (la même pour l'app et pour les essais).
    /// Un exemple complet aide beaucoup les petits modèles (Apple Intelligence) à respecter le format.
    static func planPrompt(request: String, title: String, url: String, page: String,
                           elements: [Element]) -> [[String: String]] {
        let listing = (try? String(data: JSONEncoder().encode(elements), encoding: .utf8)) ?? "[]"
        let system = """
            Tu remplis des pages web à la place de l'utilisateur. On te donne les éléments de la page (id, kind, \
            label, value = valeur actuelle, hint = texte d'exemple, options pour les listes). Réponds UNIQUEMENT \
            avec un objet JSON, sans texte autour :
            {"message": "phrase courte", "actions": [{"type": "fill", "id": "v1", "value": "…"}]}
            Types : "fill" pour un champ (kind commence par « champ »), "select" pour une liste (value = texte \
            exact d'une option), "check" / "uncheck" pour une case, "click" pour un bouton ou un lien.
            Règles :
            1. Remplis CHAQUE champ dont la demande donne l'information : nom, prénom, e-mail, téléphone, société…
            2. Champ de message ou de description : rédige le message que l'utilisateur enverrait lui-même au site, \
            à la première personne (« Bonjour, je souhaite… »), 2 à 4 phrases. Il parle de SON besoin (le projet, la \
            demande), jamais de l'acte de remplir le formulaire. L'extrait du texte décrit le site, pas l'utilisateur : \
            n'en recopie rien dans le message.
            3. Liste : choisis l'option la plus proche de la demande.
            4. « hint » n'est pas une valeur : un champ dont « value » est vide est vide.
            5. N'utilise que des id de la liste. Ne « fill » jamais un lien ou un bouton.
            6. Un champ de recherche ne se remplit que si l'utilisateur demande de chercher. Pour écrire un mail : \
            l'adresse va dans « À » / « Destinataires », le sujet dans « Objet », le texte dans le corps du message \
            (kind « champ texte riche »). Le corps EST le mail : adressé au destinataire (« Bonjour Adrien, »), il \
            dit directement ce que l'utilisateur veut faire savoir (« le projet PowerApps est terminé et la mise à \
            jour est faite »), sans parler de l'écriture ni de l'envoi du mail, puis « Cordialement ».
            7. Ne clique pas sur un bouton d'envoi, sauf demande explicite (« envoie », « valide »).
            8. N'invente aucune donnée personnelle ; s'il manque une information pour un champ "required", \
            demande-la dans « message » et fais quand même le reste.

            Exemple. Éléments : [{"id":"x1","kind":"champ text","label":"Nom","value":"","hint":"Jean Dupont"},\
            {"id":"x2","kind":"champ email","label":"Email","value":""},\
            {"id":"x3","kind":"liste","label":"Sujet","value":"Choisir","options":["Site vitrine","Boutique en ligne"]},\
            {"id":"x4","kind":"champ textarea","label":"Message","value":""},\
            {"id":"x5","kind":"bouton","label":"Envoyer"}]
            Demande : « je m'appelle Léa Martin, lea@mail.fr, je veux un devis pour vendre mes bijoux en ligne »
            Réponse : {"message": "J'ai rempli le formulaire, vérifie-le puis envoie-le.", "actions": [\
            {"type":"fill","id":"x1","value":"Léa Martin"},{"type":"fill","id":"x2","value":"lea@mail.fr"},\
            {"type":"select","id":"x3","value":"Boutique en ligne"},{"type":"fill","id":"x4","value":"Bonjour, \
            je souhaite un devis pour une boutique en ligne afin de vendre mes bijoux. Pouvez-vous me recontacter \
            par e-mail ? Merci, Léa Martin"}]}
            """
        let user = """
            Page : « \(title) » (\(url))
            Extrait du texte : \(page)

            Éléments : \(listing)

            Demande : \(request)
            """
        return [["role": "system", "content": system], ["role": "user", "content": user]]
    }

    static func csv(_ rows: [[String]], separator: String = ";") -> String {
        rows.map { row in
            row.map { cell in
                let needsQuotes = cell.contains(separator) || cell.contains("\"") || cell.contains("\n")
                return needsQuotes ? "\"" + cell.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : cell
            }.joined(separator: separator)
        }.joined(separator: "\n")
    }

    /// Lit le JSON du modèle (parfois entouré de texte ou de ```), et ne garde que les éléments qui existent.
    static func decodePlan(_ raw: String, elements: [Element]) -> (message: String?, actions: [PageAction]) {
        var text = raw
        if let end = text.range(of: "</think>") { text = String(text[end.upperBound...]) }
        let message: String?
        let items: [[String: Any]]
        if let open = text.firstIndex(of: "{"), let close = text.lastIndex(of: "}"), open < close,
           let json = try? JSONSerialization.jsonObject(with: Data(text[open...close].utf8)) as? [String: Any] {
            message = json["message"] as? String
            items = (json["actions"] as? [Any] ?? []).compactMap { item in item as? [String: Any] }
        } else if let lenient = lenientPlan(text) {
            (message, items) = lenient
        } else {
            let plain = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return (plain.isEmpty ? nil : plain, [])
        }
        let byID = Dictionary(elements.map { element in (element.id, element) }, uniquingKeysWith: { first, _ in first })
        var actions: [PageAction] = []
        for item in items {
            guard var type = (item["type"] as? String).flatMap(PageAction.Kind.init(rawValue:)),
                  let id = item["id"] as? String, let element = byID[id] else { continue }
            let value = item["value"].map { value in "\(value)" }
            // Le modèle confond parfois liste et champ texte : on prend l'action qui va avec l'élément.
            let kind = element.kind
            if type == .select && kind.hasPrefix("champ") { type = .fill }
            if type == .fill && kind == "liste" { type = .select }
            if (type == .fill || type == .select) && (value ?? "").isEmpty { continue }
            // Contenu actuel recopié (la signature d'un mail, par exemple) : rien à changer.
            let squash = { (text: String) in text.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased() }
            if type == .fill, let current = element.value, !current.isEmpty, let value, squash(value) == squash(current) {
                continue
            }
            // Texte d'exemple recopié (« Jean Dupont », « jean@exemple.com ») : ce n'est pas une vraie valeur.
            if type == .fill, let hint = element.hint, let value,
               value.trimmingCharacters(in: .whitespaces).lowercased() == hint.trimmingCharacters(in: .whitespaces).lowercased() {
                continue
            }
            // Action compatible avec l'élément : on ne « remplit » pas un lien, on ne coche pas un bouton.
            switch type {
            case .fill where !kind.hasPrefix("champ"): continue
            case .select where kind != "liste": continue
            case .check where kind != "case", .uncheck where kind != "case": continue
            default: break
            }
            actions.append(PageAction(kind: type, element: id, label: element.label, value: value))
        }
        return (message, Array(actions.prefix(20)))
    }

    /// JSON presque correct (fréquent avec Apple Intelligence : `{"type":fill,id":v11,value":"…"}`) : on relit
    /// chaque objet de « actions » clé par clé, guillemets facultatifs.
    private static func lenientPlan(_ text: String) -> (message: String?, items: [[String: Any]])? {
        func value(_ key: String, in part: String) -> String? {
            let quoted = #"\b"# + key + #""?\s*:\s*"((?:[^"\\]|\\.)*)""#
            let bare = #"\b"# + key + #""?\s*:\s*"?([A-Za-z0-9_-]+)"#
            for pattern in [quoted, bare] {
                guard let regex = try? NSRegularExpression(pattern: pattern),
                      let match = regex.firstMatch(in: part, range: NSRange(part.startIndex..., in: part)),
                      let range = Range(match.range(at: 1), in: part) else { continue }
                return String(part[range]).replacingOccurrences(of: "\\\"", with: "\"")
                    .replacingOccurrences(of: "\\n", with: "\n")
            }
            return nil
        }
        guard let start = text.range(of: "actions") else { return nil }
        let objects = text[start.upperBound...].components(separatedBy: "{").dropFirst()
        let items: [[String: Any]] = objects.compactMap { part in
            guard let type = value("type", in: part), let id = value("id", in: part) else { return nil }
            var item: [String: Any] = ["type": type, "id": id]
            item["value"] = value("value", in: part)
            return item
        }
        guard !items.isEmpty else { return nil }
        return (value("message", in: String(text[..<start.lowerBound])), items)
    }
}

/// Commandes « / » de l'assistant : forcer un mode, en plus de la détection automatique de l'intention.
enum AssistantCommand: String, CaseIterable, Identifiable {
    case remplir, chercher, resumer, espace, dev, traduire, tableau, page

    var id: String { rawValue }

    var title: String {
        switch self {
        case .remplir: "Agir sur la page (remplir, cocher, cliquer)"
        case .chercher: "Chercher sur le web"
        case .resumer: "Résumer la page"
        case .espace: "Faire le point sur tous les onglets de l'espace"
        case .dev: "Analyse technique du site (polices, couleurs, code, performances)"
        case .traduire: "Traduire la page"
        case .tableau: "Copier le premier tableau de la page en CSV"
        case .page: "Répondre avec la page seulement (sans web ni action)"
        }
    }

    /// « /remplir mon nom… » → (.remplir, « mon nom… »). Aussi en anglais et sans accent (/fill, /search…).
    static func parse(_ text: String) -> (command: AssistantCommand, rest: String)? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/") else { return nil }
        let parts = trimmed.dropFirst().split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        guard let word = parts.first?.lowercased() else { return nil }
        let aliases: [String: AssistantCommand] = [
            "remplir": .remplir, "agir": .remplir, "fill": .remplir, "ecrire": .remplir, "écrire": .remplir,
            "chercher": .chercher, "cherche": .chercher, "recherche": .chercher, "web": .chercher, "search": .chercher,
            "resumer": .resumer, "résumer": .resumer, "resume": .resumer, "résumé": .resumer, "summary": .resumer,
            "dev": .dev, "inspecter": .dev, "inspect": .dev, "analyse": .dev, "technique": .dev,
            "espace": .espace, "onglets": .espace, "space": .espace, "tabs": .espace,
            "traduire": .traduire, "traduis": .traduire, "translate": .traduire,
            "tableau": .tableau, "csv": .tableau, "table": .tableau,
            "page": .page
        ]
        guard let command = aliases[word] else { return nil }
        return (command, parts.count > 1 ? String(parts[1]).trimmingCharacters(in: .whitespaces) : "")
    }

    /// « résume mes onglets », « fais le point sur l'espace » : la demande porte sur tous les onglets.
    static func wantsSpace(_ text: String) -> Bool {
        let lowered = text.lowercased()
        let about = ["mes onglets", "tous les onglets", "tous mes onglets", "les onglets ouverts", "l'espace",
                     "cet espace", "my tabs", "all tabs", "all my tabs"]
        let verbs = ["résum", "resum", "point", "synthèse", "synthese", "récap", "recap", "summar", "compare"]
        return about.contains(where: lowered.contains) && verbs.contains(where: lowered.contains)
    }

    /// Question de développeur sur le site affiché (police, couleurs, framework, code, performances, SEO…) :
    /// l'assistant reçoit alors le relevé technique de la page (DevInspector) au lieu du seul texte.
    static func wantsDev(_ text: String) -> Bool {
        let lowered = text.lowercased()
        let words = ["police", "font", "typo", "couleur", "color", "palette", "css", "html", "code source",
                     "framework", "techno", "stack", "généré par", "genere par", "généré avec", "fait avec",
                     "construit avec", "développé avec", "developpe avec", "créé avec", "cree avec", "wordpress",
                     "webflow", "framer", "tailwind", "react", "performance", "vitesse", "lighthouse", "seo",
                     "référencement", "referencement", "accessibilit", "balise", "meta", "responsive", "animation",
                     "comment ils ont fait", "comment c'est fait", "optimis", "hébergé", "heberge", "par ia",
                     "par l'ia", "par une ia", "inspecte", "dégradé", "degrade", "variable css", "design system"]
        return words.contains(where: lowered.contains)
    }

    /// Commandes qui commencent par ce qui est tapé (« /re » → remplir, resumer).
    static func suggestions(for text: String) -> [AssistantCommand] {
        guard text.hasPrefix("/"), !text.contains(" ") else { return [] }
        let typed = text.dropFirst().lowercased()
        return allCases.filter { command in typed.isEmpty || command.rawValue.hasPrefix(typed) }
    }
}
