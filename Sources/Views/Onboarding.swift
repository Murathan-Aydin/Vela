import AppKit
import SwiftUI

/// Premier lancement, comme Arc et Dia : bienvenue, import depuis un autre navigateur, réglages rapides.
struct OnboardingView: View {
    @EnvironmentObject private var store: BrowserStore
    @State private var step = Step.welcome

    enum Step { case welcome, importing, setup, done }

    var body: some View {
        ZStack {
            VisualEffect(material: .fullScreenUI)
            LinearGradient(colors: [Color(hex: 0x4C8DF6).opacity(0.35), Color(hex: 0x9B6BF2).opacity(0.25)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            WindowDragArea()

            VStack(spacing: 0) {
                Group {
                    switch step {
                    case .welcome: welcome
                    case .importing: ImportPanel(onboarding: true) { withAnimation { step = .setup } }
                    case .setup: OnboardingSetup { withAnimation { step = .done } }
                    case .done: done
                    }
                }
                .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                                        removal: .move(edge: .leading).combined(with: .opacity)))
            }
            .frame(width: 560)
            .padding(36)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(Color.primary.opacity(0.08)))
            .shadow(color: .black.opacity(0.25), radius: 40, y: 12)
        }
        .ignoresSafeArea()
    }

    private var welcome: some View {
        VStack(spacing: 22) {
            // Icône de l'app (constellation des Voiles)
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 96, height: 96)
            VStack(spacing: 8) {
                Text("Bienvenue dans Vela")
                    .font(.system(size: 30, weight: .semibold))
                Text("La barre latérale d'Arc et de Zen, avec le moteur de Safari : rapide, léger, économe en batterie.")
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            VStack(alignment: .leading, spacing: 12) {
                Feature(symbol: "square.stack.3d.up", title: "Des espaces séparés",
                        text: "Perso, travail… chacun avec ses favoris, ses comptes et son historique.")
                Feature(symbol: "moon.zzz", title: "Économe",
                        text: "Les onglets inactifs se mettent en veille, les pubs et pisteurs sont bloqués.")
                Feature(symbol: "rectangle.on.rectangle", title: "Aperçu d'un lien",
                        text: "⌥-clic sur un lien : il s'ouvre par-dessus, sans quitter ta page.")
            }
            .padding(.vertical, 6)
            Button {
                withAnimation { step = .importing }
            } label: {
                Text("Commencer").frame(width: 200)
            }
            .controlSize(.large)
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
        }
    }

    private var done: some View {
        VStack(spacing: 20) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 44))
                .foregroundStyle(.green)
            Text("Tout est prêt")
                .font(.system(size: 26, weight: .semibold))
            VStack(alignment: .leading, spacing: 8) {
                Shortcut(keys: "⌘T", text: "Nouvel onglet, recherche, onglets ouverts")
                Shortcut(keys: "⌘S", text: "Masquer la barre latérale (elle revient au bord)")
                Shortcut(keys: "⌃⌥← →", text: "Changer d'espace (ou glisser à deux doigts sur la barre)")
                Shortcut(keys: "⌥-clic", text: "Aperçu d'un lien")
                Shortcut(keys: "⌘D", text: "Épingler l'onglet")
                Shortcut(keys: "⇧⌘A", text: "Onglets archivés")
                Shortcut(keys: "⌘,", text: "Réglages, extensions, bloqueur")
            }
            .padding(14)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            Text("Connecte-toi une fois dans chaque espace : chacun a sa propre session.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Button {
                store.finishOnboarding()
            } label: {
                Text("Commencer à naviguer").frame(width: 220)
            }
            .controlSize(.large)
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
        }
    }
}

private struct Feature: View {
    let symbol: String
    let title: String
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 17))
                .foregroundStyle(Color.accentColor)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(text).font(.system(size: 12)).foregroundStyle(.secondary)
            }
        }
    }
}

private struct Shortcut: View {
    let keys: String
    let text: String

    var body: some View {
        HStack(spacing: 12) {
            Text(keys)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .frame(width: 64, alignment: .leading)
            Text(text).font(.system(size: 12)).foregroundStyle(.secondary)
        }
    }
}

// MARK: - Import

/// Choix des navigateurs et de ce qu'on importe. Sert à l'accueil et dans Fichier > Importer.
struct ImportPanel: View {
    @EnvironmentObject private var store: BrowserStore
    @Environment(\.dismiss) private var dismiss
    var onboarding = false
    let onFinish: () -> Void

    @State private var sources: [BrowserImport.Source] = []
    @State private var selected: Set<String> = []
    @State private var options = BrowserStore.ImportOptions()
    @State private var running = false
    @State private var summary: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text(summary == nil ? "Importer depuis un autre navigateur" : "Import terminé")
                    .font(.system(size: 22, weight: .semibold))
                Text(summary == nil
                     ? "Chaque profil devient un espace, avec sa propre session. Coche plusieurs navigateurs pour les fusionner : les espaces de même nom sont réunis."
                     : "Connecte-toi une fois dans chaque espace : les connexions ne sont pas importées.")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let summary {
                Text(summary)
                    .font(.system(size: 13))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            } else if running {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Import en cours…").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 120)
            } else {
                choices
            }

