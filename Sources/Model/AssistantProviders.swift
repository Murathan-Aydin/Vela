import AppKit
import Foundation
import Security
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Où tourne l'assistant : sur ce Mac (Apple Intelligence, Ollama), sur un serveur à toi, ou dans le cloud.
enum AssistantProvider: String, CaseIterable, Identifiable, Codable {
    case apple, ollama, custom, anthropic, openai, gemini, mistral, openrouter

    var id: String { rawValue }

    static let local: [AssistantProvider] = [.apple, .ollama, .custom]
    static let cloud: [AssistantProvider] = [.anthropic, .openai, .gemini, .mistral, .openrouter]

    var name: String {
        switch self {
        case .apple: "Apple Intelligence"
        case .ollama: "Ollama (sur ce Mac)"
        case .custom: "Serveur perso (vLLM, LM Studio…)"
        case .anthropic: "Claude (Anthropic)"
        case .openai: "ChatGPT (OpenAI)"
        case .gemini: "Gemini (Google)"
        case .mistral: "Mistral"
        case .openrouter: "OpenRouter"
        }
    }

    var symbol: String {
        switch self {
        case .apple: "apple.logo"
        case .ollama: "desktopcomputer"
        case .custom: "server.rack"
        default: "cloud"
        }
    }

    var isCloud: Bool { Self.cloud.contains(self) }
    var needsKey: Bool { isCloud }

    /// Adresse de l'API (protocole « compatible OpenAI », sauf Claude et Apple).
    var defaultBaseURL: String {
        switch self {
        case .apple: ""
        case .ollama: "http://localhost:11434/v1"
        case .custom: "http://localhost:1234/v1"
        case .anthropic: "https://api.anthropic.com/v1"
        case .openai: "https://api.openai.com/v1"
        case .gemini: "https://generativelanguage.googleapis.com/v1beta/openai"
        case .mistral: "https://api.mistral.ai/v1"
        case .openrouter: "https://openrouter.ai/api/v1"
        }
    }

    /// Page où créer une clé d'API.
    var keyPage: URL? {
        switch self {
        case .anthropic: URL(string: "https://console.anthropic.com/settings/keys")
        case .openai: URL(string: "https://platform.openai.com/api-keys")
        case .gemini: URL(string: "https://aistudio.google.com/apikey")
        case .mistral: URL(string: "https://console.mistral.ai/api-keys")
        case .openrouter: URL(string: "https://openrouter.ai/keys")
        default: nil
        }
    }

    /// Modèle choisi d'office s'il est dans la liste du service (sinon le premier).
    var preferredModels: [String] {
        switch self {
        case .anthropic: ["claude-opus-5-5"]
        case .openai: ["gpt-5", "gpt-4.1", "gpt-4o"]
        case .gemini: ["gemini-2.5-flash", "gemini-2.5-pro"]
        case .mistral: ["mistral-large-latest", "mistral-medium-latest", "mistral-small-latest"]
        default: []
        }
    }

    /// Texte de page lu par onglet : le modèle d'Apple a un petit contexte (voir `AppleIntelligence.pageCharacters`).
    var pageCharacters: Int { self == .apple ? AppleIntelligence.pageCharacters : 24_000 }

    /// Pied du panneau : où partent tes questions et les pages lues.
    var privacyNote: String {
        switch self {
        case .apple: "Exécuté sur ce Mac par Apple Intelligence · rien ne quitte ton Mac"
        case .ollama: "Exécuté sur ton LLM local · rien ne quitte ton Mac"
        case .custom: "Exécuté sur ton serveur · rien ne quitte ton réseau"
        default: "Envoyé à \(name) avec ta clé · les pages lues partent avec la question"
        }
    }

    /// Garde seulement les modèles de discussion dans la liste d'un service (OpenAI liste aussi la voix, les images…).
    func chatModels(_ ids: [String]) -> [String] {
        let cleaned = ids.map { id in id.hasPrefix("models/") ? String(id.dropFirst(7)) : id }
        let excluded = ["embed", "tts", "whisper", "dall-e", "image", "audio", "realtime", "transcribe",
                        "moderation", "search", "computer-use", "aqa", "imagen", "veo", "ocr"]
        let filtered = cleaned.filter { id in
            let lower = id.lowercased()
            if excluded.contains(where: lower.contains) { return false }
            switch self {
            case .openai: return lower.hasPrefix("gpt") || lower.hasPrefix("chatgpt") || lower.hasPrefix("o1")
                || lower.hasPrefix("o3") || lower.hasPrefix("o4")
            case .gemini: return lower.hasPrefix("gemini")
            default: return true
            }
        }
        return filtered.sorted()
    }
}

