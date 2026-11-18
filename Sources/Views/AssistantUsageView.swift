import SwiftUI

/// Petit indicateur d'usage dans la barre du panneau : tokens de la conversation (et coût pour Claude),
/// avec le détail au clic : remplissage du contexte, aujourd'hui, ce mois-ci.
struct AssistantUsageChip: View {
    @ObservedObject var assistant: Assistant
    @ObservedObject var usage: AssistantUsage
    @State private var open = false

    var body: some View {
        Button { open.toggle() } label: {
            HStack(spacing: 4) {
                if let fill = contextFill {
                    ContextRing(fraction: fill).frame(width: 11, height: 11)
                } else {
                    Image(systemName: "gauge.with.dots.needle.33percent").font(.system(size: 10))
                }
                Text(label).monospacedDigit()
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 7)
            .frame(height: 22)
            .background(Capsule().fill(Color.primary.opacity(0.05)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("Usage de l'assistant")
        .popover(isPresented: $open, arrowEdge: .bottom) {
            UsageDetails(assistant: assistant, usage: usage)
                .opaquePopoverBackground()
        }
    }

    private var label: String {
        let tokens = usage.conversation.total
        let prefix = usage.conversation.estimated ? "≈ " : ""
        guard let provider = assistant.provider else { return "—" }
        if let cost = AssistantUsage.cost(usage.conversation, provider: provider, model: assistant.model), tokens > 0 {
            return prefix + tokens.compactTokens + " · " + Self.dollars(cost)
        }
        return prefix + tokens.compactTokens
    }

    /// Part du contexte occupée par la dernière question (quand la taille du contexte est connue).
    private var contextFill: Double? {
        guard let provider = assistant.provider, let last = usage.lastRequest,
              let size = AssistantUsage.contextSize(provider: provider, model: assistant.model), size > 0 else { return nil }
        return min(1, Double(last.total) / Double(size))
    }

    static func dollars(_ value: Double) -> String {
        value < 0.01 ? "< 0,01 $" : value.formatted(.number.precision(.fractionLength(2))) + " $"
    }
}

private struct ContextRing: View {
    let fraction: Double

    var body: some View {
        ZStack {
            Circle().stroke(Color.primary.opacity(0.15), lineWidth: 2)
            Circle()
                .trim(from: 0, to: fraction)
                .stroke(fraction > 0.85 ? Color.orange : AssistantPanel.violet,
                        style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
    }
}

private struct UsageDetails: View {
    @ObservedObject var assistant: Assistant
    @ObservedObject var usage: AssistantUsage

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Usage de l'assistant").font(.system(size: 13, weight: .semibold))

            if let provider = assistant.provider {
                section("Cette conversation") {
                    row(provider.name + " · " + assistant.model, usage.conversation, provider: provider, model: assistant.model)
                    if let last = usage.lastRequest,
                       let size = AssistantUsage.contextSize(provider: provider, model: assistant.model) {
                        let fraction = min(1, Double(last.total) / Double(size))
                        VStack(alignment: .leading, spacing: 3) {
                            ProgressView(value: fraction).tint(fraction > 0.85 ? .orange : AssistantPanel.violet)
                            Text("Contexte : \(last.total.compactTokens) sur \(size.compactTokens) tokens"
                                 + (provider == .apple ? " (page, question et réponse comprises)" : ""))
                                .font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                    }
                }
            }

            section("Aujourd'hui") { totals(since: Calendar.current.startOfDay(for: Date())) }
            section("Ce mois-ci") {
                totals(since: Calendar.current.dateInterval(of: .month, for: Date())?.start ?? Date())
            }

            Text(note)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(width: 330)
    }

    private var note: String {
        switch assistant.provider {
        case .apple?: "Apple Intelligence : gratuit, sans quota ; tokens estimés (≈ 4 caractères par token)."
        case .ollama?, .custom?: "Sur ton matériel : gratuit, sans quota. Tokens comptés par le serveur."
        case .anthropic?: "Coût estimé d'après les tarifs publics de l'API Claude ; la facture fait foi (console.anthropic.com)."
        case let provider?: "Tokens comptés par \(provider.name). Coût non estimé : consulte le tableau de bord du service."
        case nil: "Aucun assistant choisi."
        }
    }

    @ViewBuilder
    private func totals(since start: Date) -> some View {
        let list = usage.totals(since: start)
        if list.isEmpty {
            Text("Rien pour l'instant").font(.system(size: 12)).foregroundStyle(.secondary)
        } else {
            ForEach(list, id: \.key) { entry in
                let parts = AssistantUsage.split(entry.key)
                if let provider = parts.provider {
                    row(provider.name + " · " + parts.model, entry.usage, provider: provider, model: parts.model)
                }
            }
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title.uppercased()).font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
            content()
        }
    }

    private func row(_ name: String, _ tokens: TokenUsage, provider: AssistantProvider, model: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(name).font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 1) {
                Text((tokens.estimated ? "≈ " : "") + "\(tokens.input.compactTokens) ↑  \(tokens.output.compactTokens) ↓")
                    .font(.system(size: 11)).monospacedDigit()
                if let cost = AssistantUsage.cost(tokens, provider: provider, model: model) {
                    Text(AssistantUsageChip.dollars(cost)).font(.system(size: 11, weight: .semibold)).monospacedDigit()
                } else if !provider.isCloud {
                    Text("gratuit").font(.system(size: 10.5)).foregroundStyle(.secondary)
                }
            }
        }
    }
}
