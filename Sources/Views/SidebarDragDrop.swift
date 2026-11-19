import AppKit
import SwiftUI

// MARK: - Glisser-déposer

/// Rend une vue « déposable » : un onglet ou un lien glissé dessus est rangé dans `zone`,
/// devant `before` s'il est donné. Un trait indique où il va s'insérer.
struct TabDropModifier: ViewModifier {
    @EnvironmentObject private var store: BrowserStore
    let zone: TabDropZone
    let before: BrowserTab?
    let atEnd: Bool
    let vertical: Bool
    @State private var targeted = false

    func body(content: Content) -> some View {
        content
            .overlay(alignment: vertical ? .leading : .top) {
                if targeted {
                    Capsule()
                        .fill(Color.accentColor)
                        .frame(width: vertical ? 3 : nil, height: vertical ? nil : 2)
                        .offset(x: vertical ? -4 : 0, y: vertical ? 0 : -1)
                        .allowsHitTesting(false)
                }
            }
            .dropDestination(for: String.self) { items, _ in
                withAnimation(.spring(duration: 0.25)) {
                    store.drop(items, into: zone, before: before, atEnd: atEnd)
                }
            } isTargeted: { targeted = $0 }
    }
}

extension View {
    /// Rend un onglet glissable (barre latérale, favoris, page pour l'écran partagé).
    /// Le store retient l'onglet glissé dès le début du geste : la page n'a pas à lire le presse-papiers du glisser
    /// (SwiftUI ne fournit son contenu qu'à la demande, sur le fil principal : le lire pendant le geste bloquait Vela).
    func tabDrag(_ tab: BrowserTab) -> some View {
        modifier(TabDragModifier(tab: tab))
    }

    func tabPreviewOnHover(_ tab: BrowserTab) -> some View {
        modifier(TabPreviewModifier(tab: tab))
    }

    func tabDrop(_ zone: TabDropZone, before: BrowserTab? = nil, atEnd: Bool = false, vertical: Bool = false) -> some View {
        modifier(TabDropModifier(zone: zone, before: before, atEnd: atEnd, vertical: vertical))
    }
}

/// Aperçu au survol (comme Zen) : la souris reste un instant sur l'onglet, sa carte apparaît à côté de la barre.
struct TabPreviewModifier: ViewModifier {
    @EnvironmentObject private var store: BrowserStore
    let tab: BrowserTab
    @State private var frame: CGRect = .zero
    @State private var task: Task<Void, Never>?

    /// Délai de Zen avant l'aperçu.
    static let delay: Duration = .milliseconds(550)

    func body(content: Content) -> some View {
        content
            .background(GeometryReader { geo in
                Color.clear
                    .onAppear { frame = geo.frame(in: .named(BrowserView.space)) }
                    .onChange(of: geo.frame(in: .named(BrowserView.space))) { _, value in frame = value }
            })
            .onHover { inside in
                task?.cancel()
                if inside {
                    task = Task {
                        try? await Task.sleep(for: Self.delay)
                        guard !Task.isCancelled else { return }
                        withAnimation(.easeOut(duration: 0.15)) { store.showTabPreview(tab, rowFrame: frame) }
                    }
                } else {
                    withAnimation(.easeOut(duration: 0.12)) { store.hideTabPreview(tab) }
                }
            }
            .onDisappear {
                task?.cancel()
                store.hideTabPreview(tab)
            }
    }
}

struct TabDragModifier: ViewModifier {
    @EnvironmentObject private var store: BrowserStore
    let tab: BrowserTab

    func body(content: Content) -> some View {
        content.onDrag {
            store.beginTabDrag(tab)
            return NSItemProvider(object: tab.id.uuidString as NSString)
        } preview: {
            DragPreview(tab: tab)
        }
    }
}

/// Aperçu affiché sous le curseur pendant qu'on glisse un onglet.
struct DragPreview: View {
    @ObservedObject var tab: BrowserTab

    var body: some View {
        HStack(spacing: 8) {
            Favicon(url: tab.url, size: 16)
            Text(tab.displayTitle)
                .font(.system(size: 13))
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .frame(width: 200, height: 32, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}