// MARK: - Trousseau

/// Clés d'API dans le trousseau macOS (jamais dans les préférences ni sur le disque en clair).
enum AssistantKeychain {
    private static let service = "fr.madev.vela.assistant"

    static func key(for provider: AssistantProvider) -> String {
        var query = base(provider)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    static func setKey(_ key: String, for provider: AssistantProvider) {
        SecItemDelete(base(provider) as CFDictionary)
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var item = base(provider)
        item[kSecValueData as String] = Data(trimmed.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(item as CFDictionary, nil)
    }

    private static func base(_ provider: AssistantProvider) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: provider.rawValue]
    }
}

// MARK: - Apple Intelligence

/// Le modèle d'Apple intégré à macOS (FoundationModels) : rien à installer, tout reste sur le Mac.
enum AppleIntelligence {
    /// nil : disponible ; sinon la raison, à afficher.
    static var unavailableReason: String? {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available: return nil
            case .unavailable(.deviceNotEligible): return "Ce Mac ne prend pas en charge Apple Intelligence."
            case .unavailable(.appleIntelligenceNotEnabled):
                return "Active Apple Intelligence dans Réglages Système > Apple Intelligence et Siri."
            case .unavailable(.modelNotReady): return "Le modèle d'Apple est en cours de téléchargement par macOS."
            case .unavailable: return "Apple Intelligence n'est pas disponible pour le moment."
            }
        }
        #endif
        return "Il faut macOS 26 ou plus récent."
    }

    static var isAvailable: Bool { unavailableReason == nil }

    /// Taille de contexte du modèle d'Apple, en tokens (consignes, questions et réponse comprises).
    static var contextSize: Int? {
        #if canImport(FoundationModels)
        if #available(macOS 26.4, *) { return SystemLanguageModel.default.contextSize }
        if #available(macOS 26.0, *) { return 4_096 }
        #endif
        return nil
    }

    /// Texte de page qui tient dans le contexte du modèle d'Apple (4 096 tokens sous macOS 26, 8 192 sous macOS 27 :
    /// consignes, question et réponse comprises). Environ 3,5 caractères par token en français, par prudence ;
    /// on garde 2 500 tokens pour le reste.
    static var pageCharacters: Int {
        var tokens = 4_096
        #if canImport(FoundationModels)
        if #available(macOS 26.4, *) { tokens = SystemLanguageModel.default.contextSize }
        #endif
        return min(24_000, max(4_000, Int(Double(tokens - 2_500) * 3.5)))
    }

    /// Une réponse en flux. `messages` : les rôles « system », « user », « assistant » du protocole OpenAI.
    @MainActor
    static func stream(_ messages: [[String: String]], onChunk: @escaping (String) -> Void) async throws {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            let instructions = messages.first { message in message["role"] == "system" }?["content"] ?? ""
            let turns = messages.filter { message in message["role"] != "system" }
            // Petit contexte : les derniers échanges seulement, raccourcis, puis la question avec sa page.
            var prompt = ""
            for message in turns.dropLast().suffix(4) {
                let who = message["role"] == "user" ? "Utilisateur" : "Assistant"
                prompt += "\(who) : \(String((message["content"] ?? "").prefix(800)))\n\n"
            }
            prompt += turns.last?["content"] ?? ""
            let session = LanguageModelSession(instructions: instructions)
            var previous = ""
            for try await snapshot in session.streamResponse(to: prompt) {
                try Task.checkCancellation()
                let text = snapshot.content
                if text.hasPrefix(previous) {
                    let chunk = String(text.dropFirst(previous.count))
                    if !chunk.isEmpty { onChunk(chunk) }
                } else {
                    onChunk(text)
                }
                previous = text
            }
            return
        }
        #endif
        throw NSError(domain: "Assistant", code: 1,
                      userInfo: [NSLocalizedDescriptionKey: unavailableReason ?? "Apple Intelligence indisponible"])
    }
}

// MARK: - Ollama : installation et modèles

/// Installe Ollama depuis son site officiel, le lance, et télécharge un modèle adapté à la mémoire du Mac.
@MainActor
final class OllamaManager: NSObject, ObservableObject {
    enum State: Equatable {
        case checking
        case notInstalled
        /// Installé mais arrêté.
        case stopped
        case running
        case downloading(Double)
        case installing
        case starting
        case failed(String)
    }

