import Foundation
import Testing

@Suite("Download completion detection")
struct DownloadCompletionDetectorTests {
    private let primary = UUID()
    private let secondary = UUID()

    private func sample(_ left: Int64, size: Int64 = 400, downloaded: Int64? = 0,
                        metadata: Double? = 1, status: TorrentStatus = .downloading,
                        hash: String = "ab12", name: String = "Collection") -> TorrentCompletionSample {
        TorrentCompletionSample(name: name, hashString: hash, status: status.rawValue,
                                metadataPercentComplete: metadata, sizeWhenDone: size,
                                leftUntilDone: left, downloadedEver: downloaded)
    }

    @Test func completesSelectedFilesOnceAndRearmsWhenMoreFilesAreWanted() {
        var detector = DownloadCompletionDetector()
        let existing = sample(0, downloaded: 1000, hash: "other")
        let incomplete = sample(300, downloaded: 100)
        let first = sample(0, downloaded: 400, status: .seeding, hash: "AB12", name: "Renamed")
        #expect(detector.observe([incomplete, existing], profileID: primary).isEmpty)
        #expect(detector.observe([first, first, existing], profileID: primary) == ["Renamed"])
        #expect(detector.observe([first, existing], profileID: primary).isEmpty)

        let expanded = sample(600, size: 1000, downloaded: 400, hash: "AB12")
        let second = sample(0, size: 1000, downloaded: 1000, status: .stopped)
        #expect(detector.observe([expanded], profileID: primary).isEmpty)
        #expect(detector.observe([second], profileID: primary) == ["Collection"])
        #expect(detector.observe([second], profileID: primary).isEmpty)
    }

    @Test func switchingProfilesAndReconnectingBaselineExistingCompletions() {
        var detector = DownloadCompletionDetector()
        let incomplete = sample(200)
        let complete = sample(0, downloaded: 200, status: .seeding)
        #expect(detector.observe([incomplete], profileID: primary).isEmpty)
        #expect(detector.observe([incomplete], profileID: secondary).isEmpty)
        #expect(detector.observe([complete], profileID: primary).isEmpty)
        #expect(detector.observe([incomplete], profileID: primary).isEmpty)
        detector = DownloadCompletionDetector()
        #expect(detector.observe([complete], profileID: primary).isEmpty)
    }

    @Test func missingDataAndVerificationNeverArmCompletion() {
        let invalidBaselines = [sample(300, metadata: -1), sample(300, metadata: 2),
                                sample(300, metadata: nil),
                                sample(300, status: .checking), sample(300, status: .checkWait),
                                sample(300, downloaded: nil), sample(300, hash: "")]
        for baseline in invalidBaselines {
            var detector = DownloadCompletionDetector()
            #expect(detector.observe([sample(380)], profileID: primary).isEmpty)
            #expect(detector.observe([baseline], profileID: primary).isEmpty)
            #expect(detector.observe([sample(0, downloaded: 300)], profileID: primary).isEmpty)
        }
    }

    @Test func observedMagnetCanCompleteItsMetadataAndPayloadBetweenPolls() {
        let magnet = sample(0, size: 0, metadata: 0.9)
        let complete = sample(0, downloaded: 400, status: .seeding)
        var detector = DownloadCompletionDetector()
        #expect(detector.observe([magnet], profileID: primary).isEmpty)
        #expect(detector.observe([complete], profileID: primary) == ["Collection"])
        #expect(detector.observe([complete], profileID: primary).isEmpty)

        detector = DownloadCompletionDetector()
        #expect(detector.observe([magnet], profileID: primary).isEmpty)
        #expect(detector.observe([sample(0, status: .seeding)], profileID: primary).isEmpty)
    }

    @Test func deselectingUnfinishedFilesOrVerifyingBetweenPollsDoesNotNotify() {
        let selectionShrank = sample(0, size: 200, downloaded: 100)
        let noBytesReceived = sample(0, size: 400, downloaded: 50)
        for complete in [selectionShrank, noBytesReceived] {
            var detector = DownloadCompletionDetector()
            #expect(detector.observe([sample(350, downloaded: 50)], profileID: primary).isEmpty)
            #expect(detector.observe([complete], profileID: primary).isEmpty)
        }
    }

    @Test func regularAndSlimPollsDecodeTheSameCompletionFields() throws {
        let visible = TorrentFactory.make(["name": "Sample", "hashString": "hash",
                                           "status": TorrentStatus.seedWait.rawValue,
                                           "sizeWhenDone": 400, "leftUntilDone": 0,
                                           "metadataPercentComplete": 1, "downloadedEver": 400])
        let data = Data("""
            {"torrents":[{"name":"Sample","hashString":"hash","status":5,
            "sizeWhenDone":400,"leftUntilDone":0,"metadataPercentComplete":1,"downloadedEver":400}]}
            """.utf8)
        let background = try #require(JSONDecoder().decode(TorrentCompletionSample.Arguments.self,
                                                            from: data).torrents.first)
        var detector = DownloadCompletionDetector()
        #expect(detector.observe([sample(300, hash: "hash")], profileID: primary).isEmpty)
        #expect(detector.observe([visible.completionSample], profileID: primary) == ["Sample"])
        #expect(detector.observe([background], profileID: primary).isEmpty)
    }
}
