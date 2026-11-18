import SwiftUI

/// Bouton clé de la barre d'adresse : identifiants 1Password du site (⇧⌘L).
struct PasswordsButton: View {
    @EnvironmentObject private var store: BrowserStore

    var body: some View {
        Button {
            store.showPasswords.toggle()
        } label: {
            Image(systemName: "key.fill")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("1Password (⇧⌘L)")
        .popover(isPresented: $store.showPasswords, arrowEdge: .bottom) {
            PasswordsPanel()
                .environmentObject(store)
                .opaquePopoverBackground()
        }
    }
}

/// Panneau 1Password, dans l'esprit de l'extension : identifiants du site, puis tous les autres ;
/// fiche d'un identifiant avec copie et affichage du mot de passe.
struct PasswordsPanel: View {
    @EnvironmentObject private var store: BrowserStore
    @State private var all: [OnePassword.Item] = []
    @State private var query = ""
    @State private var loading = true
    @State private var error: String?
    @State private var filling: String?
    @State private var detail: OnePassword.Item?
    @FocusState private var searchFocused: Bool

    private var site: String { OnePassword.site(of: store.activeTab?.url) ?? "" }
    private var forSite: [OnePassword.Item] {
        OnePassword.matching(all, url: store.activeTab?.url, preferring: store.onePasswordPreference)
    }

    /// Sans recherche : ceux du site, puis tous les autres (par titre). Avec recherche : tout le coffre.
    private var sections: [(title: String, items: [OnePassword.Item])] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        if !q.isEmpty {
            let found = all.filter { item in
                item.title.lowercased().contains(q) || item.username.lowercased().contains(q)
                    || item.urls.contains { url in url.lowercased().contains(q) }
            }
            return [("\(found.count) résultat\(found.count > 1 ? "s" : "")",
                     OnePassword.sorted(found, preferring: store.onePasswordPreference))]
        }
        let siteItems = forSite
        let others = all.filter { item in !siteItems.contains(item) }
            .sorted { a, b in a.title.localizedCaseInsensitiveCompare(b.title) == .orderedAscending }
        var result: [(String, [OnePassword.Item])] = []
        if !siteItems.isEmpty { result.append(("Pour \(site)", siteItems)) }
        if !others.isEmpty { result.append((siteItems.isEmpty ? "Aucun identifiant pour \(site) — tous les identifiants" : "Autres identifiants", others)) }
        return result
    }

    var body: some View {
        Group {
            if let detail {
                PasswordDetail(item: detail, back: { self.detail = nil })
                    .environmentObject(store)
            } else {
                list
            }
        }
        .frame(width: 380)
        .task {
            searchFocused = true
            await load(refresh: false)
            // Puis une version fraîche (un élément vient peut-être d'être modifié dans 1Password).
            await load(refresh: true)
        }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "key.fill").foregroundStyle(Color.accentColor)
                Text("1Password").font(.headline)
                Spacer()
                if loading { ProgressView().controlSize(.small) }
                Button {
                    Task { await load(refresh: true) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .help("Actualiser")
            }

            TextField("Rechercher dans 1Password", text: $query)
                .textFieldStyle(.roundedBorder)
                .focused($searchFocused)
                .onSubmit {
                    if let first = sections.first?.items.first { fill(first) }
                }

            if let error {
                Text(error)
                    .font(.system(size: 12))
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(sections, id: \.title) { section in
                        Text(section.title)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.top, 6)
                            .padding(.leading, 4)
                        ForEach(section.items) { item in
                            row(item)
                        }
                    }
                }
            }
            .frame(height: 340)

            HStack {
                Text(summary)
                Spacer()
                Text("⇧⌘L : remplir à nouveau")
            }
            .font(.caption2)
            .foregroundStyle(.tertiary)
        }
        .padding(14)
    }

    private var summary: String {
        let accounts = Dictionary(grouping: all, by: { item in item.account.url }).count
        return "\(all.count) identifiants · \(accounts) compte\(accounts > 1 ? "s" : "")"
    }

    private func row(_ item: OnePassword.Item) -> some View {
        HStack(spacing: 10) {
            Button {
                detail = item
            } label: {
                HStack(spacing: 10) {
                    Favicon(url: item.urls.first.flatMap(URL.init(string:)), size: 18)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.title).lineLimit(1)
                        HStack(spacing: 5) {
                            Text(item.username.isEmpty ? item.vault : item.username)
                                .lineLimit(1)
                            AccountBadge(account: item.account)
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Afficher l'identifiant, le mot de passe…")

            Button {
                fill(item)
            } label: {
                Group {
                    if filling == item.id {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("Remplir").font(.system(size: 11, weight: .medium))
                    }
                }
                .frame(width: 58, height: 24)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.accentColor.opacity(0.18)))
            }
            .buttonStyle(.plain)
            .disabled(filling != nil)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.05)))
    }

    private func load(refresh: Bool) async {
        loading = true
        do {
            all = try await OnePassword.shared.allItems(refresh: refresh)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
        loading = false
    }

    private func fill(_ item: OnePassword.Item) {
        filling = item.id
        Task {
            if let message = await store.fill(with: item) { error = message }
            filling = nil
        }
    }
}

