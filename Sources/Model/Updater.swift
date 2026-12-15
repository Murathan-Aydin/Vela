import AppKit

/// Mises à jour : la dernière version publiée sur GitHub (Releases du dépôt), comparée à celle de l'app.
///
/// Une version se publie en créant une Release dont l'étiquette est le numéro (« v1.1 » ou « 1.1 ») et qui
/// contient le .dmg en pièce jointe. Vela la télécharge, vérifie qu'elle est signée par la même équipe
/// (même certificat Developer ID), remplace l'app en place puis se relance.
@MainActor
final class Updater: ObservableObject {
    static let shared = Updater()

    nonisolated static let repository = "Murathan-Aydin/Vela"
    static let autoCheckKey = "updates.autoCheck"
    static let autoInstallKey = "updates.autoInstall"
    private static let lastCheckKey = "updates.lastCheck"

    struct Release: Equatable {
        var version: String
        var notes: String
        var dmg: URL
        var page: URL
    }

    enum State: Equatable {
        case idle
        case checking
        case upToDate
        case available(Release)
        case downloading
        case installing
        case failed(String)
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var lastCheck: Date? = UserDefaults.standard.object(forKey: lastCheckKey) as? Date

    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    static var autoCheck: Bool { UserDefaults.standard.object(forKey: autoCheckKey) as? Bool ?? true }
    static var autoInstall: Bool { UserDefaults.standard.bool(forKey: autoInstallKey) }

    /// Au lancement : une recherche par jour au plus, si l'option est active.
    func checkAtLaunchIfNeeded() {
        guard Self.autoCheck else { return }
        if let lastCheck, Date().timeIntervalSince(lastCheck) < 24 * 3600 { return }
        Task {
            await check(userInitiated: false)
            if case .available = state, Self.autoInstall { await install() }
        }
    }

    /// Cherche la dernière version. `userInitiated` : affiche une fenêtre avec le résultat.
    func check(userInitiated: Bool) async {
        state = .checking
        do {
            let release = try await Self.fetchLatest()
            lastCheck = Date()
            UserDefaults.standard.set(lastCheck, forKey: Self.lastCheckKey)
            if let release, Self.isNewer(release.version, than: Self.currentVersion) {
                state = .available(release)
                if userInitiated || !Self.autoInstall { promptInstall(release) }
            } else {
                state = .upToDate
                if userInitiated {
                    alert("Vela est à jour", detail: "Version \(Self.currentVersion), la plus récente.")
                }
            }
        } catch {
            state = .failed(error.localizedDescription)
            if userInitiated { alert("Recherche impossible", detail: error.localizedDescription) }
        }
    }

    /// Télécharge le .dmg, vérifie sa signature, remplace l'app et relance.
    func install() async {
        guard case .available(let release) = state else { return }
        state = .downloading
        do {
            let (file, _) = try await URLSession.shared.download(from: release.dmg)
            state = .installing
            try await Task.detached { try Self.replaceApp(withDMG: file) }.value
            Self.relaunch()
        } catch {
            state = .failed(error.localizedDescription)
            alert("Mise à jour impossible", detail: error.localizedDescription
                  + "\n\nTu peux la télécharger à la main depuis la page de la version.")
            NSWorkspace.shared.open(release.page)
        }
    }

    // MARK: - GitHub

    private struct GitHubRelease: Decodable {
        struct Asset: Decodable {
            var name: String
            var browser_download_url: URL
        }
        var tag_name: String
        var body: String?
        var html_url: URL
        var draft: Bool
        var prerelease: Bool
        var assets: [Asset]
    }

    nonisolated private static func fetchLatest() async throws -> Release? {
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Vela/\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") ?? "")",
                         forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 20
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 { return nil }   // aucune version publiée
        guard status == 200 else { throw UpdateError("Le serveur des mises à jour a répondu \(status).") }
        let release = try JSONDecoder().decode(GitHubRelease.self, from: data)
        guard !release.draft, !release.prerelease,
              let dmg = release.assets.first(where: { $0.name.lowercased().hasSuffix(".dmg") }) else { return nil }
        let version = release.tag_name.hasPrefix("v") ? String(release.tag_name.dropFirst()) : release.tag_name
        return Release(version: version, notes: release.body ?? "", dmg: dmg.browser_download_url,
                       page: release.html_url)
    }

