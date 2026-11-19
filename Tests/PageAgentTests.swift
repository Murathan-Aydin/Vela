import Foundation
import Testing

/// Assistant qui agit sur la page : lecture du plan renvoyé par le modèle, et export CSV.
struct PageAgentTests {
    private let elements = [
        PageAgent.Element(id: "v1", kind: "champ email", label: "E-mail", value: "", options: nil),
        PageAgent.Element(id: "v2", kind: "liste", label: "Pays", value: "France", options: ["France", "Belgique"]),
        PageAgent.Element(id: "v3", kind: "case", label: "J'accepte", value: "non cochée", options: nil),
        PageAgent.Element(id: "v4", kind: "bouton", label: "Envoyer", value: nil, options: nil)
    ]

    @Test("Plan valide : actions gardées, libellés repris de la page")
    func validPlan() {
        let raw = """
        {"message": "Je remplis le formulaire.", "actions": [
          {"type": "fill", "id": "v1", "value": "jean@exemple.fr"},
          {"type": "select", "id": "v2", "value": "Belgique"},
          {"type": "check", "id": "v3"},
          {"type": "click", "id": "v4"}]}
        """
        let plan = PageAgent.decodePlan(raw, elements: elements)
        #expect(plan.message == "Je remplis le formulaire.")
        #expect(plan.actions.map(\.kind) == [.fill, .select, .check, .click])
        #expect(plan.actions.map(\.label) == ["E-mail", "Pays", "J'accepte", "Envoyer"])
        #expect(plan.actions[0].summary == "Remplir « E-mail » : jean@exemple.fr")
    }

    @Test("Identifiants inventés, types inconnus et valeurs manquantes : écartés")
    func invalidActionsDropped() {
        let raw = """
        Voici le plan : ```json
        {"actions": [
          {"type": "fill", "id": "v99", "value": "x"},
          {"type": "hover", "id": "v4"},
          {"type": "fill", "id": "v1"},
          {"type": "click", "id": "v4"}]}
        ```
        """
        let plan = PageAgent.decodePlan(raw, elements: elements)
        #expect(plan.actions.count == 1)
        #expect(plan.actions.first?.element == "v4")
    }

    @Test("Réflexion du modèle (<think>) ignorée, texte seul gardé comme message")
    func thinkingAndPlainText() {
        let withThinking = "<think>{\"actions\": [{\"type\": \"click\", \"id\": \"v4\"}]}</think>Il me manque ton adresse."
        let plan = PageAgent.decodePlan(withThinking, elements: elements)
        #expect(plan.actions.isEmpty)
        #expect(plan.message == "Il me manque ton adresse.")
    }

    @Test("CSV : séparateur « ; », guillemets échappés")
    func csvEscaping() {
        let csv = PageAgent.csv([["Nom", "Prix"], ["Carrelage; 30x30", "12,50 €"], ["Dit \"grès\"", "8 €"]])
        #expect(csv == "Nom;Prix\n\"Carrelage; 30x30\";12,50 €\n\"Dit \"\"grès\"\"\";8 €")
    }

    @Test("Demandes d'action reconnues, questions ordinaires non")
    func triggers() {
        #expect(PageAgent.wanted(by: "Remplis le formulaire avec mon e-mail"))
        #expect(PageAgent.wanted(by: "clique sur Envoyer"))
        #expect(!PageAgent.wanted(by: "Résume cette page"))
    }
}

/// Commandes « / », clics qui engagent, et compléments pour les petits modèles.
struct AssistantCommandTests {
    @Test("Commandes reconnues, avec alias et reste de la demande")
    func parse() {
        #expect(AssistantCommand.parse("/remplir mon nom")?.command == .remplir)
        #expect(AssistantCommand.parse("/remplir mon nom")?.rest == "mon nom")
        #expect(AssistantCommand.parse("/search vela browser")?.command == .chercher)
        #expect(AssistantCommand.parse("/résumé")?.command == .resumer)
        #expect(AssistantCommand.parse("/csv")?.command == .tableau)
        #expect(AssistantCommand.parse("/inconnue truc") == nil)
        #expect(AssistantCommand.parse("pas de commande") == nil)
    }

