import AppKit
import UserNotifications
import WebKit

/// Notifications des sites (Gmail, Google Chat, Slack…) dans le centre de notifications de macOS.
///
/// WebKit donne aux pages l'API `Notification`, mais dans une app il n'y a rien derrière : un script remplace donc
/// `Notification` (et `showNotification` des service workers appelé depuis la page) et passe chaque notification à
/// Vela, qui l'affiche avec UserNotifications. Autorisation demandée site par site, comme Safari ; jamais en
/// navigation privée. Un clic sur la notification ouvre l'onglet et prévient la page (Gmail ouvre le message).
///
/// Limite : comme dans Safari sans « Web Push », le site doit être ouvert dans un onglet. Les onglets autorisés ne
/// sont donc pas mis en veille.
@MainActor
final class WebNotifications: NSObject, WKScriptMessageHandlerWithReply, UNUserNotificationCenterDelegate {
    static let shared = WebNotifications()
    static let handlerName = "velaNotify"
    /// Décisions par site : origine (« https://mail.google.com ») → autorisé ou refusé.
    static let sitesKey = "notifications.sites"

    /// Notification affichée : l'onglet et le cadre qui l'ont créée (pour le clic).
    private struct Shown {
        weak var tab: BrowserTab?
        let frame: WKFrameInfo
        let pageID: String
    }
    private var shown: [String: Shown] = [:]
    private var askedSystem = false

    // MARK: - Décisions

