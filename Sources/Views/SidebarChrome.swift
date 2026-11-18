import AppKit
import SwiftUI

/// Poignée de redimensionnement au bord de la barre (#zen-sidebar-splitter, ZenCustomizableUI).
/// - glisser : largeur entre 169 et 500 px ;
/// - glisser sous 60 px : passe en mode compact, en gardant la largeur d'avant ;
/// - double-clic : largeur par défaut.
struct SidebarSplitter: View {
    @EnvironmentObject private var layout: SidebarLayout
    @State private var startWidth: CGFloat?
    @State private var hover = false

    var body: some View {
        Color.clear
            .frame(width: 8)
            .frame(maxHeight: .infinity)
            .overlay {
                Capsule()
                    .fill(Color.primary.opacity(hover || startWidth != nil ? 0.25 : 0))
                    .frame(width: 3, height: 44)
            }
            .contentShape(Rectangle())
            .onHover { inside in
                guard inside != hover else { return }
                hover = inside
                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
            .onDisappear {
                if hover { NSCursor.pop() }
                if startWidth != nil { layout.resizing = false }
            }
            .gesture(drag)
            .onTapGesture(count: 2) {
                withAnimation(.spring(duration: 0.25)) { layout.resetWidth() }
            }
            .help("Glisser pour redimensionner · double-clic : largeur par défaut")
            .accessibilityLabel("Redimensionner la barre latérale")
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .global)
            .onChanged { value in
                let start: CGFloat
                if let startWidth {
                    start = startWidth
                } else {
                    start = layout.width
                    startWidth = start
                    layout.resizing = true
                }
                // Barre à droite : tirer vers la gauche l'élargit.
                let direction: CGFloat = layout.onRight ? -1 : 1
                let raw = start + direction * value.translation.width
                layout.collapseHint = !layout.compact && raw < SidebarLayout.collapseThreshold
                layout.setWidth(raw)
            }
            .onEnded { _ in
                let start = startWidth ?? layout.width
                startWidth = nil
                if layout.collapseHint {
                    layout.collapseHint = false
                    layout.width = start
                    withAnimation(.spring(duration: 0.25)) { layout.compact = true }
                }
                layout.resizing = false
            }
    }
}

/// Détecte le glissement horizontal à deux doigts sur la barre latérale (ZenSpacesSwipe).
/// Les défilements verticaux passent normalement ; seuls les gestes horizontaux sont captés.
struct SpaceSwipeArea: NSViewRepresentable {
    let onSwipe: (Int) -> Void

    func makeNSView(context: Context) -> SwipeView {
        let view = SwipeView()
        view.onSwipe = onSwipe
        return view
    }

    func updateNSView(_ view: SwipeView, context: Context) {
        view.onSwipe = onSwipe
    }

    final class SwipeView: NSView {
        var onSwipe: ((Int) -> Void)?

        /// Distance à parcourir avant de changer d'espace.
        private let threshold: CGFloat = 50

        private var monitor: Any?
        private enum Axis { case undecided, horizontal, vertical }
        private var axis: Axis = .vertical
        private var accumulated: CGFloat = 0
        private var fired = false

        // Ne capte aucun clic : la vue ne sert qu'à connaître la zone de la barre.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self else { return event }
                return self.handle(event)
            }
        }

        private func handle(_ event: NSEvent) -> NSEvent? {
            // Trackpad uniquement, et pas l'inertie qui suit le geste.
            guard event.window === window, event.hasPreciseScrollingDeltas, event.momentumPhase.isEmpty else {
                return event
            }
            if event.phase.contains(.began) {
                let point = convert(event.locationInWindow, from: nil)
                axis = bounds.contains(point) ? .undecided : .vertical
                accumulated = 0
                fired = false
                return event
            }
            if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
                let consumed = axis == .horizontal
                axis = .vertical
                return consumed ? nil : event
            }
            guard event.phase.contains(.changed), axis != .vertical else { return event }

            if axis == .undecided {
                let dx = abs(event.scrollingDeltaX)
                let dy = abs(event.scrollingDeltaY)
                guard dx + dy > 0.5 else { return event }
                axis = dx > dy * 1.5 ? .horizontal : .vertical
                if axis == .vertical { return event }
            }

            // Sens physique des doigts, quel que soit le réglage « défilement naturel ».
            let fingers = event.isDirectionInvertedFromDevice ? event.scrollingDeltaX : -event.scrollingDeltaX
            accumulated += fingers
            if !fired && abs(accumulated) > threshold {
                fired = true
                // Doigts vers la gauche : espace suivant (le contenu suit les doigts).
                onSwipe?(accumulated < 0 ? 1 : -1)
            }
            return nil
        }
    }
}

/// Création ou modification d'un espace : nom, icône, couleur (ZenSpaceCreation).
struct SpaceEditor: View {
    @EnvironmentObject private var store: BrowserStore
    @Environment(\.dismiss) private var dismiss
    let request: SpaceEditorRequest

    @State private var name: String
    @State private var symbol: String
    @State private var color: UInt32
    @State private var separateSession: Bool
    @FocusState private var nameFocused: Bool

    init(request: SpaceEditorRequest) {
        self.request = request
        _name = State(initialValue: request.name)
        _symbol = State(initialValue: request.symbol)
        _color = State(initialValue: request.color)
        _separateSession = State(initialValue: request.separateSession)
    }

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(request.spaceID == nil ? "Nouvel espace" : "Modifier l'espace")
                .font(.headline)

            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 15))
                    .foregroundStyle(Color(hex: color))
                    .frame(width: 30, height: 30)
                    .background(Color(hex: color).opacity(0.18), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                TextField("Nom de l'espace", text: $name)
                    .textFieldStyle(.roundedBorder)
                    .focused($nameFocused)
                    .onSubmit(save)
            }

            LazyVGrid(columns: Array(repeating: GridItem(.fixed(30), spacing: 6), count: 10), spacing: 6) {
                ForEach(Space.symbols, id: \.self) { candidate in
                    Button {
                        symbol = candidate
                    } label: {
                        Image(systemName: candidate)
                            .font(.system(size: 13))
                            .frame(width: 30, height: 30)
                            .foregroundStyle(symbol == candidate ? Color(hex: color) : Color.secondary)
                            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(symbol == candidate ? Color(hex: color).opacity(0.2) : Color.primary.opacity(0.05)))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(candidate)
                }
            }

            HStack(spacing: 10) {
                ForEach(Space.palette, id: \.self) { candidate in
                    Button {
                        color = candidate
                    } label: {
                        Circle()
                            .fill(Color(hex: candidate))
                            .frame(width: 18, height: 18)
                            .overlay(Circle()
                                .stroke(Color.primary.opacity(color == candidate ? 0.8 : 0), lineWidth: 2)
                                .padding(-3))
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Toggle("Session séparée", isOn: $separateSession)
                Text("Cookies, connexions et historique propres à cet espace (favoris compris) : "
                     + "un autre compte Google, Teams…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Spacer()
                Button("Annuler") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(request.spaceID == nil ? "Créer" : "Enregistrer", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(trimmed.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 380)
        .onAppear { nameFocused = true }
    }

    private func save() {
        guard !trimmed.isEmpty else { return }
        store.saveSpace(id: request.spaceID, name: trimmed, symbol: symbol, color: color,
                        separateSession: separateSession)
        dismiss()
    }
}
