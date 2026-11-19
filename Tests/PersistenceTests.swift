import Foundation
import Testing

/// Fichiers de session et d'écran partagé : ils doivent se relire, même écrits par une version plus ancienne.
struct PersistenceTests {
    @Test("Écran partagé : partenaire de chaque page")
    func splitPartner() {
        let left = UUID(), right = UUID(), other = UUID()
        let pair = SplitPair(left: left, right: right)
        #expect(pair.partner(of: left) == right)
        #expect(pair.partner(of: right) == left)
        #expect(pair.partner(of: other) == nil)
        #expect(pair.contains(left) && !pair.contains(other) && !pair.contains(nil))
        #expect(pair.ratio == 0.5)
    }

    @Test("Écran partagé : écrit puis relu à l'identique")
    func splitRoundTrip() throws {
        let pair = SplitPair(left: UUID(), right: UUID(), ratio: 0.35)
        let decoded = try JSONDecoder().decode(SplitPair.self, from: JSONEncoder().encode(pair))
        #expect(decoded == pair)
    }

    @Test("Session d'une ancienne version (sans écran partagé, favoris ni session séparée) : relue")
    func legacySession() throws {
        let id = UUID().uuidString
        let json = """
        {"spaceIndex": 0, "spaces": [{"id": "\(id)", "name": "Perso", "symbol": "star.fill", "color": 4983798,
          "tabs": [{"id": "\(UUID().uuidString)", "url": "https://example.com", "title": "Exemple", "pinned": true}]}]}
        """
        let snap = try JSONDecoder().decode(SessionSnap.self, from: Data(json.utf8))
        #expect(snap.spaces.count == 1)
        #expect(snap.spaces[0].name == "Perso")
        #expect(snap.spaces[0].tabs.first?.pinned == true)
        #expect(snap.spaces[0].split == nil)
        #expect(snap.spaces[0].essentials == nil)
        #expect(snap.spaces[0].profile == nil)
    }

    @Test("Session complète : écrite puis relue")
    func sessionRoundTrip() throws {
        let tab = TabSnap(id: UUID(), url: URL(string: "https://vela.app"), title: "Vela", pinned: false,
                          state: Data([1, 2, 3]), lastActive: Date(timeIntervalSince1970: 1_000))
        let space = SpaceSnap(id: UUID(), name: "Travail", symbol: "briefcase.fill", color: 0x4C8DF6, tabs: [tab],
                              selected: tab.id, pinnedCollapsed: true, profile: UUID(), essentials: [],
                              split: SplitPair(left: tab.id, right: UUID()))
        let snap = SessionSnap(spaces: [space], spaceIndex: 0, essentials: nil)
        let decoded = try JSONDecoder().decode(SessionSnap.self, from: JSONEncoder().encode(snap))
        #expect(decoded.spaces[0].tabs[0].state == Data([1, 2, 3]))
        #expect(decoded.spaces[0].selected == tab.id)
        #expect(decoded.spaces[0].split == space.split)
        #expect(decoded.spaces[0].pinnedCollapsed == true)
    }
}
