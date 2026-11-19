import AppKit
import Foundation
import WebKit

/// L'assistant qui agit sur la page, côté WebKit : lecture des éléments interactifs, exécution des actions
/// confirmées, export des tableaux en CSV.
///
/// Sécurité : les champs mot de passe et de carte bancaire ne sont ni lus ni remplis ; le modèle ne voit que les
/// libellés et les valeurs des autres champs ; chaque plan est montré et doit être confirmé avant d'être exécuté.
extension PageAgent {
    // MARK: - Lecture

    /// Éléments interactifs visibles (100 au plus), repérés par un attribut `data-vela-agent` posé sur la page.
    /// `token` marque cette lecture : un plan fait sur une lecture plus ancienne n'agit plus sur la page.
    @MainActor
    static func snapshot(of tab: BrowserTab, token: String) async -> [Element] {
        guard let webView = tab.webView else { return [] }
        let result = try? await webView.callAsyncJavaScript(snapshotScript, arguments: ["token": token],
                                                            contentWorld: .defaultClient)
        guard let json = result as? String, let data = json.data(using: .utf8) else { return [] }
        return (try? JSONDecoder().decode([Element].self, from: data)) ?? []
    }

    private static let snapshotScript = """
        const sensitive = el => {
          const type = (el.type || '').toLowerCase();
          const hint = [el.name, el.id, el.autocomplete, el.getAttribute('aria-label')].join(' ').toLowerCase();
          return type === 'password' || type === 'hidden' || /cc-|card|cvc|cvv|iban|password|mot.de.passe|otp/.test(hint);
        };
        const visible = el => {
          const r = el.getBoundingClientRect();
          const s = getComputedStyle(el);
          return r.width > 0 && r.height > 0 && s.visibility !== 'hidden' && s.display !== 'none';
        };
        const clean = t => (t || '').replace(/\\s+/g, ' ').trim().slice(0, 80);
        // Texte écrit juste avant le champ dans son bloc (« NOM » au-dessus du champ), quand le site ne relie pas
        // son libellé au champ (pas de for=…).
        const near = el => {
          let node = el;
          for (let depth = 0; depth < 3 && node && node !== document.body; depth++, node = node.parentElement) {
            let prev = node.previousElementSibling;
            while (prev) {
              if (!prev.matches('input, textarea, select, button')) {
                const t = clean(prev.innerText);
                if (t && t.length <= 60) return t;
              }
              prev = prev.previousElementSibling;
            }
          }
          return '';
        };
        const labelOf = el => {
          if (el.labels && el.labels[0]) {
            const own = clean([...el.labels[0].childNodes].filter(n => n.nodeType === 3 || !n.matches('input, select, textarea')).map(n => n.textContent).join(' '));
            if (own) return own;
          }
          const aria = el.getAttribute('aria-label') || el.getAttribute('title');
          if (aria) return clean(aria);
          const by = el.getAttribute('aria-labelledby');
          if (by && document.getElementById(by)) return clean(document.getElementById(by).innerText);
          const isField = el.matches('input, textarea, select');
          if (isField) { const t = near(el); if (t) return t; }
          if (el.placeholder) return clean(el.placeholder);
          if (isField) return clean(el.name || el.id);
          return clean(el.innerText || el.value);
        };
        // Liste « maison » (Radix, Headless UI…) : un bouton role=combobox, et souvent un select caché à côté qui
        // porte les options pour les formulaires.
        const hiddenSelect = el => el.parentElement?.querySelector('select[aria-hidden=true], select[tabindex="-1"]')
          || el.nextElementSibling?.matches?.('select') && el.nextElementSibling || null;
        const selector = 'input, textarea, select, button, a[href], [role=button], [role=checkbox], [role=switch], [role=combobox], [contenteditable=true]';
        // Repères d'un précédent passage : retirés, pour que les id restent uniques.
        for (const old of document.querySelectorAll('[data-vela-agent]')) old.removeAttribute('data-vela-agent');
        if (typeof token !== 'undefined') document.documentElement.setAttribute('data-vela-snapshot', token);
        const found = [];
        for (const el of document.querySelectorAll(selector)) {
          if (!visible(el) || el.disabled || sensitive(el) || el.closest('[aria-hidden=true]')) continue;
          const tag = el.tagName.toLowerCase();
          const type = (el.type || '').toLowerCase();
          const combo = el.getAttribute('role') === 'combobox' && tag !== 'input' && tag !== 'select';
          let kind = combo ? 'liste' : tag === 'a' ? 'lien' : tag === 'button' || el.getAttribute('role') === 'button' || ['submit','button','reset'].includes(type) ? 'bouton'
            : tag === 'select' ? 'liste' : ['checkbox','radio'].includes(type) || ['checkbox','switch'].includes(el.getAttribute('role')) ? 'case'
            : 'champ';
          const label = labelOf(el);
          if (!label && kind !== 'champ') continue;
          found.push({ el, tag, type, kind, combo, label });
        }
        // Les grandes applis (Gmail…) ont des centaines de boutons avant le formulaire : on garde d'abord les
        // champs d'une fenêtre ouverte (« Nouveau message »), puis les autres champs, la recherche en dernier,
        // puis boutons et liens.
        const isSearch = f => f.type === 'search' || f.el.getAttribute('role') === 'searchbox' || !!f.el.closest('[role=search], form[role=search]')
          || /recherch|search/i.test(f.label + ' ' + (f.el.name || ''));
        const rank = f => {
          const inDialog = !!f.el.closest('[role=dialog], dialog[open], [aria-modal=true]');
          if (f.kind === 'champ' || f.kind === 'liste' || f.kind === 'case')
            return isSearch(f) ? 3 : inDialog ? 0 : 1;
          if (f.kind === 'bouton') return inDialog ? 2 : 4;
          return 5;
        };
        const picked = found.map((f, i) => ({ f, i, r: rank(f) })).sort((a, b) => a.r - b.r || a.i - b.i)
          .slice(0, 100).sort((a, b) => a.i - b.i).map(x => x.f);
        const out = [];
        let n = 0;
        for (const { el, tag, type, kind, combo, label } of picked) {
          const id = 'v' + (++n);
          el.setAttribute('data-vela-agent', id);
          let value = null, options = null;
          if (kind === 'champ') value = clean(el.value || el.innerText || '');
          if (kind === 'case') value = el.checked ? 'cochée' : 'non cochée';
          if (combo) {
            value = clean(el.innerText);
            const native = hiddenSelect(el);
            if (native) options = [...native.options].map(o => clean(o.text)).filter(t => t).slice(0, 30);
          } else if (kind === 'liste') { value = clean(el.options[el.selectedIndex]?.text); options = [...el.options].slice(0, 30).map(o => clean(o.text)); }
          const required = el.required || el.getAttribute('aria-required') === 'true' || null;
          const hint = el.placeholder ? clean(el.placeholder) : null;
          const sub = el.isContentEditable && kind === 'champ' ? 'texte riche' : type && kind === 'champ' ? type : '';
          out.push({ id, kind: kind + (sub ? ' ' + sub : ''), label: label || '(sans nom)', value: value && value.slice(0, 200), options, required, hint });
        }
        return JSON.stringify(out);
        """

