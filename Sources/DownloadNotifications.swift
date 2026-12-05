import AppKit
import UserNotifications

/// Posts "Download Finished" notifications (Settings ▸ General). The setting and
/// macOS's permission are separate gates: only ticking the checkbox asks for
/// permission, and the status is re-read whenever the app becomes active, since
/// it can change in System Settings at any time.
@MainActor
final class DownloadNotifications {
    enum Authorization: Equatable {
        case notDetermined, denied, allowed
    }

    /// The system calls, injectable so tests never touch `UNUserNotificationCenter`.
    struct Environment {
        let authorization: @MainActor () async -> Authorization
        let requestAuthorization: @MainActor () async -> Void
        let add: @MainActor (Post) async throws -> Void
        let openSettings: @MainActor () -> Void

        /// Each call gets the center afresh: it isn't Sendable, so a captured one
        /// can't be handed to its own async methods from the main actor.
        static var system: Self {
            Self(
                authorization: {
                    switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
                    case .notDetermined: .notDetermined
                    case .authorized, .provisional, .ephemeral: .allowed
                    default: .denied
                    }
                },
                requestAuthorization: { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) },
                add: { post in try await UNUserNotificationCenter.current().add(post.request) },
                openSettings: {
                    let id = Bundle.main.bundleIdentifier ?? ""
                    if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)") {
                        NSWorkspace.shared.open(url)
                    }
                }
            )
        }
    }

    /// One notification to post. `hashes` are what a click selects.
    struct Post: Equatable {
        let identifier: String
        let title: String
        let body: String
        let serverID: UUID
        let hashes: [String]

        static let serverKey = "server"
        static let hashesKey = "hashes"

        var request: UNNotificationRequest {
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            content.threadIdentifier = serverID.uuidString
            content.userInfo = [Self.serverKey: serverID.uuidString, Self.hashesKey: hashes]
            return UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        }
    }

    /// More than this many in one refresh become a single summary.
    static let maxSeparate = 3

    /// One per torrent, or one summary listing the names when several finish at once.
    static func posts(for completed: [DownloadCompletionDetector.Completion], serverID: UUID) -> [Post] {
        if completed.count <= maxSeparate {
            return completed.map {
                Post(identifier: "\(serverID.uuidString)-\($0.hashString.lowercased())",
                     title: String(localized: "Download Finished"), body: $0.name,
                     serverID: serverID, hashes: [$0.hashString])
            }
        }
        let count = completed.count
        return [Post(identifier: UUID().uuidString,
                     title: String(localized: "\(count) Downloads Finished"),
                     body: ListFormatter.localizedString(byJoining: completed.map(\.name)),
                     serverID: serverID, hashes: completed.map(\.hashString))]
    }

    private let environment: Environment
    private(set) var authorization: Authorization?
    /// The setting; follows `AppConfig.notifyOnDownloadCompletion`.
    var isEnabled = false {
        didSet {
            guard isEnabled != oldValue else { return }
            onChange?()
            refreshAuthorization()
        }
    }
    /// Fired when `canDeliver` or `authorization` may have changed.
    var onChange: (() -> Void)?

    init(environment: Environment) {
        self.environment = environment
    }

    var canDeliver: Bool { isEnabled && authorization == .allowed }

    /// Re-reads the permission (and asks for it the first time, if `request`).
    func refreshAuthorization(request: Bool = false) {
        guard isEnabled else { return }
        Task {
            var status = await environment.authorization()
            if request, status == .notDetermined {
                await environment.requestAuthorization()
                status = await environment.authorization()
            }
            guard status != authorization else { return }
            authorization = status
            onChange?()
        }
    }

    func openSettings() { environment.openSettings() }

    func deliver(_ completed: [DownloadCompletionDetector.Completion], serverID: UUID) {
        guard canDeliver else { return }
        let posts = Self.posts(for: completed, serverID: serverID)
        Task {
            do {
                for post in posts { try await environment.add(post) }
            } catch {
                // Refused: permission was probably taken away in System Settings.
                refreshAuthorization()
            }
        }
    }
}
