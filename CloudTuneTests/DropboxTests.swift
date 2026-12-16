import Foundation
import GRDB
import Testing
@testable import CloudTune

/// Answers HTTP requests in tests so nothing reaches the real Dropbox.
final class MockURLProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: ((URLRequest) -> (Int, Data))?
    nonisolated(unsafe) static var requests: [URLRequest] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var req = request
        if req.httpBody == nil, let stream = req.httpBodyStream {   // URLSession moves bodies into a stream
            stream.open(); defer { stream.close() }
            var data = Data(); var buf = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable { let n = stream.read(&buf, maxLength: buf.count); if n <= 0 { break }; data.append(buf, count: n) }
            req.httpBody = data
        }
        Self.requests.append(req)
        let (status, body) = Self.handler?(req) ?? (500, Data())
        let resp = HTTPURLResponse(url: req.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}

    static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        return URLSession(configuration: config)
    }
}

private func form(_ req: URLRequest) -> [String: String] {
    let body = String(data: req.httpBody ?? Data(), encoding: .utf8) ?? ""
    return Dictionary(uniqueKeysWithValues: body.split(separator: "&").map { pair -> (String, String) in
        let kv = pair.split(separator: "=", maxSplits: 1).map(String.init)
        return (kv[0], kv.count > 1 ? (kv[1].removingPercentEncoding ?? kv[1]) : "")
    })
}

@Suite(.serialized)
struct DropboxTests {
    init() { MockURLProtocol.handler = nil; MockURLProtocol.requests = [] }

