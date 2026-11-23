import Foundation

public struct PlaybackState: Sendable, Equatable {
    public let isPlaying: Bool
    public let progressMs: Int
    public let durationMs: Int
    public let trackName: String?

    public init(isPlaying: Bool, progressMs: Int, durationMs: Int, trackName: String?) {
        self.isPlaying = isPlaying
        self.progressMs = progressMs
        self.durationMs = durationMs
        self.trackName = trackName
    }

    public var remainingMs: Int { max(durationMs - progressMs, 0) }
}

/// 재생 제어. Spotify 전용 코드는 이 프로토콜 뒤(`SpotifyPlaybackController`, iOS 타겟)에 둔다.
/// Spotify API 정책이 자주 바뀌므로 다른 서비스로 교체할 수 있어야 한다.
///
/// 전환 규칙: 곡 중간에 `play`로 끊지 않는다. `state()`로 남은 시간을 보고
/// 종료 15~20초 전에 `enqueueNext`로 다음 밴드의 곡을 넣는다.
public protocol PlaybackController: AnyObject {
    /// 플레이리스트 재생 시작 (세션 첫 곡).
    func play(playlistURI: String) async throws
    /// 해당 플레이리스트에서 곡 하나를 골라 큐에 추가한다.
    func enqueueNext(fromPlaylist uri: String) async throws
    /// 현재 재생 상태. 활성 기기가 없으면 nil.
    func state() async throws -> PlaybackState?
}
