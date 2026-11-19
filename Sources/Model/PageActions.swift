import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// Actions sur la page entière : image dans l'image, enregistrer, imprimer, traduire, code source.
/// Proposées au clic droit (comme Dia et Chrome), dans la barre des menus et, pour certaines, en raccourci.
@MainActor
extension BrowserTab {
    // MARK: - Image dans l'image

    /// Réglage : en quittant un onglet qui joue une vidéo, elle passe en image dans l'image (comme Arc).
    static let autoPictureInPictureKey = "media.autoPictureInPicture"

    /// Vidéo de la page en image dans l'image, ou retour dans la page si elle y est déjà.
    /// Prend la vidéo qui joue, sinon la plus grande visible. `onlyIfPlaying` : rien si aucune ne joue.
    /// Le script lancé par l'app compte comme un geste de l'utilisateur, que WebKit exige pour l'image dans l'image.
    @discardableResult
    func togglePictureInPicture(onlyIfPlaying: Bool = false) async -> Bool {
        guard let wv = webView else { return false }
        let script = """
        const docs = [document];
        for (const f of document.querySelectorAll('iframe')) {
          try { if (f.contentDocument) docs.push(f.contentDocument); } catch (e) {}
        }
        const videos = docs.flatMap((d) => Array.from(d.querySelectorAll('video')));
        const inPip = (v) => v.webkitPresentationMode === 'picture-in-picture' || docs.some((d) => d.pictureInPictureElement === v);
        const current = videos.find(inPip);
        if (current) {
          if (onlyIfPlaying) return true;
          if (document.exitPictureInPicture && document.pictureInPictureElement) await document.exitPictureInPicture();
          else current.webkitSetPresentationMode('inline');
          return true;
        }
        const area = (v) => { const r = v.getBoundingClientRect(); return r.width * r.height; };
        const playing = videos.filter((v) => !v.paused && !v.ended && v.readyState > 1);
        const candidates = (playing.length || onlyIfPlaying ? playing : videos.filter((v) => area(v) > 0))
          .sort((a, b) => area(b) - area(a));
        const video = candidates[0];
        if (!video) return false;
        video.disablePictureInPicture = false;
        try {
          if (video.requestPictureInPicture) await video.requestPictureInPicture();
          else video.webkitSetPresentationMode('picture-in-picture');
        } catch (e) {
          video.webkitSetPresentationMode('picture-in-picture');
        }
        return true;
        """
        let result = try? await wv.callAsyncJavaScript(script, arguments: ["onlyIfPlaying": onlyIfPlaying],
                                                       contentWorld: .defaultClient)
        return (result as? NSNumber)?.boolValue ?? false
    }

    /// En revenant sur l'onglet, la vidéo reprend sa place dans la page.
    func exitPictureInPicture() {
        webView?.evaluateJavaScript("""
        if (document.pictureInPictureElement && document.exitPictureInPicture) document.exitPictureInPicture();
        for (const v of document.querySelectorAll('video'))
          if (v.webkitPresentationMode === 'picture-in-picture') v.webkitSetPresentationMode('inline');
        """, in: nil, in: .defaultClient)
    }

    // MARK: - Enregistrer, imprimer

    /// Enregistre la page : archive web (page complète, lisible hors ligne dans Safari ou Vela) ou PDF.
    func savePage() {
        guard let wv = webView, let window = wv.window else { return }
        let panel = NSSavePanel()
        let formats: [(String, UTType)] = [("Archive web", .webArchive), ("PDF", .pdf)]
        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        popup.addItems(withTitles: formats.map(\.0))
        let label = NSTextField(labelWithString: "Format :")
        let accessory = NSStackView(views: [label, popup])
        accessory.edgeInsets = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        panel.accessoryView = accessory
        panel.allowedContentTypes = [.webArchive]
        let handler = MenuAction(title: "") { [weak panel, weak popup] in
            guard let panel, let popup else { return }
            panel.allowedContentTypes = [formats[popup.indexOfSelectedItem].1]
        }
        popup.target = handler
        popup.action = handler.item.action
        panel.nameFieldStringValue = Self.fileName(for: displayTitle)
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        panel.beginSheetModal(for: window) { [weak wv] response in
            _ = handler   // garde l'action du menu Format en vie pendant le panneau
            guard response == .OK, let wv, let url = panel.url else { return }
            let finish: (Result<Data, Error>) -> Void = { result in
                if case .success(let data) = result { try? data.write(to: url) }
                else { NSSound.beep() }
            }
            if popup.indexOfSelectedItem == 1 {
                wv.createPDF(configuration: WKPDFConfiguration(), completionHandler: finish)
            } else {
                wv.createWebArchiveData(completionHandler: finish)
            }
        }
    }