            HStack {
                if summary == nil && !running {
                    Button(onboarding ? "Passer" : "Annuler") { close() }
                        .keyboardShortcut(.cancelAction)
                }
                Spacer()
                if summary != nil {
                    Button("Continuer") { close() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button("Importer", action: run)
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(selected.isEmpty || running)
                }
            }
            .controlSize(.large)
        }
        .frame(width: onboarding ? nil : 520)
        .padding(onboarding ? 0 : 24)
        .task {
            sources = await Task.detached { BrowserImport.detect() }.value
            // Coche d'office les navigateurs encore installés.
            selected = Set(sources.filter { source in source.appPath != nil }.map(\.id))
        }
    }

    @ViewBuilder
    private var choices: some View {
        if sources.isEmpty {
            Text("Aucun autre navigateur trouvé sur ce Mac.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 80)
        } else {
            VStack(spacing: 8) {
                ForEach(sources) { source in
                    let on = selected.contains(source.id)
                    Button {
                        if on { selected.remove(source.id) } else { selected.insert(source.id) }
                    } label: {
                        HStack(spacing: 12) {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: source.appPath ?? "/Applications/Safari.app"))
                                .resizable()
                                .frame(width: 30, height: 30)
                                .opacity(source.appPath == nil ? 0.5 : 1)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(source.name).font(.system(size: 14, weight: .medium))
                                Text(detail(source)).font(.system(size: 11)).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: on ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 18))
                                .foregroundStyle(on ? Color.accentColor : Color.secondary)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(on ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.04)))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }

            if let note = gridNote {
                Label(note, systemImage: "info.circle")
                    .font(.system(size: 12))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 6) {
                Toggle("Favoris et onglets épinglés", isOn: $options.favoritesAndPinned)
                Toggle("Onglets ouverts", isOn: $options.openTabs)
                Toggle("Historique", isOn: $options.history)
                Toggle("Onglets archivés", isOn: $options.archived)
            }
            .toggleStyle(.checkbox)
        }
    }

    /// Dia seul : sa grille d'icônes est chiffrée, Arc la fournit.
    private var gridNote: String? {
        let names = Set(sources.filter { s in selected.contains(s.id) }.map(\.kind))
        guard names.contains(.dia), !names.contains(.arc) else { return nil }
        return sources.contains { s in s.kind == .arc }
            ? "Dia chiffre sa grille d'icônes : coche aussi Arc pour récupérer tes grilles de favoris."
            : "Dia chiffre sa grille d'icônes : elle ne peut pas être importée."
    }

    private func detail(_ source: BrowserImport.Source) -> String {
        switch source.kind {
        case .arc: return "Espaces, favoris, épinglés, onglets, historique"
        case .dia: return "Profils, épinglés, onglets, historique, archives (la grille d'icônes est chiffrée)"
        case .chromium:
            return source.appPath == nil ? "App désinstallée · favoris, onglets, historique" : "Favoris, onglets, historique"
        }
    }

    private func run() {
        running = true
        let chosen = sources.filter { source in selected.contains(source.id) }
        Task {
            let result = await store.importBrowsers(chosen, options: options)
            running = false
            summary = result
        }
    }

    private func close() {
        if onboarding { onFinish() } else { dismiss() }
    }
}

// MARK: - Réglages rapides

private struct OnboardingSetup: View {
    @EnvironmentObject private var layout: SidebarLayout
    @ObservedObject private var blocker = ContentBlocker.shared
    @State private var isDefault = DefaultBrowser.isVela
    let onNext: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Quelques réglages")
                .font(.system(size: 22, weight: .semibold))

            VStack(alignment: .leading, spacing: 12) {
                Toggle("Bloquer les pubs et les pisteurs", isOn: $blocker.enabled)
                Toggle("Barre latérale à droite", isOn: $layout.onRight)
                Toggle("Mode compact : la barre se cache et revient au bord de la fenêtre", isOn: $layout.compact)
            }
            .toggleStyle(.switch)

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Navigateur par défaut").font(.system(size: 13, weight: .medium))
                    Text("Les liens des autres apps s'ouvriront dans Vela.")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Spacer()
                if isDefault {
                    Label("C'est fait", systemImage: "checkmark").foregroundStyle(.green)
                } else {
                    Button("Choisir Vela") {
                        DefaultBrowser.makeVela { isDefault = DefaultBrowser.isVela }
                    }
                }
            }
            .padding(12)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            HStack {
                Spacer()
                Button("Continuer", action: onNext)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
            }
        }
    }
}

enum DefaultBrowser {
    static var isVela: Bool {
        guard let url = URL(string: "https://example.com"),
              let app = NSWorkspace.shared.urlForApplication(toOpen: url) else { return false }
        return app.standardizedFileURL == Bundle.main.bundleURL.standardizedFileURL
    }

    /// macOS demande confirmation à l'utilisateur.
    static func makeVela(completion: @escaping () -> Void) {
        NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpenURLsWithScheme: "http") { _ in
            NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpenURLsWithScheme: "https") { _ in
                DispatchQueue.main.async(execute: completion)
            }
        }
    }
}
