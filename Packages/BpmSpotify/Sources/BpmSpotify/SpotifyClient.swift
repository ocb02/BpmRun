import BpmCore
import Foundation

public struct SpotifyPlaylist: Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let uri: String
    public let ownerID: String
    public let collaborative: Bool
    public let trackCount: Int?
}

public struct SpotifyDevice: Sendable, Equatable, Identifiable {
    public let id: String?
    public let name: String
    public let type: String
    public let isActive: Bool
}

/// Spotify Web API 클라이언트. 이 프로젝트가 쓰는 엔드포인트만 담는다.
///
/// 쓰지 않는 것: `audio-features`·`audio-analysis`·`recommendations` (2024-11 신규 앱 차단).
/// 2026-02 개발 모드 변경 반영: 플레이리스트 곡 목록은 `/playlists/{id}/items`, 항목 키는 `item`.
/// 내가 소유하거나 공동작업하는 플레이리스트만 곡 목록을 읽을 수 있다.
public actor SpotifyClient {
    public let config: SpotifyAppConfig
    private let store: any TokenStore
    private let transport: any HTTPTransport
    private let now: @Sendable () -> Date
    private var refreshTask: Task<SpotifyToken, Error>?

    static let apiBase = URL(string: "https://api.spotify.com/v1")!
    static let tokenURL = URL(string: "https://accounts.spotify.com/api/token")!

    public init(config: SpotifyAppConfig, store: any TokenStore = KeychainTokenStore(),
                transport: any HTTPTransport = URLSessionTransport(),
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.config = config
        self.store = store
        self.transport = transport
        self.now = now
    }

    // MARK: - 로그인

    public var isLoggedIn: Bool { ((try? store.load()) ?? nil) != nil }

    /// 웹 시트가 돌려준 콜백 URL로 로그인을 끝낸다 (code → token 교환).
    public func completeLogin(_ request: AuthorizationRequest, callback: URL) async throws {
        let code = try request.code(fromCallback: callback)
        let token = try await requestToken([
            "grant_type": "authorization_code",
            "code": code,
            "redirect_uri": config.redirectURI,
            "client_id": config.clientID,
            "code_verifier": request.codeVerifier,
        ], previousRefreshToken: nil)
        try store.save(token)
    }

    public func logout() throws {
        refreshTask?.cancel()
        refreshTask = nil
        try store.clear()
    }

    /// 만료가 가까우면 갱신한 토큰. 동시에 여러 요청이 와도 갱신은 한 번만 한다.
    func validToken(forceRefresh: Bool = false) async throws -> SpotifyToken {
        if let refreshTask { return try await refreshTask.value }
        guard let token = try store.load() else { throw SpotifyError.notLoggedIn }
        guard forceRefresh || token.needsRefresh(at: now()) else { return token }

        let task = Task { [config] in
            try await self.requestToken([
                "grant_type": "refresh_token",
                "refresh_token": token.refreshToken,
                "client_id": config.clientID,
            ], previousRefreshToken: token.refreshToken)
        }
        refreshTask = task
        defer { refreshTask = nil }
        do {
            let fresh = try await task.value
            try store.save(fresh)
            return fresh
        } catch let error as SpotifyError where error == .notLoggedIn {
            try? store.clear()
            throw error
        }
    }

    private func requestToken(_ form: [String: String], previousRefreshToken: String?) async throws -> SpotifyToken {
        var request = URLRequest(url: Self.tokenURL)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.formEncode(form).data(using: .utf8)

        let (data, response) = try await transport.send(request)
        if response.statusCode == 400 || response.statusCode == 401 {
            throw SpotifyError.notLoggedIn  // invalid_grant 등 — 리프레시 토큰이 폐기됨
        }
        if response.statusCode == 429 {
            throw SpotifyError.rateLimited(retryAfterSec: Self.retryAfter(response))
        }
        guard (200..<300).contains(response.statusCode) else {
            throw SpotifyError.http(status: response.statusCode, message: Self.errorMessage(data))
        }
        struct Body: Decodable {
            let accessToken: String
            let refreshToken: String?
            let expiresIn: Double
        }
        let body: Body = try Self.decode(data)
        // 갱신 응답에는 refresh_token이 빠질 수 있다 → 기존 값을 유지
        guard let refresh = body.refreshToken ?? previousRefreshToken else {
            throw SpotifyError.decoding("refresh_token 없음")
        }
        return SpotifyToken(accessToken: body.accessToken, refreshToken: refresh,
                            expiresAt: now().addingTimeInterval(body.expiresIn))
    }

    // MARK: - 엔드포인트

    public func currentUserID() async throws -> String {
        struct Me: Decodable { let id: String }
        let me: Me = try Self.decode(try await send("GET", "me").0)
        return me.id
    }

    /// 내 플레이리스트 전부 (팔로우만 한 것 포함). 매핑 화면에서는 `isReadable`로 거른다.
    public func myPlaylists() async throws -> [SpotifyPlaylist] {
        struct Page: Decodable {
            struct Item: Decodable {
                struct Owner: Decodable { let id: String }
                struct Count: Decodable { let total: Int? }
                let id: String
                let name: String
                let uri: String
                let owner: Owner
                let collaborative: Bool?
                let items: Count?   // 2026-02 이후
                let tracks: Count?  // 이전 응답 형식
            }
            let items: [Item?]
            let next: String?
        }
        var result: [SpotifyPlaylist] = []
        var query = [URLQueryItem(name: "limit", value: "50")]
        var path = "me/playlists"
        while true {
            let page: Page = try Self.decode(try await send("GET", path, query: query).0)
            for item in page.items.compactMap({ $0 }) {
                result.append(SpotifyPlaylist(id: item.id, name: item.name, uri: item.uri, ownerID: item.owner.id,
                                              collaborative: item.collaborative ?? false,
                                              trackCount: item.items?.total ?? item.tracks?.total))
            }
            guard let next = page.next, let (nextPath, nextQuery) = Self.relative(next) else { break }
            path = nextPath
            query = nextQuery
        }
        return result
    }

    /// 플레이리스트의 재생 가능한 곡 URI. 로컬 파일·에피소드·삭제된 곡은 뺀다.
    /// 내가 소유·공동작업하지 않는 플레이리스트는 `SpotifyError.forbidden`.
    public func playlistTrackURIs(playlistID: String) async throws -> [String] {
        struct Page: Decodable {
            struct Entry: Decodable {
                struct Track: Decodable {
                    let uri: String?
                    let type: String?
                    let isLocal: Bool?
                }
                let item: Track?   // 2026-02 이후
                let track: Track?  // 이전 응답 형식
                let isLocal: Bool?
            }
            let items: [Entry]
            let next: String?
        }
        var uris: [String] = []
        var query = [URLQueryItem(name: "limit", value: "50"), URLQueryItem(name: "additional_types", value: "track")]
        var path = "playlists/\(playlistID)/items"
        while true {
            let page: Page = try Self.decode(try await send("GET", path, query: query).0)
            for entry in page.items {
                guard let track = entry.item ?? entry.track,
                      let uri = track.uri, uri.hasPrefix("spotify:track:"),
                      track.type == nil || track.type == "track",
                      !(entry.isLocal ?? false), !(track.isLocal ?? false) else { continue }
                uris.append(uri)
            }
            guard let next = page.next, let (nextPath, nextQuery) = Self.relative(next) else { break }
            path = nextPath
            query = nextQuery
        }
        return uris
    }

    /// 현재 재생 상태. 활성 기기가 없으면 nil (204).
    public func playbackState() async throws -> PlaybackState? {
        let (data, response) = try await send("GET", "me/player")
        if response.statusCode == 204 || data.isEmpty { return nil }
        struct Body: Decodable {
            struct Item: Decodable { let uri: String?; let name: String?; let durationMs: Int? }
            struct Context: Decodable { let uri: String? }
            let isPlaying: Bool
            let progressMs: Int?
            let item: Item?
            let context: Context?
        }
        let body: Body = try Self.decode(data)
        return PlaybackState(isPlaying: body.isPlaying, progressMs: body.progressMs ?? 0,
                                    durationMs: body.item?.durationMs ?? 0, trackName: body.item?.name,
                                    trackURI: body.item?.uri, contextURI: body.context?.uri)
    }

    public func devices() async throws -> [SpotifyDevice] {
        struct Body: Decodable {
            struct Device: Decodable { let id: String?; let name: String; let type: String; let isActive: Bool }
            let devices: [Device]
        }
        let body: Body = try Self.decode(try await send("GET", "me/player/devices").0)
        return body.devices.map { SpotifyDevice(id: $0.id, name: $0.name, type: $0.type, isActive: $0.isActive) }
    }

    /// 플레이리스트를 컨텍스트로 재생. `startAt`을 주면 그 곡부터.
    public func play(contextURI: String, startAt trackURI: String? = nil, deviceID: String? = nil) async throws {
        var body: [String: Any] = ["context_uri": contextURI]
        if let trackURI { body["offset"] = ["uri": trackURI] }
        _ = try await send("PUT", "me/player/play", query: Self.deviceQuery(deviceID),
                           body: try JSONSerialization.data(withJSONObject: body))
    }

    public func addToQueue(trackURI: String, deviceID: String? = nil) async throws {
        _ = try await send("POST", "me/player/queue",
                           query: [URLQueryItem(name: "uri", value: trackURI)] + Self.deviceQuery(deviceID))
    }

    public func setShuffle(_ on: Bool, deviceID: String? = nil) async throws {
        _ = try await send("PUT", "me/player/shuffle",
                           query: [URLQueryItem(name: "state", value: on ? "true" : "false")] + Self.deviceQuery(deviceID))
    }

    public func skipToNext(deviceID: String? = nil) async throws {
        _ = try await send("POST", "me/player/next", query: Self.deviceQuery(deviceID))
    }

    /// 이전 곡. Spotify는 몇 초 지났으면 지금 곡을 처음부터 다시 튼다.
    public func skipToPrevious(deviceID: String? = nil) async throws {
        _ = try await send("POST", "me/player/previous", query: Self.deviceQuery(deviceID))
    }

    public func pause(deviceID: String? = nil) async throws {
        _ = try await send("PUT", "me/player/pause", query: Self.deviceQuery(deviceID))
    }

    /// 본문 없는 `PUT /me/player/play` = 멈춘 자리에서 재개 (컨텍스트·곡을 바꾸지 않는다).
    public func resume(deviceID: String? = nil) async throws {
        _ = try await send("PUT", "me/player/play", query: Self.deviceQuery(deviceID))
    }

    // MARK: - 요청 공통

    /// 인증 헤더를 붙여 보낸다. 401이면 토큰을 한 번 갱신해 재시도한다.
    func send(_ method: String, _ path: String, query: [URLQueryItem] = [], body: Data? = nil) async throws
        -> (Data, HTTPURLResponse)
    {
        var token = try await validToken()
        for attempt in 0..<2 {
            var components = URLComponents(url: Self.apiBase.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
            if !query.isEmpty { components.queryItems = query }
            var request = URLRequest(url: components.url!)
            request.httpMethod = method
            request.setValue("Bearer \(token.accessToken)", forHTTPHeaderField: "Authorization")
            if let body {
                request.httpBody = body
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            } else if method != "GET" {
                request.setValue("0", forHTTPHeaderField: "Content-Length")
            }

            let (data, response) = try await transport.send(request)
            switch response.statusCode {
            case 200..<300:
                return (data, response)
            case 401 where attempt == 0:
                token = try await validToken(forceRefresh: true)
                continue
            case 401:
                throw SpotifyError.notLoggedIn
            case 429:
                throw SpotifyError.rateLimited(retryAfterSec: Self.retryAfter(response))
            default:
                throw Self.apiError(status: response.statusCode, data: data)
            }
        }
        throw SpotifyError.notLoggedIn
    }

    static func apiError(status: Int, data: Data) -> SpotifyError {
        struct Body: Decodable {
            struct Inner: Decodable { let message: String?; let reason: String? }
            let error: Inner
        }
        let inner = (try? JSONDecoder().decode(Body.self, from: data))?.error
        let message = inner?.message ?? ""
        switch (status, inner?.reason) {
        case (_, "NO_ACTIVE_DEVICE"): return .noActiveDevice
        case (_, "PREMIUM_REQUIRED"): return .premiumRequired
        case (404, _) where message.localizedCaseInsensitiveContains("active device"): return .noActiveDevice
        case (403, _): return .forbidden(message)
        default: return .http(status: status, message: message)
        }
    }

    static func retryAfter(_ response: HTTPURLResponse) -> Double? {
        (response.value(forHTTPHeaderField: "Retry-After")).flatMap(Double.init)
    }

    static func errorMessage(_ data: Data) -> String {
        struct Body: Decodable { let error: String?; let errorDescription: String? }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let body = try? decoder.decode(Body.self, from: data)
        return body?.errorDescription ?? body?.error ?? ""
    }

    static func decode<T: Decodable>(_ data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw SpotifyError.decoding(String(describing: error))
        }
    }

    static func formEncode(_ form: [String: String]) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return form.keys.sorted().map { key in
            "\(key)=\(form[key]!.addingPercentEncoding(withAllowedCharacters: allowed)!)"
        }.joined(separator: "&")
    }

    static func deviceQuery(_ deviceID: String?) -> [URLQueryItem] {
        deviceID.map { [URLQueryItem(name: "device_id", value: $0)] } ?? []
    }

    /// 페이지의 `next` 절대 URL을 apiBase 기준 상대 경로와 쿼리로 바꾼다.
    static func relative(_ absolute: String) -> (String, [URLQueryItem])? {
        guard let components = URLComponents(string: absolute),
              components.path.hasPrefix("/v1/") else { return nil }
        return (String(components.path.dropFirst(4)), components.queryItems ?? [])
    }
}
