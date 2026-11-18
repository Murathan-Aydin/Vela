import Foundation
import WebKit

/// Téléchargements enregistrés dans ~/Téléchargements.
@MainActor
final class DownloadManager: NSObject, ObservableObject, WKDownloadDelegate {
    @Published private(set) var finished: [URL] = []
    @Published private(set) var active = 0

    /// Fichier créé par Vela (capture d'écran) : il apparaît dans la liste des téléchargements.
    func add(_ url: URL) {
        finished.insert(url, at: 0)
    }

    /// « Effacer » : vide la liste (les fichiers restent dans Téléchargements).
    func clear() { finished = [] }

    private var destinations: [ObjectIdentifier: URL] = [:]

    func track(_ download: WKDownload) {
        download.delegate = self
        active += 1
    }

    func download(_ download: WKDownload,
                  decideDestinationUsing response: URLResponse,
                  suggestedFilename: String,
                  completionHandler: @escaping (URL?) -> Void) {
        let dir = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        let base = (suggestedFilename as NSString).deletingPathExtension
        let ext = (suggestedFilename as NSString).pathExtension
        var destination = dir.appendingPathComponent(suggestedFilename)
        var n = 1
        while FileManager.default.fileExists(atPath: destination.path) {
            n += 1
            destination = dir.appendingPathComponent(ext.isEmpty ? "\(base) (\(n))" : "\(base) (\(n)).\(ext)")
        }
        destinations[ObjectIdentifier(download)] = destination
        completionHandler(destination)
    }

    func downloadDidFinish(_ download: WKDownload) {
        active = max(0, active - 1)
        if let url = destinations.removeValue(forKey: ObjectIdentifier(download)) {
            finished.insert(url, at: 0)
        }
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        active = max(0, active - 1)
        destinations.removeValue(forKey: ObjectIdentifier(download))
    }
}
