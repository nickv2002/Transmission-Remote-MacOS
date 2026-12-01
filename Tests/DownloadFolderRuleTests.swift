import Foundation
import Testing

@Suite("Download folder rules")
struct DownloadFolderRuleTests {
    private func filename(_ pattern: String, _ folder: String) -> DownloadFolderRule {
        .init(kind: .filename, pattern: pattern, folder: folder)
    }

    private func fileExtension(_ pattern: String, _ folder: String) -> DownloadFolderRule {
        .init(kind: .fileExtension, pattern: pattern, folder: folder)
    }

    @Test func firstMatchingRuleWinsAcrossAllFilesRegardlessOfTheirOrder() {
        let video = fileExtension(".MKV", "/remote/Кино с пробелами ")
        let subtitles = fileExtension("srt", "/remote/subtitles")
        let files = ["first.srt", "nested/second.mkv"]
        #expect(DownloadFolderRule.firstMatch(in: [video, subtitles], filenames: files)?.folder == video.folder)
        #expect(DownloadFolderRule.firstMatch(in: [subtitles, video], filenames: files) == subtitles)
    }

    @Test func maskUsesOnlyStarAndQuestionMarkAgainstTheWholeLeaf() {
        let episode = filename("SERIES* E?[1].MKV", "/remote/series")
        #expect(DownloadFolderRule.firstMatch(in: [episode], filenames: ["season/Series HD e👩‍💻[1].mkv"]) == episode)
        #expect(DownloadFolderRule.firstMatch(in: [episode], filenames: ["Series e1[1].mkv"]) == episode)
        #expect(DownloadFolderRule.firstMatch(in: [episode], filenames: ["Series e12[1].mkv", "Series e11.mkv"]) == nil)
        #expect(DownloadFolderRule.firstMatch(in: [filename("Season*", "/wrong")], filenames: ["Season 1/episode"]) == nil)
    }

    @Test func extensionIsLiteralCaseInsensitiveAndOnlyChecksTheLastSuffix() {
        let video = fileExtension("mkv", "/remote/video")
        #expect(DownloadFolderRule.firstMatch(in: [video], filenames: [".hidden.Movie.MkV"]) == video)
        #expect(DownloadFolderRule.firstMatch(in: [video], filenames: [".mkv", "movie.mkv.tmp", "movie.mkv/file", "mkv"]) == nil)
    }

    @Test func skipsInvalidRulesAndFallsBackWhenThereAreNoMatches() {
        let invalid = [
            filename("*", " \t"), filename("*", "/x\0y"), filename("*", "relative/folder"),
            filename("*", "D:relative"), filename("", "/remote"),
            filename("parent/child", "/remote"), filename("parent\\child", "/remote"),
            fileExtension(".", "/remote"), fileExtension("*.mkv", "/remote"), fileExtension("tar.gz", "/remote"),
        ]
        let valid = filename("*.mkv", #"\\remote\Shared Folder"#)
        #expect(invalid.allSatisfy { !$0.isValid })
        #expect(filename("*", "relative/folder").validationIssue == .folder)
        #expect(fileExtension("*.mkv", "/remote").validationIssue == .pattern)
        #expect(valid.isValid)
        #expect(filename("*", #"D:\Media Folder "#).isValid)
        #expect(filename("*", "D:/Media Folder ").isValid)
        #expect(DownloadFolderRule.firstMatch(in: invalid + [valid], filenames: ["Movie.MKV"])?.folder == valid.folder)
        #expect(DownloadFolderRule.firstMatch(in: [valid], filenames: ["notes.txt"]) == nil)
        #expect(DownloadFolderRule.firstMatch(in: [filename("*", "/remote")], filenames: ["", "folder/", "/"]) == nil)
        #expect(DownloadFolderRule.firstMatch(in: [], filenames: ["Movie.MKV"]) == nil)
    }

    @Test func legacyProfilesDefaultToEmptyAndMalformedRowsDontEraseValidRules() throws {
        let decoder = JSONDecoder()
        let legacy = try decoder.decode(ServerConfig.self, from: Data(#"{"host":"old.local"}"#.utf8))
        #expect(legacy.downloadFolderRules.isEmpty)
        let data = Data(#"""
            {"host":"server.local","downloadFolderRules":[
              {"kind":"filename","pattern":"*.mp4","folder":"/Media/ First "},
              {"kind":"unsupported","pattern":"*", "folder":"/Unused"},
              {"kind":"fileExtension","pattern":7,"folder":"/Unused"},
              {"kind":"fileExtension","pattern":".mkv","folder":"/Медиа / Second"}
            ]}
            """#.utf8)
        let server = try decoder.decode(ServerConfig.self, from: data)
        #expect(server.downloadFolderRules == [filename("*.mp4", "/Media/ First "), fileExtension(".mkv", "/Медиа / Second")])
        let roundTripped = try decoder.decode(ServerConfig.self, from: JSONEncoder().encode(server))
        #expect(roundTripped == server)
        #expect(filename("*", "/remote/é") != filename("*", "/remote/e\u{0301}"))
    }

    @Test func profileApplyPersistsOrderWithoutReconnectingOrSavingOtherDrafts() throws {
        let first = ServerConfig(name: "A", host: "a.local", port: 9091, useHTTPS: false, rpcPath: "/rpc")
        let second = ServerConfig(name: "B", host: "b.local", port: 9091, useHTTPS: false, rpcPath: "/rpc")
        var editor = SettingsEditor(AppConfig(servers: [first, second], refreshSeconds: 4))
        var firstDraft = first
        firstDraft.downloadFolderRules = [fileExtension("mkv", "/remote/Z"), filename("*", "/remote/A")]
        var secondDraft = second
        secondDraft.downloadFolderRules = [filename("*", "/not applied")]
        editor.updateServer(at: 0, to: firstDraft, normalizeName: true)
        editor.updateServer(at: 1, to: secondDraft, normalizeName: true)
        #expect(editor.isServerDirty(first.id))
        #expect(!firstDraft.requiresReconnect(from: first))
        let saved = editor.applyServer(first.id)
        #expect(!editor.isServerDirty(first.id))
        #expect(editor.isServerDirty(second.id))
        let decoded = try JSONDecoder().decode(AppConfig.self, from: JSONEncoder().encode(saved))
        #expect(decoded.server(id: first.id)?.downloadFolderRules == firstDraft.downloadFolderRules)
        #expect(decoded.server(id: second.id)?.downloadFolderRules == [])
    }
}