    @Test func pkceChallengeIsBase64URLSHA256() {
        // Expected value computed independently (Python hashlib + urlsafe_b64encode).
        #expect(PKCE(verifier: "dBjftJeZ4CVP-mJ92ZtiTTDTKRexnbpfmh5BgLQi4JN4").challenge
                == "_uwjnk2eN-Jo9JDFEJ9puToov_UEPjP_yM6k81r6gmw")
        let made = PKCE.make()
        #expect(made.verifier.count >= 43)
        #expect(!made.verifier.contains("=") && !made.verifier.contains("+") && !made.verifier.contains("/"))
    }

    @Test func authorizeURLAsksForOfflineAccessWithPKCE() throws {
        let pkce = PKCE(verifier: "abc")
        let items = try #require(URLComponents(url: DropboxTokenStore.authorizeURL(pkce: pkce),
                                               resolvingAgainstBaseURL: false)?.queryItems)
        let q = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
        #expect(q["client_id"] == DropboxConfig.appKey)
        #expect(q["code_challenge"] == pkce.challenge)
        #expect(q["code_challenge_method"] == "S256")
        #expect(q["token_access_type"] == "offline")
        #expect(q["redirect_uri"] == "db-\(DropboxConfig.appKey)://2/token")
    }

    @Test func signInExchangesCodeAndRefreshesWhenExpired() async throws {
        let store = DropboxTokenStore(session: MockURLProtocol.session(), keychainService: "DropboxTests-\(UUID().uuidString)")
        MockURLProtocol.handler = { req in
            let f = form(req)
            if f["grant_type"] == "authorization_code" {
                return (200, Data(#"{"access_token":"A1","expires_in":-10,"refresh_token":"R1","account_id":"acct"}"#.utf8))
            }
            return (200, Data(#"{"access_token":"A2","expires_in":14400}"#.utf8))
        }
        let pkce = PKCE(verifier: "verifier-123")
        try await store.finishSignIn(callbackURL: URL(string: "db-x://2/token?code=THECODE")!, pkce: pkce)
        let exchange = form(MockURLProtocol.requests[0])
        #expect(exchange["code"] == "THECODE")
        #expect(exchange["code_verifier"] == "verifier-123")
        #expect(exchange["client_id"] == DropboxConfig.appKey)
        #expect(await store.isConnected)

        // A1 is already expired, so asking for a token refreshes it with R1.
        #expect(try await store.accessToken() == "A2")
        let refresh = form(MockURLProtocol.requests[1])
        #expect(refresh["grant_type"] == "refresh_token")
        #expect(refresh["refresh_token"] == "R1")
        #expect(try await store.accessToken() == "A2")       // now valid: no extra request
        #expect(MockURLProtocol.requests.count == 2)
        await store.disconnectLocallyForTesting()
    }

    @Test func revokedRefreshTokenSignsOut() async throws {
        let store = DropboxTokenStore(session: MockURLProtocol.session(), keychainService: "DropboxTests-\(UUID().uuidString)")
        await store.setTokensForTesting(DropboxTokens(accessToken: "old", refreshToken: "revoked",
                                                      expiresAt: .distantPast, accountID: nil))
        MockURLProtocol.handler = { _ in (400, Data(#"{"error":"invalid_grant"}"#.utf8)) }
        await #expect(throws: DropboxError.self) { try await store.accessToken() }
        #expect(!(await store.isConnected))
    }

    @Test func signInErrorFromDropboxIsReported() async {
        let store = DropboxTokenStore(session: MockURLProtocol.session(), keychainService: "DropboxTests-\(UUID().uuidString)")
        let url = URL(string: "db-x://2/token?error=access_denied&error_description=The+user+denied")!
        await #expect(throws: DropboxError.self) { try await store.finishSignIn(callbackURL: url, pkce: PKCE(verifier: "v")) }
        #expect(MockURLProtocol.requests.isEmpty)
    }

    @Test func listFolderFollowsPagesAndSortsFoldersFirst() async throws {
        let store = DropboxTokenStore(session: MockURLProtocol.session(), keychainService: "DropboxTests-\(UUID().uuidString)")
        await store.setTokensForTesting(DropboxTokens(accessToken: "T", refreshToken: "R",
                                                      expiresAt: .distantFuture, accountID: nil))
        MockURLProtocol.handler = { req in
            if req.url!.path.hasSuffix("/continue") {
                return (200, Data(#"{"entries":[{".tag":"folder","name":"Albums","id":"id:f1","path_lower":"/music/albums","path_display":"/Music/Albums"},{".tag":"deleted","name":"old.mp3"}],"cursor":"c2","has_more":false}"#.utf8))
            }
            return (200, Data(#"{"entries":[{".tag":"file","name":"b Song.mp3","id":"id:2","path_lower":"/music/b song.mp3","path_display":"/Music/b Song.mp3","size":100},{".tag":"file","name":"A Song.FLAC","id":"id:1","path_lower":"/music/a song.flac","path_display":"/Music/A Song.FLAC","size":200},{".tag":"file","name":"notes.txt","id":"id:3","path_lower":"/music/notes.txt","path_display":"/Music/notes.txt"}],"cursor":"c1","has_more":true}"#.utf8))
        }
        let client = DropboxClient(tokens: store, session: MockURLProtocol.session())
        let entries = try await client.listFolder(path: "/music")
        #expect(entries.map(\.name) == ["Albums", "A Song.FLAC", "b Song.mp3", "notes.txt"])
        #expect(entries.filter(\.isAudio).map(\.id) == ["id:1", "id:2"])
        #expect(MockURLProtocol.requests.first?.value(forHTTPHeaderField: "Authorization") == "Bearer T")
    }

    @Test func apiArgHeaderIsASCII() {
        #expect(DropboxClient.apiArg(["path": "/Música/🎵.mp3"]) == #"{"path":"\/M\u00fasica\/\ud83c\udfb5.mp3"}"#)
    }

    @Test func cloudSongRoundTripsThroughTheDatabase() throws {
        let db = try LibraryDatabase(dbQueue: DatabaseQueue())
        let cloud = CloudFile(provider: "dropbox", fileID: "id:abc", path: "/Music/Goblin/Yonkers.mp3",
                              folderKey: CloudFile.dropboxFolderKey(path: "/music/goblin"))
        db.saveCloudFolder(CloudFolder(key: cloud.folderKey, name: "Goblin", provider: "dropbox", path: "/Music/Goblin"))
        db.saveSongs([Song(id: "dropbox:id:abc", title: "Yonkers", artist: "", album: "Goblin", duration: 0,
                           url: cloud.localURL, cloud: cloud)])

        let song = try #require(db.fetchSongs().first)
        #expect(song.cloud == cloud)
        #expect(song.url == cloud.localURL)
        #expect(song.url.path.contains("/Cloud/dropbox/"))
        #expect(db.fetchCloudFolders().map(\.name) == ["Goblin"])

        db.deleteFolder(key: cloud.folderKey)
        #expect(db.fetchSongs().isEmpty)
        #expect(db.fetchCloudFolders().isEmpty)
    }

    @Test func albumLookupSkipsAlbumsWithNoArtist() {
        let song = Song(id: "x", title: "T", artist: "", album: "Goblin", duration: 0, url: URL(fileURLWithPath: "/x.mp3"))
        #expect(AlbumLookup.groups(in: [song], defaultArtworkID: nil).isEmpty)
    }

    // MARK: - Reading tags without downloading the whole song

    @Test func id3TagSizeReadsSynchsafeHeader() {
        // "ID3", v4.0, no flags, size 0x00 0x00 0x02 0x01 = 257 (7 bits per byte) + 10-byte header
        let header = Data([0x49, 0x44, 0x33, 4, 0, 0, 0, 0, 2, 1])
        #expect(FileTags.id3TagSize(header) == 267)
        #expect(FileTags.id3TagSize(Data("fLaC0000000".utf8)) == nil)
    }

    @Test func mp4BoxesHandleLargeSizes() {
        var d = Data([0, 0, 0, 16]) + Data("ftyp".utf8) + Data(count: 8)
        d += Data([0, 0, 0, 1]) + Data("mdat".utf8) + Data([0, 0, 0, 0, 0, 0, 0, 0x20]) + Data(count: 16)
        d += Data([0, 0, 0, 8]) + Data("moov".utf8)
        let boxes = FileTags.mp4Boxes(d)
        #expect(boxes.map(\.type) == ["ftyp", "mdat", "moov"])
        #expect(boxes[1].size == 32)
        #expect(boxes[2].offset == 48)
    }

    /// The sample song keeps its tags after the audio (like many M4A files): only the header and
    /// the tail should be downloaded, and the tags and length still come through.
    @MainActor @Test func m4aTagsAtTheEndAreReadWithoutTheAudio() async throws {
        let url = try #require(Bundle.main.url(forResource: "DemoSong", withExtension: "m4a"))
        let file = try Data(contentsOf: url)
        let store = DropboxTokenStore(session: MockURLProtocol.session(), keychainService: "DropboxTests-\(UUID().uuidString)")
        await store.setTokensForTesting(DropboxTokens(accessToken: "T", refreshToken: "R",
                                                      expiresAt: .distantFuture, accountID: nil))
        MockURLProtocol.handler = { req in
            // "bytes=A-B" or "bytes=A-"
            let range = req.value(forHTTPHeaderField: "Range")!.dropFirst("bytes=".count).split(separator: "-", omittingEmptySubsequences: false)
            let lo = Int(range[0])!
            let hi = range[1].isEmpty ? file.count - 1 : min(Int(range[1])!, file.count - 1)
            return (206, file.subdata(in: lo..<(hi + 1)))
        }
        let downloads = CloudDownloads(client: DropboxClient(tokens: store, session: MockURLProtocol.session()))
        let cloud = CloudFile(provider: "dropbox", fileID: "id:test-\(UUID().uuidString)", path: "/Music/demo.m4a", folderKey: "dropbox:/music")
        let song = Song(id: "dropbox:x", title: "demo", artist: "", album: "Music", duration: 0,
                        url: cloud.localURL, cloud: cloud)

        let tags = await downloads.readTagsAhead(song)
        #expect(tags.title == "Study and Relax")
        #expect(tags.artist == "Kevin MacLeod")
        #expect(abs((tags.duration ?? 0) - 90) < 1)
        let fetched = MockURLProtocol.requests.compactMap { $0.value(forHTTPHeaderField: "Range") }
        #expect(fetched.count == 2)               // the start, then the tail after the audio
        #expect(!cloud.isDownloaded)              // the song itself wasn't downloaded
    }

    // MARK: - Hidden songs

    @Test func hiddenSongsLeaveTheLibraryAndComeBack() throws {
        let db = try LibraryDatabase(dbQueue: DatabaseQueue())
        let key = CloudFile.dropboxFolderKey(path: "/music/goblin")
        db.saveCloudFolder(CloudFolder(key: key, name: "Goblin", provider: "dropbox", path: "/Music/Goblin"))
        func song(_ n: Int) -> Song {
            let cloud = CloudFile(provider: "dropbox", fileID: "id:\(n)", path: "/Music/Goblin/0\(n) Song.mp3", folderKey: key)
            var s = Song(id: "dropbox:id:\(n)", title: "Song \(n)", artist: "Tyler", album: "Goblin", duration: 0,
                         url: cloud.localURL, cloud: cloud)
            s.trackNumber = n
            return s
        }
        db.saveSongs([song(1), song(2)])

        db.hideSongs([song(2)])
        #expect(db.fetchSongs().map(\.id) == ["dropbox:id:1"])
        let hidden = db.fetchHiddenSongs()
        #expect(hidden.map(\.id) == ["dropbox:id:2"])
        #expect(hidden.first?.folderKey == key)
        #expect(hidden.first?.song.trackNumber == 2)          // the whole song is kept

        db.unhideSongs(ids: ["dropbox:id:2"])
        #expect(db.fetchHiddenSongs().isEmpty)

        // Removing the folder forgets its hidden songs too.
        db.hideSongs([song(1)])
        db.deleteFolder(key: key)
        #expect(db.fetchHiddenSongs().isEmpty)
        #expect(db.fetchSongs().isEmpty)
    }
}
