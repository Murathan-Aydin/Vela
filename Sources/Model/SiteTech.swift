import WebKit

/// Technologies d'un site (frameworks, CMS, statistiques, serveur…), à la façon de Wappalyzer, en plus léger :
/// rien ne tourne tant qu'on ne le demande pas (contrôles du site > Technologies du site),
/// pas d'extension ni de base de 100 Mo : une centaine de signatures dans un script lancé une fois sur la page.
enum SiteTech {
    struct Finding: Identifiable, Hashable {
        var id: String { name }
        let name: String
        let category: String
        let version: String

        var label: String { version.isEmpty ? name : "\(name) \(version)" }
    }

    /// Ordre d'affichage des catégories.
    static let categories = ["Framework", "Bibliothèque", "Interface", "CMS", "E-commerce", "Langage", "Serveur",
                             "Hébergement", "Statistiques", "Marketing", "Support client", "Paiement", "Sécurité",
                             "Consentement", "Suivi d'erreurs"]

    @MainActor
    static func detect(in webView: WKWebView) async -> [Finding] {
        // Monde de la page : il faut voir ses variables globales (React, jQuery, gtag…).
        guard let raw = try? await webView.callAsyncJavaScript(script, arguments: [:], contentWorld: .page),
              let list = raw as? [[String: Any]] else { return [] }
        let findings = list.compactMap { item -> Finding? in
            guard let name = item["name"] as? String, let category = item["cat"] as? String else { return nil }
            return Finding(name: name, category: category, version: (item["version"] as? String) ?? "")
        }
        return findings.sorted { a, b in
            let ia = categories.firstIndex(of: a.category) ?? 99, ib = categories.firstIndex(of: b.category) ?? 99
            return ia != ib ? ia < ib : a.name < b.name
        }
    }

    /// Signatures : variables globales, balises, adresses des scripts, cookies et en-têtes de la réponse.
    private static let script = #"""
    const out = [];
    const add = (name, cat, version) => {
      if (!version) return;
      if (out.some((o) => o.name === name)) return;
      // Seul un vrai numéro de version est affiché (pas un identifiant de requête lu dans un en-tête).
      const v = typeof version === 'string' || typeof version === 'number' ? String(version) : '';
      out.push({ name, cat, version: /^v?\d+(\.\d+)*([-.+][\w.]+)?$/.test(v) && v.length < 24 ? v : '' });
    };
    const w = window, d = document;
    const q = (s) => { try { return d.querySelector(s); } catch (e) { return null; } };
    const srcs = Array.from(d.scripts).map((s) => s.src).filter(Boolean)
      .concat(Array.from(d.querySelectorAll('link[href]')).map((l) => l.href)).join('\n');
    const has = (re) => re.test(srcs);
    const html = d.documentElement.outerHTML.slice(0, 400000);
    const gen = (q('meta[name="generator" i]') || {}).content || '';
    const genIs = (re) => { const m = gen.match(re); return m ? (m[1] || true) : false; };
    const cookies = d.cookie;
    const cookie = (re) => re.test(cookies);
    const g = (path) => { try { return path.split('.').reduce((o, k) => o == null ? undefined : o[k], w); } catch (e) { return undefined; } };
    const elements = Array.from(d.querySelectorAll('body *')).slice(0, 400);
    const keyStarts = (prefix) => elements.some((el) => Object.keys(el).some((k) => k.startsWith(prefix)));

    // En-têtes de la réponse (requête HEAD sur la page, même origine)
    const h = {};
    try {
      const r = await fetch(location.href, { method: 'HEAD', credentials: 'include', cache: 'no-store' });
      r.headers.forEach((v, k) => { h[k] = v; });
    } catch (e) {}
    const server = h['server'] || '', powered = h['x-powered-by'] || '';
    const ver = (s, re) => { const m = s.match(re); return m ? (m[1] || true) : false; };

