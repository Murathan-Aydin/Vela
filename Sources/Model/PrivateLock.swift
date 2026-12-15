import AppKit
import LocalAuthentication

/// Verrouillage des fenêtres privées par Touch ID, comme dans Safari : quand le Mac se verrouille ou se met
/// en veille, ou après 5 minutes passées dans une autre app, le contenu des fenêtres privées est masqué jusqu'à
/// Touch ID (ou le mot de passe du Mac). Réglage désactivé d'office.
@MainActor
final class PrivateLock: ObservableObject {
    static let shared = PrivateLock()
    static let enabledKey = "privateLock.enabled"
    /// Temps passé dans une autre app avant le verrouillage.
    private static let awayDelay: TimeInterval = 5 * 60

    @Published private(set) var isLocked = false
    private var resignedAt: Date?
    private var observers: [NSObjectProtocol] = []
    private var authenticating = false

    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }

    private init() {
        let center = NotificationCenter.default
        let workspace = NSWorkspace.shared.notificationCenter
        let distributed = DistributedNotificationCenter.default()
        observers = [
            center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { PrivateLock.shared.resignedAt = Date() }
            },
            center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    let lock = PrivateLock.shared
                    if let since = lock.resignedAt, Date().timeIntervalSince(since) >= Self.awayDelay { lock.lock() }
                    lock.resignedAt = nil
                }
            },
            workspace.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { PrivateLock.shared.lock() }
            },
            workspace.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { PrivateLock.shared.lock() }
            },
            distributed.addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil,
                                    queue: .main) { _ in
                MainActor.assumeIsolated { PrivateLock.shared.lock() }
            },
        ]
    }

    /// À appeler à l'ouverture d'une fenêtre privée : démarre la surveillance.
    func start() {}

    func lock() {
        guard Self.isEnabled else { return }
        isLocked = true
    }

    /// Fermeture de la dernière fenêtre privée : plus rien à protéger.
    func reset() {
        isLocked = false
    }

    func unlock() {
        guard isLocked, !authenticating else { return }
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            // Ni Touch ID ni mot de passe disponibles : on ne bloque pas l'utilisateur.
            isLocked = false
            return
        }
        authenticating = true
        context.evaluatePolicy(.deviceOwnerAuthentication,
                               localizedReason: "déverrouiller la navigation privée") { success, _ in
            Task { @MainActor in
                let lock = PrivateLock.shared
                lock.authenticating = false
                if success { lock.isLocked = false }
            }
        }
    }
}
