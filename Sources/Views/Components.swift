import AppKit
import SwiftUI

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: 1)
    }
}

/// Fond translucide macOS (comme la barre latérale du Finder).
/// Fond flouté (matériau macOS), ou couleur unie si « Effets de transparence » est désactivé dans Vela :
/// moins de travail pour le GPU (la fenêtre n'a plus à flouter ce qu'il y a derrière elle).
/// macOS rend déjà ces fonds opaques quand « Réduire la transparence » est activé dans Réglages Système.
struct VisualEffect: View {
    static let transparencyKey = "appearance.transparency"

    var material: NSVisualEffectView.Material = .sidebar
    @AppStorage(Self.transparencyKey) private var transparency = true

    var body: some View {
        if transparency {
            VisualEffectBackground(material: material)
        } else {
            Color(nsColor: material == .popover ? .windowBackgroundColor : .underPageBackgroundColor)
        }
    }
}

private struct VisualEffectBackground: NSViewRepresentable {
    var material: NSVisualEffectView.Material

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.material = material
    }
}

/// Zone qui permet de déplacer la fenêtre (double-clic = agrandir), puisqu'il n'y a pas de barre de titre.
struct WindowDragArea: NSViewRepresentable {
    final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 {
                window?.zoom(nil)
            } else {
                window?.performDrag(with: event)
            }
        }
    }

    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

/// Icône du site (voir FaviconStore : celle de la page, mise en cache).
struct Favicon: View {
    let url: URL?
    var size: CGFloat = 16
    @ObservedObject var icons = FaviconStore.shared

    var body: some View {
        let key = FaviconStore.key(for: url)
        Group {
            if let key, let image = icons.images[key] {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
            } else {
                fallback
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.2, style: .continuous))
        .task(id: key) {
            if let key { await icons.load(key) }
        }
    }

    private var fallback: some View {
        Image(systemName: "globe")
            .resizable()
            .scaledToFit()
            .foregroundStyle(.secondary)
    }
}

struct IconButton: View {
    let symbol: String
    let help: String
    var disabled = false
    /// Côté de la zone cliquable (et du fond au survol).
    var side: CGFloat = 26
    var cornerRadius: CGFloat = 6
    var iconSize: CGFloat = 13
    var weight: Font.Weight = .medium
    let action: () -> Void

    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: iconSize, weight: weight))
                .frame(width: side, height: side)
                .background(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(hover && !disabled ? Color.primary.opacity(0.1) : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.35 : 1)
        .help(help)
        .accessibilityLabel(help)
        .onHover { hover = $0 }
    }
}

extension View {
    /// Fond opaque des panneaux (1Password, contrôles du site, téléchargements) : le verre par défaut laissait
    /// passer les couleurs de la page et rendait le texte illisible.
    func opaquePopoverBackground() -> some View {
        presentationBackground(Color(nsColor: .windowBackgroundColor))
    }

    /// Fond des cartes posées sur la page (suggestions 1Password, ⌘T, ⌘F, lien survolé, messages).
    /// Un simple matériau prend la couleur de la page dessous : sur une page claire avec le Mac en sombre,
    /// le gris du texte secondaire se confondait avec le fond. Une couche opaque par-dessus le flou
    /// garde le contraste du thème, quelle que soit la page ou la couleur de l'espace.
    func cardBackground<S: Shape>(_ shape: S) -> some View {
        background {
            ZStack {
                shape.fill(.ultraThinMaterial)
                shape.fill(Color(nsColor: .windowBackgroundColor).opacity(0.88))
            }
        }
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
