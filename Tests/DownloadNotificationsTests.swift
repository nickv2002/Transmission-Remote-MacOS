import Foundation
import Testing

@Suite("Download notifications")
@MainActor
struct DownloadNotificationsTests {
    private let server = UUID()

    private func completions(_ count: Int) -> [DownloadCompletionDetector.Completion] {
        (1...count).map { .init(name: "Torrent \($0)", hashString: "HASH\($0)") }
    }

    @Test func upToThreeGetOneNotificationEachNamingTheTorrent() {
        let posts = DownloadNotifications.posts(for: completions(3), serverID: server)
        #expect(posts.map(\.body) == ["Torrent 1", "Torrent 2", "Torrent 3"])
        #expect(posts.map(\.hashes) == [["HASH1"], ["HASH2"], ["HASH3"]])
        #expect(Set(posts.map(\.title)) == [String(localized: "Download Finished")])
        // Stable per torrent, so a repeat replaces rather than stacks.
        #expect(posts.first?.identifier == "\(server.uuidString)-hash1")
        #expect(posts.allSatisfy { $0.serverID == server })
    }

    @Test func moreThanThreeBecomeOneSummaryListingEveryName() throws {
        let posts = DownloadNotifications.posts(for: completions(4), serverID: server)
        let post = try #require(posts.first)
        #expect(posts.count == 1)
        let count = 4
        #expect(post.title == String(localized: "\(count) Downloads Finished"))
        for n in 1...4 { #expect(post.body.contains("Torrent \(n)")) }
        #expect(post.hashes == ["HASH1", "HASH2", "HASH3", "HASH4"])
    }

    @Test func clickDataRoundTripsThroughTheRequest() {
        let post = DownloadNotifications.posts(for: completions(1), serverID: server)[0]
        let info = post.request.content.userInfo
        #expect(info[DownloadNotifications.Post.serverKey] as? String == server.uuidString)
        #expect(info[DownloadNotifications.Post.hashesKey] as? [String] == ["HASH1"])
        #expect(post.request.content.threadIdentifier == server.uuidString)
    }

    @MainActor
    private final class Stub {
        var status: DownloadNotifications.Authorization = .notDetermined
        var afterRequest: DownloadNotifications.Authorization = .allowed
        var requests = 0
        var added: [DownloadNotifications.Post] = []

        func make() -> DownloadNotifications {
            DownloadNotifications(environment: .init(
                authorization: { self.status },
                requestAuthorization: { self.requests += 1; self.status = self.afterRequest },
                add: { self.added.append($0) },
                openSettings: {}))
        }
    }

    private func settle(_ condition: () -> Bool) async {
        for _ in 0..<400 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(condition())
    }

    @Test func onlyAnExplicitRequestAsksForPermission() async {
        let stub = Stub()
        let notifications = stub.make()
        notifications.isEnabled = true
        await settle { notifications.authorization == .notDetermined }
        #expect(stub.requests == 0)
        #expect(!notifications.canDeliver)
        notifications.refreshAuthorization(request: true)
        await settle { notifications.canDeliver }
        #expect(stub.requests == 1)
    }

    @Test func deliversOnlyWhileEnabledAndAllowed() async {
        let stub = Stub()
        stub.status = .denied
        let notifications = stub.make()
        var changes = 0
        notifications.onChange = { changes += 1 }
        notifications.deliver(completions(1), serverID: server)   // off
        notifications.isEnabled = true
        await settle { notifications.authorization == .denied }
        notifications.deliver(completions(1), serverID: server)   // denied
        stub.status = .allowed
        notifications.refreshAuthorization()
        await settle { notifications.canDeliver }
        notifications.deliver(completions(2), serverID: server)
        await settle { stub.added.count == 2 }
        notifications.isEnabled = false
        #expect(!notifications.canDeliver)
        notifications.deliver(completions(1), serverID: server)
        try? await Task.sleep(for: .milliseconds(20))
        #expect(stub.added.map(\.body) == ["Torrent 1", "Torrent 2"])
        #expect(changes >= 3)   // on, allowed, off
        #expect(stub.requests == 0)
    }
}
