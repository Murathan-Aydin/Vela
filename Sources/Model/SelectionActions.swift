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
    /// Seulement l'icône ✦ au bout de la sélection ; la barre s'ouvre au clic (réglage, activé par défaut).
    static let compactKey = "selectionBar.compact"

    struct Selection: Equatable, Identifiable {
        let id = UUID()
        let text: String
        /// Position du passage dans la page (points, origine en haut à gauche de la vue).
        var rect: CGRect
        /// Fin de la sélection (bord droit de sa dernière ligne) : là où se pose l'icône ✦.
        var end: CGRect
        /// Passage pris dans un champ (message en cours d'écriture) : la réponse peut le remplacer.
        var editable = false
        /// Cadre (page ou page intégrée) où se trouve la sélection, pour y écrire le remplacement.
        var frame: WKFrameInfo?
        /// Sélection dans une page intégrée : repère de la position que la page principale renvoie ensuite.
        var positionID: String?

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.text == rhs.text && lhs.rect == rhs.rect && lhs.end == rhs.end
        }
    }

    static var isEnabled: Bool {
        UserDefaults.standard.register(defaults: [enabledKey: true])
        return UserDefaults.standard.bool(forKey: enabledKey)
    }

    static func install(in controller: WKUserContentController) {
        controller.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentEnd,
                                              forMainFrameOnly: false, in: world))
        controller.add(MessageHandler.shared, contentWorld: world, name: handlerName)
    }

    /// « Remplacer » : la réponse prend la place du passage sélectionné dans le champ, comme si on la tapait
    /// (annulable avec ⌘Z, et vue par Gmail, React…).
    @MainActor
    static func replace(_ selection: Selection, with text: String, in webView: WKWebView) async -> Bool {
        let result = try? await webView.callAsyncJavaScript(
            "return window.__velaReplace ? window.__velaReplace(text) : false;",
            arguments: ["text": text], in: selection.frame, contentWorld: world)
        return result as? Bool ?? false
    }

    final class MessageHandler: NSObject, WKScriptMessageHandler {
        static let shared = MessageHandler()

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any],
                  let tab = (message.webView as? VelaWebView)?.owner else { return }
            MainActor.assumeIsolated {
                // Page intégrée : sa page parente a calculé où se trouve vraiment le passage dans l'onglet.
                if body["type"] as? String == "position", message.frameInfo.isMainFrame {
                    guard let id = body["id"] as? String, tab.selection?.positionID == id,
                          let x = body["x"] as? Double, let y = body["y"] as? Double,
                          let w = body["w"] as? Double, let h = body["h"] as? Double,
                          let ex = body["ex"] as? Double, let ey = body["ey"] as? Double,
                          let eh = body["eh"] as? Double else { return }
                    let zoom = tab.webView?.pageZoom ?? 1
                    tab.placeSelection(rect: CGRect(x: x * zoom, y: y * zoom, width: w * zoom, height: h * zoom),
                                       end: CGRect(x: ex * zoom, y: ey * zoom, width: 1, height: eh * zoom))
                    return
                }
                guard SelectionActions.isEnabled, body["type"] as? String == "select",
                      let text = body["text"] as? String,
                      let x = body["x"] as? Double, let y = body["y"] as? Double,
                      let w = body["w"] as? Double, let h = body["h"] as? Double else {
                    tab.updateSelection(nil)
                    return
                }
                let zoom = tab.webView?.pageZoom ?? 1
                if message.frameInfo.isMainFrame {
                    let rect = CGRect(x: x * zoom, y: y * zoom, width: w * zoom, height: h * zoom)
                    let end = CGRect(x: (body["ex"] as? Double ?? x + w) * zoom, y: (body["ey"] as? Double ?? y) * zoom,
                                     width: 1, height: (body["eh"] as? Double ?? h) * zoom)
                    tab.updateSelection(Selection(text: text, rect: rect, end: end,
                                                  editable: body["editable"] as? Bool ?? false, frame: message.frameInfo))
                } else if let current = tab.selection, current.text == text {
                    // Même passage (page intégrée qui défile) : la position arrive par le message « position ».
                    tab.placeSelection(positionID: body["id"] as? String)
                } else if let webView = message.webView {
                    // Page intégrée (Gmail Chat, éditeurs…) : en attendant sa position exacte (message
                    // « position » de la page principale), on se cale sur la souris.
                    let inWindow = webView.window?.mouseLocationOutsideOfEventStream ?? .zero
                    var point = webView.convert(inWindow, from: nil)
                    if !webView.isFlipped { point.y = webView.bounds.height - point.y }
                    // Décalée en bas à droite du pointeur (comme une info-bulle) : ni le pointeur ni le texte
                    // ne la recouvrent.
                    let line: CGFloat = 26
                    let end = CGRect(x: point.x + 14, y: point.y + 6, width: 1, height: line)
                    tab.updateSelection(Selection(text: text, rect: end, end: end,
                                                  editable: body["editable"] as? Bool ?? false, frame: message.frameInfo,
                                                  positionID: body["id"] as? String))
                }
            }
        }
    }

    private static let script = """
    (() => {
      if (window.__velaSelection) return;
      window.__velaSelection = true;
      const send = (message) => { try { window.webkit.messageHandlers.velaSelection.postMessage(message); } catch (e) {} };
      const isTop = window === window.top;
      // Champs mot de passe : jamais. Les autres champs (message à reformuler) : oui, à la souris ou ⇧ + flèches.
      const secret = (node) => {
        const el = node && (node.nodeType === 1 ? node : node.parentElement);
        return !!(el && el.closest('input[type=password]'));
      };
      const fieldText = () => {
        const el = document.activeElement;
        if (!el || !(el instanceof HTMLInputElement || el instanceof HTMLTextAreaElement) || el.type === 'password') return '';
        try { return el.value.slice(el.selectionStart, el.selectionEnd); } catch (e) { return ''; }
      };
      let shown = false;
      const report = () => {
        const sel = window.getSelection();
        const inField = fieldText().trim();
        const text = inField || (sel ? sel.toString().trim() : '');
        if (!sel || text.length < 2 || secret(sel.anchorNode) || (!inField && sel.rangeCount === 0)) {
          if (shown) { shown = false; send({ type: 'clear' }); }
          return;
        }
        // Dans un input/textarea, la sélection n'a pas de rectangle : on prend celui du champ.
        const box = inField ? document.activeElement.getBoundingClientRect() : null;
        const r = box || sel.getRangeAt(0).getBoundingClientRect();
        if (r.width === 0 && r.height === 0) return;
        const lines = box ? [] : sel.getRangeAt(0).getClientRects();
        const last = lines.length ? lines[lines.length - 1] : r;
        shown = true;
        // Gardé pour « Remplacer » : le champ et l'endroit exact du passage.
        const root = !inField && sel.anchorNode && (sel.anchorNode.nodeType === 1 ? sel.anchorNode : sel.anchorNode.parentElement);
        const host = root && root.closest('[contenteditable=""], [contenteditable="true"], [contenteditable="plaintext-only"]');
        if (inField) {
          const el = document.activeElement;
          window.__velaTarget = { field: el, start: el.selectionStart, end: el.selectionEnd };
        } else if (host) {
          window.__velaTarget = { host, range: sel.getRangeAt(0).cloneRange() };
        } else {
          window.__velaTarget = null;
        }
        const place = { x: r.left, y: r.top, w: r.width, h: r.height,
                        ex: box ? r.right - 8 : last.right, ey: last.top, eh: box ? Math.min(r.height, 24) : last.height };
        const id = isTop ? null : Math.random().toString(36).slice(2);
        send({ type: 'select', editable: !!window.__velaTarget, id, text: text.slice(0, 4000), ...place });
        // Page intégrée : la position (jamais le texte) remonte aux pages parentes, qui ajoutent la place du cadre.
        if (!isTop) { try { window.parent.postMessage({ __velaSelection: id, ...place }, '*'); } catch (e) {} }
      };
      document.addEventListener('mouseup', () => setTimeout(report, 10), true);
      document.addEventListener('keyup', (e) => { if (e.shiftKey || e.key === 'Shift') setTimeout(report, 10); }, true);
      document.addEventListener('selectionchange', () => {
        const sel = window.getSelection();
        if (shown && (!sel || sel.isCollapsed) && !fieldText().trim()) { shown = false; send({ type: 'clear' }); }
      });
      window.__velaReplace = (text) => {
        const target = window.__velaTarget;
        if (!target) return false;
        if (target.field) {
          const el = target.field;
          el.focus();
          el.setSelectionRange(target.start, target.end);
          if (!document.execCommand('insertText', false, text)) {
            el.setRangeText(text, target.start, target.end, 'end');
            el.dispatchEvent(new Event('input', { bubbles: true }));
          }
        } else {
          target.host.focus();
          const sel = window.getSelection();
          sel.removeAllRanges();
          sel.addRange(target.range);
          if (!document.execCommand('insertText', false, text)) {
            target.range.deleteContents();
            target.range.insertNode(document.createTextNode(text));
            target.host.dispatchEvent(new Event('input', { bubbles: true }));
          }
        }
        window.__velaTarget = null;
        return true;
      };
      // La barre suit le passage quand la page défile.
      let pending = false;
      window.addEventListener('message', (event) => {
        const data = event.data;
        if (!data || typeof data.__velaSelection !== 'string') return;
        const frame = [...document.querySelectorAll('iframe, frame')].find(f => f.contentWindow === event.source);
        if (!frame) return;
        const f = frame.getBoundingClientRect();
        const dx = f.left + frame.clientLeft, dy = f.top + frame.clientTop;
        const moved = { __velaSelection: data.__velaSelection, x: data.x + dx, y: data.y + dy, w: data.w, h: data.h,
                        ex: data.ex + dx, ey: data.ey + dy, eh: data.eh };
        if (isTop) {
          const { __velaSelection, ...place } = moved;
          send({ type: 'position', id: __velaSelection, ...place });
        } else {
          try { window.parent.postMessage(moved, '*'); } catch (e) {}
        }
      });
      window.addEventListener('scroll', () => {
        if (!shown || pending) return;
        pending = true;
        requestAnimationFrame(() => { pending = false; report(); });
      }, { capture: true, passive: true });
    })();
    """
}

/// Action ajoutée par l'utilisateur dans la barre de sélection (Réglages > Assistant), par exemple
/// « Tâche Vikunja » : « Transforme ce passage en tâche : un titre court, une description, une échéance si
/// elle est mentionnée ».
struct CustomSelectionAction: Codable, Identifiable, Hashable {
    var id = UUID()
    var title: String
    var prompt: String

    static let key = "selectionBar.customActions"

    static func decode(_ data: Data) -> [CustomSelectionAction] {
        (try? JSONDecoder().decode([CustomSelectionAction].self, from: data)) ?? []
    }

    static func encode(_ actions: [CustomSelectionAction]) -> Data {
        (try? JSONEncoder().encode(actions)) ?? Data()
    }
}
