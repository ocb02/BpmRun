import Foundation

/// 선곡 엔진의 목표 밴드를 실제 재생으로 옮긴다. 재생 서비스와 무관한 전환 규칙만 담는다.
///
/// 전환 방식 (끊김 없는 전환, 다음 곡 미리 예약):
/// 1. 세션 시작 시 첫 밴드의 플레이리스트를 **컨텍스트로** 재생한다.
/// 2. 재생 상태를 주기적으로 폴링한다 (기본 5초, 적응형이면 최대 30초).
/// 3. 목표 밴드가 지금 컨텍스트와 다르면, 곡마다 **그 곡이 재생되는 동안 아무 때나** 목표 밴드 곡을 큐에 하나 넣는다.
///    큐는 컨텍스트보다 먼저 재생되므로 다음 곡이 목표 밴드에서 나온다. 재생 중인 곡은 끊지 않는다.
///    큐에 넣은 곡이 끝나면 원래 컨텍스트로 돌아가므로, 목표가 다른 동안은 곡마다 한 번씩 계속 넣는다.
///    곡 끝 직전의 좁은 구간을 노리지 않으므로, 워치에서 요청이 수십 초 늦어도 곡 하나 길이 안에만 성공하면 된다.
/// 4. 목표 밴드가 컨텍스트와 같으면 아무것도 하지 않는다 — 컨텍스트가 이어서 재생한다.
/// 5. 이미 큐에 넣은 뒤 목표가 바뀌면 큐에서 뺄 수 없으므로, 그 곡이 나온 다음 곡부터 새 목표를 따른다.
///
/// 사용자 조작 (워치 음악 페이지): 다음 곡은 항상 지금 목표 밴드의 곡이 나오게 한다(`skipForward`).
/// 선곡 엔진의 구간 판단은 건드리지 않으므로 버튼을 눌러도 구간 전환이 빨라지지 않는다.
/// 음악 일시정지 중에는 폴링이 예약하지 않는다 (재생 중이 아니면 판단하지 않음).
///
/// 재생 시작(`startPlayback`): Spotify가 꺼져 있어 첫 재생이 실패하면 심박수가 들어올 때마다 그 순간의 목표 밴드로
/// 다시 시도한다. 기기 없음은 계속, 429는 알려준 시간만큼 기다렸다가, 로그인 만료·Premium 아님은 중단한다.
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
        public var minBackoffSec: Double
        public var maxBackoffSec: Double
        /// 폴링을 늦춰 워치 배터리·레이트 리밋을 아낀다. 곡이 바뀐 직후에 깨어나 다음 곡을 일찍 예약한다.
        public var adaptivePolling: Bool
        /// 적응형 폴링에서 가장 길게 쉬는 시간. 목표가 바뀌거나 사용자가 곡을 넘겨도 이 안에 알아챈다.
        public var maxIdleDelaySec: Double
        /// 기기가 없어 재생 시작이 실패했을 때 다음 시도까지 최소 간격 (앞 시도 시작 기준).
        /// 워치 심박수(5초 간격)마다 다시 시도하되, 빨리 감는 시뮬레이션이 Spotify를 몰아치지 않게 한다.
        public var startRetryIntervalSec: Double

        public init(pollIntervalSec: Double = 5, minBackoffSec: Double = 5, maxBackoffSec: Double = 60,
                    adaptivePolling: Bool = false, maxIdleDelaySec: Double = 30, startRetryIntervalSec: Double = 4) {
            self.pollIntervalSec = pollIntervalSec
            self.minBackoffSec = minBackoffSec
            self.maxBackoffSec = maxBackoffSec
            self.adaptivePolling = adaptivePolling
            self.maxIdleDelaySec = maxIdleDelaySec
            self.startRetryIntervalSec = startRetryIntervalSec
        }

        /// 재생 중일 때 다음 폴링까지: 적응형이면 지금 곡이 끝난 직후(새 곡 감지)까지 쉬되 `maxIdleDelaySec`를 넘지 않는다.
        func playingDelay(remainingMs: Int) -> Double {
            guard adaptivePolling else { return pollIntervalSec }
            let untilNextTrack = Double(remainingMs) / 1000 + 1
            return min(max(untilNextTrack, pollIntervalSec), maxIdleDelaySec)
        }
    }

    /// `startPlayback` 한 번의 결과.
    public enum StartAttempt: Sendable, Equatable {
        /// 이번 시도로 재생을 시작했다 → 폴링을 시작한다
        case started
        /// 이미 재생을 시작했다 → 평소 흐름 (`setTarget`)
        case alreadyStarted
        /// 이번엔 시도하지 않았다: 앞 요청이 진행 중이거나, 429·오류 뒤 기다리는 중
        case skipped
        /// 시도했지만 실패했다. 다음 심박수 때 다시 시도한다 (안내는 `status`)
        case willRetry
        /// 다시 시도해도 안 되는 실패 (로그인 만료·Premium 아님) → 재시도 중단, 안내만
        case gaveUp
    }

    public struct TickResult: Sendable, Equatable {
        public let status: Status
        /// 이번 틱에 큐에 넣은 밴드 (전환 이력용). 넣지 않았으면 nil.
        public let enqueuedBandID: String?
        /// 다음 폴링까지 기다릴 시간.
        public let nextDelaySec: Double
        /// 이번 틱에 읽은 재생 상태 (화면 표시용). 읽지 못했으면 nil.
        public var state: PlaybackState? = nil
        /// 다음 곡 예약(큐 추가)을 시도했다가 실패했다. 다음 틱에 다시 시도한다.
        public var enqueueFailed = false
    }

    public let settings: Settings
    private let controller: any PlaybackController
    private let now: @Sendable () -> Date
    // 재생 시작 재시도
    private var hasStarted = false
    private var startInFlight = false
    private var startGaveUp = false
    private var nextStartAllowedAt: Date?
    private var startFailures = 0
    private var target: BpmBand?
    /// 이 곡에 대해서는 판단을 끝냈다 (예약했거나, 예약이 필요 없었다).
    private var handledTrackURI: String?
    /// `handledTrackURI` 곡 동안 실제로 큐에 넣었는지. 넣은 곡은 큐에서 뺄 수 없다.
    private var enqueuedForHandledTrack = false
    /// 사용자가 이전 곡으로 돌아갔는데 큐에 예약한 곡이 아직 남아 있다. 돌아간 곡에서는 다시 예약하지 않는다.
    private var queuedBeforePrevious = false
    private var consecutiveFailures = 0
    private var loop: Task<Void, Never>?
    private var statusHandler: (@Sendable (Status) -> Void)?
    public private(set) var status: Status = .idle {
        didSet { if status != oldValue { statusHandler?(status) } }
    }

    public init(controller: any PlaybackController, settings: Settings = Settings(),
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.controller = controller
        self.settings = settings
        self.now = now
    }

    public func setStatusHandler(_ handler: (@Sendable (Status) -> Void)?) {
        statusHandler = handler
    }

    /// 선곡 엔진의 결정이 바뀔 때마다 호출한다. 실제 반영은 다음 곡부터.
    public func setTarget(_ band: BpmBand) {
        guard band.id != target?.id || band.playlistURI != target?.playlistURI else { return }
        target = band
        // 지금 곡 동안 아직 아무것도 예약하지 않았다면, 같은 곡 안에서 새 목표로 다시 판단한다
        if !enqueuedForHandledTrack { handledTrackURI = nil }
    }

    /// 세션 시작: 첫 밴드 플레이리스트를 컨텍스트로 재생한다.
    public func begin(with band: BpmBand) async throws {
        guard let uri = band.playlistURI else { throw PlaybackError.emptyPlaylist(uri: "") }
        target = band
        handledTrackURI = nil
        enqueuedForHandledTrack = false
        queuedBeforePrevious = false
        consecutiveFailures = 0
        do {
            try await controller.play(playlistURI: uri)
            hasStarted = true
            status = .playing(trackName: nil, targetBandID: band.id)
        } catch {
            status = Self.status(for: error, retryAfter: settings.minBackoffSec)
            throw error
        }
    }

    /// 재생 시작을 시도한다. 아직 재생 전이면 심박수가 들어올 때마다 그 순간의 목표 밴드로 부른다.
    /// 아이폰 Spotify를 켜기 전에 러닝을 시작해도, 노래를 트는 순간 다음 심박수에서 첫 구간 플레이리스트가 붙는다.
    /// - 활성 기기 없음 → 계속 다시 시도 (앞 시도 시작부터 `startRetryIntervalSec` 뒤부터)
    /// - 429 → Spotify가 알려준 시간만큼 기다린다 (없으면 지수 백오프)
    /// - 로그인 만료·Premium 아님 → 중단
    /// - 그 밖의 오류(네트워크 등) → 지수 백오프(5→60초) 뒤 다시 시도
    /// - 앞 요청이 끝나기 전에는 새로 시도하지 않는다
    public func startPlayback(with band: BpmBand) async -> StartAttempt {
        if hasStarted { return .alreadyStarted }
        if startGaveUp { return .gaveUp }
        if startInFlight { return .skipped }
        let attemptedAt = now()
        if let nextStartAllowedAt, attemptedAt < nextStartAllowedAt { return .skipped }

        startInFlight = true
        defer { startInFlight = false }
        do {
            try await begin(with: band)
            startFailures = 0
            nextStartAllowedAt = nil
            return .started
        } catch {
            switch error {
            case PlaybackError.noActiveDevice:
                nextStartAllowedAt = attemptedAt.addingTimeInterval(settings.startRetryIntervalSec)
                return .willRetry
            case PlaybackError.authorizationRequired, PlaybackError.premiumRequired:
                startGaveUp = true
                return .gaveUp
            default:
                startFailures += 1
                let backoff = min(settings.minBackoffSec * pow(2, Double(startFailures - 1)), settings.maxBackoffSec)
                var wait = backoff
                if case let PlaybackError.rateLimited(retryAfter) = error, let retryAfter {
                    wait = retryAfter
                    status = .rateLimited(retryAfterSec: retryAfter)
                }
                nextStartAllowedAt = now().addingTimeInterval(wait)
                return .willRetry
            }
        }
    }

    /// 폴링 한 번. `startPolling`이 반복 호출한다. 테스트에서는 직접 부른다.
    @discardableResult
    public func tick() async -> TickResult {
        guard let target, let uri = target.playlistURI else {
            status = .failed("목표 밴드에 플레이리스트가 연결되지 않았다")
            return TickResult(status: status, enqueuedBandID: nil, nextDelaySec: settings.pollIntervalSec)
        }

        var readState: PlaybackState?
        var attemptedEnqueue = false
        do {
            guard let state = try await controller.state() else {
                consecutiveFailures = 0
                status = .noActiveDevice
                return TickResult(status: status, enqueuedBandID: nil, nextDelaySec: settings.pollIntervalSec)
            }
            readState = state
            consecutiveFailures = 0
            guard state.isPlaying else {
                status = .paused
                return TickResult(status: status, enqueuedBandID: nil, nextDelaySec: settings.pollIntervalSec,
                                  state: state)
            }

            var enqueued: String?
            if let track = state.trackURI, track == handledTrackURI {
                // 이전 곡 버튼이 지금 곡을 처음부터 다시 틀었다 → 예약 상태는 그대로 유효하다
                queuedBeforePrevious = false
            } else if let track = state.trackURI, queuedBeforePrevious {
                // 이전 곡으로 돌아갔다. 예약해 둔 곡이 큐에 남아 있으니 이 곡이 끝나면 그 곡이 나온다
                queuedBeforePrevious = false
                handledTrackURI = track
                enqueuedForHandledTrack = true
            } else if let track = state.trackURI {
                let needsQueue = state.contextURI != uri
                // 넣는 동안 사용자 조작이 같은 곡에 또 예약하지 않게 먼저 처리 완료로 표시한다.
                // 실패하면 되돌려 다음 틱에서 다시 시도한다.
                let before = (handledTrackURI, enqueuedForHandledTrack)
                handledTrackURI = track
                enqueuedForHandledTrack = needsQueue
                if needsQueue {
                    attemptedEnqueue = true
                    do {
                        try await controller.enqueueNext(fromPlaylist: uri)
                    } catch {
                        if handledTrackURI == track { (handledTrackURI, enqueuedForHandledTrack) = before }
                        throw error
                    }
                    enqueued = target.id
                }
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
            return TickResult(status: status, enqueuedBandID: nil, nextDelaySec: delay, state: readState,
                              enqueueFailed: attemptedEnqueue)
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
            enqueuedForHandledTrack = false
            queuedBeforePrevious = false
        } catch {
            status = Self.status(for: error, retryAfter: settings.minBackoffSec)
            throw error
        }
    }

    // MARK: - 사용자 조작 (워치 음악 페이지)

    /// 사용자가 누른 '다음 곡'. 항상 지금 목표 밴드(엔진이 확정한 구간)의 다른 곡이 나오게 한다.
    /// - 목표 = 지금 컨텍스트 → 그냥 넘긴다 (컨텍스트의 다음 곡이 목표 밴드)
    /// - 이 곡 동안 이미 목표 곡을 예약했다 → 그냥 넘긴다 (중복 예약 안 함)
    /// - 아직 예약하지 못했다 → 목표 곡을 큐에 넣고 넘긴다. 큐 추가가 실패하면 넘기지 않는다
    ///
    /// 폴링 간격이 길 수 있어 지금 곡을 새로 읽고 판단한다.
    /// - Returns: 이번에 큐에 넣은 밴드 ID. 그냥 넘겼으면 nil.
    @discardableResult
    public func skipForward() async throws -> String? {
        guard let target, let uri = target.playlistURI else { throw PlaybackError.emptyPlaylist(uri: "") }
        do {
            guard let state = try await controller.state() else { throw PlaybackError.noActiveDevice }
            let alreadyQueued = state.trackURI != nil && state.trackURI == handledTrackURI && enqueuedForHandledTrack
            var enqueued: String?
            if state.contextURI != uri && !alreadyQueued {
                let before = (handledTrackURI, enqueuedForHandledTrack)
                handledTrackURI = state.trackURI
                enqueuedForHandledTrack = true
                do {
                    try await controller.enqueueNext(fromPlaylist: uri)
                } catch {
                    if handledTrackURI == state.trackURI { (handledTrackURI, enqueuedForHandledTrack) = before }
                    throw error
                }
                enqueued = target.id
            }
            try await controller.skipToNext()
            // 넘긴 곡은 새 곡이므로 다음 틱이 처음부터 다시 판단한다
            handledTrackURI = nil
            enqueuedForHandledTrack = false
            queuedBeforePrevious = false
            return enqueued
        } catch {
            status = Self.status(for: error, retryAfter: settings.minBackoffSec)
            throw error
        }
    }

    /// 사용자가 누른 '이전 곡'. 재생 서비스의 기본 동작을 따른다 (몇 초 지났으면 지금 곡을 처음부터).
    /// 이미 예약해 둔 곡이 있으면 돌아간 곡에서 다시 예약하지 않는다.
    public func skipToPrevious() async throws {
        do {
            var queued = false
            if enqueuedForHandledTrack, let handledTrackURI {
                // 예약이 지금 곡 몫인지 확인한다. 폴링이 아직 못 본 새 곡이면 큐는 이미 비었다
                queued = try await controller.state()?.trackURI == handledTrackURI
            }
            try await controller.skipToPrevious()
            queuedBeforePrevious = queued
        } catch {
            status = Self.status(for: error, retryAfter: settings.minBackoffSec)
            throw error
        }
    }

    /// 음악 일시정지. 러닝 일시정지와는 따로 동작한다. 멈춘 동안 폴링은 예약하지 않는다.
    public func pause() async throws {
        do {
            try await controller.pause()
            status = .paused
        } catch {
            status = Self.status(for: error, retryAfter: settings.minBackoffSec)
            throw error
        }
    }

    /// 멈춘 자리에서 다시 재생. 상태는 다음 틱에서 읽는다.
    public func resume() async throws {
        do {
            try await controller.resume()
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
