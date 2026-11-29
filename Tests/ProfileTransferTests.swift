import Foundation
import Testing

@Suite("Profile transfer")
struct ProfileTransferTests {
    private func server(_ name: String, _ host: String) -> ServerConfig {
        ServerConfig(name: name, host: host, port: 9091, useHTTPS: false, rpcPath: "/transmission/rpc")
    }

    @Test func exportUsesOnlyTheSafeWireSchemaAndRemovesCredentialsFromURLs() throws {
        let profile = ServerConfig(name: "Vídeo 家庭", host: "https://url-user:url-secret@gateway.test/rpc?token=secret-query#secret-fragment\n192.0.2.1:9092",
                                   port: 9091, useHTTPS: false, rpcPath: "/transmission/rpc?another=secret-default",
                                   username: "rpc-user", password: "rpc-password",
                                   pathMappings: [PathMapping(remote: "/media", local: "smb://share-user:share-password@nas.test/Share%20Name?auth=share-token")],
                                   downSpeedPresets: [200, 10], upSpeedPresets: [25],
                                   headers: [.init(name: "Authorization", value: "header-token"), .init(name: "X-Key", value: "key-secret")],
                                   useCustomHeaders: true, useCloudflareAccess: true,
                                   downloadFolderRules: [.init(kind: .fileExtension, pattern: ".mkv", folder: "/media/Папка ")],
                                   profileImportOriginName: "local-origin-marker")
        let bytes = try ProfileTransfer.export([profile])
        let exported = String(decoding: bytes, as: UTF8.self)
        for forbidden in ["url-user", "url-secret", "secret-query", "secret-fragment", "secret-default", "rpc-password",
                          "share-user", "share-password", "share-token", "header-token", "key-secret", "Authorization",
                          "useCustomHeaders", "useCloudflareAccess", "watchFolder", "profileImportOriginName",
                          "local-origin-marker", profile.id.uuidString] {
            #expect(!exported.contains(forbidden), Comment(rawValue: forbidden))
        }
        let envelope = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        #expect(Set(envelope.keys) == ["format", "version", "profiles"])
        #expect(envelope["format"] as? String == "transmission-remote-profiles")
        #expect(envelope["version"] as? Int == 1)

        let imported = try #require(ProfileTransfer.decode(bytes).preview(against: []).additions.first)
        #expect(imported.name == profile.name && imported.id != profile.id)
        #expect(imported.profileImportOriginName == profile.name)
        #expect(imported.host == "https://gateway.test/rpc, 192.0.2.1:9092")
        #expect(imported.rpcPath == "/transmission/rpc")
        #expect(imported.username == "rpc-user" && imported.password == nil)
        #expect(imported.headers == [] && !imported.useCustomHeaders && !imported.useCloudflareAccess)
        #expect(imported.pathMappings == [PathMapping(remote: "/media", local: "smb://nas.test/Share%20Name")])
        #expect(imported.downSpeedPresets == [200, 10] && imported.upSpeedPresets == [25])
        #expect(imported.downloadFolderRules == profile.downloadFolderRules)
    }

    @Test func deterministicConflictPlanningAndRepeatAfterRename() throws {
        let original = [server("Sync", "one.test"), server("Sync", "two.test"), server("SYNC", "one.test")]
        let file = try ProfileTransfer.decode(ProfileTransfer.export(original))
        let kept = [server("sync", "existing.test")]
        let preview = file.preview(against: kept, reservedNames: ["SYNC (2)"])
        #expect(preview.rows.map(\.status) == [.rename, .rename, .duplicate])
        #expect(preview.rows.map(\.destinationName) == ["Sync (3)", "Sync (4)", "Sync (3)"])
        #expect(preview.rows == file.preview(against: kept, reservedNames: ["SYNC (2)"]).rows)

        var saved = preview.additions
        saved[0].password = "local-password"
        let repeated = file.preview(against: kept + saved)
        #expect(repeated.additions.isEmpty)
        #expect(repeated.rows.map(\.status) == [.duplicate, .duplicate, .duplicate])
        #expect(repeated.rows.first?.destinationName == "Sync (3)")
    }

