import AppKit
import SwiftUI
import WebKit

/// Actions sur la page : contrôles du site, 1Password, recherche dans la page.
extension BrowserStore {
    // MARK: - Contrôles du site (comme Arc)

    /// Capture de la page (visible ou entière) : enregistrée dans Téléchargements et copiée.
    func capture(fullPage: Bool) {
        guard let tab = activeTab, tab.webView != nil else { return }
        show(toast: fullPage ? "Capture de la page entière…" : "Capture…")
        Task {
            do {
                // PNG tiré directement de l'image : avant, un passage par TIFF en faisait deux copies brutes de plus
                // (jusqu'à 1,5 Go pour une longue page).
                let bitmap = fullPage ? try await tab.captureFullPage() : try await tab.captureVisible()
                guard let png = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
                let formatter = DateFormatter()
                formatter.dateFormat = "yyyy-MM-dd 'à' HH.mm.ss"
                let host = tab.url?.host.map { h in h.hasPrefix("www.") ? String(h.dropFirst(4)) : h } ?? "page"
                let name = "Capture \(host) \(formatter.string(from: Date())).png"
                let folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
                let file = folder.appendingPathComponent(name)
                try png.write(to: file, options: .atomic)
                // PNG compressé dans le presse-papiers (un NSImage y mettait un TIFF brut de plusieurs centaines de Mo,
                // gardé en mémoire tant que la capture restait copiée).
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setData(png, forType: .png)
                downloads.add(file)
                show(toast: "Capture enregistrée dans Téléchargements et copiée")
            } catch {
                show(toast: "Capture impossible : \(error.localizedDescription)")
            }
        }
    }

    /// Efface les données (cache ou cookies) du site de l'onglet affiché, dans la session de son espace.
    func clearSiteData(cookies: Bool) {
        guard let tab = activeTab, let site = OnePassword.site(of: tab.url) else { return }
        let dataStore = dataStore(for: tab)
        let types: Set<String> = cookies
            ? [WKWebsiteDataTypeCookies, WKWebsiteDataTypeLocalStorage, WKWebsiteDataTypeSessionStorage,
               WKWebsiteDataTypeIndexedDBDatabases]
            : [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache, WKWebsiteDataTypeFetchCache]
        dataStore.fetchDataRecords(ofTypes: types) { [weak self] records in
            let matching = records.filter { record in
                record.displayName == site || record.displayName.hasSuffix("." + site)
            }
            dataStore.removeData(ofTypes: types, for: matching) {
                tab.reload()
                self?.show(toast: cookies ? "Cookies de \(site) effacés" : "Cache de \(site) effacé")
            }
        }
    }

    // MARK: - 1Password

    /// ⇧⌘L : identifiant déjà choisi sur ce site (page suivante d'une connexion) → remplit tout de suite ;
    /// sinon, ouvre le panneau 1Password.
    func onePasswordShortcut() {
        guard let tab = activeTab else { return }
        guard OnePassword.isEnabled else {
            return show(toast: "1Password est désactivé : Réglages > Général > 1Password")
        }
        if let item = OnePassword.shared.recentItem(tab: tab.id, url: tab.url) {
            Task { await fill(with: item) }
        } else {
            showPasswords = true
        }
    }

    /// Mot-clé du compte 1Password à proposer en premier : le nom de l'espace (« OID » → compte OID).
    var onePasswordPreference: String { space.name.lowercased() }

    /// Remplit la page avec cet identifiant. Renvoie un message d'erreur, ou nil si tout va bien.
    @discardableResult
    func fill(with item: OnePassword.Item) async -> String? {
        guard let tab = activeTab else { return "Aucune page ouverte." }
        do {
            let credentials = try await OnePassword.shared.credentials(for: item)
            let filled = await tab.fillLogin(username: credentials.username, password: credentials.password,
                                             totp: credentials.totp)
            OnePassword.shared.remember(item, tab: tab.id, url: tab.url)
            showPasswords = false
            if filled.isEmpty {
                show(toast: "Aucun champ de connexion trouvé sur la page")
            } else {
                show(toast: "1Password : " + filled.joined(separator: ", ") + " rempli" + (filled.count > 1 ? "s" : "")
                     + (filled.contains("mot de passe") ? "" : " — ⇧⌘L sur la page suivante"))
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func show(toast message: String) {
        toastTask?.cancel()
        toast = message
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }

    // MARK: - Rechercher dans la page

    func showFind() {
        findVisible = true
        findFocusToken += 1
    }

    func hideFind() {
        findVisible = false
        findMatches = nil
        findIndex = nil
        activeTab?.clearFindSelection()
    }

    func findNext(backwards: Bool = false) {
        guard let tab = activeTab, !findQuery.isEmpty else { return }
        if !findVisible { showFind() }
        tab.find(findQuery, backwards: backwards) { _ in }
    }

    /// Pendant la frappe : compte les occurrences et va à la première.
    func findAsYouType() async {
        guard findVisible, let tab = activeTab else { return }
        guard !findQuery.isEmpty else {
            findMatches = nil
            findIndex = nil
            tab.clearFindSelection()
            return
        }
        let query = findQuery
        // Recherche de WebKit : nombre et position arrivent par `setFindResult`.
        var handled = false
        tab.find(query) { found in handled = found }
        if handled { return }
        let count = await tab.countMatches(query)
        guard query == findQuery else { return }
        findMatches = count
        findIndex = nil
        if count > 0 { tab.find(query) { _ in } }
    }

    /// Résultat de la recherche de WebKit pour l'onglet actif.
    func setFindResult(count: Int, index: Int?) {
        guard findVisible, !findQuery.isEmpty else { return }
        findMatches = count
        findIndex = count == 0 ? nil : index
    }

    func togglePinnedCollapsed() {
        spaces[spaceIndex].pinnedCollapsed.toggle()
        save()
    }
}
