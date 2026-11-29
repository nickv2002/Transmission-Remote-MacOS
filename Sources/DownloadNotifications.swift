import AppKit
import UserNotifications

/// The app preference and system authorization are separate gates. Only a user
/// action asks the operating system for permission.
@MainActor
final class DownloadNotifications {
    enum Authorization: Equatable {
        case notDetermined, denied, allowed, unavailable
    }

    struct Environment {
        let authorization: @MainActor () async -> Authorization
        let requestAuthorization: @MainActor () async throws -> Void
        let deliver: @MainActor (String) async throws -> Void
        let openSettings: @MainActor () -> Void

        @MainActor
        static func system(_ center: UNUserNotificationCenter) -> Self {
            Self(
                authorization: {
                    let settings = await center.notificationSettings()
                    switch settings.authorizationStatus {
                    case .notDetermined: return .notDetermined
                    case .denied: return .denied
                    case .authorized, .provisional: return .allowed
                    @unknown default: return .unavailable
                    }
                },
                requestAuthorization: { _ = try await center.requestAuthorization(options: [.alert]) },
                deliver: { body in
                    let content = UNMutableNotificationContent()
                    content.body = body
                    let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
                    try await center.add(request)
                },
                openSettings: {
                    let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!
                    if !NSWorkspace.shared.open(url),
                       let settings = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.systempreferences") {
                        NSWorkspace.shared.open(settings)
                    }
                }
            )
        }
    }

    private let environment: Environment
    private var isEnabled = false
    private var permissionPromptPending = false
    private var authorizationTask: Task<Void, Never>?
    private(set) var authorization: Authorization?
    var onChange: (() -> Void)?

    init(environment: Environment) {
        self.environment = environment
    }

    var canDeliver: Bool { isEnabled && authorization == .allowed }

    func setEnabled(_ enabled: Bool) {
        guard isEnabled != enabled else { return }
        isEnabled = enabled
        if enabled {
            refreshAuthorization()
        } else {
            if !permissionPromptPending {
                authorizationTask?.cancel()
                authorizationTask = nil
            }
            authorization = nil
        }
        onChange?()
    }

    func refreshAuthorization(requestIfNeeded: Bool = false) {
        guard isEnabled, !permissionPromptPending else { return }
        authorizationTask?.cancel()
        permissionPromptPending = requestIfNeeded
        let environment = environment
        authorizationTask = Task { [weak self] in
            var permission = await environment.authorization()
            if requestIfNeeded {
                defer { self?.permissionPromptPending = false }
                if permission == .notDetermined, self?.isEnabled == true {
                    do {
                        try await environment.requestAuthorization()
                        permission = await environment.authorization()
                    } catch {
                        permission = .unavailable
                    }
                }
            }
            guard !Task.isCancelled, self?.isEnabled == true else { return }
            self?.updateAuthorization(permission)
            // Recheck while allowed so revoking permission also stops the
            // background feed if the user hasn't returned to the app yet.
            while permission == .allowed {
                do { try await Task.sleep(for: .seconds(15)) }
                catch { return }
                guard self?.isEnabled == true else { return }
                permission = await environment.authorization()
                guard !Task.isCancelled, self?.isEnabled == true else { return }
                self?.updateAuthorization(permission)
            }
        }
    }

    private func updateAuthorization(_ permission: Authorization) {
        guard authorization != permission else { return }
        authorization = permission
        onChange?()
    }

    func openSettings() {
        environment.openSettings()
    }

    func deliver(completedCount: Int) async {
        guard canDeliver, completedCount > 0 else { return }
        let body = completedCount == 1
            ? "A torrent finished downloading."
            : "\(completedCount.formatted()) torrents finished downloading."
        do {
            try await environment.deliver(body)
        } catch {
            refreshAuthorization()
        }
    }
}
