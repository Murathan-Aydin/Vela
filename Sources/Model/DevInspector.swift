import WebKit

/// Relevé technique d'une page pour l'assistant « développeur » : polices, couleurs, variables CSS, balises meta,
/// structure, images, scripts, performances et indices d'outil de création (Framer, Webflow, Lovable…), plus les
/// technologies de `SiteTech`. Le modèle reçoit ce relevé (pas de code source brut : trop long pour un petit
/// modèle) et répond comme un développeur qui inspecte le site.
enum DevInspector {
    /// Relevé lisible, quelques milliers de caractères au plus (`limit`).
    @MainActor
    static func report(for tab: BrowserTab, limit: Int) async -> String? {
        guard let webView = tab.webView else { return nil }
        let raw = try? await webView.callAsyncJavaScript(script, arguments: [:], contentWorld: .defaultClient)
        guard var text = raw as? String else { return nil }
        let technologies = await SiteTech.detect(in: webView)
        if !technologies.isEmpty {
            text += "\n\nTechnologies détectées : "
                + technologies.map { finding in "\(finding.label) (\(finding.category))" }.joined(separator: ", ")
        }
        return String(text.prefix(limit))
    }

    private static let script = #"""
    const hex = (c) => {
      const m = (c || '').match(/rgba?\(([^)]+)\)/);
      if (!m) return c;
      const [r, g, b, a] = m[1].split(',').map((v) => parseFloat(v));
      if (a === 0) return null;
      const h = '#' + [r, g, b].map((v) => Math.round(v).toString(16).padStart(2, '0')).join('');
      return a !== undefined && a < 1 ? h + ' (' + Math.round(a * 100) + '%)' : h;
    };
    // next/font renomme les polices (« __Cherry_Bomb_One_8a44bf ») : on retrouve le vrai nom.
    let nextFont = false;
    const family = (f) => f.replace(/["']/g, '').trim().replace(/^__(.+?)(_Fallback)?_[0-9a-f]{6}$/,
      (m, name, fallback) => { nextFont = true; return name.replace(/_/g, ' ') + (fallback ? ' (secours)' : ''); });
    const families = (list) => [...new Set(list.split(',').map(family))].slice(0, 3).join(', ');
    const lines = [];
    const add = (title, value) => { if (value && String(value).trim()) lines.push(title + ' : ' + value); };
    const meta = (name) => document.querySelector(`meta[name="${name}"], meta[property="${name}"]`)?.content;

    // En-tête
    add('Adresse', location.href);
    add('Titre', document.title);
    add('Langue', document.documentElement.lang);
    add('Description', meta('description'));
    add('Générateur (meta generator)', meta('generator'));
    add('Viewport', meta('viewport'));
    add('Couleur du thème', meta('theme-color'));
    add('Open Graph', ['og:title', 'og:image', 'og:type'].map((k) => meta(k) ? k + '=' + meta(k) : '').filter(Boolean).join(' · '));
    add('Canonical', document.querySelector('link[rel=canonical]')?.href);
    add('Robots', meta('robots'));

    // Typographie : styles calculés des éléments principaux
    const typo = [];
    for (const sel of ['body', 'h1', 'h2', 'h3', 'p', 'a', 'button', 'nav a', 'input']) {
      const el = document.querySelector(sel);
      if (!el) continue;
      const s = getComputedStyle(el);
      typo.push(`${sel} → ${families(s.fontFamily)} ${s.fontSize}/${s.lineHeight} graisse ${s.fontWeight}`
        + (s.letterSpacing !== 'normal' ? ` interlettrage ${s.letterSpacing}` : '') + ` couleur ${hex(s.color)}`);
    }
    if (typo.length) lines.push('Typographie :\n  ' + typo.join('\n  '));
    const loaded = [...new Set([...document.fonts].filter((f) => f.status === 'loaded')
      .map((f) => `${family(f.family)} ${f.weight}${f.style !== 'normal' ? ' ' + f.style : ''}`))];
    add('Polices chargées', loaded.slice(0, 20).join(', '));
    const fontSources = [];
    const rootVars = [];
    for (const sheet of document.styleSheets) {
      let rules;
      try { rules = sheet.cssRules; } catch (e) { continue; }   // feuille d'un autre domaine : illisible
      for (const rule of rules) {
        if (rule instanceof CSSFontFaceRule) {
          const src = (rule.style.getPropertyValue('src').match(/url\(([^)]+)\)/) || [])[1];
          const name = family(rule.style.getPropertyValue('font-family'));
          if (src && fontSources.filter((f) => f.startsWith(name)).length < 2) fontSources.push(name + ' ← ' + src.replace(/["']/g, '').split('?')[0].slice(-80));
        }
        if (rule.selectorText === ':root' && rule.style) {
          for (const prop of rule.style) if (prop.startsWith('--') && rootVars.length < 40) rootVars.push(prop + ': ' + rule.style.getPropertyValue(prop).trim());
        }
      }
    }
    if (nextFont) add('Chargement des polices', 'next/font (Next.js), fichiers woff2 servis par le site');
    add('Fichiers de police', [...new Set(fontSources)].slice(0, 10).join(' | '));
    const fontLinks = [...document.querySelectorAll('link[href*="fonts.googleapis"], link[href*="typekit"], link[href*="fonts.bunny"]')].map((l) => l.href);
    add('Services de polices', fontLinks.slice(0, 4).join(' | '));
    add('Variables CSS (:root)', rootVars.join(' ; '));

    // Couleurs les plus utilisées (texte, fonds, bordures)
    const tally = { texte: {}, fond: {}, bordure: {} };
    const count = (kind, c) => { const h = hex(c); if (h) tally[kind][h] = (tally[kind][h] || 0) + 1; };
    const all = document.querySelectorAll('body *');
    for (let i = 0; i < all.length && i < 2500; i++) {
      const el = all[i];
      const r = el.getBoundingClientRect();
      if (!r.width || !r.height) continue;
      const s = getComputedStyle(el);
      if (el.childNodes.length && [...el.childNodes].some((n) => n.nodeType === 3 && n.textContent.trim())) count('texte', s.color);
      count('fond', s.backgroundColor);
      if (parseFloat(s.borderTopWidth) > 0) count('bordure', s.borderTopColor);
      if (s.backgroundImage.includes('gradient') && lines.length < 200) tally.gradient = (tally.gradient || 0) + 1;
    }
    const top = (kind) => Object.entries(tally[kind]).sort((a, b) => b[1] - a[1]).slice(0, 8).map(([c, n]) => `${c} ×${n}`).join(', ');
    add('Couleurs de texte', top('texte'));
    add('Couleurs de fond', top('fond'));
    add('Couleurs de bordure', top('bordure'));
    add('Éléments avec dégradé', tally.gradient);
    const bodyStyle = getComputedStyle(document.body);
    add('Fond de la page', hex(bodyStyle.backgroundColor) + (bodyStyle.backgroundImage !== 'none' ? ' + ' + bodyStyle.backgroundImage.slice(0, 120) : ''));

    // Structure et contenu
    const headings = [...document.querySelectorAll('h1, h2, h3')].slice(0, 20)
      .map((h) => h.tagName.toLowerCase() + ' ' + h.innerText.replace(/\s+/g, ' ').trim().slice(0, 70));
    add('Titres', headings.join(' | '));
    add('Nombre de h1', document.querySelectorAll('h1').length);
    const imgs = [...document.images];
    const formats = {};
    for (const img of imgs) {
      const src = img.currentSrc || img.src;
      const ext = src.includes('/_next/image') ? 'next/image' : src.startsWith('data:') ? 'data' : src.split('?')[0].split('.').pop().toLowerCase().slice(0, 5);
      formats[ext] = (formats[ext] || 0) + 1;
    }
    add('Images', `${imgs.length} (sans alt : ${imgs.filter((i) => !i.alt).length}, lazy : ${imgs.filter((i) => i.loading === 'lazy').length}) formats ${JSON.stringify(formats)}`);
    add('SVG inline', document.querySelectorAll('svg').length);
    add('Éléments du DOM', document.getElementsByTagName('*').length);
    const scripts = [...document.scripts];
    const hosts = [...new Set(scripts.filter((s) => s.src).map((s) => { try { return new URL(s.src).host; } catch (e) { return ''; } }))];
    add('Scripts', `${scripts.length} (externes depuis : ${hosts.slice(0, 12).join(', ')})`);
    add('Feuilles de style', document.styleSheets.length);
    add('Iframes', [...document.querySelectorAll('iframe')].map((f) => { try { return new URL(f.src).host; } catch (e) { return 'inline'; } }).slice(0, 6).join(', '));
    const classes = [...document.querySelectorAll('[class]')].slice(0, 400).map((e) => e.getAttribute('class')).join(' ');
    const tailwind = (classes.match(/\b(?:flex|grid|px-\d|py-\d|mt-\d|text-(?:sm|lg|xl)|rounded-(?:lg|xl|full)|bg-[a-z]+-\d{2,3})\b/g) || []).length;
    add('Classes utilitaires type Tailwind', tailwind > 20 ? `oui (${tailwind} sur un échantillon)` : 'peu ou pas');
    add('Exemple de classes', classes.split(/\s+/).filter(Boolean).slice(0, 25).join(' '));

    // Indices d'outil de création (sites faits avec un constructeur ou une IA)
    const html = document.documentElement.outerHTML.slice(0, 400000);
    const clues = [
      ['Framer', /data-framer|framerusercontent|framer\.com/],
      ['Webflow', /data-wf-page|webflow\.(?:com|io)/],
      ['Wix', /wixstatic|_wix|wix\.com/],
      ['Squarespace', /squarespace/],
      ['Shopify', /cdn\.shopify|Shopify\./],
      ['WordPress', /wp-content|wp-includes/],
      ['Elementor', /elementor/],
      ['Lovable (IA)', /lovable|gptengineer/],
      ['Bolt (IA)', /bolt\.new|stackblitz/],
      ['v0 / shadcn', /v0\.dev|data-slot=|shadcn/],
      ['Durable (IA)', /durable\.co/],
      ['Hostinger (constructeur IA)', /hostinger|zyrosite/],
      ['10Web (IA)', /10web/],
      ['Next.js', /__NEXT_DATA__|\/_next\//],
      ['Nuxt', /__NUXT__|\/_nuxt\//],
      ['Astro', /astro-island|\/_astro\//],
      ['Vite', /\/assets\/index-[\w-]+\.js/],
    ].filter(([, re]) => re.test(html)).map(([name]) => name);
    add('Indices d\'outil de création', clues.join(', ') || 'aucun indice net');

    // Performances (chargement de cette page)
    const nav = performance.getEntriesByType('navigation')[0];
    if (nav) {
      add('Chargement', `TTFB ${Math.round(nav.responseStart)} ms, DOM prêt ${Math.round(nav.domContentLoadedEventEnd)} ms, chargé ${Math.round(nav.loadEventEnd)} ms, HTML ${Math.round((nav.encodedBodySize || 0) / 1024)} Ko, protocole ${nav.nextHopProtocol}`);
    }
    const resources = performance.getEntriesByType('resource');
    const total = resources.reduce((sum, r) => sum + (r.transferSize || r.encodedBodySize || 0), 0);
    const heavy = [...resources].sort((a, b) => (b.encodedBodySize || 0) - (a.encodedBodySize || 0)).slice(0, 6)
      .map((r) => `${r.name.split('?')[0].split('/').pop().slice(0, 40) || r.name.slice(0, 40)} ${Math.round((r.encodedBodySize || 0) / 1024)} Ko (${r.initiatorType})`);
    add('Ressources', `${resources.length} fichiers, ${Math.round(total / 1024)} Ko transférés ; plus lourdes : ${heavy.join(', ')}`);

    // Début de l'en-tête HTML (sans le contenu des scripts)
    const head = document.head.outerHTML.replace(/<script\b[^>]*>[\s\S]*?<\/script>/gi, (m) => m.slice(0, m.indexOf('>') + 1) + '…</script>')
      .replace(/<style\b[^>]*>[\s\S]*?<\/style>/gi, '<style>…</style>').replace(/\s+/g, ' ');
    lines.push('Extrait du <head> : ' + head.slice(0, 1800));
    return lines.join('\n');
    """#
}