    struct Pull: Equatable {
        var model: String
        var status: String
        var progress: Double?
    }

    struct Recommendation {
        let model: String
        let size: String
        let reason: String
    }

    static let shared = OllamaManager()
    static let downloadURL = URL(string: "https://ollama.com/download/Ollama-darwin.zip")!
    private static let api = URL(string: "http://localhost:11434")!

    @Published private(set) var state: State = .checking
    /// L'assistant, pour qu'il recharge sa liste de modèles quand Ollama démarre ou que ses modèles changent
    /// (sinon « Ollama prêt · 5 modèles » d'un côté, « Aucun modèle trouvé » de l'autre).
    weak var assistant: Assistant?
    @Published private(set) var installedModels: [String] = []
    @Published private(set) var pull: Pull?
    @Published private(set) var pullError: String?

    /// Modèle conseillé selon la mémoire du Mac (il doit tenir en mémoire avec le reste).
    static var recommendation: Recommendation {
        let memory = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824
        switch memory {
        case ..<12: return Recommendation(model: "llama3.2:3b", size: "2 Go", reason: "léger, pour \(Int(memory)) Go de mémoire")
        case ..<24: return Recommendation(model: "gemma3:4b", size: "3,3 Go", reason: "équilibré pour \(Int(memory)) Go de mémoire")
        case ..<48: return Recommendation(model: "gemma3:12b", size: "8 Go", reason: "très bon pour \(Int(memory)) Go de mémoire")
        default: return Recommendation(model: "gemma3:27b", size: "17 Go", reason: "le plus capable pour \(Int(memory)) Go de mémoire")
        }
    }