/// Fiche d'un identifiant : nom d'utilisateur, mot de passe (masqué), code 2FA, site.
private struct PasswordDetail: View {
    @EnvironmentObject private var store: BrowserStore
    let item: OnePassword.Item
    let back: () -> Void

    @State private var credentials: OnePassword.Credentials?
    @State private var loading = false
    @State private var error: String?
    @State private var reveal = false
    @State private var copied: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Button(action: back) {
                    Image(systemName: "chevron.left")
                }
                .buttonStyle(.borderless)
                Favicon(url: item.urls.first.flatMap(URL.init(string:)), size: 22)
                VStack(alignment: .leading, spacing: 0) {
                    Text(item.title).font(.headline).lineLimit(1)
                    Text("\(item.vault) · \(item.account.url)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
            }

            VStack(spacing: 0) {
                field("nom d'utilisateur", value: credentials?.username ?? item.username, secret: false)
                Divider()
                passwordField
                if let totp = credentials?.totp, !totp.isEmpty {
                    Divider()
                    field("code à usage unique", value: totp, secret: true, monospaced: true)
                }
            }
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.05)))

            if let url = item.urls.first {
                VStack(alignment: .leading, spacing: 2) {
                    Text("site web").font(.caption).foregroundStyle(Color.accentColor)
                    Text(url).font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
                }
                .padding(.horizontal, 4)
            }

            if let error {
                Text(error).font(.system(size: 12)).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                if let copied {
                    Label("\(copied) copié", systemImage: "checkmark")
                        .font(.caption)
                        .foregroundStyle(.green)
                }
                Spacer()
                Button("Remplir la page") {
                    Task {
                        if let message = await store.fill(with: item) { error = message }
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(14)
    }

    private var passwordField: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("mot de passe").font(.caption).foregroundStyle(Color.accentColor)
                if reveal, let password = credentials?.password {
                    Text(password)
                        .font(.system(size: 13, design: .monospaced))
                        .textSelection(.enabled)
                        .lineLimit(2)
                } else {
                    Text("••••••••••").font(.system(size: 13))
                }
            }
            Spacer()
            if loading { ProgressView().controlSize(.small) }
            Button {
                Task {
                    if await loadCredentials() { reveal.toggle() }
                }
            } label: {
                Image(systemName: reveal ? "eye.slash" : "eye")
            }
            .buttonStyle(.borderless)
            .help(reveal ? "Masquer" : "Afficher le mot de passe")
            Button {
                Task {
                    if await loadCredentials(), let password = credentials?.password {
                        OnePassword.copy(password, secret: true)
                        copied = "Mot de passe"
                    }
                }
            } label: {
                Image(systemName: "doc.on.doc")
            }
            .buttonStyle(.borderless)
            .help("Copier le mot de passe (effacé du presse-papiers après 90 s)")
        }
        .padding(10)
    }

    private func field(_ label: String, value: String, secret: Bool, monospaced: Bool = false) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(label).font(.caption).foregroundStyle(Color.accentColor)
                Text(value.isEmpty ? "—" : value)
                    .font(.system(size: 13, design: monospaced ? .monospaced : .default))
                    .textSelection(.enabled)
                    .lineLimit(1)
            }
            Spacer()
            if !value.isEmpty {
                Button {
                    OnePassword.copy(value, secret: secret)
                    copied = label.prefix(1).uppercased() + label.dropFirst()
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .buttonStyle(.borderless)
                .help("Copier")
            }
        }
        .padding(10)
    }

    /// Demande le mot de passe à 1Password (Touch ID si besoin), une fois par fiche.
    private func loadCredentials() async -> Bool {
        if credentials != nil { return true }
        loading = true
        defer { loading = false }
        do {
            credentials = try await OnePassword.shared.credentials(for: item)
            error = nil
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }
}

/// Petit badge du compte 1Password (Perso, oidconsultants…).
struct AccountBadge: View {
    let account: OnePassword.Account

    var body: some View {
        Text(OnePassword.accountLabel(account))
            .font(.system(size: 9, weight: .semibold))
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Capsule().fill(Color.primary.opacity(0.1)))
            .fixedSize()
    }
}

