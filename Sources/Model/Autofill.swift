import WebKit

/// Suggestions 1Password dans les champs de connexion (comme l'extension 1Password).
///
/// Un petit script, isolé de la page (monde « vela-autofill », invisible pour le site), repère quand on
/// entre dans un champ identifiant, e-mail ou mot de passe. Il envoie à Vela uniquement la position du champ
/// et son type — jamais ce qui est tapé. Vela affiche alors une carte avec les identifiants du site.
enum Autofill {
    static let world = WKContentWorld.world(name: "vela-autofill")
    static let handlerName = "velaAutofill"

    /// Ouvre ou ferme la liste côté page : le script ne capte ↓ ↑ Entrée Échap que si elle est ouverte.
    @MainActor
    static func setMenuOpen(_ open: Bool, in webView: WKWebView?) {
        webView?.evaluateJavaScript("window.__velaMenuOpen = \(open); 0", in: nil, in: world)
    }

    struct Field: Equatable {
        /// Position du champ dans la page (points, origine en haut à gauche de la vue).
        var rect: CGRect
        /// « username », « password » ou « otp »
        var kind: String
    }

    static func install(in controller: WKUserContentController) {
        controller.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentEnd,
                                              forMainFrameOnly: true, in: world))
        controller.add(MessageHandler.shared, contentWorld: world, name: handlerName)
    }

    /// Reçoit les messages du script et les transmet à l'onglet de la page.
    final class MessageHandler: NSObject, WKScriptMessageHandler {
        static let shared = MessageHandler()

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any],
                  let tab = (message.webView as? VelaWebView)?.owner else { return }
            MainActor.assumeIsolated {
                if body["type"] as? String == "focus",
                   let x = body["x"] as? Double, let y = body["y"] as? Double,
                   let w = body["w"] as? Double, let h = body["h"] as? Double {
                    let zoom = tab.webView?.pageZoom ?? 1
                    let rect = CGRect(x: x * zoom, y: y * zoom, width: w * zoom, height: h * zoom)
                    tab.autofillFocus(Field(rect: rect, kind: body["kind"] as? String ?? "username"))
                } else if body["type"] as? String == "key", let key = body["key"] as? String {
                    tab.autofillKey(key)
                } else {
                    tab.autofillFocus(nil)
                }
            }
        }
    }

    private static let script = """
    (() => {
      if (window.__velaAutofill) return;
      window.__velaAutofill = true;
      const kindOf = (el) => {
        if (!(el instanceof HTMLInputElement) || el.disabled || el.readOnly) return null;
        const type = (el.type || 'text').toLowerCase();
        const hint = [el.name, el.id, el.autocomplete, el.placeholder, el.getAttribute('aria-label')].join(' ').toLowerCase();
        if (type === 'password') return 'password';
        if (el.autocomplete === 'one-time-code') return 'otp';
        if (type === 'email') return 'username';
        if (['text', 'tel', ''].includes(type) && /user|login|mail|identifiant|account|courriel|phone|t\\u00e9l\\u00e9phone/.test(hint)) return 'username';
        return null;
      };
      const send = (message) => { try { window.webkit.messageHandlers.velaAutofill.postMessage(message); } catch (e) {} };
      let current = null;
      let navigated = false;
      const report = () => {
        if (!current || !current.isConnected) return;
        const r = current.getBoundingClientRect();
        if (r.width === 0 || r.height === 0) return;
        send({ type: 'focus', kind: current.__velaKind, x: r.left, y: r.top, w: r.width, h: r.height });
      };
      const enter = (el) => {
        const kind = kindOf(el);
        if (!kind) return;
        navigated = false;
        current = el;
        current.__velaKind = kind;
        report();
      };
      document.addEventListener('focusin', (e) => enter(e.target), true);
      // Liste de Vela ouverte : ↓ ↑ Entrée Échap la pilotent (seules ces touches, jamais le texte tapé).
      // Entrée n'est prise que si une ligne a été choisie au clavier : sinon le formulaire s'envoie normalement.
      document.addEventListener('keydown', (e) => {
        if (!window.__velaMenuOpen || e.target !== current) { navigated = false; return; }
        const arrow = e.key === 'ArrowDown' || e.key === 'ArrowUp';
        if (arrow) navigated = true;
        if (arrow || e.key === 'Escape' || (e.key === 'Enter' && navigated)) {
          e.preventDefault();
          e.stopPropagation();
          send({ type: 'key', key: e.key });
          if (e.key !== 'ArrowDown' && e.key !== 'ArrowUp') navigated = false;
        }
      }, true);
      document.addEventListener('focusout', (e) => {
        if (e.target === current) { current = null; send({ type: 'blur' }); }
      }, true);
      window.addEventListener('scroll', report, { passive: true, capture: true });
      window.addEventListener('resize', report);
      if (document.activeElement) enter(document.activeElement);
    })();
    """
}
