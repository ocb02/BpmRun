import Foundation
import Security

public enum SpotifyError: Error, Sendable, Equatable {
    case authorizationDenied(String)
    case stateMismatch
    /// 저장된 토큰이 없거나 리프레시가 거부됨 → 다시 로그인
    case notLoggedIn
    case rateLimited(retryAfterSec: Double?)
    case noActiveDevice
    case premiumRequired
    /// 403. 개발 모드에서는 내가 소유·공동작업하지 않는 플레이리스트의 곡 목록이 막혀 있다.
    case forbidden(String)
    case http(status: Int, message: String)
    case decoding(String)
}

// MARK: - HTTP

/// 테스트에서 가짜 응답을 넣을 수 있게 네트워크를 추상화한다.
public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionTransport: HTTPTransport {
    let session: URLSession

    public init(session: URLSession = .shared) { self.session = session }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw SpotifyError.http(status: -1, message: "HTTP 응답이 아님")
        }
        return (data, http)
    }
}

// MARK: - 토큰 저장소

public protocol TokenStore: Sendable {
    func load() throws -> SpotifyToken?
    func save(_ token: SpotifyToken) throws
    func clear() throws
}

/// 테스트·미리보기용.
public final class InMemoryTokenStore: TokenStore, @unchecked Sendable {
    private let lock = NSLock()
    private var token: SpotifyToken?

    public init(_ token: SpotifyToken? = nil) { self.token = token }

    public func load() throws -> SpotifyToken? { lock.withLock { token } }
    public func save(_ token: SpotifyToken) throws { lock.withLock { self.token = token } }
    public func clear() throws { lock.withLock { token = nil } }
}

/// 실제 앱용. 폰이 잠긴 채 주머니에 있어도 러닝 중 폴링이 토큰을 읽어야 하므로
/// `AfterFirstUnlockThisDeviceOnly`로 저장한다 (기기 밖으로 백업되지 않음).
public struct KeychainTokenStore: TokenStore {
    let service: String
    let account: String

    public init(service: String = "BpmRun.Spotify", account: String = "token") {
        self.service = service
        self.account = account
    }

    private var baseQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    public func load() throws -> SpotifyToken? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw KeychainError(status: status) }
        return try JSONDecoder().decode(SpotifyToken.self, from: data)
    }

    public func save(_ token: SpotifyToken) throws {
        let data = try JSONEncoder().encode(token)
        let update: [String: Any] = [kSecValueData as String: data]
        var status = SecItemUpdate(baseQuery as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var add = baseQuery
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(add as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    public func clear() throws {
        let status = SecItemDelete(baseQuery as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
    }
}

/// 아이폰·워치가 같은 Spotify 로그인을 나눠 쓰기 위한 저장소.
///
/// - 이 기기에서 토큰이 새로 저장되면(로그인·갱신) `onSave`로 알린다 → 상대 기기로 보낸다.
/// - 상대 기기에서 온 토큰은 `adopt`로 받는다. 지금 것보다 만료가 늦을 때만 바꾸고, `onSave`는 부르지 않는다
///   (주고받기가 무한히 반복되지 않게).
/// - 리프레시 토큰이 갱신 때 바뀌어도, 마지막으로 갱신한 쪽의 토큰이 양쪽에 퍼진다.
public final class SyncingTokenStore: TokenStore, @unchecked Sendable {
    private let base: any TokenStore
    private let lock = NSLock()
    private var _onSave: (@Sendable (SpotifyToken?) -> Void)?

    public init(base: any TokenStore) { self.base = base }

    /// 토큰이 저장되거나(값) 지워질 때(nil) 불린다. 아무 스레드에서나 불릴 수 있다.
    public var onSave: (@Sendable (SpotifyToken?) -> Void)? {
        get { lock.withLock { _onSave } }
        set { lock.withLock { _onSave = newValue } }
    }

    public func load() throws -> SpotifyToken? { try base.load() }

    public func save(_ token: SpotifyToken) throws {
        try base.save(token)
        onSave?(token)
    }

    public func clear() throws {
        try base.clear()
        onSave?(nil)
    }

    /// 상대 기기의 토큰을 받는다. 바꿨으면 true.
    @discardableResult
    public func adopt(_ token: SpotifyToken) throws -> Bool {
        if let current = try base.load(), current.expiresAt >= token.expiresAt { return false }
        try base.save(token)
        return true
    }

    /// 상대 기기에서 로그아웃했을 때.
    public func adoptLogout() throws { try base.clear() }
}

public struct KeychainError: Error, Sendable, Equatable {
    public let status: OSStatus
}
