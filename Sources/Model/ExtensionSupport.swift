import CryptoKit
import Foundation

/// Outils pour faire tourner des extensions Chrome dans WebKit.
enum ExtensionSupport {

    // MARK: - Identifiant Chrome

    /// Identifiant Chrome d'une extension, calculé depuis la clé publique de son manifeste (« key ») :
    /// les 16 premiers octets du SHA-256, écrits avec les lettres a à p.
    /// Les programmes natifs (1Password…) n'acceptent que cet identifiant officiel.
    static func chromeID(manifestAt folder: URL) -> String? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("manifest.json")),
              let manifest = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let key = manifest["key"] as? String,
              let der = Data(base64Encoded: key.replacingOccurrences(of: "\n", with: "")) else { return nil }
        let letters = Array("abcdefghijklmnop")
        return SHA256.hash(data: der).prefix(16).map { byte in
            String([letters[Int(byte >> 4)], letters[Int(byte & 0x0F)]])
        }.joined()
    }

    static func isChromeID(_ text: String) -> Bool {
        text.count == 32 && text.allSatisfy { c in ("a"..."p").contains(c) }
    }

    // MARK: - Adaptation à WebKit

    /// Ajoute vela-shim.js à l'extension (dossier copié dans Vela, jamais l'original) :
    /// avant l'arrière-plan, les scripts de contenu et chaque page HTML de l'extension.
    static func patch(_ folder: URL) throws {
        let fm = FileManager.default
        let manifestURL = folder.appendingPathComponent("manifest.json")
        let data = try Data(contentsOf: manifestURL)
        guard var manifest = (try JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
        try shim.write(to: folder.appendingPathComponent("vela-shim.js"), atomically: true, encoding: .utf8)

        // Arrière-plan
        if var background = manifest["background"] as? [String: Any] {
            if let worker = background["service_worker"] as? String, worker != "vela-background.js" {
                let path = "/" + worker.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                let wrapper = background["type"] as? String == "module"
                    ? "import '/vela-shim.js';\nimport '\(path)';\n"
                    : "importScripts('/vela-shim.js', '\(path)');\n"
                try wrapper.write(to: folder.appendingPathComponent("vela-background.js"), atomically: true, encoding: .utf8)
                background["service_worker"] = "vela-background.js"
            } else if var scripts = background["scripts"] as? [String], scripts.first != "vela-shim.js" {
                scripts.insert("vela-shim.js", at: 0)
                background["scripts"] = scripts
            }
            manifest["background"] = background
        }

        // Scripts de contenu (sauf ceux qui tournent dans la page elle-même : « world: MAIN »)
        if var contentScripts = manifest["content_scripts"] as? [[String: Any]] {
            for i in contentScripts.indices where (contentScripts[i]["world"] as? String) != "MAIN" {
                var js = contentScripts[i]["js"] as? [String] ?? []
                if !js.isEmpty && js.first != "vela-shim.js" {
                    js.insert("vela-shim.js", at: 0)
                    contentScripts[i]["js"] = js
                }
            }
            manifest["content_scripts"] = contentScripts
        }

        let updated = try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .withoutEscapingSlashes])
        try updated.write(to: manifestURL, options: .atomic)

        // Pages de l'extension (popup, options, arrière-plan en page…)
        let tag = "<script src=\"/vela-shim.js\"></script>"
        let enumerator = fm.enumerator(at: folder, includingPropertiesForKeys: nil)
        while let url = enumerator?.nextObject() as? URL {
            guard url.pathExtension.lowercased() == "html",
                  var html = try? String(contentsOf: url, encoding: .utf8), !html.contains(tag) else { continue }
            if let head = html.range(of: "<head>", options: .caseInsensitive) {
                html.insert(contentsOf: tag, at: head.upperBound)
            } else {
                html = tag + html
            }
            try? html.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    /// API de Chrome absentes de WebKit : versions vides, pour que l'extension démarre.
    /// Les vraies API passent telles quelles.
    private static let shim = """
    // Ajouté par Vela : les API de Chrome absentes de WebKit deviennent des versions vides.
    (() => {
      const real = globalThis.chrome || globalThis.browser;
      if (!real || real.__navShim) return;
      const event = () => ({ addListener() {}, removeListener() {}, hasListener() { return false; }, hasListeners() { return false; } });
      const stub = (path) => new Proxy(function () {}, {
        get(_, prop) {
          if (prop === Symbol.toPrimitive) return () => '';
          if (prop === 'toString' || prop === 'valueOf') return () => '';
          if (prop === 'then' || typeof prop === 'symbol') return undefined;
          if (/^on[A-Z]/.test(prop)) return event();
          return stub(path + '.' + prop);
        },
        apply() { return Promise.resolve(undefined); }
      });
      const cache = new Map();
      const wrap = (target, path, depth) => {
        if (cache.has(target)) return cache.get(target);
        const proxy = new Proxy(target, {
          get(t, prop) {
            if (prop === '__navShim') return true;
            let value;
            try { value = Reflect.get(t, prop); } catch (e) { value = undefined; }
            if (value === undefined || value === null) {
              if (typeof prop !== 'string' || prop === 'then') return value;
              if (/^on[A-Z]/.test(prop)) return event();
              if (/^[A-Z_]+$/.test(prop)) return value;
              return stub(path + '.' + prop);
            }
            if (typeof value === 'function') return value.bind(t);
            if (typeof value === 'object' && depth < 1 && !Array.isArray(value)) return wrap(value, path + '.' + String(prop), depth + 1);
            return value;
          }
        });
        cache.set(target, proxy);
        return proxy;
      };
      const shimmed = wrap(real, 'chrome', 0);
      for (const name of ['chrome', 'browser']) {
        try { Object.defineProperty(globalThis, name, { value: shimmed, configurable: true, writable: true }); }
        catch (e) { try { globalThis[name] = shimmed; } catch (e2) {} }
      }
    })();
    """

    // MARK: - Extensions des autres navigateurs

    struct Foreign: Identifiable {
        var id: String { folder.path }
        var chromeID: String
        var name: String
        var version: String
        var browser: String
        var folder: URL
    }

    /// Extensions installées dans Arc, Dia, Chrome, Edge, Brave, Vivaldi (dernière version, sans doublons).
    static func scanOtherBrowsers() -> [Foreign] {
        let fm = FileManager.default
        let support = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        let browsers: [(String, String)] = [
            ("Arc", "Arc/User Data"), ("Dia", "Dia/User Data"), ("Chrome", "Google/Chrome"),
            ("Edge", "Microsoft Edge"), ("Brave", "BraveSoftware/Brave-Browser"), ("Vivaldi", "Vivaldi")
        ]
        var found: [Foreign] = []
        var seen = Set<String>()
        for (browser, path) in browsers {
            let root = support.appendingPathComponent(path, isDirectory: true)
            let profiles = (try? fm.contentsOfDirectory(atPath: root.path))?.filter { name in
                name == "Default" || name.hasPrefix("Profile ")
            }.sorted() ?? []
            for profile in profiles {
                let extensions = root.appendingPathComponent("\(profile)/Extensions", isDirectory: true)
                for id in ((try? fm.contentsOfDirectory(atPath: extensions.path)) ?? []).sorted() where isChromeID(id) {
                    let versions = ((try? fm.contentsOfDirectory(atPath: extensions.appendingPathComponent(id).path)) ?? [])
                        .filter { v in !v.hasPrefix(".") }
                        .sorted { a, b in a.compare(b, options: .numeric) == .orderedAscending }
                    guard let version = versions.last, !seen.contains(id) else { continue }
                    let folder = extensions.appendingPathComponent("\(id)/\(version)", isDirectory: true)
                    guard let data = try? Data(contentsOf: folder.appendingPathComponent("manifest.json")),
                          let manifest = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                          manifest["theme"] == nil, manifest["app"] == nil else { continue }
                    seen.insert(id)
                    found.append(Foreign(chromeID: id,
                                         name: localizedName(manifest, folder: folder) ?? id,
                                         version: manifest["version"] as? String ?? "",
                                         browser: browser,
                                         folder: folder))
                }
            }
        }
        return found.sorted { a, b in a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending }
    }

    /// « __MSG_extName__ » → texte des fichiers _locales (français si possible).
    private static func localizedName(_ manifest: [String: Any], folder: URL) -> String? {
        guard let name = manifest["name"] as? String else { return nil }
        guard name.hasPrefix("__MSG_"), name.hasSuffix("__") else { return name }
        let key = String(name.dropFirst(6).dropLast(2)).lowercased()
        let locales = ["fr", "fr_FR", manifest["default_locale"] as? String, "en", "en_US"].compactMap { $0 }
        for locale in locales {
            let file = folder.appendingPathComponent("_locales/\(locale)/messages.json")
            guard let data = try? Data(contentsOf: file),
                  let messages = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }
            for (k, v) in messages where k.lowercased() == key {
                if let message = (v as? [String: Any])?["message"] as? String { return message }
            }
        }
        return nil
    }

    // MARK: - Chrome Web Store

    /// Identifiant à partir d'un lien du Chrome Web Store (ou de l'identifiant lui-même).
    static func webStoreID(from input: String) -> String? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if isChromeID(text) { return text }
        let parts = text.split(whereSeparator: { c in c == "/" || c == "?" || c == "#" }).map(String.init)
        return parts.first(where: isChromeID)
    }

    /// Télécharge le .crx d'une extension du Chrome Web Store.
    static func downloadFromWebStore(id: String) async throws -> URL {
        var components = URLComponents(string: "https://clients2.google.com/service/update2/crx")!
        components.queryItems = [
            URLQueryItem(name: "response", value: "redirect"),
            URLQueryItem(name: "os", value: "mac"),
            URLQueryItem(name: "arch", value: "arm64"),
            URLQueryItem(name: "os_arch", value: "arm64"),
            URLQueryItem(name: "nacl_arch", value: "arm"),
            URLQueryItem(name: "prod", value: "chromecrx"),
            URLQueryItem(name: "prodchannel", value: ""),
            URLQueryItem(name: "prodversion", value: "138.0.7204.100"),
            URLQueryItem(name: "acceptformat", value: "crx3"),
            URLQueryItem(name: "x", value: "id=\(id)&installsource=ondemand&uc")
        ]
        let (data, response) = try await URLSession.shared.data(from: components.url!)
        guard (response as? HTTPURLResponse)?.statusCode == 200, data.count > 16, data.prefix(4) == Data("Cr24".utf8) else {
            throw NSError(domain: "Vela", code: 1, userInfo: [NSLocalizedDescriptionKey:
                "Le Chrome Web Store n'a pas fourni cette extension. Si elle est installée dans Arc, Dia ou Chrome, "
                + "ajoute-la depuis la liste « Depuis tes autres navigateurs »."])
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(id).crx")
        try data.write(to: file)
        return file
    }
}