    // MARK: - Exécution

    /// Exécute les actions dans l'ordre, et note pour chacune si elle a pu être faite.
    @MainActor
    static func execute(_ actions: [PageAction], in tab: BrowserTab, token: String?) async -> [PageAction] {
        guard let webView = tab.webView else {
            return actions.map { action in var copy = action; copy.outcome = .notFound; return copy }
        }
        var results: [PageAction] = []
        for action in actions {
            var copy = action
            let raw = try? await webView.callAsyncJavaScript(executeScript, arguments: [
                "id": action.element, "kind": action.kind.rawValue, "value": action.value ?? "", "token": token ?? ""
            ], contentWorld: .defaultClient)
            copy.outcome = PageAction.Outcome(rawValue: raw as? String ?? "") ?? .notFound
            results.append(copy)
            // Laisse la page réagir (menus qui s'ouvrent, champs qui apparaissent).
            try? await Task.sleep(for: .milliseconds(250))
        }
        return results
    }

    private static let executeScript = """
        // Page relue depuis (autre plan, page rechargée) : les repères ne désignent plus les mêmes éléments.
        if (token && document.documentElement.getAttribute('data-vela-snapshot') !== token) return 'notFound';
        const el = document.querySelector('[data-vela-agent="' + id + '"]');
        if (!el) return 'notFound';
        const clean = t => (t || '').replace(/\\s+/g, ' ').trim();
        const hiddenSelect = el => el.parentElement?.querySelector('select[aria-hidden=true], select[tabindex="-1"]')
          || el.nextElementSibling?.matches?.('select') && el.nextElementSibling || null;
        const type = (el.type || '').toLowerCase();
        if (type === 'password') return 'refused';
        el.scrollIntoView({ block: 'center', behavior: 'smooth' });
        el.style.outline = '2px solid rgba(110, 80, 225, .9)';
        el.style.outlineOffset = '2px';
        setTimeout(() => { el.style.outline = ''; el.style.outlineOffset = ''; }, 1500);
        // Valeur posée comme le ferait la saisie (React, Vue… écoutent « input » et le setter natif).
        const setNative = (target, v) => {
          const proto = target instanceof HTMLTextAreaElement ? HTMLTextAreaElement.prototype
            : target instanceof HTMLSelectElement ? HTMLSelectElement.prototype : HTMLInputElement.prototype;
          const setter = Object.getOwnPropertyDescriptor(proto, 'value')?.set;
          setter ? setter.call(target, v) : (target.value = v);
          target.dispatchEvent(new Event('input', { bubbles: true }));
          target.dispatchEvent(new Event('change', { bubbles: true }));
        };
        switch (kind) {
          case 'fill':
            el.focus();
            if (el.isContentEditable) {
              // Texte riche (corps d'un mail) : inséré au début, comme au clavier, sans effacer la signature.
              const range = document.createRange();
              range.selectNodeContents(el);
              range.collapse(true);
              const selection = getSelection();
              selection.removeAllRanges();
              selection.addRange(range);
              const before = el.innerText;
              const parts = value.split('\\n');
              parts.forEach((part, i) => {
                if (i > 0) document.execCommand('insertParagraph') || document.execCommand('insertLineBreak');
                if (part) document.execCommand('insertText', false, part);
              });
              if (el.innerText === before) { el.innerText = value; el.dispatchEvent(new Event('input', { bubbles: true })); }
            } else setNative(el, value);
            return 'done';
          case 'select': {
            const wanted = value.toLowerCase();
            const matches = t => (t || '').trim().toLowerCase() === wanted;
            const contains = t => (t || '').toLowerCase().includes(wanted);
            if (!(el instanceof HTMLSelectElement)) {
              if (el.getAttribute('role') !== 'combobox') return 'notFound';
              const sleep = ms => new Promise(r => setTimeout(r, ms));
              const shown = () => clean(el.innerText).toLowerCase();
              // 1. Le select caché que la bibliothèque écoute (remplissage automatique des formulaires).
              const native = hiddenSelect(el);
              if (native) {
                const option = [...native.options].find(o => matches(o.text)) || [...native.options].find(o => contains(o.text));
                if (option) {
                  setNative(native, option.value);
                  await sleep(150);
                  if (shown().includes(clean(option.text).toLowerCase())) return 'done';
                }
              }
              // 2. Comme à la souris : ouvrir la liste, puis choisir l'option.
              const box = el.getBoundingClientRect();
              const at = { bubbles: true, cancelable: true, button: 0, pointerType: 'mouse', isPrimary: true,
                           clientX: box.left + box.width / 2, clientY: box.top + box.height / 2 };
              el.focus();
              el.dispatchEvent(new PointerEvent('pointerdown', at));
              el.dispatchEvent(new MouseEvent('mousedown', at));
              await sleep(200);
              if (!document.querySelector('[role=option]')) {
                el.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true }));
                await sleep(200);
              }
              if (!document.querySelector('[role=option]')) { el.click(); await sleep(200); }
              const items = [...document.querySelectorAll('[role=option]')];
              const item = items.find(o => matches(o.innerText)) || items.find(o => contains(o.innerText));
              if (!item) { el.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true })); return 'notFound'; }
              const r = item.getBoundingClientRect();
              const on = { ...at, clientX: r.left + r.width / 2, clientY: r.top + r.height / 2 };
              item.dispatchEvent(new PointerEvent('pointermove', on));
              item.dispatchEvent(new PointerEvent('pointerup', on));
              item.dispatchEvent(new MouseEvent('mouseup', on));
              await sleep(150);
              if (item.isConnected) { item.focus(); item.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true })); await sleep(100); }
              if (item.isConnected) item.click();
              return 'done';
            }
            const option = [...el.options].find(o => matches(o.text)) || [...el.options].find(o => contains(o.text));
            if (!option) return 'notFound';
            setNative(el, option.value);
            return 'done';
          }
          case 'check':
          case 'uncheck': {
            const want = kind === 'check';
            const current = el.checked ?? (el.getAttribute('aria-checked') === 'true');
            if (current !== want) el.click();
            return 'done';
          }
          case 'click':
            el.click();
            return 'done';
        }
        return 'notFound';
        """

