import WebKit

/// Barre d'actions sur le texte sélectionné (façon Apple Intelligence, mais propre à Vela) : quand tu sélectionnes
/// un passage, une petite barre apparaît au-dessus (Expliquer, Résumer, Traduire, Reformuler, Demander…).
///
/// Un script isolé de la page (monde « vela-selection », invisible pour le site) envoie à Vela le texte sélectionné
/// et sa position, seulement quand on relâche la souris (ou ⇧ + flèches). Rien n'est envoyé pendant la frappe dans
/// un champ.
enum SelectionActions {
    static let world = WKContentWorld.world(name: "vela-selection")
    static let handlerName = "velaSelection"
    static let enabledKey = "selectionBar.enabled"

    struct Selection: Equatable, Identifiable {
        let id = UUID()
        let text: String
        /// Position du passage dans la page (points, origine en haut à gauche de la vue).
        var rect: CGRect

        static func == (lhs: Self, rhs: Self) -> Bool { lhs.text == rhs.text && lhs.rect == rhs.rect }
    }

    static var isEnabled: Bool {
        UserDefaults.standard.register(defaults: [enabledKey: true])
        return UserDefaults.standard.bool(forKey: enabledKey)
    }

    static func install(in controller: WKUserContentController) {
        controller.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentEnd,
                                              forMainFrameOnly: true, in: world))
        controller.add(MessageHandler.shared, contentWorld: world, name: handlerName)
    }

    final class MessageHandler: NSObject, WKScriptMessageHandler {
        static let shared = MessageHandler()

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any],
                  let tab = (message.webView as? VelaWebView)?.owner else { return }
            MainActor.assumeIsolated {
                guard SelectionActions.isEnabled, body["type"] as? String == "select",
                      let text = body["text"] as? String,
                      let x = body["x"] as? Double, let y = body["y"] as? Double,
                      let w = body["w"] as? Double, let h = body["h"] as? Double else {
                    tab.updateSelection(nil)
                    return
                }
                let zoom = tab.webView?.pageZoom ?? 1
                let rect = CGRect(x: x * zoom, y: y * zoom, width: w * zoom, height: h * zoom)
                tab.updateSelection(Selection(text: text, rect: rect))
            }
        }
    }

    private static let script = """
    (() => {
      if (window.__velaSelection) return;
      window.__velaSelection = true;
      const send = (message) => { try { window.webkit.messageHandlers.velaSelection.postMessage(message); } catch (e) {} };
      const editable = (node) => {
        const el = node && (node.nodeType === 1 ? node : node.parentElement);
        return !!(el && el.closest('input, textarea, select, [contenteditable=""], [contenteditable="true"]'));
      };
      let shown = false;
      const report = () => {
        const sel = window.getSelection();
        const text = sel ? sel.toString().trim() : '';
        if (!sel || sel.rangeCount === 0 || text.length < 2 || editable(sel.anchorNode)) {
          if (shown) { shown = false; send({ type: 'clear' }); }
          return;
        }
        const r = sel.getRangeAt(0).getBoundingClientRect();
        if (r.width === 0 && r.height === 0) return;
        shown = true;
        send({ type: 'select', text: text.slice(0, 4000), x: r.left, y: r.top, w: r.width, h: r.height });
      };
      document.addEventListener('mouseup', () => setTimeout(report, 10), true);
      document.addEventListener('keyup', (e) => { if (e.shiftKey || e.key === 'Shift') setTimeout(report, 10); }, true);
      document.addEventListener('selectionchange', () => {
        const sel = window.getSelection();
        if (shown && (!sel || sel.isCollapsed)) { shown = false; send({ type: 'clear' }); }
      });
      // La barre suit le passage quand la page défile.
      let pending = false;
      window.addEventListener('scroll', () => {
        if (!shown || pending) return;
        pending = true;
        requestAnimationFrame(() => { pending = false; report(); });
      }, { capture: true, passive: true });
    })();
    """
}
