import Foundation
@testable import BpmSpotify

/// 요청을 기록하고, 경로별로 미리 정한 응답을 돌려주는 가짜 네트워크.
final class StubTransport: HTTPTransport, @unchecked Sendable {
    struct Response {
        var status: Int
        var body: String
        var headers: [String: String] = [:]
    }

    private let lock = NSLock()
    private var routes: [String: [Response]] = [:]
    private(set) var requests: [URLRequest] = []

    /// key 예: "GET /v1/me/player", "POST /api/token". 같은 키에 여러 개를 넣으면 순서대로 쓴다 (마지막은 반복).
    func on(_ key: String, _ responses: Response...) {
        lock.withLock { routes[key, default: []].append(contentsOf: responses) }
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let key = "\(request.httpMethod ?? "GET") \(request.url!.path)"
        let response: Response = try lock.withLock {
            requests.append(request)
            guard var queue = routes[key], !queue.isEmpty else {
                throw URLError(.unsupportedURL, userInfo: [NSLocalizedDescriptionKey: "stub 없음: \(key)"])
            }
            let r = queue.count > 1 ? queue.removeFirst() : queue[0]
            routes[key] = queue
            return r
        }
        let http = HTTPURLResponse(url: request.url!, statusCode: response.status, httpVersion: nil,
                                   headerFields: response.headers)!
        return (Data(response.body.utf8), http)
    }

    func requests(_ key: String) -> [URLRequest] {
        lock.withLock { requests.filter { "\($0.httpMethod ?? "GET") \($0.url!.path)" == key } }
    }
}

extension URLRequest {
    var bodyString: String { httpBody.map { String(decoding: $0, as: UTF8.self) } ?? "" }
    var bearer: String? { value(forHTTPHeaderField: "Authorization") }
    func query(_ name: String) -> String? {
        URLComponents(url: url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value
    }
}

final class FixedClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date
    init(_ value: Date) { self.value = value }
    var now: Date { lock.withLock { value } }
    func advance(_ sec: TimeInterval) { lock.withLock { value = value.addingTimeInterval(sec) } }
}

enum TestData {
    static let config = SpotifyAppConfig(clientID: "test-client", redirectURI: "bpmrun://callback")
    static let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)

    static func freshToken(_ access: String = "access-1", expiresIn: TimeInterval = 3600) -> SpotifyToken {
        SpotifyToken(accessToken: access, refreshToken: "refresh-1", expiresAt: t0.addingTimeInterval(expiresIn))
    }

    static func client(_ transport: StubTransport, token: SpotifyToken? = freshToken(),
                       clock: FixedClock = FixedClock(t0)) -> (SpotifyClient, InMemoryTokenStore) {
        let store = InMemoryTokenStore(token)
        return (SpotifyClient(config: config, store: store, transport: transport, now: { clock.now }), store)
    }

    static let tokenJSON = #"{"access_token":"access-2","token_type":"Bearer","expires_in":3600,"refresh_token":"refresh-2","scope":"x"}"#
    static let refreshedJSONWithoutRefresh = #"{"access_token":"access-2","token_type":"Bearer","expires_in":3600}"#
}