/// Suggestions 1Password dans le champ de connexion (comme l'extension) :
/// une icône dans le champ, et la liste des identifiants du site accrochée dessous.
struct AutofillOverlay: View {
    @EnvironmentObject private var store: BrowserStore
    @ObservedObject var tab: BrowserTab
    let field: Autofill.Field
    @State private var items: [OnePassword.Item] = []
    @State private var loaded = false
    @State private var filling: String?

    private var listWidth: CGFloat { min(max(300, field.rect.width * 0.6), 440) }

    var body: some View {
        ZStack(alignment: .topLeading) {
            // Icône dans le champ, à droite (dessinée par Vela, rien n'est ajouté à la page)
            Button {
                if items.isEmpty {
                    store.showPasswords = true
                } else {
                    tab.setAutofillMenu(!tab.autofillMenuOpen)
                }
            } label: {
                Image(systemName: "key.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(Color.accentColor))
                    .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
            }
            .buttonStyle(.plain)
            .help("1Password")
            .offset(x: field.rect.maxX - 30, y: field.rect.midY - 11)

            if tab.autofillMenuOpen && !items.isEmpty {
                list
                    .offset(x: max(8, field.rect.minX), y: field.rect.maxY + 4)
                    .transition(.opacity.combined(with: .offset(y: -4)))
            }
        }
        .task(id: tab.url) {
            guard OnePassword.executable != nil,
                  let all = try? await OnePassword.shared.allItems() else { loaded = true; return }
            items = OnePassword.matching(all, url: tab.url, preferring: store.onePasswordPreference)
            loaded = true
            // Rien pour ce site : la liste se ferme (Entrée et Échap reviennent à la page).
            if items.isEmpty { tab.setAutofillMenu(false) }
        }
        .onChange(of: tab.autofillKeyEvent.count) {
            handle(tab.autofillKeyEvent.key)
        }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                            row(item, selected: index == tab.autofillSelection)
                                .id(index)
                                .onHover { inside in if inside { tab.autofillSelection = index } }
                                .onTapGesture { fill(item) }
                        }
                    }
                    .padding(6)
                }
                .frame(height: min(CGFloat(items.count) * 56 + 12, 4 * 56 + 12))
                .onChange(of: tab.autofillSelection) { proxy.scrollTo(tab.autofillSelection) }
            }
            Divider()
            Button {
                tab.dismissAutofill()
                store.showPasswords = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "key.fill").foregroundStyle(Color.accentColor)
                    Text("Ouvrir 1Password…")
                    Spacer()
                    Text("↑↓ choisir · ↩ remplir · ⎋ fermer").foregroundStyle(.tertiary)
                }
                .font(.system(size: 11))
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .frame(width: listWidth)
        .cardBackground(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.primary.opacity(0.12)))
        .shadow(color: .black.opacity(0.3), radius: 16, y: 6)
    }

    private func row(_ item: OnePassword.Item, selected: Bool) -> some View {
        HStack(spacing: 12) {
            Favicon(url: item.urls.first.flatMap(URL.init(string:)), size: 22)
                .frame(width: 34, height: 34)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white))
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                HStack(spacing: 5) {
                    Text(item.username).lineLimit(1)
                    AccountBadge(account: item.account)
                }
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            if filling == item.id { ProgressView().controlSize(.small) }
        }
        .padding(.horizontal, 8)
        .frame(height: 54)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(selected ? Color.accentColor.opacity(0.22) : Color.clear))
        .contentShape(Rectangle())
    }

    private func handle(_ key: String) {
        guard tab.autofillMenuOpen, !items.isEmpty else { return }
        switch key {
        case "ArrowDown": tab.autofillSelection = min(items.count - 1, tab.autofillSelection + 1)
        case "ArrowUp": tab.autofillSelection = max(0, tab.autofillSelection - 1)
        case "Enter": fill(items[min(tab.autofillSelection, items.count - 1)])
        case "Escape": tab.setAutofillMenu(false)
        default: break
        }
    }

    private func fill(_ item: OnePassword.Item) {
        filling = item.id
        Task {
            await store.fill(with: item)
            filling = nil
            tab.setAutofillMenu(false)
        }
    }
}

private struct AutofillRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.primary.opacity(configuration.isPressed ? 0.14 : 0)))
            .padding(.horizontal, 4)
    }
}

/// Message bref en bas de la fenêtre.
struct Toast: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .cardBackground(Capsule())
            .overlay(Capsule().stroke(Color.primary.opacity(0.1)))
            .shadow(color: .black.opacity(0.2), radius: 8, y: 2)
            .padding(.bottom, 22)
            .allowsHitTesting(false)
    }
}