    @Test func endpointIdentityIgnoresConnectionStringSpellingButRetainsPathCaseAndPreferences() throws {
        let existing = server("Existing", "FOO.test")
        let aliases = [server("existing", "HTTP://foo.test:9091/transmission/rpc"), server("Existing", "foo.test/Transmission/rpc")]
        let preview = try ProfileTransfer.decode(ProfileTransfer.export(aliases)).preview(against: [existing])
        #expect(preview.rows.map(\.status) == [.duplicate, .rename])
        #expect(preview.additions.map(\.name) == ["Existing (2)"])
    }

    @Test func distinctIntendedNamesSharingOneEndpointArePreserved() throws {
        let archive = [server("Office", "shared.test"), server("Guest", "shared.test")]
        let document = try ProfileTransfer.decode(ProfileTransfer.export(archive))
        let unrelated = [server("Other", "shared.test"), server("Office (01)", "shared.test")]
        let initial = document.preview(against: unrelated)
        #expect(initial.rows.map(\.status) == [.add, .add])
        #expect(initial.additions.map(\.name) == ["Office", "Guest"])
        #expect(document.preview(against: unrelated + initial.additions).rows.map(\.status) == [.duplicate, .duplicate])
    }

    @Test func explicitIncomingSuffixNamesAreNeitherConsumedNorReadAsAnotherRowsAlias() throws {
        let source = [server("A", "shared.test"), server("A (2)", "shared.test")]
        let document = try ProfileTransfer.decode(ProfileTransfer.export(source))
        let conflict = server("A", "unrelated.test")
        let initial = document.preview(against: [conflict])
        #expect(initial.rows.map(\.status) == [.rename, .add])
        #expect(initial.rows.map(\.destinationName) == ["A (3)", "A (2)"])

        let partlyImported = document.preview(against: [conflict, server("A (2)", "shared.test")])
        #expect(partlyImported.rows.map(\.status) == [.rename, .duplicate])
        #expect(partlyImported.rows.map(\.destinationName) == ["A (3)", "A (2)"])

        let repeated = document.preview(against: [conflict] + initial.additions)
        #expect(repeated.rows.map(\.status) == [.duplicate, .duplicate])
        #expect(repeated.rows.map(\.destinationName) == ["A (3)", "A (2)"])
    }

