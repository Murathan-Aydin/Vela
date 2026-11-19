import Foundation
import Testing

/// Règles de liens : site → espace, pour les liens venus d'autres apps.
struct LinkRulesTests {
    private let work = UUID()
    private let maps = UUID()

    @Test("Domaine et sous-domaines ; chemin seulement s'il commence pareil")
    func matching() throws {
        let url = { (text: String) in try #require(URL(string: text)) }
        #expect(LinkRules.matches("github.com", try url("https://github.com/apple")))
        #expect(LinkRules.matches("github.com", try url("https://gist.github.com/x")))
        #expect(!LinkRules.matches("github.com", try url("https://notgithub.com")))
        #expect(LinkRules.matches("google.com/maps", try url("https://www.google.com/maps/place/Macon")))
        #expect(!LinkRules.matches("google.com/maps", try url("https://www.google.com/mapsearch")))
        #expect(LinkRules.matches("https://www.Notion.so/", try url("https://notion.so/page")))
    }

    @Test("La règle la plus précise l'emporte")
    func mostSpecific() throws {
        let rules = [LinkRule(pattern: "google.com", spaceID: work), LinkRule(pattern: "google.com/maps", spaceID: maps)]
        #expect(LinkRules.space(for: try #require(URL(string: "https://google.com/maps/x")), in: rules) == maps)
        #expect(LinkRules.space(for: try #require(URL(string: "https://google.com/search")), in: rules) == work)
        #expect(LinkRules.space(for: try #require(URL(string: "https://apple.com")), in: rules) == nil)
    }

    @Test("Saisie nettoyée : schéma, www, *., barre finale")
    func normalized() {
        #expect(LinkRules.normalized(" https://www.GitHub.com/ ") == "github.com")
        #expect(LinkRules.normalized("*.notion.so") == "notion.so")
    }
}
