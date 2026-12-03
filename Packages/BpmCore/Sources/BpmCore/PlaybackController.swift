import Foundation

public struct PlaybackState: Sendable, Equatable {
    public let isPlaying: Bool
    public let progressMs: Int
    public let durationMs: Int
    public let trackName: String?
    /// 지금 재생 중인 곡. 같은 곡에 큐를 두 번 넣지 않으려고 쓴다.
    public let trackURI: String?
    /// 재생 컨텍스트(플레이리스트) URI. 큐에 넣은 곡이 재생 중이어도 원래 컨텍스트가 남는다.
    public let contextURI: String?

    public init(isPlaying: Bool, progressMs: Int, durationMs: Int, trackName: String?,
                trackURI: String? = nil, contextURI: String? = nil) {
        self.isPlaying = isPlaying
        self.progressMs = progressMs
        self.durationMs = durationMs
        self.trackName = trackName
        self.trackURI = trackURI
        self.contextURI = contextURI
    }

    public var remainingMs: Int { max(durationMs - progressMs, 0) }
}

/// 재생 제어 구현체가 던지는 공통 오류. Spotify 전용 오류는 구현체 안에서 이걸로 바꾼다.
public enum PlaybackError: Error, Sendable, Equatable {
    /// 재생 가능한 기기가 없다 → "Spotify에서 재생을 먼저 시작하세요"
    case noActiveDevice
    /// 레이트 리밋. 서버가 알려준 대기 시간(초), 없으면 nil.
    case rateLimited(retryAfterSec: Double?)
    /// 토큰 갱신 실패 → 재로그인 필요
    case authorizationRequired
    /// Premium 계정이 아니다
    case premiumRequired
    /// 플레이리스트에서 재생할 곡을 찾지 못했다 (비어 있거나 내 플레이리스트가 아님)
    case emptyPlaylist(uri: String)
}

/// 재생 제어. Spotify 전용 코드는 이 프로토콜 뒤(`BpmSpotify` 패키지)에 둔다.
/// Spotify API 정책이 자주 바뀌므로 다른 서비스로 교체할 수 있어야 한다.
///
/// 전환 규칙은 `PlaybackCoordinator`가 정한다: 곡 중간에 끊지 않고, 종료 직전에 다음 곡을 큐에 넣는다.
public protocol PlaybackController: AnyObject, Sendable {
    /// 플레이리스트를 컨텍스트로 재생 시작 (세션 첫 곡).
    func play(playlistURI: String) async throws
    /// 해당 플레이리스트에서 곡 하나를 골라 큐에 추가한다.
    func enqueueNext(fromPlaylist uri: String) async throws
    /// 현재 재생 상태. 활성 기기가 없으면 nil.
    func state() async throws -> PlaybackState?
    /// 지금 곡을 건너뛰고 큐의 다음 곡으로. 발표 시연에서 곡 끝을 기다리지 않을 때 쓴다.
    func skipToNext() async throws
    /// 이전 곡으로. 재생 서비스의 기본 동작을 따른다 (Spotify: 몇 초 지났으면 지금 곡을 처음부터).
    func skipToPrevious() async throws
    /// 음악 일시정지. 러닝 일시정지와는 따로 동작한다.
    func pause() async throws
    /// 멈춘 자리에서 다시 재생.
    func resume() async throws
}