    /// « 1.10 » est plus récent que « 1.9 » ; « 1.1 » égale « 1.1.0 ».
    nonisolated static func isNewer(_ candidate: String, than current: String) -> Bool {
        let a = candidate.split(separator: ".").map { Int($0) ?? 0 }
        let b = current.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    // MARK: - Installation

    nonisolated private static func replaceApp(withDMG dmg: URL) throws {
        let mount = FileManager.default.temporaryDirectory.appendingPathComponent("vela-update-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
        try run("/usr/bin/hdiutil", ["attach", dmg.path, "-nobrowse", "-readonly", "-noautoopen",
                                     "-mountpoint", mount.path])
        defer { _ = try? run("/usr/bin/hdiutil", ["detach", mount.path, "-force"]) }

        let newApp = mount.appendingPathComponent("Vela.app")
        guard FileManager.default.fileExists(atPath: newApp.path) else {
            throw UpdateError("Le .dmg ne contient pas Vela.app.")
        }
        // Même équipe de signature que l'app installée : on n'installe rien d'autre.
        try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", newApp.path])
        guard let mine = teamIdentifier(of: Bundle.main.bundleURL),
              teamIdentifier(of: newApp) == mine else {
            throw UpdateError("La signature de la nouvelle version ne correspond pas à celle de Vela.")
        }

        // Copie à côté, puis échange : l'app en cours reste intacte si la copie échoue.
        let current = Bundle.main.bundleURL
        let staged = current.deletingLastPathComponent().appendingPathComponent(".Vela-update.app")
        try? FileManager.default.removeItem(at: staged)
        try run("/usr/bin/ditto", [newApp.path, staged.path])
        _ = try FileManager.default.replaceItemAt(current, withItemAt: staged)
    }

    nonisolated private static func teamIdentifier(of app: URL) -> String? {
        guard let output = try? run("/usr/bin/codesign", ["-dv", app.path]) else { return nil }
        return output.split(separator: "\n")
            .first { $0.hasPrefix("TeamIdentifier=") }
            .map { String($0.dropFirst("TeamIdentifier=".count)) }
            .flatMap { $0 == "not set" ? nil : $0 }
    }

    @discardableResult
    nonisolated private static func run(_ tool: String, _ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let output = String(decoding: data, as: UTF8.self)
        guard process.terminationStatus == 0 else {
            throw UpdateError("\((tool as NSString).lastPathComponent) a échoué : \(output.prefix(300))")
        }
        return output
    }

    /// Relance la nouvelle version une fois celle-ci fermée.
    private static func relaunch() {
        let path = Bundle.main.bundlePath
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "while kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do sleep 0.2; done; open \"$0\"", path]
        try? process.run()
        NSApp.terminate(nil)
    }

    // MARK: - Fenêtres

    private func promptInstall(_ release: Release) {
        let alert = NSAlert()
        alert.messageText = "Vela \(release.version) est disponible"
        let notes = release.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        alert.informativeText = "Tu as la version \(Self.currentVersion)."
            + (notes.isEmpty ? "" : "\n\nNouveautés :\n" + String(notes.prefix(800)))
        alert.addButton(withTitle: "Installer et relancer")
        alert.addButton(withTitle: "Plus tard")
        alert.addButton(withTitle: "Voir la version")
        switch alert.runModal() {
        case .alertFirstButtonReturn: Task { await install() }
        case .alertThirdButtonReturn: NSWorkspace.shared.open(release.page)
        default: break
        }
    }

    private func alert(_ message: String, detail: String) {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = detail
        alert.runModal()
    }
}

struct UpdateError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
