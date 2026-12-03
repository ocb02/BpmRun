import BpmCore
import Foundation
import Testing
@testable import BpmSpotify

@Suite("Web API 엔드포인트")
struct SpotifyClientTests {
    @Test("재생 상태: 곡·컨텍스트·남은 시간을 읽는다")
    func playbackState() async throws {
        let stub = StubTransport()
        stub.on("GET /v1/me/player", .init(status: 200, body: """
            {"is_playing":true,"progress_ms":120000,"device":{"id":"d1","name":"iPhone"},
             "context":{"type":"playlist","uri":"spotify:playlist:p1"},
             "item":{"uri":"spotify:track:t1","name":"곡1","duration_ms":200000,"type":"track"}}
            """))
        let (client, _) = TestData.client(stub)
        let s = try #require(try await client.playbackState())
        #expect(s == PlaybackState(isPlaying: true, progressMs: 120_000, durationMs: 200_000, trackName: "곡1",
                                   trackURI: "spotify:track:t1", contextURI: "spotify:playlist:p1"))
        #expect(s.remainingMs == 80_000)
    }

    @Test("활성 기기가 없으면 nil (204)")
    func noPlayback() async throws {
        let stub = StubTransport()
        stub.on("GET /v1/me/player", .init(status: 204, body: ""))
        let (client, _) = TestData.client(stub)
        #expect(try await client.playbackState() == nil)
    }

    @Test("플레이리스트 곡: 새 형식(item)·옛 형식(track) 모두 읽고, 로컬·에피소드·삭제된 곡은 뺀다, 다음 페이지도 따라간다")
    func playlistItems() async throws {
        let stub = StubTransport()
        stub.on("GET /v1/playlists/p1/items",
                .init(status: 200, body: """
                    {"items":[
                      {"item":{"uri":"spotify:track:a","type":"track","duration_ms":1}},
                      {"item":{"uri":"spotify:episode:e","type":"episode"}},
                      {"item":null},
                      {"is_local":true,"item":{"uri":"spotify:local:x","type":"track"}},
                      {"track":{"uri":"spotify:track:b","type":"track"}}
                    ],"next":"https://api.spotify.com/v1/playlists/p1/items?offset=50&limit=50"}
                    """),
                .init(status: 200, body: #"{"items":[{"item":{"uri":"spotify:track:c","type":"track"}}],"next":null}"#))
        let (client, _) = TestData.client(stub)

        #expect(try await client.playlistTrackURIs(playlistID: "p1") == ["spotify:track:a", "spotify:track:b", "spotify:track:c"])
        let reqs = stub.requests("GET /v1/playlists/p1/items")
        #expect(reqs.count == 2)
        #expect(reqs[1].query("offset") == "50")
    }

    @Test("남의 플레이리스트 곡 목록은 403 → forbidden")
    func playlistNotOwned() async throws {
        let stub = StubTransport()
        stub.on("GET /v1/playlists/p9/items", .init(status: 403, body: #"{"error":{"status":403,"message":"Forbidden"}}"#))
        let (client, _) = TestData.client(stub)
        await #expect(throws: SpotifyError.forbidden("Forbidden")) { try await client.playlistTrackURIs(playlistID: "p9") }
    }

    @Test("내 플레이리스트 목록: 곡 수를 새 필드(items.total)·옛 필드(tracks.total)에서 읽는다")
    func myPlaylists() async throws {
        let stub = StubTransport()
        stub.on("GET /v1/me/playlists", .init(status: 200, body: """
            {"items":[
              {"id":"p1","name":"160대","uri":"spotify:playlist:p1","owner":{"id":"me"},"collaborative":false,"items":{"total":24}},
              {"id":"p2","name":"공유","uri":"spotify:playlist:p2","owner":{"id":"friend"},"collaborative":true,"tracks":{"total":7}},
              {"id":"p3","name":"팔로우","uri":"spotify:playlist:p3","owner":{"id":"spotify"}}
            ],"next":null}
            """))
        let (client, _) = TestData.client(stub)
        let lists = try await client.myPlaylists()
        #expect(lists.map(\.trackCount) == [24, 7, nil])
        #expect(lists[1].collaborative)
        #expect(lists[2].ownerID == "spotify")
    }

    @Test("재생: context_uri와 시작 곡(offset)을 보낸다")
    func playBody() async throws {
        let stub = StubTransport()
        stub.on("PUT /v1/me/player/play", .init(status: 204, body: ""))
        let (client, _) = TestData.client(stub)
        try await client.play(contextURI: "spotify:playlist:p1", startAt: "spotify:track:a")

        let body = try JSONSerialization.jsonObject(with: stub.requests("PUT /v1/me/player/play")[0].httpBody!) as! [String: Any]
        #expect(body["context_uri"] as? String == "spotify:playlist:p1")
        #expect((body["offset"] as? [String: String])?["uri"] == "spotify:track:a")
    }

    @Test("다음 곡: POST /me/player/next")
    func skipNext() async throws {
        let stub = StubTransport()
        stub.on("POST /v1/me/player/next", .init(status: 204, body: ""))
        let (client, _) = TestData.client(stub)
        try await SpotifyPlaybackController(client: client).skipToNext()
        #expect(stub.requests("POST /v1/me/player/next").count == 1)
    }

    @Test("이전 곡: POST /me/player/previous")
    func skipPrevious() async throws {
        let stub = StubTransport()
        stub.on("POST /v1/me/player/previous", .init(status: 204, body: ""))
        let (client, _) = TestData.client(stub)
        try await SpotifyPlaybackController(client: client).skipToPrevious()
        #expect(stub.requests("POST /v1/me/player/previous").count == 1)
    }

    @Test("음악 일시정지: PUT /me/player/pause")
    func pause() async throws {
        let stub = StubTransport()
        stub.on("PUT /v1/me/player/pause", .init(status: 204, body: ""))
        let (client, _) = TestData.client(stub)
        try await SpotifyPlaybackController(client: client).pause()
        #expect(stub.requests("PUT /v1/me/player/pause").count == 1)
    }

    @Test("재개: 본문 없는 PUT /me/player/play — 컨텍스트·곡을 바꾸지 않는다")
    func resume() async throws {
        let stub = StubTransport()
        stub.on("PUT /v1/me/player/play", .init(status: 204, body: ""))
        let (client, _) = TestData.client(stub)
        try await SpotifyPlaybackController(client: client).resume()
        let request = try #require(stub.requests("PUT /v1/me/player/play").first)
        #expect(request.httpBody == nil)
    }

    @Test("음악 조작 오류도 PlaybackError로 바꾼다: 기기 없음")
    func controlErrors() async throws {
        let stub = StubTransport()
        stub.on("PUT /v1/me/player/pause", .init(status: 404, body: """
            {"error":{"status":404,"message":"Player command failed: No active device found","reason":"NO_ACTIVE_DEVICE"}}
            """))
        let (client, _) = TestData.client(stub)
        await #expect(throws: PlaybackError.noActiveDevice) { try await SpotifyPlaybackController(client: client).pause() }
    }

    @Test("큐 추가: uri를 쿼리로 보낸다")
    func queue() async throws {
        let stub = StubTransport()
        stub.on("POST /v1/me/player/queue", .init(status: 200, body: ""))
        let (client, _) = TestData.client(stub)
        try await client.addToQueue(trackURI: "spotify:track:a")
        #expect(stub.requests("POST /v1/me/player/queue")[0].query("uri") == "spotify:track:a")
    }

    @Test("오류 매핑: 429 Retry-After / 기기 없음 / Premium 아님")
    func errorMapping() async throws {
        let stub = StubTransport()
        stub.on("GET /v1/me/player/devices", .init(status: 429, body: "", headers: ["Retry-After": "7"]))
        stub.on("POST /v1/me/player/queue",
                .init(status: 404, body: #"{"error":{"status":404,"message":"Player command failed: No active device found","reason":"NO_ACTIVE_DEVICE"}}"#))
        stub.on("PUT /v1/me/player/play",
                .init(status: 403, body: #"{"error":{"status":403,"message":"Player command failed: Premium required","reason":"PREMIUM_REQUIRED"}}"#))
        let (client, _) = TestData.client(stub)

        await #expect(throws: SpotifyError.rateLimited(retryAfterSec: 7)) { try await client.devices() }
        await #expect(throws: SpotifyError.noActiveDevice) { try await client.addToQueue(trackURI: "spotify:track:a") }
        await #expect(throws: SpotifyError.premiumRequired) { try await client.play(contextURI: "spotify:playlist:p1") }
    }
}

@Suite("SpotifyPlaybackController")
struct SpotifyPlaybackControllerTests {
    func stubWithPlaylist() -> StubTransport {
        let stub = StubTransport()
        stub.on("GET /v1/playlists/p1/items", .init(status: 200, body: """
            {"items":[{"item":{"uri":"spotify:track:a","type":"track"}},
                      {"item":{"uri":"spotify:track:b","type":"track"}},
                      {"item":{"uri":"spotify:track:c","type":"track"}}],"next":null}
            """))
        stub.on("POST /v1/me/player/queue", .init(status: 204, body: ""))
        return stub
    }

    @Test("곡 목록은 한 번만 불러오고, 덱을 다 쓰면 다시 섞되 방금 곡이 바로 나오지 않는다")
    func deckBehaviour() async throws {
        let stub = stubWithPlaylist()
        let (client, _) = TestData.client(stub)
        // 섞기를 "뒤집기"로 고정: 첫 덱 c,b,a → 다 쓰면 다시 c,b,a. 방금 곡은 a라 c부터 그대로 나온다
        let controller = SpotifyPlaybackController(client: client, shuffle: { $0.reversed() })
        for _ in 0..<4 {
            try await controller.enqueueNext(fromPlaylist: "spotify:playlist:p1")
        }
        let queued = stub.requests("POST /v1/me/player/queue").compactMap { $0.query("uri") }
        #expect(queued == ["spotify:track:c", "spotify:track:b", "spotify:track:a", "spotify:track:c"])
        #expect(stub.requests("GET /v1/playlists/p1/items").count == 1)
    }

    @Test("새 덱 첫 곡이 방금 곡이면 뒤로 보낸다")
    func avoidsImmediateRepeat() async throws {
        let stub = stubWithPlaylist()
        let (client, _) = TestData.client(stub)
        // 첫 덱 a,b,c → 마지막 c. 두 번째 덱을 c,a,b로 섞으면 c가 뒤로 가서 a부터
        let orders = Orders([["spotify:track:a", "spotify:track:b", "spotify:track:c"],
                             ["spotify:track:c", "spotify:track:a", "spotify:track:b"]])
        let controller = SpotifyPlaybackController(client: client, shuffle: { _ in orders.next() })
        for _ in 0..<4 {
            try await controller.enqueueNext(fromPlaylist: "spotify:playlist:p1")
        }
        let queued = stub.requests("POST /v1/me/player/queue").compactMap { $0.query("uri") }
        #expect(queued.last == "spotify:track:a")
    }

    @Test("Spotify 오류를 BpmCore 오류로 바꾼다")
    func mapsErrors() async throws {
        let stub = StubTransport()
        stub.on("GET /v1/me/player", .init(status: 429, body: "", headers: ["Retry-After": "3"]))
        stub.on("GET /v1/playlists/p9/items", .init(status: 403, body: #"{"error":{"status":403,"message":"Forbidden"}}"#))
        let (client, _) = TestData.client(stub)
        let controller = SpotifyPlaybackController(client: client)

        await #expect(throws: PlaybackError.rateLimited(retryAfterSec: 3)) { try await controller.state() }
        await #expect(throws: PlaybackError.emptyPlaylist(uri: "spotify:playlist:p9")) {
            try await controller.enqueueNext(fromPlaylist: "spotify:playlist:p9")
        }

        let (loggedOut, _) = TestData.client(StubTransport(), token: nil)
        await #expect(throws: PlaybackError.authorizationRequired) {
            try await SpotifyPlaybackController(client: loggedOut).state()
        }
    }

    @Test("재생 시작: 덱의 첫 곡부터 컨텍스트 재생 후 셔플을 켠다 (셔플 실패는 무시)")
    func playStartsContext() async throws {
        let stub = stubWithPlaylist()
        stub.on("PUT /v1/me/player/play", .init(status: 204, body: ""))
        stub.on("PUT /v1/me/player/shuffle", .init(status: 500, body: ""))
        let (client, _) = TestData.client(stub)
        let controller = SpotifyPlaybackController(client: client, shuffle: { $0 })
        try await controller.play(playlistURI: "spotify:playlist:p1")

        let body = try JSONSerialization.jsonObject(with: stub.requests("PUT /v1/me/player/play")[0].httpBody!) as! [String: Any]
        #expect(body["context_uri"] as? String == "spotify:playlist:p1")
        #expect((body["offset"] as? [String: String])?["uri"] == "spotify:track:a")
        #expect(stub.requests("PUT /v1/me/player/shuffle")[0].query("state") == "true")
    }

    @Test func playlistIDParsing() {
        #expect(SpotifyPlaybackController.playlistID(fromURI: "spotify:playlist:37i9dQ") == "37i9dQ")
        #expect(SpotifyPlaybackController.playlistID(fromURI: "spotify:album:x") == nil)
    }

    @Test("코디네이터와 연결: 목표 밴드가 바뀌면 곡 종료 직전에 그 밴드 곡이 큐에 들어간다")
    func withCoordinator() async throws {
        let stub = stubWithPlaylist()
        stub.on("GET /v1/me/player", .init(status: 200, body: """
            {"is_playing":true,"progress_ms":185000,"context":{"uri":"spotify:playlist:p0"},
             "item":{"uri":"spotify:track:z","name":"z","duration_ms":200000}}
            """))
        let (client, _) = TestData.client(stub)
        let coordinator = PlaybackCoordinator(controller: SpotifyPlaybackController(client: client, shuffle: { $0 }))
        await coordinator.setTarget(BpmBand(id: "band4", lowBpm: 173, highBpm: 177, playlistURI: "spotify:playlist:p1"))

        let r = await coordinator.tick()
        #expect(r.enqueuedBandID == "band4")
        #expect(stub.requests("POST /v1/me/player/queue")[0].query("uri") == "spotify:track:a")
    }
}

final class Orders: @unchecked Sendable {
    private let lock = NSLock()
    private var queue: [[String]]
    init(_ queue: [[String]]) { self.queue = queue }
    func next() -> [String] { lock.withLock { queue.count > 1 ? queue.removeFirst() : queue[0] } }
}
