import BpmCore
import Foundation

/// `PlaybackController`의 Spotify 구현. Spotify 오류는 여기서 `PlaybackError`로 바꿔 BpmCore에 넘긴다.
///
/// 큐에 넣을 곡은 플레이리스트마다 섞은 "덱"에서 하나씩 뽑는다. 덱이 비면 다시 섞되,
/// 방금 나온 곡이 바로 또 나오지 않게 한다. 곡 목록은 플레이리스트당 한 번만 불러와 캐시한다.
public actor SpotifyPlaybackController: PlaybackController {
    private let client: SpotifyClient
    private let shuffle: @Sendable ([String]) -> [String]
    private var trackCache: [String: [String]] = [:]
    private var decks: [String: [String]] = [:]
    private var lastPicked: [String: String] = [:]

    public init(client: SpotifyClient, shuffle: @escaping @Sendable ([String]) -> [String] = { $0.shuffled() }) {
        self.client = client
        self.shuffle = shuffle
    }

    /// 러닝 시작 전에 매핑된 플레이리스트의 곡 목록을 미리 불러둔다. 러닝 중 첫 전환이 느려지지 않게.
    public func preload(playlistURIs: [String]) async throws {
        for uri in playlistURIs {
            _ = try await tracks(of: uri)
        }
    }

    public func play(playlistURI: String) async throws {
        try await mapErrors(playlistURI) {
            let start = try await nextTrack(from: playlistURI)
            try await client.play(contextURI: playlistURI, startAt: start)
            // 컨텍스트 안에서도 곡 순서가 섞이도록. 실패해도 재생에는 지장이 없다.
            try? await client.setShuffle(true)
        }
    }

    public func enqueueNext(fromPlaylist uri: String) async throws {
        try await mapErrors(uri) {
            try await client.addToQueue(trackURI: try await nextTrack(from: uri))
        }
    }

    public func state() async throws -> PlaybackState? {
        try await mapErrors(nil) { try await client.playbackState() }
    }

    public func skipToNext() async throws {
        try await mapErrors(nil) { try await client.skipToNext() }
    }

    public func skipToPrevious() async throws {
        try await mapErrors(nil) { try await client.skipToPrevious() }
    }

    public func pause() async throws {
        try await mapErrors(nil) { try await client.pause() }
    }

    public func resume() async throws {
        try await mapErrors(nil) { try await client.resume() }
    }

    // MARK: - 덱

    func nextTrack(from playlistURI: String) async throws -> String {
        var deck = decks[playlistURI] ?? []
        if deck.isEmpty {
            let all = try await tracks(of: playlistURI)
            guard !all.isEmpty else { throw PlaybackError.emptyPlaylist(uri: playlistURI) }
            deck = shuffle(all)
            // 새로 섞은 덱의 첫 곡이 방금 곡이면 뒤로 보낸다
            if deck.count > 1, deck.first == lastPicked[playlistURI] {
                deck.append(deck.removeFirst())
            }
        }
        let pick = deck.removeFirst()
        decks[playlistURI] = deck
        lastPicked[playlistURI] = pick
        return pick
    }

    private func tracks(of playlistURI: String) async throws -> [String] {
        if let cached = trackCache[playlistURI] { return cached }
        guard let id = Self.playlistID(fromURI: playlistURI) else { throw PlaybackError.emptyPlaylist(uri: playlistURI) }
        let uris = try await client.playlistTrackURIs(playlistID: id)
        trackCache[playlistURI] = uris
        return uris
    }

    static func playlistID(fromURI uri: String) -> String? {
        let parts = uri.split(separator: ":")
        guard parts.count == 3, parts[0] == "spotify", parts[1] == "playlist" else { return nil }
        return String(parts[2])
    }

    private func mapErrors<T: Sendable>(_ playlistURI: String?, _ body: () async throws -> T) async throws -> T {
        do {
            return try await body()
        } catch let error as SpotifyError {
            switch error {
            case .noActiveDevice: throw PlaybackError.noActiveDevice
            case let .rateLimited(retryAfter): throw PlaybackError.rateLimited(retryAfterSec: retryAfter)
            case .notLoggedIn: throw PlaybackError.authorizationRequired
            case .premiumRequired: throw PlaybackError.premiumRequired
            case .forbidden where playlistURI != nil: throw PlaybackError.emptyPlaylist(uri: playlistURI!)
            default: throw error
            }
        }
    }
}