    // MARK: - Tableaux

    struct Table: Identifiable {
        let id: Int
        let title: String
        let rows: Int
        let columns: Int
    }

    /// Tableaux de la page (balises table et grilles ARIA) qui ont au moins 2 lignes.
    @MainActor
    static func tables(in tab: BrowserTab) async -> [Table] {
        guard let webView = tab.webView,
              let raw = try? await webView.callAsyncJavaScript(tablesScript + "return JSON.stringify(found.map(t => t.info));",
                                                               arguments: [:], contentWorld: .defaultClient) as? String,
              let list = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [[String: Any]] else { return [] }
        return list.enumerated().map { index, item in
            Table(id: index, title: item["title"] as? String ?? "Tableau \(index + 1)",
                  rows: item["rows"] as? Int ?? 0, columns: item["columns"] as? Int ?? 0)
        }
    }

    /// Contenu d'un tableau en CSV (séparateur « ; » pour Excel en français, guillemets si nécessaire).
    @MainActor
    static func csv(table index: Int, in tab: BrowserTab) async -> String? {
        guard let webView = tab.webView,
              let raw = try? await webView.callAsyncJavaScript(
                tablesScript + "return JSON.stringify(found[index] ? found[index].cells : null);",
                arguments: ["index": index], contentWorld: .defaultClient) as? String,
              let rows = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [[String]] else { return nil }
        return csv(rows)
    }

