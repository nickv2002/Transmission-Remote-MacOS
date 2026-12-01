import Foundation
import Testing

@Suite("Download notification permission and delivery")
@MainActor
struct DownloadNotificationsTests {
    @MainActor
    private final class Stub {
        var permission: DownloadNotifications.Authorization = .notDetermined
        var permissionAfterRequest: DownloadNotifications.Authorization = .allowed
        var requestCount = 0
        var messages: [String] = []

        func makeController() -> DownloadNotifications {
            DownloadNotifications(environment: .init(
                authorization: { self.permission },
                requestAuthorization: {
                    self.requestCount += 1
                    self.permission = self.permissionAfterRequest
                },
                deliver: { self.messages.append($0) },
                openSettings: {}
            ))
        }
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<400 where !condition() { try await Task.sleep(for: .milliseconds(5)) }
        #expect(condition())
    }

    @Test func onlyExplicitUserEnableMayRequestPermission() async throws {
        let stub = Stub()
        let notifications = stub.makeController()
        notifications.setEnabled(true)
        try await waitUntil { notifications.authorization == .notDetermined }
        #expect(stub.requestCount == 0)
        #expect(!notifications.canDeliver)
        notifications.refreshAuthorization(requestIfNeeded: true)
        try await waitUntil { notifications.canDeliver }
        #expect(stub.requestCount == 1)
    }

    @Test func denialAndRevocationBlockDelivery() async throws {
        let stub = Stub()
        stub.permissionAfterRequest = .denied
        let notifications = stub.makeController()
        notifications.setEnabled(true)
        notifications.refreshAuthorization(requestIfNeeded: true)
        try await waitUntil { notifications.authorization == .denied }
        await notifications.deliver(completedCount: 1)
        #expect(stub.messages.isEmpty)
        notificationSettingsChanged(.allowed)
        try await waitUntil { notifications.canDeliver }
        await notifications.deliver(completedCount: 1)
        notificationSettingsChanged(.denied)
        try await waitUntil { !notifications.canDeliver }
        await notifications.deliver(completedCount: 1)
        // The hostless test runner uses the localized template's source fallback.
        let completedCount = 1
        #expect(stub.messages == [String(localized: "\(completedCount) torrents finished downloading.")])
        #expect(stub.requestCount == 1)

        func notificationSettingsChanged(_ permission: DownloadNotifications.Authorization) {
            stub.permission = permission
            notifications.refreshAuthorization()
        }
    }

    @Test func groupsCompletionsAndDisablingStopsDelivery() async throws {
        let stub = Stub()
        stub.permission = .allowed
        let notifications = stub.makeController()
        notifications.setEnabled(true)
        try await waitUntil { notifications.canDeliver }
        await notifications.deliver(completedCount: 0)
        await notifications.deliver(completedCount: 2)
        notifications.setEnabled(false)
        await notifications.deliver(completedCount: 3)
        #expect(stub.messages == ["2 torrents finished downloading."])
        #expect(stub.requestCount == 0)
    }
}