    // Frameworks
    add('Next.js', 'Framework', g('next.version') || (w.__NEXT_DATA__ || has(/\/_next\//) || /next\.js/i.test(powered)) && true);
    add('Nuxt', 'Framework', w.__NUXT__ || w.$nuxt || has(/\/_nuxt\//));
    add('Remix', 'Framework', w.__remixContext);
    add('Gatsby', 'Framework', w.___gatsby || q('#___gatsby'));
    add('SvelteKit', 'Framework', Object.keys(w).some((k) => k.startsWith('__sveltekit')) || has(/\/_app\/immutable\//));
    add('Astro', 'Framework', q('astro-island') || genIs(/Astro v?([\d.]+)?/i));
    add('Qwik', 'Framework', q('[q\\:container]'));
    add('React', 'Bibliothèque', g('React.version') || ((q('[data-reactroot]') || keyStarts('__react') || keyStarts('_reactRoot')) && true));
    add('Vue.js', 'Bibliothèque', g('Vue.version') || ((q('[data-v-app]') || keyStarts('__vue')) && true));
    add('Angular', 'Framework', (q('[ng-version]') || {}).getAttribute?.('ng-version'));
    add('AngularJS', 'Framework', g('angular.version.full'));
    add('Svelte', 'Bibliothèque', elements.some((el) => /\bsvelte-[a-z0-9]+\b/.test(el.className)));
    add('SolidJS', 'Bibliothèque', w._$HY);
    add('Ember.js', 'Framework', g('Ember.VERSION'));
    add('Alpine.js', 'Bibliothèque', g('Alpine.version') || q('[x-data]'));
    add('htmx', 'Bibliothèque', g('htmx.version'));
    add('Hotwire Turbo', 'Bibliothèque', w.Turbo);
    add('Stimulus', 'Bibliothèque', w.Stimulus || q('[data-controller]') && has(/stimulus/i));
    add('Livewire', 'Framework', w.Livewire);
    add('Inertia.js', 'Bibliothèque', q('#app[data-page]'));
    add('jQuery', 'Bibliothèque', g('jQuery.fn.jquery'));
    add('Lodash', 'Bibliothèque', g('_.VERSION') && g('_.chunk') && g('_.VERSION'));
    add('Moment.js', 'Bibliothèque', g('moment.version'));
    add('Three.js', 'Bibliothèque', g('THREE.REVISION'));
    add('D3', 'Bibliothèque', g('d3.version'));
    add('GSAP', 'Bibliothèque', g('gsap.version'));
    add('Vite', 'Framework', q('script[type="module"][src*="/@vite/"]') || has(/\/@vite\/client/));
    add('webpack', 'Framework', Object.keys(w).some((k) => k.startsWith('webpackChunk')) || w.webpackJsonp);

    // Interface
    add('Bootstrap', 'Interface', g('bootstrap.Tooltip.VERSION') || has(/bootstrap(\.min)?\.(css|js)/i));
    let tailwind = false;
    try {
      for (const sheet of Array.from(d.styleSheets).slice(0, 20)) {
        let rules; try { rules = sheet.cssRules; } catch (e) { continue; }
        const text = Array.from(rules).slice(0, 300).map((r) => r.cssText).join('');
        if (text.includes('--tw-')) { tailwind = (text.match(/tailwindcss v([\d.]+)/) || [])[1] || true; break; }
      }
    } catch (e) {}
    add('Tailwind CSS', 'Interface', tailwind || html.includes('--tw-'));
    add('MUI', 'Interface', elements.some((el) => /\bMui[A-Z]/.test(el.className)));
    add('Chakra UI', 'Interface', elements.some((el) => /\bchakra-/.test(el.className)));
    add('Font Awesome', 'Interface', has(/font-?awesome|kit\.fontawesome/i) || q('.fa, .fas, .fa-solid'));
    add('Google Fonts', 'Interface', has(/fonts\.(googleapis|gstatic)\.com/));
    add('Adobe Fonts', 'Interface', has(/use\.typekit\.net/));

    // CMS et plateformes
    add('WordPress', 'CMS', genIs(/WordPress ?([\d.]+)?/i) || /\/wp-(content|includes)\//.test(html));
    add('Drupal', 'CMS', genIs(/Drupal ?([\d.]+)?/i) || w.Drupal);
    add('Joomla', 'CMS', genIs(/Joomla/i));
    add('Ghost', 'CMS', genIs(/Ghost ?([\d.]+)?/i));
    add('Hugo', 'CMS', genIs(/Hugo ?([\d.]+)?/i));
    add('Jekyll', 'CMS', genIs(/Jekyll v?([\d.]+)?/i));
    add('Docusaurus', 'CMS', genIs(/Docusaurus v?([\d.]+)?/i));
    add('Wix', 'CMS', genIs(/Wix/i) || w.wixBiSession);
    add('Squarespace', 'CMS', g('Static.SQUARESPACE_CONTEXT'));
    add('Webflow', 'CMS', d.documentElement.getAttribute('data-wf-site'));
    add('Framer', 'CMS', genIs(/Framer/i) || has(/framerusercontent\.com/));
    add('Odoo', 'CMS', w.odoo || genIs(/Odoo/i));
    add('Grafana', 'CMS', g('grafanaBootData.settings.buildInfo.version') || w.grafanaBootData && true);
    add('phpMyAdmin', 'CMS', /phpMyAdmin/.test(d.title) || w.CommonParams && true);
    add('Nextcloud', 'CMS', w.OC && w.OCA && true);
    add('GitLab', 'CMS', w.gon && w.gon.gitlab_url && true);
    add('Discourse', 'CMS', w.Discourse);
    add('n8n', 'CMS', /n8n/i.test(d.title) && q('#app') && true);
    add('Shopify', 'E-commerce', w.Shopify);
    add('WooCommerce', 'E-commerce', has(/\/plugins\/woocommerce\//) || q('body.woocommerce, body.woocommerce-page'));
    add('PrestaShop', 'E-commerce', w.prestashop);
    add('Magento', 'E-commerce', w.Mage || /Magento_/.test(html));

    // Langages (cookies visibles et en-têtes)
    add('PHP', 'Langage', ver(powered, /PHP\/?([\d.]+)?/i) || cookie(/PHPSESSID/));
    add('ASP.NET', 'Langage', ver(powered, /ASP\.NET/i) || h['x-aspnet-version'] || cookie(/ASP\.NET_SessionId/));
    add('Java', 'Langage', cookie(/JSESSIONID/));
    add('Laravel', 'Framework', cookie(/laravel_session|XSRF-TOKEN/) && cookie(/laravel_session/));
    add('Django', 'Framework', cookie(/csrftoken/) && q('input[name="csrfmiddlewaretoken"]') && true);
    add('Ruby on Rails', 'Framework', q('meta[name="csrf-param"][content="authenticity_token"]'));
    add('Express', 'Framework', /Express/i.test(powered));

    // Serveur et hébergement
    add('Nginx', 'Serveur', ver(server, /nginx\/?([\d.]+)?/i));
    add('Apache', 'Serveur', ver(server, /Apache\/?([\d.]+)?/i));
    add('LiteSpeed', 'Serveur', ver(server, /LiteSpeed/i));
    add('Caddy', 'Serveur', ver(server, /Caddy/i));
    add('OpenResty', 'Serveur', ver(server, /openresty\/?([\d.]+)?/i));
    add('IIS', 'Serveur', ver(server, /Microsoft-IIS\/?([\d.]+)?/i));
    add('Kestrel', 'Serveur', ver(server, /Kestrel/i));
    add('Cloudflare', 'Hébergement', h['cf-ray'] || /cloudflare/i.test(server));
    add('Vercel', 'Hébergement', h['x-vercel-id'] || /Vercel/i.test(server));
    add('Netlify', 'Hébergement', h['x-nf-request-id'] || /Netlify/i.test(server));
    add('Amazon CloudFront', 'Hébergement', h['x-amz-cf-id']);
    add('Amazon S3', 'Hébergement', /AmazonS3/i.test(server));
    add('Fastly', 'Hébergement', /fastly/i.test(h['x-served-by'] || '') || h['fastly-restarts']);
    add('GitHub Pages', 'Hébergement', h['x-github-request-id'] && /GitHub/i.test(server) && !/(^|\.)github\.com$/.test(location.hostname));
    add('Fly.io', 'Hébergement', h['fly-request-id']);
    add('Render', 'Hébergement', h['x-render-origin-server'] || h['rndr-id']);
    add('Google Cloud', 'Hébergement', /Google Frontend|gws|ESF/i.test(server));
    add('Azure', 'Hébergement', h['x-azure-ref'] || h['x-msedge-ref']);
    add('Varnish', 'Hébergement', h['x-varnish']);

    // Statistiques et marketing
    add('Google Analytics', 'Statistiques', w.gtag || w.ga || has(/google-analytics\.com|googletagmanager\.com\/gtag/));
    add('Google Tag Manager', 'Statistiques', w.google_tag_manager || has(/googletagmanager\.com\/gtm\.js/));
    add('Matomo', 'Statistiques', w.Matomo || w.Piwik || (w._paq && true));
    add('Plausible', 'Statistiques', w.plausible || has(/plausible\.io/));
    add('Umami', 'Statistiques', w.umami || has(/umami/));
    add('Fathom', 'Statistiques', w.fathom);
    add('Microsoft Clarity', 'Statistiques', w.clarity);
    add('Hotjar', 'Statistiques', w.hj);
    add('PostHog', 'Statistiques', w.posthog);
    add('Mixpanel', 'Statistiques', w.mixpanel);
    add('Amplitude', 'Statistiques', w.amplitude);
    add('Segment', 'Statistiques', g('analytics.VERSION'));
    add('Vercel Analytics', 'Statistiques', w.va || has(/_vercel\/insights/));
    add('Meta Pixel', 'Marketing', w.fbq);
    add('LinkedIn Insight', 'Marketing', w._linkedin_partner_id);
    add('TikTok Pixel', 'Marketing', w.ttq);
    add('HubSpot', 'Marketing', w._hsq || has(/js\.hs-scripts\.com/));
    add('Google Ads', 'Marketing', has(/googleadservices\.com|googlesyndication\.com/));

    // Support, paiement, sécurité, consentement, erreurs
    add('Intercom', 'Support client', w.Intercom);
    add('Crisp', 'Support client', w.$crisp);
    add('Zendesk', 'Support client', w.zE);
    add('Tawk.to', 'Support client', w.Tawk_API);
    add('Stripe', 'Paiement', w.Stripe || has(/js\.stripe\.com/));
    add('PayPal', 'Paiement', w.paypal || has(/paypal\.com\/sdk/));
    add('reCAPTCHA', 'Sécurité', w.grecaptcha);
    add('hCaptcha', 'Sécurité', w.hcaptcha);
    add('Cloudflare Turnstile', 'Sécurité', w.turnstile);
    add('HSTS', 'Sécurité', h['strict-transport-security'] && true);
    add('Cookiebot', 'Consentement', w.Cookiebot);
    add('OneTrust', 'Consentement', w.OneTrust);
    add('Axeptio', 'Consentement', w.axeptioSettings || w._axcb);
    add('Didomi', 'Consentement', w.Didomi);
    add('tarteaucitron', 'Consentement', w.tarteaucitron);
    add('Sentry', 'Suivi d\'erreurs', g('Sentry.SDK_VERSION') || (w.__SENTRY__ || w.Sentry) && true);
    add('Datadog RUM', 'Suivi d\'erreurs', w.DD_RUM);
    add('Bugsnag', 'Suivi d\'erreurs', w.Bugsnag);
    return out;
    """#
}