    @Test("Suggestions pendant la frappe de « / »")
    func suggestions() {
        #expect(AssistantCommand.suggestions(for: "/").count == AssistantCommand.allCases.count)
        #expect(AssistantCommand.suggestions(for: "/re").map(\.rawValue) == ["remplir", "resumer"])
        #expect(AssistantCommand.suggestions(for: "/remplir nom").isEmpty)
        #expect(AssistantCommand.suggestions(for: "bonjour").isEmpty)
    }

    @Test("Seuls les clics qui engagent attendent un accord")
    func risky() {
        #expect(PageAgent.isRisky(PageAction(kind: .click, element: "v1", label: "Envoyer le message")))
        #expect(PageAgent.isRisky(PageAction(kind: .click, element: "v1", label: "Payer 49 €")))
        #expect(!PageAgent.isRisky(PageAction(kind: .click, element: "v1", label: "Voir plus")))
        #expect(!PageAgent.isRisky(PageAction(kind: .fill, element: "v1", label: "Envoyer à", value: "x")))
    }

    @Test("E-mail de la demande ajouté si le modèle l'a oublié")
    func completesEmail() {
        let elements = [
            PageAgent.Element(id: "v1", kind: "champ text", label: "Nom", value: "", options: nil),
            PageAgent.Element(id: "v2", kind: "champ email", label: "Email", value: "", options: nil)
        ]
        let planned = [PageAction(kind: .fill, element: "v1", label: "Nom", value: "Murathan Aydin")]
        let actions = PageAgent.completing(planned, request: "je m'appelle Murathan Aydin, mon mail murathan0308@gmail.com merci",
                                           elements: elements)
        #expect(actions.count == 2)
        #expect(actions.contains { $0.element == "v2" && $0.value == "murathan0308@gmail.com" })
        // Déjà rempli par le plan : rien n'est ajouté.
        #expect(PageAgent.completing(actions, request: "Murathan Aydin murathan0308@gmail.com", elements: elements).count == 2)
    }

    /// Formulaire de ma-dev.fr (accueil), tel que Vela le lit.
    private let contactForm = [
        PageAgent.Element(id: "v22", kind: "champ text", label: "Nom", value: "", options: nil, hint: "Jean Dupont"),
        PageAgent.Element(id: "v23", kind: "champ email", label: "Email", value: "", options: nil,
                          hint: "jean@exemple.com"),
        PageAgent.Element(id: "v24", kind: "liste", label: "Sujet du projet", value: "Sélectionnez un sujet",
                          options: ["Site One Page", "Site vitrine 3 pages", "Site e-commerce", "Autre demande"]),
        PageAgent.Element(id: "v25", kind: "champ textarea", label: "Votre message", value: "", options: nil),
        PageAgent.Element(id: "v26", kind: "bouton", label: "Envoyer le message", value: nil, options: nil)
    ]

    @Test("JSON mal formé d'Apple Intelligence (guillemets manquants) : actions quand même lues")
    func lenientJSON() {
        let raw = """
        {"message": "C'est rempli.", "actions": [{"type":fill,id":v22,value":"Léa Martin"},\
        {"type":select,"id":"v24","value":"Site e-commerce"}]}
        """
        let plan = PageAgent.decodePlan(raw, elements: contactForm)
        #expect(plan.message == "C'est rempli.")
        #expect(plan.actions.map(\.element) == ["v22", "v24"])
        #expect(plan.actions.map(\.value) == ["Léa Martin", "Site e-commerce"])
    }