    private static var appLocations: [URL] {
        [URL(fileURLWithPath: "/Applications/Ollama.app"),
         FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications/Ollama.app")]
    }

    /// Ollama installé par Homebrew (sans l'app) : on le lance avec « ollama serve ».
    private static var commandLocations: [String] { ["/opt/homebrew/bin/ollama", "/usr/local/bin/ollama"] }

    // MARK: État

    func refresh() async {
        if let models = await Self.tags() {
            setRunning(models)
        } else if Self.appLocations.contains(where: { url in FileManager.default.fileExists(atPath: url.path) })
                    || Self.commandLocations.contains(where: FileManager.default.isExecutableFile) {
            state = .stopped
        } else {
            state = .notInstalled
        }
    }

    /// Ollama répond : on note ses modèles, et l'assistant recharge les siens s'il utilise Ollama et que quelque chose
    /// a changé (Ollama vient de démarrer, ou un modèle a été ajouté ou retiré).
    private func setRunning(_ models: [String]) {
        let changed = state != .running || installedModels != models
        installedModels = models
        state = .running
        guard changed, let assistant, assistant.provider == .ollama else { return }
        Task { await assistant.refreshModels() }
    }

    private static func tags() async -> [String]? {
        var request = URLRequest(url: api.appendingPathComponent("api/tags"), timeoutInterval: 2)
        request.httpMethod = "GET"
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let list = try? JSONDecoder().decode(Tags.self, from: data) else { return nil }
        return list.models.map(\.name).sorted()
    }

    private struct Tags: Decodable {
        struct Model: Decodable { let name: String }
        let models: [Model]
    }

    // MARK: Installation

    /// Télécharge l'app officielle, vérifie sa signature (Gatekeeper), la range dans Applications et la lance.
    func install() async {
        do {
            state = .downloading(0)
            let archive = try await download(Self.downloadURL)
            state = .installing
            let destination = try installApp(from: archive)
            try? FileManager.default.removeItem(at: archive)
            try await launch(app: destination)
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    /// Lance Ollama s'il est installé mais arrêté.
    func start() async {
        do {
            if let app = Self.appLocations.first(where: { url in FileManager.default.fileExists(atPath: url.path) }) {
                try await launch(app: app)
            } else if let command = Self.commandLocations.first(where: FileManager.default.isExecutableFile) {
                state = .starting
                let process = Process()
                process.executableURL = URL(fileURLWithPath: command)
                process.arguments = ["serve"]
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                try process.run()
                try await waitUntilRunning()
            }
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    private func launch(app: URL) async throws {
        state = .starting
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        _ = try await NSWorkspace.shared.openApplication(at: app, configuration: configuration)
        try await waitUntilRunning()
    }

    private func waitUntilRunning() async throws {
        for _ in 0..<60 {
            if let models = await Self.tags() {
                setRunning(models)
                return
            }
            try await Task.sleep(for: .milliseconds(500))
        }
        throw NSError(domain: "Ollama", code: 2, userInfo: [NSLocalizedDescriptionKey: "Ollama ne répond pas après son lancement."])
    }

    private var downloadContinuation: CheckedContinuation<URL, Error>?

    private func download(_ url: URL) async throws -> URL {
        let session = URLSession(configuration: .default, delegate: self, delegateQueue: .main)
        defer { session.finishTasksAndInvalidate() }
        return try await withCheckedThrowingContinuation { continuation in
            downloadContinuation = continuation
            session.downloadTask(with: url).resume()
        }
    }

    private func installApp(from archive: URL) throws -> URL {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("vela-ollama-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        try run("/usr/bin/ditto", ["-x", "-k", archive.path, work.path])
        let app = work.appendingPathComponent("Ollama.app")
        guard FileManager.default.fileExists(atPath: app.path) else {
            throw NSError(domain: "Ollama", code: 3, userInfo: [NSLocalizedDescriptionKey: "Archive inattendue : Ollama.app absent."])
        }
        // Signature valide et app notarisée par Apple : sinon on n'installe rien.
        try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path])
        try run("/usr/sbin/spctl", ["--assess", "--type", "execute", app.path])

        let applications = URL(fileURLWithPath: "/Applications")
        let folder = FileManager.default.isWritableFile(atPath: applications.path)
            ? applications : FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let destination = folder.appendingPathComponent("Ollama.app")
        if FileManager.default.fileExists(atPath: destination.path) { try FileManager.default.removeItem(at: destination) }
        try FileManager.default.moveItem(at: app, to: destination)
        return destination
    }

    private func run(_ tool: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw NSError(domain: "Ollama", code: Int(process.terminationStatus), userInfo: [
                NSLocalizedDescriptionKey: "Vérification refusée (\((tool as NSString).lastPathComponent)) : l'app téléchargée n'est pas installée."
            ])
        }
    }

    // MARK: Modèles

    /// Télécharge un modèle (POST /api/pull), avec la progression.
    func pullModel(_ name: String) async -> Bool {
        pullError = nil
        pull = Pull(model: name, status: "Préparation…", progress: nil)
        defer { pull = nil }
        var request = URLRequest(url: Self.api.appendingPathComponent("api/pull"), timeoutInterval: 3_600)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["model": name, "stream": true])
        do {
            let (bytes, response) = try await URLSession.shared.bytes(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            for try await line in bytes.lines {
                guard let data = line.data(using: .utf8),
                      let event = try? JSONDecoder().decode(PullEvent.self, from: data) else { continue }
                if let error = event.error { throw NSError(domain: "Ollama", code: 4, userInfo: [NSLocalizedDescriptionKey: error]) }
                var progress: Double?
                if let total = event.total, total > 0 { progress = Double(event.completed ?? 0) / Double(total) }
                pull = Pull(model: name, status: Self.describe(event.status), progress: progress)
                if event.status == "success" { break }
            }
            await refresh()
            return installedModels.contains { model in model == name || model.hasPrefix(name + ":") }
        } catch {
            pullError = error.localizedDescription
            return false
        }
    }

    private static func describe(_ status: String?) -> String {
        guard let status else { return "Téléchargement…" }
        if status.hasPrefix("pulling") { return "Téléchargement…" }
        if status.contains("verifying") { return "Vérification…" }
        if status.contains("writing") { return "Installation…" }
        if status == "success" { return "Prêt" }
        return status
    }

    private struct PullEvent: Decodable {
        let status: String?
        let total: Int64?
        let completed: Int64?
        let error: String?
    }
}

extension OllamaManager: URLSessionDownloadDelegate {
    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                                didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                                totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let progress = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        MainActor.assumeIsolated { self.state = .downloading(progress) }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                                didFinishDownloadingTo location: URL) {
        // Le fichier temporaire disparaît au retour : on le déplace tout de suite.
        let kept = FileManager.default.temporaryDirectory.appendingPathComponent("Ollama-\(UUID().uuidString).zip")
        let result: Result<URL, Error> = Result { try FileManager.default.moveItem(at: location, to: kept); return kept }
        MainActor.assumeIsolated {
            downloadContinuation?.resume(with: result)
            downloadContinuation = nil
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        MainActor.assumeIsolated {
            downloadContinuation?.resume(throwing: error)
            downloadContinuation = nil
        }
    }
}
