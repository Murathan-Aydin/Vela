import AppKit
import SwiftUI

// MARK: - Éléments communs

struct NavButtons: View {
    @ObservedObject var tab: BrowserTab
    var side: CGFloat = 26
    var cornerRadius: CGFloat = 6
    var showsReload = true
    /// En-tête de la barre latérale : flèches d'Arc (← → ↻) ; barre du haut : chevrons.
    var arrows = false

    var body: some View {
        let iconSize: CGFloat = arrows ? 15 : 13
        let weight: Font.Weight = arrows ? .regular : .medium
        IconButton(symbol: arrows ? "arrow.left" : "chevron.left", help: "Précédent (⌘[)", disabled: !tab.canGoBack,
                   side: side, cornerRadius: cornerRadius, iconSize: iconSize, weight: weight) { tab.goBack() }
        IconButton(symbol: arrows ? "arrow.right" : "chevron.right", help: "Suivant (⌘])", disabled: !tab.canGoForward,
                   side: side, cornerRadius: cornerRadius, iconSize: iconSize, weight: weight) { tab.goForward() }
        if showsReload {
            if tab.isLoading {
                IconButton(symbol: "xmark", help: "Arrêter",
                           side: side, cornerRadius: cornerRadius, iconSize: iconSize, weight: weight) { tab.stop() }
            } else {
                IconButton(symbol: "arrow.clockwise", help: "Recharger (⌘R)",
                           side: side, cornerRadius: cornerRadius, iconSize: iconSize, weight: weight) { tab.reload() }
            }
        }
    }
}

/// L'adresse de l'onglet : en haut de la barre latérale (comme Arc), ou au centre de la barre du haut.
/// Clic ou ⌘L pour la modifier.
struct AddressPill: View {
    @AppStorage(OnePassword.enabledKey) private var onePassword = OnePassword.isEnabled
    @EnvironmentObject private var store: BrowserStore
    /// Dans la barre latérale (Arc) : toute la largeur, 34 pt de haut, domaine seul, puis 1Password, copier le lien
    /// et les contrôles du site.
    var fillsWidth = false

