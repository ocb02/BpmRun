import CryptoKit
import Foundation

/// Spotify 개발자 대시보드에 등록한 앱 정보. Client ID는 `.env` 또는 Xcode 스킴 환경변수로 주입한다.
public struct SpotifyAppConfig: Sendable, Equatable {
    public let clientID: String
    public let redirectURI: String
    public let scopes: [String]

    /// 이 앱이 쓰는 권한: 재생 상태 읽기·제어, 내 플레이리스트(비공개·공동 포함) 읽기.
    public static let requiredScopes = [
        "user-read-playback-state",
        "user-modify-playback-state",
        "playlist-read-private",
        "playlist-read-collaborative",
    ]

    public init(clientID: String, redirectURI: String, scopes: [String] = SpotifyAppConfig.requiredScopes) {
        self.clientID = clientID
        self.redirectURI = redirectURI
        self.scopes = scopes
    }

    /// 환경변수 `SPOTIFY_CLIENT_ID`, `SPOTIFY_REDIRECT_URI`에서 읽는다. 없으면 nil.
    public static func fromEnvironment(_ env: [String: String] = ProcessInfo.processInfo.environment) -> SpotifyAppConfig? {
        guard let id = env["SPOTIFY_CLIENT_ID"], !id.isEmpty,
              let redirect = env["SPOTIFY_REDIRECT_URI"], !redirect.isEmpty else { return nil }
        return SpotifyAppConfig(clientID: id, redirectURI: redirect)
    }
}

/// 액세스·리프레시 토큰. Keychain에만 저장한다 (UserDefaults 금지). 로그에 찍지 않는다.
public struct SpotifyToken: Sendable, Equatable, Codable {
    public let accessToken: String
    public let refreshToken: String
    public let expiresAt: Date

    public init(accessToken: String, refreshToken: String, expiresAt: Date) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
    }

    /// 만료 60초 전부터 갱신 대상으로 본다.
    public func needsRefresh(at now: Date) -> Bool {
        now.addingTimeInterval(60) >= expiresAt
    }
}

extension SpotifyToken: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String { "SpotifyToken(expiresAt: \(expiresAt), <redacted>)" }
    public var debugDescription: String { description }
}

/// Authorization Code + PKCE. 클라이언트 시크릿을 앱에 넣지 않는다.
public enum PKCE {
    /// RFC 7636: 43~128자, [A-Z a-z 0-9 - . _ ~]
    public static func makeVerifier(length: Int = 64) -> String {
        precondition((43...128).contains(length))
        let charset = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        var rng = SystemRandomNumberGenerator()
        return String((0..<length).map { _ in charset.randomElement(using: &rng)! })
    }

    /// code_challenge = BASE64URL(SHA256(verifier)), 패딩 없음.
    public static func challenge(for verifier: String) -> String {
        let digest = SHA256.hash(data: Data(verifier.utf8))
        return Data(digest).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// CSRF 방지용 state.
    public static func makeState() -> String { makeVerifier(length: 43) }
}

/// 로그인 한 번에 필요한 값. 웹 시트를 열기 전에 만들고, 콜백을 받을 때까지 보관한다.
public struct AuthorizationRequest: Sendable, Equatable {
    public let url: URL
    public let state: String
    public let codeVerifier: String

    public init(config: SpotifyAppConfig, state: String = PKCE.makeState(), codeVerifier: String = PKCE.makeVerifier()) {
        var components = URLComponents(string: "https://accounts.spotify.com/authorize")!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: config.clientID),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: config.redirectURI),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "code_challenge", value: PKCE.challenge(for: codeVerifier)),
            URLQueryItem(name: "scope", value: config.scopes.joined(separator: " ")),
            URLQueryItem(name: "state", value: state),
        ]
        self.url = components.url!
        self.state = state
        self.codeVerifier = codeVerifier
    }

    /// 리다이렉트 URL에서 code를 꺼낸다. state가 다르거나 사용자가 거부하면 오류.
    public func code(fromCallback callback: URL) throws -> String {
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let value = { (name: String) in items.first { $0.name == name }?.value }
        if let error = value("error") { throw SpotifyError.authorizationDenied(error) }
        guard value("state") == state else { throw SpotifyError.stateMismatch }
        guard let code = value("code"), !code.isEmpty else { throw SpotifyError.authorizationDenied("code 없음") }
        return code
    }
}
