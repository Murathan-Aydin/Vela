import Foundation

/// Messagerie native, comme dans Chrome : une extension (ex. 1Password) parle à un programme du Mac
/// (ex. « 1Password-BrowserSupport »). Le programme se déclare dans un petit fichier JSON
/// (« NativeMessagingHosts/<nom>.json ») qui donne son chemin et les extensions autorisées.
///
/// Protocole : le navigateur lance le programme avec l'origine de l'extension en argument
/// (« chrome-extension://<id>/ »), puis chaque message est un JSON précédé de sa taille (4 octets).
/// Journal des extensions : ~/Library/Application Support/Vela/extensions.log
/// (erreurs des extensions, connexions aux programmes natifs, type des messages — jamais leur contenu).
enum ExtensionLog {
    static var file: URL { SessionStore.directory.appendingPathComponent("extensions.log") }
    private static let queue = DispatchQueue(label: "vela.extension-log")

    static func write(_ line: String) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        let text = "\(stamp)  \(line)\n"
        queue.async {
            let url = file
            if let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int, size > 1_000_000 {
                try? FileManager.default.removeItem(at: url)
            }
            if let handle = try? FileHandle(forWritingTo: url) {
                handle.seekToEndOfFile()
                handle.write(Data(text.utf8))
                try? handle.close()
            } else {
                try? Data(text.utf8).write(to: url)
            }
        }
    }

    /// Résumé d'un message : ses clés et son type, pas son contenu.
    /// Les notifications d'état de 1Password (ex. refus du navigateur) sont gardées en entier : elles ne contiennent pas de secret.
    static func summary(_ message: Any) -> String {
        guard let dict = message as? [String: Any] else { return String(describing: type(of: message)) }
        var text = "{" + dict.keys.sorted().joined(separator: ",") + "}"
        if let type = dict["type"] as? String { text += " type=\(type)" }
        if (dict["type"] as? String)?.hasPrefix("Notification") == true,
           let content = dict["content"], let data = try? JSONSerialization.data(withJSONObject: content),
           data.count < 600 {
            text += " " + String(decoding: data, as: UTF8.self)
        }
        return text
    }
}

enum NativeMessaging {
    struct Host {
        var name: String
        var path: String
        var allowedOrigins: [String]
    }

    /// Dossiers où les apps déclarent leurs programmes pour Chrome et ses dérivés.
    private static var directories: [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let support = home.appendingPathComponent("Library/Application Support", isDirectory: true)
        return [
            "Google/Chrome/NativeMessagingHosts",
            "Chromium/NativeMessagingHosts",
            "Microsoft Edge/NativeMessagingHosts",
            "BraveSoftware/Brave-Browser/NativeMessagingHosts",
            "Arc/User Data/NativeMessagingHosts",
            "Dia/User Data/NativeMessagingHosts",
            "Vivaldi/NativeMessagingHosts"
        ].map { support.appendingPathComponent($0, isDirectory: true) }
        + [URL(fileURLWithPath: "/Library/Google/Chrome/NativeMessagingHosts", isDirectory: true)]
    }

    /// Programme déclaré sous ce nom, s'il autorise l'extension.
    static func host(named name: String, origin: String) -> Host? {
        // Le nom vient de l'extension : on refuse tout ce qui pourrait sortir du dossier.
        guard !name.isEmpty, name.allSatisfy({ c in c.isLetter || c.isNumber || c == "." || c == "_" || c == "-" }) else {
            return nil
        }
        for directory in directories {
            let file = directory.appendingPathComponent(name + ".json")
            guard let data = try? Data(contentsOf: file),
                  let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let path = json["path"] as? String,
                  (json["type"] as? String ?? "stdio") == "stdio" else { continue }
            let origins = json["allowed_origins"] as? [String] ?? []
            guard origins.contains(origin) else { continue }
            let resolved = path.hasPrefix("/") ? path : directory.appendingPathComponent(path).path
            guard FileManager.default.isExecutableFile(atPath: resolved) else { continue }
            return Host(name: name, path: resolved, allowedOrigins: origins)
        }
        return nil
    }

    /// Une connexion ouverte avec un programme natif.
    final class Connection {
        private let process = Process()
        private let input = Pipe()
        private let output = Pipe()
        private var buffer = Data()
        private let queue = DispatchQueue(label: "vela.native-messaging")

        /// Appelés sur le fil principal.
        var onMessage: ((Any) -> Void)?
        var onExit: ((Int32) -> Void)?

        init(host: Host, origin: String) {
            process.executableURL = URL(fileURLWithPath: host.path)
            process.arguments = [origin]
            process.standardInput = input
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            let name = host.name
            process.terminationHandler = { [weak self] p in
                ExtensionLog.write("programme natif \(name) terminé, code \(p.terminationStatus)")
                let status = p.terminationStatus
                DispatchQueue.main.async { self?.onExit?(status) }
            }
            output.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let chunk = handle.availableData
                guard !chunk.isEmpty, let self else { return }
                self.queue.async { self.receive(chunk) }
            }
        }

        func start() throws {
            try process.run()
            ExtensionLog.write("programme natif lancé : \(process.executableURL?.lastPathComponent ?? "?") \(process.arguments ?? [])")
        }

        func send(_ message: Any) {
            ExtensionLog.write("  extension → programme : \(ExtensionLog.summary(message))")
            guard process.isRunning,
                  let data = try? JSONSerialization.data(withJSONObject: message, options: [.fragmentsAllowed]) else { return }
            var length = UInt32(data.count).littleEndian
            let frame = Data(bytes: &length, count: 4) + data
            queue.async { [input] in try? input.fileHandleForWriting.write(contentsOf: frame) }
        }

        func close() {
            output.fileHandleForReading.readabilityHandler = nil
            if process.isRunning { process.terminate() }
        }

        private func receive(_ chunk: Data) {
            buffer.append(chunk)
            while buffer.count >= 4 {
                let length = Int(buffer.prefix(4).withUnsafeBytes { raw in UInt32(littleEndian: raw.loadUnaligned(as: UInt32.self)) })
                // Chrome limite les messages venant du programme à 1 Mo.
                guard length <= 1_048_576 else { close(); return }
                guard buffer.count >= 4 + length else { return }
                let body = buffer.subdata(in: buffer.startIndex + 4 ..< buffer.startIndex + 4 + length)
                buffer.removeFirst(4 + length)
                if let message = try? JSONSerialization.jsonObject(with: body, options: [.fragmentsAllowed]) {
                    ExtensionLog.write("  programme → extension : \(ExtensionLog.summary(message))")
                    DispatchQueue.main.async { [weak self] in self?.onMessage?(message) }
                }
            }
        }
    }
}