    var body: some View {
        let hasPage = store.currentTab?.url != nil
        Button {
            store.openCommandBar(.editCurrent)
        } label: {
            Group {
                if let tab = store.currentTab {
                    AddressLabel(tab: tab, showsIcon: !fillsWidth)
                } else {
                    Text("Rechercher ou saisir une adresse").foregroundStyle(.secondary)
                }
            }
            .font(.system(size: fillsWidth ? 13.5 : 13, weight: .medium))
            .padding(.horizontal, 12)
            // Place des boutons posés à droite du champ
            .padding(.trailing, hasPage ? (fillsWidth ? 90 : 66) : 0)
            .frame(maxWidth: fillsWidth ? .infinity : nil, alignment: fillsWidth ? .leading : .center)
            .frame(width: fillsWidth ? nil : 520, height: fillsWidth ? 34 : 28)
            .background(Color.primary.opacity(fillsWidth ? 0.08 : 0.07),
                        in: RoundedRectangle(cornerRadius: fillsWidth ? 10 : 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Modifier l'adresse (⌘L)")
        .overlay(alignment: .trailing) {
            // Clé 1Password, copier le lien (Arc seulement) et contrôles du site (partager, capturer, bloqueur…)
            if let tab = store.currentTab, tab.url != nil {
                HStack(spacing: 0) {
                    if onePassword { PasswordsButton() }
                    if fillsWidth { CopyLinkButton(side: 22) }
                    AssistantButton(assistant: store.assistant)
                    SiteControlsButton(tab: tab)
                }
                .padding(.trailing, 5)
            }
        }
    }
}

/// ✦ dans le champ d'adresse : ouvre ou ferme l'assistant (⌘J). Il s'allume quand le panneau est ouvert.
struct AssistantButton: View {
    @ObservedObject var assistant: Assistant

    var body: some View {
        Button {
            assistant.toggle()
        } label: {
            Image(systemName: "sparkles")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(assistant.isOpen ? Color.white : Color.secondary)
                .frame(width: 20, height: 20)
                .background(Circle().fill(assistant.isOpen ? AssistantPanel.violet : Color.clear))
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Ouvrir / fermer l'assistant (⌘J)")
    }
}

struct AddressLabel: View {
    @ObservedObject var tab: BrowserTab
    /// Cadenas ou globe devant l'adresse (barre du haut). Arc n'affiche que le domaine.
    var showsIcon = true

    var body: some View {
        HStack(spacing: 6) {
            if !showsIcon {
                EmptyView()
            } else if tab.isLoading {
                ProgressView().controlSize(.mini)
            } else {
                Image(systemName: tab.url?.scheme == "https" ? "lock.fill" : "globe")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            Text(tab.url.map(Self.short) ?? "Nouvel onglet")
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    static func short(_ url: URL) -> String {
        let host = url.host ?? url.absoluteString
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}

struct NewTabRow: View {
    @EnvironmentObject private var store: BrowserStore
    @State private var hover = false

    var body: some View {
        Button {
            store.openCommandBar(.newTab)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "plus").frame(width: 16)
                Text("Nouvel onglet")
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text("⌘T").foregroundStyle(.tertiary).opacity(hover ? 1 : 0)
            }
            .font(.system(size: 13.5, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 9)
            .frame(height: 35)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(hover ? Color.primary.opacity(0.06) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

struct TabRow: View {
    @EnvironmentObject private var store: BrowserStore
    @ObservedObject var tab: BrowserTab
    @State private var hover = false

    var body: some View {
        // Écran partagé affiché : les deux onglets sont en surbrillance, comme dans Arc.
        let selected = store.space.selectedTabID == tab.id
            || store.splitTabs.map { pair in pair.left === tab || pair.right === tab } == true
        HStack(spacing: 10) {
            Favicon(url: tab.url, size: 16)
                .opacity(tab.isHibernated && !selected ? 0.6 : 1)
                .overlay(alignment: .bottomTrailing) {
                    if tab.hasNews && !selected { NewsDot().offset(x: 3, y: 2) }
                }
            Text(tab.displayTitle)
                .font(.system(size: 13.5, weight: .medium))
                .lineLimit(1)
                // Onglet en veille : titre grisé
                .foregroundStyle(tab.isHibernated && !selected ? Color.secondary : Color.primary)
            Spacer(minLength: 4)
            if store.isSplit(tab) && !hover {
                Image(systemName: "rectangle.split.2x1")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .help("Écran partagé")
            }
            if hover || selected {
                Button {
                    store.close(tab)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Fermer l'onglet")
            }
        }
        .padding(.horizontal, 9)
        .frame(height: 35)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(selected ? Color.primary.opacity(0.14) : hover ? Color.primary.opacity(0.06) : .clear))
        .shadow(color: selected ? .black.opacity(0.12) : .clear, radius: 2, y: 1)
        .contentShape(Rectangle())
        .onTapGesture { store.select(tab) }
        .onHover { hover = $0 }
        .help(tab.url.map { url in "\(tab.displayTitle)\n\(AddressLabel.short(url))" } ?? tab.displayTitle)
        .accessibilityAddTraits(.isButton)
        .contextMenu { TabMenu(tab: tab) }
        .tabDrag(tab)
        .tabPreviewOnHover(tab)
    }
}

struct TabMenu: View {
    @EnvironmentObject private var store: BrowserStore
    let tab: BrowserTab

    var body: some View {
        let favorite = store.isEssential(tab)
        if favorite {
            Button("Retirer des favoris") { store.toggleEssential(tab) }
        } else {
            Button("Ajouter aux favoris") { store.toggleEssential(tab) }
                .disabled(tab.url == nil || store.essentials.count >= BrowserStore.maxEssentials)
            Button(tab.isPinned ? "Désépingler" : "Épingler") { store.togglePin(tab) }
        }
        Button("Copier le lien") { store.copyURL(of: tab) }
            .disabled(tab.url == nil)
        if store.isSplit(tab) {
            Button("Quitter l'écran partagé") { store.unsplit() }
        } else if let current = store.currentTab, current !== tab {
            Button("Ouvrir en écran partagé avec l'onglet affiché") { store.split(with: tab) }
        }
        Button("Mettre en veille") { tab.hibernate() }
            .disabled(tab.isHibernated || store.currentTab === tab)
        if !favorite && store.spaces.count > 1 {
            Menu("Déplacer vers") {
                ForEach(store.spaces.indices, id: \.self) { index in
                    if index != store.spaceIndex {
                        Button(store.spaces[index].name) { store.move(tab, toSpace: index) }
                    }
                }
            }
        }
        if store.spaces.count > 1, let url = tab.url, let site = LinkRules.pattern(for: url) {
            // Règle de lien : les liens de ce site venus d'autres apps (Mail, Slack…) s'ouvrent dans cet espace.
            let current = store.linkRuleSpace(for: site)
            Menu("Toujours ouvrir \(site) dans") {
                ForEach(store.spaces) { space in
                    Toggle(space.name, isOn: Binding(
                        get: { current == space.id },
                        set: { on in store.setLinkRule(site, space: on ? space.id : nil) }))
                }
            }
        }
        Divider()
        Button(favorite ? "Décharger l'onglet" : "Fermer l'onglet") { store.close(tab) }
    }
}
