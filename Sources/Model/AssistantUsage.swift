import Foundation

/// Tokens d'une requête (ou d'un total). `estimated` : compté par Vela (≈ 4 caractères par token), faute de chiffre
/// renvoyé par le modèle (Apple Intelligence).
struct TokenUsage: Codable, Equatable {
    var input = 0
    var output = 0
    var estimated = false

    var total: Int { input + output }

    static func + (lhs: Self, rhs: Self) -> Self {
        TokenUsage(input: lhs.input + rhs.input, output: lhs.output + rhs.output,
                   estimated: lhs.estimated || rhs.estimated)
    }

    static func estimate(input: String, output: String) -> Self {
        TokenUsage(input: max(1, input.count / 4), output: max(1, output.count / 4), estimated: true)
    }
}

/// Usage de l'assistant : par conversation, par jour et par mois, par modèle. Gardé sur ce Mac
/// (Application Support/Vela/assistant-usage.json).
@MainActor
final class AssistantUsage: ObservableObject {
    private static let file = "assistant-usage.json"

    /// Jour (aaaa-mm-jj) → « fournisseur · modèle » → tokens.
    @Published private(set) var days: [String: [String: TokenUsage]] = [:]
    /// Conversation affichée dans le panneau.
    @Published private(set) var conversation = TokenUsage()
    /// Dernière question de la conversation : ce qu'elle a occupé dans le contexte du modèle.
    @Published private(set) var lastRequest: TokenUsage?

    init() {
        days = SessionStore.read(Self.file) ?? [:]
    }

    func record(_ usage: TokenUsage, provider: AssistantProvider, model: String, inConversation: Bool) {
        let key = Self.key(provider: provider, model: model)
        let day = Self.dayFormatter.string(from: Date())
        days[day, default: [:]][key, default: TokenUsage()] = days[day, default: [:]][key, default: TokenUsage()] + usage
        if inConversation {
            conversation = conversation + usage
            lastRequest = usage
        }
        // Un an d'historique suffit.
        if days.count > 400, let oldest = days.keys.sorted().first { days[oldest] = nil }
        SessionStore.write(days, Self.file)
    }

    func resetConversation(_ usage: TokenUsage = TokenUsage()) {
        conversation = usage
        lastRequest = nil
    }

    // MARK: - Lecture

    /// Totaux par modèle depuis `start` (jour inclus).
    func totals(since start: Date) -> [(key: String, usage: TokenUsage)] {
        let from = Self.dayFormatter.string(from: start)
        var result: [String: TokenUsage] = [:]
        for (day, models) in days where day >= from {
            for (key, usage) in models { result[key, default: TokenUsage()] = result[key, default: TokenUsage()] + usage }
        }
        return result.sorted { lhs, rhs in lhs.value.total > rhs.value.total }.map { (key: $0.key, usage: $0.value) }
    }

    static func key(provider: AssistantProvider, model: String) -> String {
        "\(provider.rawValue)|\(model)"
    }

    static func split(_ key: String) -> (provider: AssistantProvider?, model: String) {
        let parts = key.split(separator: "|", maxSplits: 1).map(String.init)
        return (AssistantProvider(rawValue: parts.first ?? ""), parts.count > 1 ? parts[1] : "")
    }

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    // MARK: - Coût

    /// Prix en dollars par million de tokens (entrée, sortie) : tarifs publiés par Anthropic pour l'API Claude.
    /// Les autres services ne sont pas chiffrés (Vela ne connaît pas leurs tarifs) ; le local est gratuit.
    static func price(provider: AssistantProvider, model: String) -> (input: Double, output: Double)? {
        guard provider == .anthropic else { return nil }
        let table: [(prefix: String, input: Double, output: Double)] = [
            ("claude-fable-5", 10, 50), ("claude-mythos-5", 10, 50),
            ("claude-opus-5-5", 4, 20), ("claude-opus-5", 5, 25), ("claude-opus-4", 5, 25),
            ("claude-sonnet-5", 2, 10), ("claude-sonnet-4-6", 3, 15),
            ("claude-haiku-5-5", 0.10, 0.50), ("claude-haiku-4-5", 1, 5)
        ]
        guard let row = table.first(where: { row in model.hasPrefix(row.prefix) }) else { return nil }
        return (row.input, row.output)
    }

    static func cost(_ usage: TokenUsage, provider: AssistantProvider, model: String) -> Double? {
        guard let price = price(provider: provider, model: model) else { return nil }
        return (Double(usage.input) * price.input + Double(usage.output) * price.output) / 1_000_000
    }

    /// Taille de contexte du modèle (tokens), quand Vela la connaît.
    static func contextSize(provider: AssistantProvider, model: String) -> Int? {
        switch provider {
        case .apple:
            return AppleIntelligence.contextSize
        case .anthropic:
            return model.hasPrefix("claude-haiku-4-5") ? 200_000 : 1_000_000
        default:
            return nil
        }
    }
}

extension Int {
    /// 1 234 → « 1,2 k », 1 234 567 → « 1,2 M ».
    var compactTokens: String {
        switch self {
        case ..<1_000: return "\(self)"
        case ..<1_000_000: return (Double(self) / 1_000).formatted(.number.precision(.fractionLength(1))) + " k"
        default: return (Double(self) / 1_000_000).formatted(.number.precision(.fractionLength(1))) + " M"
        }
    }
}