    private static func fileName(for title: String) -> String {
        let cleaned = title.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        return String(cleaned.prefix(120)).trimmingCharacters(in: .whitespaces).isEmpty ? "Page" : String(cleaned.prefix(120))
    }

    /// ⌘P : fenêtre d'impression de macOS (et « Enregistrer au format PDF » de cette fenêtre).
    func printPage() {
        guard let wv = webView, let window = wv.window else { return }
        let info = NSPrintInfo.shared.copy() as! NSPrintInfo
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.isHorizontallyCentered = true
        info.isVerticallyCentered = false
        let operation = wv.printOperation(with: info)
        operation.jobTitle = displayTitle
        // Sans cadre, WebKit imprime des pages blanches.
        operation.view?.frame = wv.bounds
        operation.showsPrintPanel = true
        operation.showsProgressPanel = true
        operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
    }

    // MARK: - Traduire, code source

    /// Traduction de la page par Google Traduction, dans la langue du Mac.
    func translatePage() {
        guard let url, url.scheme?.hasPrefix("http") == true else { return }
        var components = URLComponents(string: "https://translate.google.com/translate")!
        components.queryItems = [
            URLQueryItem(name: "sl", value: "auto"),
            URLQueryItem(name: "tl", value: Self.translationLanguage),
            URLQueryItem(name: "u", value: url.absoluteString)
        ]
        if let target = components.url { load(target) }
    }

    static var translationLanguage: String {
        Locale.preferredLanguages.first.map { Locale(identifier: $0).language.languageCode?.identifier ?? "fr" } ?? "fr"
    }

    static var translationLanguageName: String {
        Locale.current.localizedString(forLanguageCode: translationLanguage) ?? "français"
    }

    /// Code source tel que le serveur l'a envoyé (relu avec les cookies de la page), sinon la page actuelle.
    func showSource() {
        guard let wv = webView else { return }
        let script = """
        try {
          const response = await fetch(location.href, { cache: 'force-cache', credentials: 'include' });
          if (response.ok) return await response.text();
        } catch (e) {}
        return '<!DOCTYPE html>\\n' + document.documentElement.outerHTML;
        """
        let title = url?.absoluteString ?? displayTitle
        Task {
            let source = (try? await wv.callAsyncJavaScript(script, arguments: [:], contentWorld: .defaultClient)) as? String
            SourceWindow.show(source ?? "", title: title)
        }
    }

    // MARK: - Partager

    func shareMenuItem() -> NSMenuItem? {
        guard let url else { return nil }
        let picker = NSSharingServicePicker(items: [url])
        let item = picker.standardShareMenuItem
        item.title = "Partager"
        return item
    }
}

/// Fenêtre du code source : texte à chasse fixe, sélectionnable, ⌘F pour chercher.
@MainActor
enum SourceWindow {
    private static var windows: [NSWindow] = []

    static func show(_ source: String, title: String) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable],
                              backing: .buffered, defer: false)
        window.title = "Source : \(title)"
        window.isReleasedWhenClosed = false
        let scroll = NSTextView.scrollableTextView()
        if let text = scroll.documentView as? NSTextView {
            text.isEditable = false
            text.isSelectable = true
            text.usesFindBar = true
            text.isIncrementalSearchingEnabled = true
            text.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            text.textContainerInset = NSSize(width: 8, height: 8)
            text.string = source
        }
        window.contentView = scroll
        window.center()
        window.makeKeyAndOrderFront(nil)
        windows.append(window)
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window,
                                               queue: .main) { _ in
            MainActor.assumeIsolated { windows.removeAll { $0 === window } }
        }
    }
}

// MARK: - Clic droit