    var decisions: [String: Bool] {
        get { UserDefaults.standard.dictionary(forKey: Self.sitesKey) as? [String: Bool] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: Self.sitesKey) }
    }

    func isAllowed(_ origin: String) -> Bool { decisions[origin] == true }

    /// Onglet d'un site autorisé : il reste éveillé pour pouvoir notifier.
    func keepsAwake(_ tab: BrowserTab) -> Bool {
        guard !tab.isPrivate, let url = tab.url else { return false }
        return isAllowed(Self.origin(of: url))
    }

    func forget(_ origin: String) {
        decisions[origin] = nil
    }

    static func origin(of url: URL) -> String {
        guard let scheme = url.scheme, let host = url.host else { return url.absoluteString }
        return scheme + "://" + host + (url.port.map { port in ":\(port)" } ?? "")
    }

    private static func origin(of frame: WKFrameInfo) -> String {
        let origin = frame.securityOrigin
        let defaultPort = (origin.protocol == "https" && origin.port == 443) || (origin.protocol == "http" && origin.port == 80)
        return origin.protocol + "://" + origin.host + (origin.port == 0 || defaultPort ? "" : ":\(origin.port)")
    }

    // MARK: - Installation

    static func install(in controller: WKUserContentController) {
        let allowed = shared.decisions.filter { $0.value }.map(\.key)
        let denied = shared.decisions.filter { !$0.value }.map(\.key)
        let json = { (list: [String]) in
            (try? String(data: JSONSerialization.data(withJSONObject: list), encoding: .utf8)) ?? "[]"
        }
        let source = script.replacingOccurrences(of: "__ALLOWED__", with: json(allowed))
            .replacingOccurrences(of: "__DENIED__", with: json(denied))
        controller.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentStart,
                                              forMainFrameOnly: false, in: .page))
        controller.addScriptMessageHandler(shared, contentWorld: .page, name: handlerName)
    }

    // MARK: - Messages de la page

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
        guard let body = message.body as? [String: Any], let type = body["type"] as? String,
              let webView = message.webView, let tab = (webView as? VelaWebView)?.owner else {
            return replyHandler(nil, "refusé")
        }
        let origin = Self.origin(of: message.frameInfo)
        switch type {
        case "state":
            // Décision actuelle (la liste du script date de la création de l'onglet).
            if tab.isPrivate { return replyHandler("denied", nil) }
            replyHandler(decisions[origin].map { $0 ? "granted" : "denied" } ?? "default", nil)
        case "request":
            if tab.isPrivate { return replyHandler("denied", nil) }
            if let decision = decisions[origin] { return replyHandler(decision ? "granted" : "denied", nil) }
            ask(origin: origin, in: webView) { [weak self] allowed in
                self?.decisions[origin] = allowed
                if allowed { self?.requestSystemPermission() }
                replyHandler(allowed ? "granted" : "denied", nil)
            }
        case "show":
            guard !tab.isPrivate, isAllowed(origin), let pageID = body["id"] as? String else {
                return replyHandler(nil, "refusé")
            }
            requestSystemPermission()
            show(body, origin: origin, tab: tab, frame: message.frameInfo, pageID: pageID)
            replyHandler(true, nil)
        case "close":
            if let pageID = body["id"] as? String {
                let ids = shown.filter { $0.value.pageID == pageID }.map(\.key)
                UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ids)
                for id in ids { shown[id] = nil }
            }
            replyHandler(true, nil)
        default:
            replyHandler(nil, "inconnu")
        }
    }

    /// « mail.google.com souhaite afficher des notifications », sur la fenêtre de la page.
    private func ask(origin: String, in webView: WKWebView, completion: @escaping (Bool) -> Void) {
        let alert = NSAlert()
        let site = URL(string: origin)?.host ?? origin
        alert.messageText = "« \(site) » souhaite afficher des notifications"
        alert.informativeText = "Elles arrivent dans le centre de notifications de macOS tant que le site est ouvert "
            + "dans un onglet. Tu peux changer d'avis dans Réglages > Général."
        alert.addButton(withTitle: "Autoriser")
        alert.addButton(withTitle: "Refuser")
        guard let window = webView.window else { return completion(alert.runModal() == .alertFirstButtonReturn) }
        alert.beginSheetModal(for: window) { response in
            MainActor.assumeIsolated { completion(response == .alertFirstButtonReturn) }
        }
    }

    /// Autorisé depuis les contrôles du site : macOS demande tout de suite s'il faut montrer les notifications.
    func prepareSystemPermission() { requestSystemPermission() }

    private func requestSystemPermission() {
        guard !askedSystem else { return }
        askedSystem = true
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    private func show(_ body: [String: Any], origin: String, tab: BrowserTab, frame: WKFrameInfo, pageID: String) {
        let content = UNMutableNotificationContent()
        content.title = body["title"] as? String ?? ""
        content.body = body["body"] as? String ?? ""
        content.subtitle = URL(string: origin)?.host ?? ""
        content.sound = (body["silent"] as? Bool ?? false) ? nil : .default
        content.threadIdentifier = origin
        // Même « tag » : la nouvelle notification remplace l'ancienne (comme dans les navigateurs).
        let tag = body["tag"] as? String ?? ""
        let identifier = tag.isEmpty ? UUID().uuidString : origin + "#" + tag
        shown[identifier] = Shown(tab: tab, frame: frame, pageID: pageID)
        tab.noteNotification(title: content.title, body: content.body)
        let iconURL = (body["icon"] as? String).flatMap(URL.init(string:))
        Task {
            if let iconURL, let attachment = await Self.attachment(from: iconURL) { content.attachments = [attachment] }
            let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
            try? await UNUserNotificationCenter.current().add(request)
        }
    }

    /// Image de la notification (avatar de l'expéditeur…) : copiée dans un fichier, comme l'exige macOS.
    private static func attachment(from url: URL) async -> UNNotificationAttachment? {
        guard url.scheme?.hasPrefix("http") == true else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 3)
        request.httpShouldHandleCookies = false
        guard let (data, _) = try? await URLSession.shared.data(for: request), NSImage(data: data) != nil else {
            return nil
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        guard (try? data.write(to: file)) != nil else { return nil }
        return try? UNNotificationAttachment(identifier: file.lastPathComponent, url: file)
    }

    // MARK: - Centre de notifications

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        // Vela au premier plan : la notification s'affiche quand même (c'est souvent un autre onglet).
        completionHandler([.banner, .sound, .list])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let identifier = response.notification.request.identifier
        Task { @MainActor in
            self.open(identifier)
            completionHandler()
        }
    }

    /// Clic : Vela passe devant, l'onglet s'affiche, et la page reçoit l'événement « click » de sa notification.
    private func open(_ identifier: String) {
        NSApp.activate()
        guard let entry = shown[identifier], let tab = entry.tab else { return }
        if let window = tab.webView?.window {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        }
        tab.store?.select(tab)
        tab.webView?.callAsyncJavaScript("window.__velaNotificationClick && window.__velaNotificationClick(id)",
                                         arguments: ["id": entry.pageID], in: entry.frame, in: .page)
    }

    private static let script = """
    (() => {
      if (window.__velaNotifications) return;
      window.__velaNotifications = true;
      const handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.velaNotify;
      if (!handler) return;
      const allowed = new Set(__ALLOWED__), denied = new Set(__DENIED__);
      let permission = allowed.has(location.origin) ? 'granted' : denied.has(location.origin) ? 'denied' : 'default';
      const instances = new Map();
      // Décision à jour (autorisé depuis les contrôles du site après l'ouverture de l'onglet…).
      handler.postMessage({ type: 'state' }).then((state) => { if (state) permission = state; }, () => {});
      class VelaNotification extends EventTarget {
        constructor(title, options = {}) {
          super();
          this.title = String(title);
          this.body = options.body || '';
          this.tag = options.tag || '';
          this.icon = options.icon || '';
          this.data = options.data === undefined ? null : options.data;
          this.silent = !!options.silent;
          this.onclick = null; this.onclose = null; this.onshow = null; this.onerror = null;
          this.__id = Math.random().toString(36).slice(2);
          instances.set(this.__id, this);
          if (permission !== 'granted') { setTimeout(() => this.__fire('error'), 0); return; }
          let icon = '';
          try { icon = this.icon ? new URL(this.icon, location.href).href : ''; } catch (e) {}
          handler.postMessage({ type: 'show', id: this.__id, title: this.title, body: this.body, tag: this.tag,
                                icon, silent: this.silent })
            .then(() => this.__fire('show'), () => this.__fire('error'));
        }
        __fire(type) {
          const event = new Event(type);
          const listener = this['on' + type];
          if (typeof listener === 'function') { try { listener.call(this, event); } catch (e) {} }
          this.dispatchEvent(event);
        }
        close() {
          handler.postMessage({ type: 'close', id: this.__id }).catch(() => {});
          instances.delete(this.__id);
          this.__fire('close');
        }
        static get permission() { return permission; }
        static get maxActions() { return 0; }
        static requestPermission(callback) {
          const result = permission !== 'default' ? Promise.resolve(permission)
            : handler.postMessage({ type: 'request' }).then((answer) => { permission = answer; return answer; },
                                                             () => 'default');
          if (typeof callback === 'function') result.then(callback);
          return result;
        }
      }
      window.Notification = VelaNotification;
      window.__velaNotificationClick = (id) => {
        const notification = instances.get(id);
        if (!notification) return;
        try { window.focus(); } catch (e) {}
        notification.__fire('click');
      };
      // Notifications passées par le service worker depuis la page (Google Chat, Slack…).
      if (window.ServiceWorkerRegistration) {
        ServiceWorkerRegistration.prototype.showNotification = function (title, options) {
          new VelaNotification(title, options || {});
          return Promise.resolve();
        };
        ServiceWorkerRegistration.prototype.getNotifications = () => Promise.resolve([]);
      }
      // navigator.permissions.query({ name: 'notifications' }) : même réponse que Notification.permission.
      if (navigator.permissions && navigator.permissions.query) {
        const query = navigator.permissions.query.bind(navigator.permissions);
        navigator.permissions.query = (descriptor) => descriptor && descriptor.name === 'notifications'
          ? Promise.resolve({ name: 'notifications', state: permission === 'default' ? 'prompt' : permission,
                              onchange: null, addEventListener() {}, removeEventListener() {} })
          : query(descriptor);
      }
    })();
    """
}