    @Test func literalNumericSuffixIsNotProvenanceAndAnActualOriginSurvivesReloadAndRename() throws {
        let incoming = server("Lab", "shared.test")
        let archive = try ProfileTransfer.decode(ProfileTransfer.export([incoming]))
        let literal = server("Lab (2)", "shared.test")
        #expect(literal.profileImportOriginName == nil)
        #expect(archive.preview(against: [literal]).rows.map(\.status) == [.add])

        let collision = server("Lab", "other.test")
        let initial = archive.preview(against: [literal, collision])
        let imported = try #require(initial.additions.first)
        #expect(imported.name == "Lab (3)")
        #expect(imported.profileImportOriginName == "Lab")
        let saved = AppConfig(servers: [literal, collision, imported], refreshSeconds: 4)
        let restored = try JSONDecoder().decode(AppConfig.self, from: JSONEncoder().encode(saved))
        var renamed = try #require(restored.server(id: imported.id))
        renamed.name = "Custom name"
        let repeated = archive.preview(against: [literal, renamed])
        #expect(repeated.rows.map(\.status) == [.duplicate])
        #expect(repeated.rows.first?.destinationName == "Custom name")
        #expect(repeated.additions.isEmpty)

        let legacy = try JSONDecoder().decode(ServerConfig.self, from: Data(#"{"name":"Legacy","host":"legacy.test"}"#.utf8))
        #expect(legacy.profileImportOriginName == nil)
    }

    @Test func oneRenamedProfileCannotClaimTwoExplicitNamesInACombinedArchive() throws {
        let source = server("A", "shared.test")
        let literal = server("A (2)", "shared.test")
        let firstArchive = try ProfileTransfer.decode(ProfileTransfer.export([source]))
        let blocker = server("A", "other.test")
        let alias = try #require(firstArchive.preview(against: [blocker]).additions.first)
        #expect(alias.name == "A (2)")
        let combined = try ProfileTransfer.decode(ProfileTransfer.export([literal, source]))
        let preview = combined.preview(against: [blocker, alias])
        #expect(preview.rows.map(\.status) == [.rename, .duplicate])
        #expect(preview.rows.map(\.destinationName) == ["A (2) (2)", "A (2)"])
        #expect(preview.additions.first?.profileImportOriginName == literal.name)
        #expect(combined.preview(against: [blocker, alias] + preview.additions).additions.isEmpty)
    }

    @Test func actualLegacyKeysAndUnicodeAcrossUTFEncodings() throws {
        let ini = """
            [Hosts]
            Count=2
            Host2=第二
            Host1=Семья
            Host3=Old Removed
            CurHost=第二
            [Connection.第二]
            Host=second.test
            Port=9091
            UseSSL=0
            [Connection.Семья]
            Host=https://legacy-user:legacy-token@home.test/daemon/rpc?token=legacy-query
            Port=9100
            UseSSL=1
            RpcPath=/fallback
            UserName=朋友
            Password=ZW5jb2RlZC1wYXNzd29yZA==
            CertPass=cert-secret
            ProxyHost=evil.test
            ProxyPass=proxy-secret
            PathMap=/mnt/Видео=/Volumes/Медиа|/srv/二=smb://smbuser:smbpass@nas.test/二
            DownSpeeds=0, 100, 25, 100, nope
            UpSpeeds=5 10 20
            [Connection.Old Removed]
            Host=stale.test
            [Interface]
            WatchLocalFolder=/private
            """
        let utf8 = Data(ini.utf8)
        let little = try #require(ini.data(using: .utf16LittleEndian))
        let big = try #require(ini.data(using: .utf16BigEndian))
        for data in [utf8, Data([0xef, 0xbb, 0xbf]) + utf8, little, big, Data([0xff, 0xfe]) + little, Data([0xfe, 0xff]) + big] {
            let document = try ProfileTransfer.decode(data)
            #expect(document.format == .legacyINI)
            let preview = document.preview(against: [])
            #expect(preview.additions.map(\.name) == ["Семья", "第二"])
            let first = try #require(preview.additions.first)
            #expect(first.host == "https://home.test/daemon/rpc")
            #expect(first.port == 9100 && first.useHTTPS && first.rpcPath == "/fallback")
            #expect(first.username == "朋友" && first.password == nil)
            #expect(first.pathMappings.map(\.remote) == ["/mnt/Видео", "/srv/二"])
            #expect(first.pathMappings.map(\.local) == ["/Volumes/Медиа", "smb://nas.test/%E4%BA%8C"])
            #expect(first.downSpeedPresets == [25, 100] && first.upSpeedPresets == [5, 10, 20])
            #expect(!first.useCustomHeaders && !first.useCloudflareAccess)
        }
    }

    @Test func repeatedLegacyHostNamesCannotExpandOneUnqualifiedConnection() throws {
        let slots = (1...260).map { "Host\($0)=\($0.isMultiple(of: 2) ? "alias" : "Alias")" }
        let mappings = (1...1500).map { "/srv/\($0)=/Volumes/Media Folder/\($0)" }.joined(separator: "|")
        let ini = """
            [Hosts]
            Count=262
            \(slots.joined(separator: "\n"))
            Host261=Missing
            Host262=Another Missing
            [Connection]
            Host=legacy.test
            PathMap=\(mappings)
            """
        let document = try ProfileTransfer.decode(Data(ini.utf8))
        let preview = document.preview(against: [])
        #expect(preview.rows.map(\.sourceName) == ["Alias", "Missing", "Another Missing"])
        #expect(preview.rows.map(\.status) == [.add, .invalid, .invalid])
        #expect(preview.additions.count == 1)
        #expect(preview.additions.first?.pathMappings.count == 1500)

        let standalone = try ProfileTransfer.decode(Data("[Connection]\nHost=legacy.test\n".utf8))
        #expect(standalone.preview(against: []).additions.map(\.name) == ["legacy.test"])
    }

    @Test func previewIncludesInvalidRowsAndDiscardsSecretFieldsInUntrustedJSON() throws {
        let input = Data(#"""
            {"format":"transmission-remote-profiles","version":1,"profiles":[
              {"name":"Invalid","host":"https://user:secret@"},
              {"name":"Malformed","host":"ok.test","port":"error"},
              {"name":"Safe","host":"safe.test","password":"never","username":"permitted",
               "headers":[{"name":"Secret","value":"gone"}],"useCustomHeaders":true,"useCloudflareAccess":true}
            ]}
            """#.utf8)
        let preview = try ProfileTransfer.decode(input).preview(against: [])
        #expect(preview.rows.map(\.status) == [.invalid, .invalid, .add])
        #expect(preview.rows.map(\.address) == [nil, nil, "safe.test"])
        let imported = try #require(preview.additions.first)
        #expect(imported.password == nil && imported.username == "permitted" && imported.headers.isEmpty)
        #expect(!imported.useCustomHeaders && !imported.useCloudflareAccess)
    }

    @Test func invalidFormatsAndOversizeFilesFailActionably() throws {
        #expect(throws: ProfileTransfer.Error.unsupportedVersion(99)) {
            try ProfileTransfer.decode(Data(#"{"format":"transmission-remote-profiles","version":99}"#.utf8))
        }
        #expect(throws: ProfileTransfer.Error.noProfiles) {
            try ProfileTransfer.decode(Data("[Hosts]\nCount=0\n".utf8))
        }
        #expect(throws: ProfileTransfer.Error.unrecognizedFormat) {
            try ProfileTransfer.decode(Data("[MainForm]\nTop=0\n".utf8))
        }
        #expect(throws: ProfileTransfer.Error.malformed) {
            try ProfileTransfer.decode(Data(#"{"format":"transmission-remote-profiles","version":1,"profiles":null}"#.utf8))
        }
        #expect(throws: ProfileTransfer.Error.tooLarge) {
            try ProfileTransfer.decode(Data(repeating: 32, count: ProfileTransfer.maximumFileBytes + 1))
        }
        #expect(throws: ProfileTransfer.Error.invalidExport) {
            try ProfileTransfer.export([server("Bad", "https://user:password@")])
        }
    }

    @Test func separatorsCannotLeakQueryFragmentOrAmbiguousUserInfoIntoFallbackHosts() throws {
        let source = server("Safe", "http://127.0.0.1?token=first,sentinel-query\nreal.test, second.test\nhttps://elsewhere.test/rpc#first,sentinel-fragment")
        let data = try ProfileTransfer.export([source])
        #expect(!String(decoding: data, as: UTF8.self).contains("sentinel"))
        let expected = "http://127.0.0.1, real.test, second.test, https://elsewhere.test/rpc"
        #expect(try ProfileTransfer.decode(data).preview(against: []).additions.first?.host == expected)
        #expect(throws: ProfileTransfer.Error.invalidExport) {
            try ProfileTransfer.export([server("Ambiguous", "http://prefix,sentinel-user@127.0.0.1")])
        }
        let input = Data(#"""
            {"format":"transmission-remote-profiles","version":1,"profiles":[
              {"name":"Ambiguous","host":"http://prefix,sentinel-user@127.0.0.1"}
            ]}
            """#.utf8)
        let preview = try ProfileTransfer.decode(input).preview(against: [])
        #expect(preview.rows.map(\.status) == [.invalid])
        #expect(preview.rows.first?.address == nil && preview.additions.isEmpty)
    }
}
