import Foundation
import Testing

/// Ce qui est tapé dans ⌘T : adresse ou recherche Google.
struct OmniboxTests {
    private func url(_ input: String) -> String? {
        if case .url(let url) = Omnibox.interpret(input) { return url.absoluteString }
        return nil
    }

    private func search(_ input: String) -> String? {
        if case .search(let text) = Omnibox.interpret(input) { return text }
        return nil
    }

    @Test("Adresse complète gardée telle quelle")
    func fullURL() {
        #expect(url("https://github.com/madev/Vela") == "https://github.com/madev/Vela")
        #expect(url("about:blank") == "about:blank")
    }

    @Test("Domaine sans schéma : https:// ajouté")
    func bareDomain() {
        #expect(url("github.com") == "https://github.com")
        #expect(url("oid-smart-solutions.com/x") == "https://oid-smart-solutions.com/x")
    }

    @Test("Adresses locales en http://")
    func localHosts() {
        #expect(url("localhost:3000") == "http://localhost:3000")
        #expect(url("192.168.1.10") == "http://192.168.1.10")
        #expect(url("rack.local/api") == "http://rack.local/api")
    }

    @Test("Texte, mots avec espaces et faux domaines : recherche")
    func searches() {
        #expect(search("erbek carrelage") == "erbek carrelage")
        #expect(search("  swift testing  ") == "swift testing")
        #expect(search("version 2.0") == "version 2.0")
        #expect(search("fichier.12") == "fichier.12")   // extension numérique : pas un domaine
    }

    @Test("Recherche Google encodée")
    func searchURL() {
        let url = Omnibox.searchURL("café & thé")
        #expect(url.host == "www.google.com")
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "q" }?.value
        #expect(query == "café & thé")
    }

    @Test("Onglets en double : mêmes pages malgré https, www, barre finale, ancre ; pages différentes sinon")
    func sameAddress() {
        let page = URL(string: "https://www.ma-dev.fr/contact/")
        #expect(Omnibox.sameAddress(page, URL(string: "http://ma-dev.fr/contact#form")))
        #expect(Omnibox.sameAddress(URL(string: "https://MA-DEV.fr"), URL(string: "https://ma-dev.fr/")))
        #expect(!Omnibox.sameAddress(page, URL(string: "https://ma-dev.fr/contact?x=1")))
        #expect(!Omnibox.sameAddress(page, URL(string: "https://ma-dev.fr/")))
        #expect(!Omnibox.sameAddress(page, nil))
    }

    @Test("Résultats de recherche reconnus ; pages ordinaires non")
    func searchResults() {
        #expect(Omnibox.isSearchResults(URL(string: "https://www.google.com/search?q=youtube")))
        #expect(Omnibox.isSearchResults(URL(string: "https://www.google.fr/search?q=vela&hl=fr")))
        #expect(Omnibox.isSearchResults(URL(string: "https://duckduckgo.com/?q=vela")))
        #expect(Omnibox.isSearchResults(URL(string: "https://www.bing.com/search?q=vela")))
        #expect(!Omnibox.isSearchResults(URL(string: "https://www.google.com/maps?q=lyon")))
        #expect(!Omnibox.isSearchResults(URL(string: "https://www.youtube.com/results?search_query=x")))
        #expect(!Omnibox.isSearchResults(URL(string: "https://ma-dev.fr/")))
        #expect(!Omnibox.isSearchResults(URL(string: "https://duckduckgo.com/")))
    }

    @Test("Non-lus dans le titre : Gmail, Slack, Outlook ; pas de compteur sinon")
    func unreadInTitle() {
        #expect(Omnibox.unreadCount(inTitle: "Boîte de réception (3) - murathan@gmail.com - Gmail") == 3)
        #expect(Omnibox.unreadCount(inTitle: "(12) Slack | général") == 12)
        #expect(Omnibox.unreadCount(inTitle: "Courrier – Outlook (5+)") == 5)
        #expect(Omnibox.unreadCount(inTitle: "Boîte de réception - murathan@gmail.com - Gmail") == nil)
    }
}
