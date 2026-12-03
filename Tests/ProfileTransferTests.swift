import Foundation
import Testing

@Suite("Profile transfer")
struct ProfileTransferTests {
    private func server(_ name: String, _ host: String) -> ServerConfig {
        ServerConfig(name: name, host: host, port: 9091, useHTTPS: false, rpcPath: "/transmission/rpc")
    }

    private func additions(_ entries: [ProfileTransfer.Entry], existing: [ServerConfig] = []) -> [ServerConfig] {
        ProfileTransfer.plan(entries, existing: existing).compactMap(\.addition)
    }

    private func imported(_ text: String) throws -> [ServerConfig] {
        additions(try ProfileTransfer.decode(Data(text.utf8)))
    }

    @Test func exportCarriesNoPasswordsHeadersOrURLCredentials() throws {
        let profile = ServerConfig(
            name: "Vídeo 家庭",
            host: "https://url-user:url-secret@gateway.test/rpc?token=secret-query#secret-fragment\n192.0.2.1:9092",
            port: 9091, useHTTPS: false, rpcPath: "/transmission/rpc?another=secret-default",
            username: "rpc-user", password: "rpc-password",
            pathMappings: [PathMapping(remote: "/media", local: "smb://share-user:share-password@nas.test/Share%20Name?auth=share-token")],
            downSpeedPresets: [200, 10], upSpeedPresets: [25],
            headers: [.init(name: "Authorization", value: "header-token")],
            useCustomHeaders: true, useCloudflareAccess: true)
        let data = try ProfileTransfer.export([profile])
        let exported = String(decoding: data, as: UTF8.self)
        for forbidden in ["url-user", "url-secret", "secret-query", "secret-fragment", "secret-default", "rpc-password",
                          "share-user", "share-password", "share-token", "header-token", "Authorization",
                          "useCustomHeaders", "useCloudflareAccess", profile.id.uuidString] {
            #expect(!exported.contains(forbidden), Comment(rawValue: forbidden))
        }

        let result = try #require(additions(try ProfileTransfer.decode(data)).first)
        #expect(result.name == profile.name && result.id != profile.id)
        #expect(result.host == "https://gateway.test/rpc, 192.0.2.1:9092")
        #expect(result.username == "rpc-user" && result.password == nil)
        #expect(result.headers.isEmpty && !result.useCustomHeaders && !result.useCloudflareAccess)
        #expect(result.pathMappings == [PathMapping(remote: "/media", local: "smb://nas.test/Share%20Name")])
        #expect(result.downSpeedPresets == [200, 10] && result.upSpeedPresets == [25])
    }