    @Test("Type adapté à l'élément ; texte d'exemple recopié et « fill » sur un bouton écartés")
    func actionsMatchElements() {
        let raw = """
        {"actions": [{"type": "fill", "id": "v22", "value": "Jean Dupont"},
          {"type": "fill", "id": "v24", "value": "Site vitrine 3 pages"},
          {"type": "fill", "id": "v26", "value": "x"}]}
        """
        let plan = PageAgent.decodePlan(raw, elements: contactForm)
        #expect(plan.actions.count == 1)
        #expect(plan.actions.first?.kind == .select)
    }

    @Test("Demande réelle : nom sans « je m'appelle », e-mail corrigé, option choisie par mot distinctif")
    func realRequest() {
        let request = """
            tu peu remplir le formulaire de contact avec mes info personnel pour une demande de devis personnaliser \
            je prefere quil me conact directmeent murathan aydin mails murathan0308@gmail.com dis leur qui me re \
            contact pour un site de e commerce pour l'automobile
            """
        let planned = [PageAction(kind: .fill, element: "v23", label: "Email", value: "jean@test.com")]
        let actions = PageAgent.completing(planned, request: request, elements: contactForm)
        #expect(actions.contains { $0.element == "v22" && $0.value == "Murathan Aydin" })
        #expect(actions.contains { $0.element == "v23" && $0.value == "murathan0308@gmail.com" })
        #expect(actions.contains { $0.element == "v24" && $0.value == "Site e-commerce" })
    }

    @Test("Nom : déclencheurs reconnus, phrase sans nom ignorée")
    func names() {
        #expect(PageAgent.nameBeforeEmail(in: "paul martin, mail paul@x.fr") == "Paul Martin")
        #expect(PageAgent.nameBeforeEmail(in: "contacte moi par mail") == nil)
        #expect(PageAgent.bestOption(["Site One Page", "Site e-commerce"], for: "un site vitrine") == nil)
    }

    @Test("Champ de recherche laissé tranquille, sauf demande de recherche")
    func searchFieldUntouched() {
        let elements = [
            PageAgent.Element(id: "v1", kind: "champ text", label: "Rechercher dans les messages", value: "", options: nil),
            PageAgent.Element(id: "v2", kind: "champ text", label: "Objet", value: "", options: nil)
        ]
        let planned = [PageAction(kind: .fill, element: "v1", label: "Rechercher", value: "Murathan AYDIN"),
                       PageAction(kind: .fill, element: "v2", label: "Objet", value: "PowerApps")]
        #expect(PageAgent.completing(planned, request: "écris un mail sujet PowerApps", elements: elements)
            .map(\.element) == ["v2"])
        #expect(PageAgent.completing(planned, request: "cherche les mails de Murathan", elements: elements).count == 2)
    }

    @Test("Point sur l'espace : commande et demandes en français")
    func wholeSpace() {
        #expect(AssistantCommand.parse("/espace")?.command == .espace)
        #expect(AssistantCommand.parse("/onglets compare les prix")?.rest == "compare les prix")
        #expect(AssistantCommand.wantsSpace("résume mes onglets"))
        #expect(AssistantCommand.wantsSpace("fais le point sur cet espace"))
        #expect(!AssistantCommand.wantsSpace("résume cette page"))
        #expect(!AssistantCommand.wantsSpace("ouvre mes onglets"))
    }

    @Test("Questions de développeur : analyse technique, pas une question ordinaire")
    func developerQuestions() {
        #expect(AssistantCommand.parse("/dev")?.command == .dev)
        #expect(AssistantCommand.wantsDev("ce site a t'il été généré par ia ou pas ?"))
        #expect(AssistantCommand.wantsDev("quelle police et quelles couleurs ?"))
        #expect(AssistantCommand.wantsDev("c'est fait avec quel framework"))
        #expect(!AssistantCommand.wantsDev("résume cette page"))
        #expect(!AssistantCommand.wantsDev("quel est le prix de l'offre ?"))
    }
}
