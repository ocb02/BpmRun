import Foundation

/// 선곡 엔진의 목표 밴드를 실제 재생으로 옮긴다. 재생 서비스와 무관한 전환 규칙만 담는다.
///
/// 전환 방식 (끊김 없는 전환):
/// 1. 세션 시작 시 첫 밴드의 플레이리스트를 **컨텍스트로** 재생한다.
/// 2. 재생 상태를 주기적으로 폴링한다 (기본 5초).
/// 3. 곡이 끝나기 `enqueueLeadMs` 전, 목표 밴드가 지금 컨텍스트와 다르면 목표 밴드의 곡을 **큐에 하나** 넣는다.
///    큐는 컨텍스트보다 먼저 재생되므로 다음 곡이 목표 밴드에서 나온다.
///    큐에 넣은 곡이 끝나면 원래 컨텍스트로 돌아가므로, 목표가 다른 동안은 곡마다 한 번씩 계속 넣는다.
/// 4. 목표 밴드가 컨텍스트와 같으면 아무것도 하지 않는다 — 컨텍스트가 이어서 재생한다.
///
/// 오류: 레이트 리밋은 `Retry-After`와 지수 백오프 중 긴 쪽만큼 기다린다. 기기 없음·네트워크 오류는
/// 상태로 알리고 다음 폴링에서 다시 시도한다. 앱을 죽이지 않는다.
public actor PlaybackCoordinator {
    public enum Status: Sendable, Equatable {
        case idle
        case playing(trackName: String?, targetBandID: String)
        case paused
        case noActiveDevice
        case rateLimited(retryAfterSec: Double)
        case authorizationRequired
        case premiumRequired
        case failed(String)
    }

    public struct Settings: Sendable, Equatable {
        public var pollIntervalSec: Double
        /// 곡 종료 몇 ms 전에 큐에 넣을지. 폴링 간격보다 커야 놓치지 않는다.
        public var enqueueLeadMs: Int
        public var minBackoffSec: Double
        public var maxBackoffSec: Double
        /// 곡 끝이 멀면 폴링을 늦춘다 (워치 배터리·레이트 리밋 절약). 곡 끝 근처에서는 `pollIntervalSec`.
        public var adaptivePolling: Bool
        /// 적응형 폴링에서 가장 길게 쉬는 시간. 사용자가 곡을 직접 넘겨도 이 안에 알아챈다.
        public var maxIdleDelaySec: Double

        public init(pollIntervalSec: Double = 5, enqueueLeadMs: Int = 20_000,
                    minBackoffSec: Double = 5, maxBackoffSec: Double = 60,
                    adaptivePolling: Bool = false, maxIdleDelaySec: Double = 30) {
            precondition(Double(enqueueLeadMs) / 1000 > pollIntervalSec, "enqueueLeadMs는 폴링 간격보다 길어야 한다")
            self.pollIntervalSec = pollIntervalSec
            self.enqueueLeadMs = enqueueLeadMs
            self.minBackoffSec = minBackoffSec
            self.maxBackoffSec = maxBackoffSec
            self.adaptivePolling = adaptivePolling
            self.maxIdleDelaySec = maxIdleDelaySec
        }

        /// 재생 중일 때 다음 폴링까지: 곡 끝 큐 추가 구간에 들어가기 직전까지는 쉰다.
        func playingDelay(remainingMs: Int) -> Double {
            guard adaptivePolling else { return pollIntervalSec }
            let untilWindow = Double(remainingMs - enqueueLeadMs) / 1000 - pollIntervalSec
            return min(max(untilWindow, pollIntervalSec), maxIdleDelaySec)
        }
    }

    public struct TickResult: Sendable, Equatable {
        public let status: Status
        /// 이번 틱에 큐에 넣은 밴드 (전환 이력용). 넣지 않았으면 nil.
        public let enqueuedBandID: String?
        /// 다음 폴링까지 기다릴 시간.
        public let nextDelaySec: Double
        /// 이번 틱에 읽은 재생 상태 (화면 표시용). 읽지 못했으면 nil.
        public var state: PlaybackState? = nil
    }

    public let settings: Settings
    private let controller: any PlaybackController
    private var target: BpmBand?
    private var handledTrackURI: String?
    private var consecutiveFailures = 0
    private var loop: Task<Void, Never>?
    private var statusHandler: (@Sendable (Status) -> Void)?
    public private(set) var status: Status = .idle {
        didSet { if status != oldValue { statusHandler?(status) } }
    }

    public init(controller: any PlaybackController, settings: Settings = Settings()) {
        self.controller = controller
        self.settings = settings
    }

    public func setStatusHandler(_ handler: (@Sendable (Status) -> Void)?) {
        statusHandler = handler
    }

    /// 선곡 엔진의 결정이 바뀔 때마다 호출한다. 실제 반영은 다음 곡부터.
    public func setTarget(_ band: BpmBand) {
        target = band
    }

    /// 세션 시작: 첫 밴드 플레이리스트를 컨텍스트로 재생한다.
    public func begin(with band: BpmBand) async throws {
        guard let uri = band.playlistURI else { throw PlaybackError.emptyPlaylist(uri: "") }
        target = band
        handledTrackURI = nil
        consecutiveFailures = 0
        do {
            try await controller.play(playlistURI: uri)
            status = .playing(trackName: nil, targetBandID: band.id)
        } catch {
            status = Self.status(for: error, retryAfter: settings.minBackoffSec)
            throw error
        }
    }

    /// 폴링 한 번. `startPolling`이 반복 호출한다. 테스트에서는 직접 부른다.
    @discardableResult
    public func tick() async -> TickResult {
        guard let target, let uri = target.playlistURI else {
            status = .failed("목표 밴드에 플레이리스트가 연결되지 않았다")
            return TickResult(status: status, enqueuedBandID: nil, nextDelaySec: settings.pollIntervalSec)
        }

        do {
            guard let state = try await controller.state() else {
                consecutiveFailures = 0
                status = .noActiveDevice
                return TickResult(status: status, enqueuedBandID: nil, nextDelaySec: settings.pollIntervalSec)
            }
            consecutiveFailures = 0
            guard state.isPlaying else {
                status = .paused
                return TickResult(status: status, enqueuedBandID: nil, nextDelaySec: settings.pollIntervalSec,
                                  state: state)
            }

            var enqueued: String?
            if state.remainingMs <= settings.enqueueLeadMs,
               let track = state.trackURI,
               track != handledTrackURI {
                if state.contextURI != uri {
                    try await controller.enqueueNext(fromPlaylist: uri)
                    enqueued = target.id
                }
                // 큐에 넣는 데 성공했거나 넣을 필요가 없을 때만 이 곡을 처리 완료로 표시한다.
                // 실패하면 다음 틱에서 다시 시도한다.
                handledTrackURI = track
            }
            status = .playing(trackName: state.trackName, targetBandID: target.id)
            return TickResult(status: status, enqueuedBandID: enqueued,
                              nextDelaySec: settings.playingDelay(remainingMs: state.remainingMs), state: state)
        } catch {
            consecutiveFailures += 1
            let backoff = min(settings.minBackoffSec * pow(2, Double(consecutiveFailures - 1)), settings.maxBackoffSec)
            var delay = backoff
            if case let PlaybackError.rateLimited(retryAfter) = error, let retryAfter {
                delay = max(retryAfter, backoff)
            }
            if case PlaybackError.noActiveDevice = error {
                delay = settings.pollIntervalSec
            }
            status = Self.status(for: error, retryAfter: delay)
            return TickResult(status: status, enqueuedBandID: nil, nextDelaySec: delay)
        }
    }

    /// 발표 시연용: 곡 끝을 기다리지 않고 지금 목표 밴드의 곡으로 바로 넘어간다.
    /// 목표 밴드 곡을 큐에 넣고 다음 곡으로 건너뛴다. 큐 추가가 실패하면 건너뛰지 않는다.
    public func skipToTarget() async throws {
        guard let target, let uri = target.playlistURI else { throw PlaybackError.emptyPlaylist(uri: "") }
        do {
            try await controller.enqueueNext(fromPlaylist: uri)
            try await controller.skipToNext()
            handledTrackURI = nil
        } catch {
            status = Self.status(for: error, retryAfter: settings.minBackoffSec)
            throw error
        }
    }

    /// 러닝 중에만 폴링한다. 러닝이 끝나면 `stopPolling`.
    public func startPolling() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let delay = await self?.tick().nextDelaySec else { return }
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
        }
    }

    public func stopPolling() {
        loop?.cancel()
        loop = nil
        status = .idle
    }

    private static func status(for error: Error, retryAfter: Double) -> Status {
        switch error {
        case PlaybackError.noActiveDevice: .noActiveDevice
        case PlaybackError.rateLimited: .rateLimited(retryAfterSec: retryAfter)
        case PlaybackError.authorizationRequired: .authorizationRequired
        case PlaybackError.premiumRequired: .premiumRequired
        case let PlaybackError.emptyPlaylist(uri): .failed("재생할 곡이 없는 플레이리스트: \(uri)")
        default: .failed(String(describing: error))
        }
    }
}
