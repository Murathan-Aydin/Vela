import AppKit
import WebKit

/// Localisation demandée par un site (cartes, météo, magasins proches…), comme dans Safari :
/// Vela demande la première fois, puis retient la réponse pour ce site. macOS demande aussi, une seule fois,
/// d'autoriser Vela à utiliser le service de localisation.
/// En navigation privée, la réponse n'est pas retenue.
@MainActor
final class SiteLocation {
    static let shared = SiteLocation()
    private static let key = "siteLocation.decisions"

    /// Origine (« https://www.google.com ») → autorisé ou refusé.
    private(set) var decisions: [String: Bool] = UserDefaults.standard.dictionary(forKey: key) as? [String: Bool] ?? [:]

    func forget(_ origin: String) {
        decisions[origin] = nil
        UserDefaults.standard.set(decisions, forKey: Self.key)
    }

    func request(origin: String, in webView: WKWebView, remember: Bool, decision: @escaping (Bool) -> Void) {
        if remember, let known = decisions[origin] { return decision(known) }
        let alert = NSAlert()
        let host = URL(string: origin)?.host ?? origin
        alert.messageText = "« \(host) » souhaite utiliser ta position"
        alert.informativeText = remember
            ? "Ta réponse est retenue pour ce site. Tu peux la changer dans Réglages > Général."
            : "Navigation privée : la réponse vaut pour cette page seulement."
        alert.addButton(withTitle: "Autoriser")
        alert.addButton(withTitle: "Refuser")
        let finish: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            let allowed = response == .alertFirstButtonReturn
            if remember, let self {
                self.decisions[origin] = allowed
                UserDefaults.standard.set(self.decisions, forKey: Self.key)
            }
            decision(allowed)
        }
        if let window = webView.window {
            alert.beginSheetModal(for: window, completionHandler: finish)
        } else {
            finish(alert.runModal())
        }
    }
}