extension VelaWebView {
    /// Technologies du site dans une bulle, à l'endroit du clic droit.
    func showSiteTech(at point: NSPoint) {
        guard let owner else { return }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(rootView: SiteTechPanel(tab: owner))
        popover.show(relativeTo: NSRect(x: point.x, y: point.y, width: 1, height: 1), of: self, preferredEdge: .maxY)
    }

    /// Identifiants des entrées de WebKit qui montrent qu'on a cliqué sur une vidéo ou un son.
    private static let mediaItems: Set<String> = [
        "WKMenuItemIdentifierShowHideMediaControls", "WKMenuItemIdentifierToggleFullScreen",
        "WKMenuItemIdentifierCopyMediaLink", "WKMenuItemIdentifierDownloadMedia",
        "WKMenuItemIdentifierOpenMediaInNewWindow", "WKMenuItemIdentifierToggleEnhancedFullScreen"
    ]

    /// Complète le menu de WebKit. Sur le fond de la page (WebKit ne propose que Précédent, Recharger,
    /// Inspecter), on ajoute ce que proposent Dia et Chrome ; sur une vidéo, l'image dans l'image ;
    /// partout, les entrées des extensions (1Password…).
    /// Clic droit > Assistant : les actions de l'IA sur la page (ou sur le passage sélectionné), réponse dans le
    /// panneau ⌘J.
    private func assistantMenu(for owner: BrowserTab, selection: Bool) -> NSMenuItem {
        let root = NSMenuItem(title: "Assistant", action: nil, keyEquivalent: "")
        root.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil)
        let submenu = NSMenu()
        let ask = { [weak owner] (prompt: String) in
            guard let store = owner?.store else { return }
            store.assistant.open()
            store.assistant.quickAction(prompt, store: store)
        }
        if selection {
            // Sur le passage : il est cité dans la question, comme « Demander à l'assistant ».
            for (title, instruction) in [("Expliquer la sélection", "Explique simplement ce passage :"),
                                         ("Résumer la sélection", "Résume ce passage en deux ou trois phrases :"),
                                         ("Traduire la sélection", "Traduis ce passage en français (en anglais s'il est déjà en français) :"),
                                         ("Reformuler la sélection", "Reformule ce passage plus clairement, en corrigeant les fautes :")] {
                submenu.addItem(MenuAction(title: title) { [weak owner] in
                    Task { @MainActor in
                        guard let owner else { return }
                        // Page intégrée (Gmail Chat) : la sélection lue par la barre ✦.
                        var text = await owner.selectedText() ?? ""
                        if text.isEmpty { text = owner.selection?.text ?? "" }
                        guard !text.isEmpty else { return }
                        ask(instruction + "\n\n« \(text.prefix(4_000)) »")
                    }
                }.item)
            }
            submenu.addItem(.separator())
        }
        submenu.addItem(MenuAction(title: "Résumer la page") { ask("Résume cette page en quelques points.") }.item)
        submenu.addItem(MenuAction(title: "Traduire la page") {
            ask("Traduis le contenu principal de cette page en français.")
        }.item)
        submenu.addItem(MenuAction(title: "Points clés et actions à faire") {
            ask("Liste les points clés de cette page, puis ce qu'il y a à faire (dates, demandes, décisions).")
        }.item)
        submenu.addItem(MenuAction(title: "Point sur tous les onglets de l'espace") { ask("/espace") }.item)
        submenu.addItem(MenuAction(title: "Analyse technique du site (polices, couleurs, code…)") { ask("/dev") }.item)
        submenu.addItem(MenuAction(title: "Copier le tableau de la page en CSV") { ask("/tableau") }.item)
        submenu.addItem(.separator())
        submenu.addItem(MenuAction(title: "Poser une question sur la page…") { [weak owner] in
            owner?.store?.assistant.open()
        }.item)
        root.submenu = submenu
        return root
    }

    func addPageItems(to menu: NSMenu, at point: NSPoint) {
        guard let owner else { return }
        let ids = Set(menu.items.compactMap { $0.identifier?.rawValue })
        let inspectIndex = menu.items.firstIndex { $0.identifier?.rawValue == "WKMenuItemIdentifierInspectElement" }

        if !ids.isDisjoint(with: Self.mediaItems) {
            let pip = MenuAction(title: "Image dans l'image") { [weak owner] in
                Task { await owner?.togglePictureInPicture() }
            }
            menu.insertItem(pip.item, at: 0)
            menu.insertItem(.separator(), at: 1)
        }

        // Sous-menu « Assistant » partout (page, cadre intégré comme Gmail Chat, texte sélectionné).
        let selected = ids.contains("WKMenuItemIdentifierCopy") || ids.contains("WKMenuItemIdentifierLookUp")
        if owner.url?.scheme?.hasPrefix("http") == true {
            menu.insertItem(assistantMenu(for: owner, selection: selected), at: 0)
            menu.insertItem(.separator(), at: 1)
        }

        // Texte sélectionné : « Demander à l'assistant » (comme dans la maquette).
        if selected {
            let ask = MenuAction(title: "Demander à l'assistant") { [weak owner] in
                Task { @MainActor in
                    guard let owner, let text = await owner.selectedText(), !text.isEmpty else { return }
                    owner.store?.assistant.ask(about: text)
                }
            }
            menu.insertItem(ask.item, at: 0)
            menu.insertItem(.separator(), at: 1)
        }

        // Fond de la page : ni lien, ni image, ni texte sélectionné.
        let isPageMenu = ids.contains("WKMenuItemIdentifierReload")
        var additions: [NSMenuItem] = []
        if isPageMenu {
            if !ids.contains("WKMenuItemIdentifierGoForward") && owner.canGoForward {
                let forward = MenuAction(title: "Suivant") { [weak owner] in owner?.goForward() }
                if let reload = menu.items.firstIndex(where: { $0.identifier?.rawValue == "WKMenuItemIdentifierReload" }) {
                    menu.insertItem(forward.item, at: reload)
                }
            }
            additions.append(.separator())
            additions.append(MenuAction(title: "Enregistrer sous…") { [weak owner] in owner?.savePage() }.item)
            additions.append(MenuAction(title: "Imprimer…") { [weak owner] in owner?.printPage() }.item)
            if let share = owner.shareMenuItem() { additions.append(share) }
            additions.append(MenuAction(title: "Copier l'adresse") { [weak owner] in
                guard let url = owner?.url else { return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(url.absoluteString, forType: .string)
            }.item)
            if owner.url?.scheme?.hasPrefix("http") == true {
                additions.append(MenuAction(title: "Traduire en \(BrowserTab.translationLanguageName)") { [weak owner] in
                    owner?.translatePage()
                }.item)
            }
            additions.append(MenuAction(title: "Image dans l'image") { [weak owner] in
                Task {
                    if await owner?.togglePictureInPicture() == false { NSSound.beep() }
                }
            }.item)
            additions.append(.separator())
            additions.append(MenuAction(title: "Capturer la page entière") { [weak owner] in
                owner?.store?.capture(fullPage: true)
            }.item)
            additions.append(MenuAction(title: "Capturer la zone visible") { [weak owner] in
                owner?.store?.capture(fullPage: false)
            }.item)
            additions.append(MenuAction(title: "Technologies du site…") { [weak self] in
                self?.showSiteTech(at: point)
            }.item)
        }

        let extensionItems = ExtensionManager.shared.menuItems(for: owner)
        if !extensionItems.isEmpty {
            additions.append(.separator())
            additions.append(contentsOf: extensionItems)
        }

        if isPageMenu {
            additions.append(.separator())
            additions.append(MenuAction(title: "Afficher le code source") { [weak owner] in owner?.showSource() }.item)
        }

        guard !additions.isEmpty else { return }
        // Avant « Inspecter l'élément » (et son séparateur), sinon à la fin.
        var index = menu.items.firstIndex { $0.identifier?.rawValue == "WKMenuItemIdentifierInspectElement" } ?? menu.items.count
        if inspectIndex != nil, index > 0, menu.items[index - 1].isSeparatorItem { index -= 1 }
        for item in additions {
            menu.insertItem(item, at: index)
            index += 1
        }
        // Pas de séparateurs doublés ni en bord de menu.
        var previousWasSeparator = true
        for item in menu.items {
            if item.isSeparatorItem && previousWasSeparator { menu.removeItem(item) }
            else { previousWasSeparator = item.isSeparatorItem }
        }
        if let last = menu.items.last, last.isSeparatorItem { menu.removeItem(last) }
    }
}
