import Foundation
import Testing
@testable import BpmSpotify

@Suite("PKCE·로그인")
struct SpotifyAuthTests {
    @Test("RFC 7636 부록 B 테스트 벡터")
    func challengeMatchesRFC() {
        #expect(PKCE.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
            == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    }

    @Test func verifierUsesAllowedCharset() {
        let v = PKCE.makeVerifier()
        #expect(v.count == 64)
        #expect(v.allSatisfy { $0.isLetter || $0.isNumber || "-._~".contains($0) })
        #expect(PKCE.makeVerifier() != v)
    }

    @Test("인가 URL에 PKCE·스코프·state가 들어간다")
    func authorizationURL() {
        let req = AuthorizationRequest(config: TestData.config, state: "s1", codeVerifier: String(repeating: "a", count: 43))
        let items = URLComponents(url: req.url, resolvingAgainstBaseURL: false)!.queryItems!
        let q = { (n: String) in items.first { $0.name == n }?.value }
        #expect(req.url.host == "accounts.spotify.com")
        #expect(q("response_type") == "code")
        #expect(q("code_challenge_method") == "S256")
        #expect(q("code_challenge") == PKCE.challenge(for: String(repeating: "a", count: 43)))
        #expect(q("redirect_uri") == "bpmrun://callback")
        #expect(q("state") == "s1")
        #expect(q("scope")?.contains("user-modify-playback-state") == true)
        #expect(q("client_secret") == nil)
    }

    @Test("콜백 처리: 성공 / state 불일치 / 사용자 거부")
    func callbackParsing() throws {
        let req = AuthorizationRequest(config: TestData.config, state: "s1")
        #expect(try req.code(fromCallback: URL(string: "bpmrun://callback?code=abc&state=s1")!) == "abc")
        #expect(throws: SpotifyError.stateMismatch) {
            try req.code(fromCallback: URL(string: "bpmrun://callback?code=abc&state=evil")!)
        }
        #expect(throws: SpotifyError.authorizationDenied("access_denied")) {
            try req.code(fromCallback: URL(string: "bpmrun://callback?error=access_denied&state=s1")!)
        }
    }

    @Test("로그인 완료: code_verifier로 토큰을 교환하고 저장한다")
    func completeLogin() async throws {
        let stub = StubTransport()
        stub.on("POST /api/token", .init(status: 200, body: TestData.tokenJSON))
        let (client, store) = TestData.client(stub, token: nil)
        let req = AuthorizationRequest(config: TestData.config, state: "s1", codeVerifier: String(repeating: "v", count: 50))

        try await client.completeLogin(req, callback: URL(string: "bpmrun://callback?code=abc&state=s1")!)

        let body = stub.requests("POST /api/token")[0].bodyString
        #expect(body.contains("grant_type=authorization_code"))
        #expect(body.contains("code=abc"))
        #expect(body.contains("code_verifier=\(String(repeating: "v", count: 50))"))
        #expect(body.contains("redirect_uri=bpmrun%3A%2F%2Fcallback"))
        #expect(try store.load() == SpotifyToken(accessToken: "access-2", refreshToken: "refresh-2",
                                                 expiresAt: TestData.t0.addingTimeInterval(3600)))
        #expect(await client.isLoggedIn)
    }

    @Test("토큰 설명 문자열에 토큰 값이 노출되지 않는다")
    func tokenIsRedacted() {
        let token = TestData.freshToken("secret-access")
        #expect(!"\(token)".contains("secret-access"))
        #expect(!String(reflecting: token).contains("refresh-1"))
    }

    @Test func configFromEnvironment() {
        #expect(SpotifyAppConfig.fromEnvironment([:]) == nil)
        let c = SpotifyAppConfig.fromEnvironment(["SPOTIFY_CLIENT_ID": "id", "SPOTIFY_REDIRECT_URI": "bpmrun://cb"])
        #expect(c?.clientID == "id")
    }
}

@Suite("토큰 갱신")
struct TokenRefreshTests {
    @Test("만료 60초 전이면 요청 전에 갱신하고, 응답에 refresh_token이 없으면 기존 값을 유지")
    func refreshesBeforeExpiry() async throws {
        let stub = StubTransport()
        stub.on("POST /api/token", .init(status: 200, body: TestData.refreshedJSONWithoutRefresh))
        stub.on("GET /v1/me/player", .init(status: 204, body: ""))
        let (client, store) = TestData.client(stub, token: TestData.freshToken(expiresIn: 30))

        _ = try await client.playbackState()

        #expect(stub.requests("POST /api/token")[0].bodyString.contains("grant_type=refresh_token"))
        #expect(stub.requests("GET /v1/me/player")[0].bearer == "Bearer access-2")
        #expect(try store.load()?.refreshToken == "refresh-1")
    }

    @Test("401이면 한 번 갱신하고 재시도")
    func retriesOn401() async throws {
        let stub = StubTransport()
        stub.on("GET /v1/me/player",
                .init(status: 401, body: #"{"error":{"status":401,"message":"The access token expired"}}"#),
                .init(status: 204, body: ""))
        stub.on("POST /api/token", .init(status: 200, body: TestData.tokenJSON))
        let (client, _) = TestData.client(stub)

        let state = try await client.playbackState()
        #expect(state == nil)
        #expect(stub.requests("GET /v1/me/player").map(\.bearer) == ["Bearer access-1", "Bearer access-2"])
    }

    @Test("리프레시가 거부되면 토큰을 지우고 notLoggedIn")
    func refreshRejected() async throws {
        let stub = StubTransport()
        stub.on("POST /api/token", .init(status: 400, body: #"{"error":"invalid_grant","error_description":"Refresh token revoked"}"#))
        let (client, store) = TestData.client(stub, token: TestData.freshToken(expiresIn: -10))

        await #expect(throws: SpotifyError.notLoggedIn) { try await client.playbackState() }
        #expect(try store.load() == nil)
        #expect(await !client.isLoggedIn)
    }

    @Test("동시에 여러 요청이 와도 갱신은 한 번만")
    func refreshIsDeduplicated() async throws {
        let stub = StubTransport()
        stub.on("POST /api/token", .init(status: 200, body: TestData.tokenJSON))
        stub.on("GET /v1/me/player", .init(status: 204, body: ""))
        stub.on("GET /v1/me/player/devices", .init(status: 200, body: #"{"devices":[]}"#))
        let (client, _) = TestData.client(stub, token: TestData.freshToken(expiresIn: 0))

        async let a = client.playbackState()
        async let b = client.devices()
        _ = try await (a, b)
        #expect(stub.requests("POST /api/token").count == 1)
    }

    @Test("로그인 안 된 상태에서 API 호출은 notLoggedIn")
    func notLoggedIn() async {
        let (client, _) = TestData.client(StubTransport(), token: nil)
        await #expect(throws: SpotifyError.notLoggedIn) { try await client.devices() }
    }
}
