import Foundation
import Testing

struct TorrentMetainfoTests {
    @Test func readsSingleFileWithoutDecodingBinaryPiecesAsText() throws {
        let torrent = metainfo([("length", number(10)), ("name", string("фильм.mkv"))])
        let files = try previewFiles(torrent)
        #expect(files == [TorrentFile(index: 0, name: "фильм.mkv", length: 10,
                                      bytesCompleted: 0, wanted: true, priorityRaw: 0)])
        #expect(try TorrentMetainfo.inspect(torrent).payloadFilenames == ["фильм.mkv"])
    }

    @Test func preservesListIndicesThroughNestedUnicodeNamesAndDisplaySorting() throws {
        let legacyPath = list([string(Data([0xff]))])
        let first = dictionary([
            ("length", number(32)), ("path", legacyPath), ("path.utf-8", list([string("папка"), string("z.mkv")]))
        ])
        let torrent = metainfo([
            ("files", list([first, entry(22, ["a.srt"]), entry(8, ["папка", "b.mkv"])])),
            ("name", string(Data([0xff]))), ("name.utf-8", string("Образцы"))
        ])
        let files = try previewFiles(torrent)
        #expect(files.map(\.name) == ["Образцы/папка/z.mkv", "Образцы/a.srt", "Образцы/папка/b.mkv"])
        #expect(files.map(\.index) == [0, 1, 2])
        #expect(files.map(\.length) == [32, 22, 8])

        let outline = TorrentFileTree.build(from: files, sortedBy: .name, ascending: true)
        #expect(outline.flatMap(\.fileIndices) == [2, 0, 1])
    }

    @Test func hybridUsesV1OrderAndKeepsThePaddingIndex() throws {
        let torrent = metainfo([
            ("file tree", fileTree),
            ("files", list([entry(1024, ["a.bin"]), entry(15_360, [".pad", "15360"], attribute: "p"), entry(100, ["z.bin"])])),
            ("meta version", number(2)), ("name", string("Hybrid"))
        ], pieceCount: 2)
        let files = try previewFiles(torrent)
        #expect(files.map(\.name) == ["Hybrid/a.bin", "Hybrid/.pad/15360", "Hybrid/z.bin"])
        #expect(files.map(\.index) == [0, 1, 2])
        let inspected = try TorrentMetainfo.inspect(torrent)
        #expect(inspected.preview == .available(files))
        #expect(inspected.payloadFilenames == ["a.bin", "z.bin"])
    }

    @Test func ignoresPaddingAndUsesLeafNamesForFolderRules() throws {
        let torrent = metainfo([
            ("files", list([
                entry(2, ["episode.SRT"]), entry(3, [".pad", "padding.mkv"], attribute: "xp"),
                entry(4, ["Subfolder", "episode.MP4"], attribute: "h"),
            ])),
            ("name", string("Collection")),
        ])
        let inspected = try TorrentMetainfo.inspect(torrent)
        let pad = DownloadFolderRule(kind: .fileExtension, pattern: "mkv", folder: "/wrong")
        let video = DownloadFolderRule(kind: .filename, pattern: "episod?.*.mp4", folder: "/does not match")
        let subtitle = DownloadFolderRule(kind: .fileExtension, pattern: "srt", folder: "/subtitles")
        let anyVideo = DownloadFolderRule(kind: .fileExtension, pattern: "mp4", folder: "/video")
        #expect(inspected.payloadFilenames == ["episode.SRT", "episode.MP4"])
        #expect(DownloadFolderRule.firstMatch(in: [pad, video, anyVideo, subtitle],
                                            filenames: inspected.payloadFilenames) == anyVideo)

        let paddingOnly = metainfo([("length", number(1)), ("name", string("synthetic.mp4")), ("attr", string("ph"))])
        #expect(try TorrentMetainfo.inspect(paddingOnly).payloadFilenames.isEmpty)
    }

    @Test func leavesV2OnlyAndLegacyMagnetMetainfoToTheDaemon() throws {
        let v2 = dictionary([("info", dictionary([
            ("file tree", fileTree), ("meta version", number(2)), ("name", string("V2")),
            ("piece length", number(16_384))
        ]))])
        let magnet = dictionary([("magnet-info", dictionary([("info_hash", string(Data(repeating: 0xff, count: 20)))]))])
        #expect(try TorrentMetainfo.preview(v2) == .unsupported)
        #expect(try TorrentMetainfo.preview(magnet) == .unsupported)
        #expect(try TorrentMetainfo.inspect(v2).payloadFilenames.isEmpty)
        #expect(try TorrentMetainfo.inspect(magnet).payloadFilenames.isEmpty)
    }

    @Test func leavesIncompatibleZeroLengthAndAmbiguousPathOrderingToTheDaemon() throws {
        // Transmission 4.0.6 skips zero-length entries but 4.1.4 retains them.
        let emptyEntry = metainfo([("files", list([entry(0, ["empty"]), entry(1, ["data"])])), ("name", string("Root"))])
        let noncanonical = dictionary([
            ("length", number(1)), ("path.utf-8", list([string("Unicode")])), ("path", list([string("Legacy")]))
        ])
        let aliases = metainfo([("files", list([noncanonical])), ("name", string("Root"))])
        #expect(try TorrentMetainfo.preview(emptyEntry) == .unsupported)
        #expect(try TorrentMetainfo.preview(aliases) == .unsupported)
        #expect(try TorrentMetainfo.inspect(emptyEntry).payloadFilenames == ["empty", "data"])
        #expect(try TorrentMetainfo.inspect(aliases).payloadFilenames.isEmpty)
    }

    @Test func unreliablePayloadNameSuppressesAllFolderRuleMatches() throws {
        let ambiguous = dictionary([
            ("length", number(1)),
            ("path.utf-8", list([string("Video.mkv")])),
            ("path", list([string("Unknown")])),
        ])
        let torrent = metainfo([
            ("files", list([entry(1, ["Notes.txt"]), ambiguous])),
            ("name", string("Root")),
        ])
        let inspected = try TorrentMetainfo.inspect(torrent)
        let video = DownloadFolderRule(kind: .fileExtension, pattern: "mkv", folder: "/video")
        let notes = DownloadFolderRule(kind: .fileExtension, pattern: "txt", folder: "/notes")
        #expect(inspected.preview == .unsupported)
        #expect(inspected.payloadFilenames.isEmpty)
        #expect(DownloadFolderRule.firstMatch(in: [video, notes], filenames: inspected.payloadFilenames) == nil)
    }

    @Test func automaticAddValidatesRawPathsWithoutPreviewOrderingOrTreeDepthLimits() throws {
        let ambiguous = dictionary([
            ("length", number(1)),
            ("path.utf-8", list([string("Video.mkv")])),
            ("path", list([string(Data([0xff]))])),
        ])
        let deep = entry(1, Array(repeating: "subfolder", count: 40) + ["Video.mkv"])
        for file in [ambiguous, deep] {
            let torrent = metainfo([("files", list([file])), ("name", string("Root"))])
            #expect(try TorrentMetainfo.preview(torrent) == .unsupported)
            #expect(try TorrentMetainfo.automaticAddInfoHash(torrent).count == 40)
        }
        let truncated = metainfo([("files", list([deep])), ("name", string("Root"))]).dropLast()
        #expect(throws: TorrentMetainfo.ParseError.self) { try TorrentMetainfo.automaticAddInfoHash(Data(truncated)) }
    }

    @Test func acceptsLegacyTopLevelPieceLengthAndUsesTheLastIntegerInStreamOrder() throws {
        let fields = [("length", number(20_000)), ("name", string("legacy")),
                      ("pieces", string(Data(repeating: 0xff, count: 40)))]
        let legacy = dictionary([("info", dictionary(fields)), ("piece length", number(16_384))])
        let outerLast = dictionary([("info", dictionary(fields + [("piece length", number(32_768))])),
                                    ("piece length", number(16_384))])
        let innerLast = dictionary([("piece length", number(32_768)),
                                    ("info", dictionary(fields + [("piece length", number(16_384))]))])
        for data in [legacy, outerLast, innerLast] {
            let files = try previewFiles(data)
            #expect(files.map(\.length) == [20_000])
        }
    }

    @Test func ignoresTrailingDataAfterACompleteDictionary() throws {
        let valid = metainfo([("length", number(1)), ("name", string("file"))])
        let files = try previewFiles(valid)
        #expect(try previewFiles(valid + Data("\r\n\t ".utf8)) == files)
        #expect(try previewFiles(valid + Data("trailing data".utf8)) == files)
    }

    @Test func rejectsMalformedTruncatedAndOverflowingMetainfo() throws {
        let valid = metainfo([("length", number(1)), ("name", string("file"))])
        let invalidInputs = [
            Data("not metainfo".utf8), Data(valid.dropLast()), Data(" ".utf8) + valid,
            metainfo([("length", number(-1)), ("name", string("file"))]),
            metainfo([("length", number(16_385)), ("name", string("file"))]),
            metainfo([("files", list([entry(.max, ["huge"]), entry(1, ["more"])])), ("name", string("Root"))]),
            dictionary([("info", dictionary([("name", string("file"))]))]),
            Data("d4:info99999999999999999999:e".utf8)
        ]
        for data in invalidInputs {
            #expect(throws: TorrentMetainfo.ParseError.invalidMetainfo) {
                try TorrentMetainfo.preview(data)
            }
        }
    }

    private func previewFiles(_ data: Data) throws -> [TorrentFile] {
        if case .available(let files) = try TorrentMetainfo.preview(data) { return files }
        Issue.record("Expected a file preview")
        return []
    }

    private var fileTree: Data {
        dictionary([
            ("a.bin", v2Leaf(1024)),
            ("z.bin", v2Leaf(100))
        ])
    }

    private func v2Leaf(_ length: Int64) -> Data {
        dictionary([("", dictionary([("length", number(length)),
                                     ("pieces root", string(Data(repeating: 0x80, count: 32)))]))])
    }

    private func metainfo(_ fields: [(String, Data)], pieceCount: Int = 1) -> Data {
        dictionary([("info", dictionary(fields + [("piece length", number(16_384)),
                                                 ("pieces", string(Data(repeating: 0xff, count: 20 * pieceCount)))]))])
    }

    private func entry(_ length: Int64, _ path: [String], attribute: String? = nil) -> Data {
        let fields = [("length", number(length)), ("path", list(path.map { string($0) }))]
        return dictionary(attribute.map { [("attr", string($0))] + fields } ?? fields)
    }

    private func dictionary(_ fields: [(String, Data)]) -> Data {
        fields.reduce(Data("d".utf8)) { $0 + string($1.0) + $1.1 } + Data("e".utf8)
    }

    private func list(_ elements: [Data]) -> Data { elements.reduce(Data("l".utf8), +) + Data("e".utf8) }
    private func number(_ value: Int64) -> Data { Data("i\(value)e".utf8) }
    private func string(_ value: String) -> Data { string(Data(value.utf8)) }
    private func string(_ value: Data) -> Data { Data("\(value.count):".utf8) + value }
}