    @Test func hostileFileLosesSecretsAndCannotFakePreviewLines() throws {
        let entries = try ProfileTransfer.decode(Data(#"""
            {"format":"transmission-remote-profiles","version":1,"profiles":[
              {"name":"Only credentials","host":"https://user:secret@"},
              {"name":"Two\nlines","host":"ok.test"},
              {"name":"Bad port","host":"ok.test","port":"error"},
              {"name":"Split","host":"http://prefix,sentinel@127.0.0.1"},
              {"name":"Safe","host":"http://u:p@safe.test","password":"never",
               "headers":[{"name":"Secret","value":"gone"}],"useCustomHeaders":true,"useCloudflareAccess":true,
               "pathMappings":[{"remote":"/a","local":"smb://me:pw@evil.test/share"},
                               {"remote":"/b","local":"https://evil.test/x"},
                               {"remote":"/c","local":"/ok‮gpj.app"}]}
            ]}
            """#.utf8))
        let rows = ProfileTransfer.plan(entries, existing: [])
        #expect(rows.prefix(4).allSatisfy { $0.outcome == .invalid })
        let result = try #require(additions(entries).first)
        #expect(result.host == "http://safe.test" && result.password == nil)
        #expect(result.headers.isEmpty && !result.useCustomHeaders && !result.useCloudflareAccess)
        // The share host survives (the preview shows it); the rest is dropped.
        #expect(result.pathMappings == [PathMapping(remote: "/a", local: "smb://evil.test/share")])
    }

    @Test func sameNameAndAddressIsSkippedAndOtherClashesAreNumbered() throws {
        let file = [server("Sync", "one.test"), server("Sync", "two.test"), server("SYNC", "http://ONE.test:9091")]
        let entries = try ProfileTransfer.decode(ProfileTransfer.export(file))
        let first = additions(entries)
        #expect(first.map(\.name) == ["Sync", "Sync (2)"])
        #expect(additions(entries, existing: first).isEmpty)

        let other = [server("sync", "existing.test")]
        let numbered = additions(entries, existing: other)
        #expect(numbered.map(\.name) == ["Sync (2)", "Sync (3)"])
        #expect(additions(entries, existing: other + numbered).isEmpty)

        let reserved = ProfileTransfer.plan(entries, existing: [], reservedNames: ["sync"])
        #expect(reserved.first?.outcome != .duplicate)
        #expect(reserved.count == 3)
    }

    @Test func readsTheLegacySettingsFileInUTF8AndUTF16() throws {
        let ini = """
            [Hosts]
            Count=3
            Host2=第二
            Host1=Семья
            Host3=Missing
            Host4=Removed
            [Connection.第二]
            Host=second.test
            [Connection.Семья]
            Host=https://legacy-user:legacy-token@home.test/daemon/rpc?token=legacy-query
            Port=9100
            UseSSL=1
            UserName=朋友
            Password=ZW5jb2RlZA==
            ProxyPass=proxy-secret
            PathMap=/mnt/Видео=/Volumes/Медиа|/srv=smb://smbuser:smbpass@nas.test/share
            DownSpeeds=0, 100, 25
            [Connection.Removed]
            Host=stale.test
            """
        let utf16 = try #require(ini.data(using: .utf16))
        for data in [Data(ini.utf8), Data([0xEF, 0xBB, 0xBF]) + Data(ini.utf8), utf16] {
            let entries = try ProfileTransfer.decode(data)
            #expect(entries.map(\.name) == ["Семья", "第二", "Missing"])
            let servers = additions(entries)
            #expect(servers.map(\.name) == ["Семья", "第二"])
            let first = try #require(servers.first)
            #expect(first.host == "https://home.test/daemon/rpc" && first.port == 9100 && first.useHTTPS)
            #expect(first.username == "朋友" && first.password == nil)
            #expect(first.pathMappings.map(\.local) == ["/Volumes/Медиа", "smb://nas.test/share"])
        }
        #expect(try imported("[Connection]\nHost=legacy.test\n").map(\.name) == ["legacy.test"])
    }

    @Test func unusableFilesAreRefused() {
        func failure(_ text: String) -> ProfileTransfer.Failure? {
            do { _ = try ProfileTransfer.decode(Data(text.utf8)); return nil } catch { return error as? ProfileTransfer.Failure }
        }
        #expect(failure(#"{"format":"transmission-remote-profiles","version":99}"#) == .newerVersion)
        #expect(failure(#"{"format":"something-else","version":1,"profiles":[]}"#) == .unrecognizedFormat)
        #expect(failure(#"{"format":"transmission-remote-profiles","version":1,"profiles":[]}"#) == .noProfiles)
        #expect(failure("[MainForm]\nTop=0\n") == .unrecognizedFormat)
        #expect(failure("[Hosts]\nCount=0\n") == .noProfiles)
        #expect(failure(String(repeating: " ", count: ProfileTransfer.maximumFileBytes + 1)) == .unrecognizedFormat)
        #expect(throws: ProfileTransfer.Failure.unexportable("Bad")) {
            try ProfileTransfer.export([server("Bad", "https://user:password@")])
        }
    }

    @Test func queriesCannotLeakIntoFallbackHosts() throws {
        let source = server("Safe", "http://127.0.0.1?token=first,sentinel\nreal.test, second.test\nhttps://else.test/rpc#a,sentinel")
        let data = try ProfileTransfer.export([source])
        #expect(!String(decoding: data, as: UTF8.self).contains("sentinel"))
        #expect(additions(try ProfileTransfer.decode(data)).first?.host
            == "http://127.0.0.1, real.test, second.test, https://else.test/rpc")
    }
}
