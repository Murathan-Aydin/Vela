import Foundation

/// Une conversation gardée dans l'historique de l'assistant.
struct AssistantConversation: Identifiable, Codable, Equatable {
    var id = UUID()
    var title: String
    var date: Date
    var provider: String
    var model: String
    var messages: [AssistantMessage]
}

/// Historique des conversations de l'assistant, gardé sur ce Mac seulement
/// (~/Library/Application Support/Vela/assistant-history.json). Les services cloud ne donnent pas accès, par leur
/// API, à l'historique de leurs sites : l'historique de Vela est donc le même quel que soit le fournisseur.
@MainActor
final class AssistantHistory: ObservableObject {
    static let enabledKey = "assistant.keepHistory"
    static let maxConversations = 300
    private static let file = "assistant-history.json"

    @Published private(set) var conversations: [AssistantConversation] = []

    static var isEnabled: Bool {
        UserDefaults.standard.register(defaults: [enabledKey: true])
        return UserDefaults.standard.bool(forKey: enabledKey)
    }

    init() {
        conversations = SessionStore.read(Self.file) ?? []
    }

    /// Enregistre (ou met à jour) une conversation, en tête de liste.
    func save(id: UUID, messages: [AssistantMessage], provider: AssistantProvider?, model: String) {
        guard Self.isEnabled else { return }
        let kept = messages.filter { message in !message.failed && !message.text.isEmpty }
        guard let first = kept.first(where: { message in message.role == .user }) else { return }
        let title = first.text
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespaces)
        var conversation = AssistantConversation(id: id, title: String(title.prefix(80)), date: Date(),
                                                 provider: provider?.name ?? "", model: model, messages: kept)
        if let index = conversations.firstIndex(where: { other in other.id == id }) {
            conversation.title = conversations[index].title
            conversations.remove(at: index)
        }
        conversations.insert(conversation, at: 0)
        if conversations.count > Self.maxConversations { conversations.removeLast(conversations.count - Self.maxConversations) }
        write()
    }

    func delete(_ id: UUID) {
        conversations.removeAll { conversation in conversation.id == id }
        write()
    }

    func clear() {
        conversations = []
        write()
    }

    private func write() {
        SessionStore.write(conversations, Self.file)
    }
}
