import Foundation
import Testing
@testable import BpmSpotify

private final class SaveLog: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [SpotifyToken?] = []
    func add(_ t: SpotifyToken?) { lock.withLock { items.append(t) } }
    var all: [SpotifyToken?] { lock.withLock { items } }
}

@Suite("아이폰·워치 토큰 동기화")
struct SyncingTokenStoreTests {
    let older = SpotifyToken(accessToken: "a1", refreshToken: "r1", expiresAt: Date(timeIntervalSinceReferenceDate: 1000))
    let newer = SpotifyToken(accessToken: "a2", refreshToken: "r2", expiresAt: Date(timeIntervalSinceReferenceDate: 5000))

    @Test("이 기기에서 저장·삭제하면 상대에게 알린다")
    func notifiesOnLocalChanges() throws {
        let store = SyncingTokenStore(base: InMemoryTokenStore())
        let log = SaveLog()
        store.onSave = { log.add($0) }
        try store.save(older)
        try store.clear()
        #expect(log.all == [older, nil])
    }

    @Test("상대 토큰은 더 새것일 때만 받고, 받아도 다시 알리지 않는다")
    func adoptsOnlyNewer() throws {
        let store = SyncingTokenStore(base: InMemoryTokenStore(newer))
        let log = SaveLog()
        store.onSave = { log.add($0) }
        #expect(try store.adopt(older) == false)
        #expect(try store.load() == newer)

        let empty = SyncingTokenStore(base: InMemoryTokenStore())
        empty.onSave = { log.add($0) }
        #expect(try empty.adopt(older) == true)
        #expect(try empty.adopt(newer) == true)
        #expect(try empty.load() == newer)
        #expect(log.all.isEmpty)
    }

    @Test("워치에서 갱신한 토큰이 클라이언트를 거쳐 알림으로 나간다")
    func refreshOnWatchIsBroadcast() async throws {
        let stub = StubTransport()
        stub.on("POST /api/token", .init(status: 200, body: TestData.tokenJSON))
        stub.on("GET /v1/me/player", .init(status: 204, body: ""))
        let store = SyncingTokenStore(base: InMemoryTokenStore(TestData.freshToken(expiresIn: 10)))
        let log = SaveLog()
        store.onSave = { log.add($0) }
        let clock = FixedClock(TestData.t0)
        let client = SpotifyClient(config: TestData.config, store: store, transport: stub, now: { clock.now })

        _ = try await client.playbackState()
        #expect(log.all.count == 1)
        #expect(log.all.first??.accessToken == "access-2")
    }
}