    private static let tablesScript = """
        const clean = t => (t || '').replace(/\\s+/g, ' ').trim();
        const found = [];
        const add = (rows, el) => {
          const cells = rows.map(r => r.map(clean)).filter(r => r.some(c => c));
          if (cells.length < 2) return;
          const caption = el.querySelector('caption')?.innerText || el.getAttribute('aria-label')
            || (el.previousElementSibling && /^H[1-6]$/.test(el.previousElementSibling.tagName) ? el.previousElementSibling.innerText : '')
            || cells[0].slice(0, 3).join(' · ');
          found.push({ cells, info: { title: clean(caption).slice(0, 60), rows: cells.length, columns: Math.max(...cells.map(r => r.length)) } });
        };
        for (const table of document.querySelectorAll('table')) {
          if (table.closest('table') !== table) continue;
          add([...table.rows].map(row => [...row.cells].map(c => c.innerText)), table);
        }
        for (const grid of document.querySelectorAll('[role=grid], [role=table]')) {
          if (grid.tagName === 'TABLE') continue;
          add([...grid.querySelectorAll('[role=row]')].map(row =>
            [...row.querySelectorAll('[role=cell], [role=gridcell], [role=columnheader], [role=rowheader]')].map(c => c.innerText)), grid);
        }
        """
}
