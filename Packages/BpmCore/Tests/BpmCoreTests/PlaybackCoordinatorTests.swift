import Foundation
import Testing
@testable import BpmCore

/// 호출을 기록하고, 미리 정한 상태·오류를 돌려주는 가짜 재생 제어.
actor MockPlaybackController: PlaybackController {
    enum Call: Equatable {
        case play(String)
        case enqueue(String)
        case state
        case skip
        case previous
        case pause
        case resume
    }

    private(set) var calls: [Call] = []
    var nextState: PlaybackState?
    var stateError: Error?
    var enqueueError: Error?
    var playError: Error?
    /// true면 play가 `releasePlay()`까지 끝나지 않는다 (요청이 겹치는 상황 재현).
    var holdPlay = false
    private var playGate: CheckedContinuation<Void, Never>?

    func set(state: PlaybackState?) { nextState = state; stateError = nil }
    func set(stateError: Error?) { self.stateError = stateError }
    func set(enqueueError: Error?) { self.enqueueError = enqueueError }
    func set(playError: Error?) { self.playError = playError }
    func set(holdPlay: Bool) { self.holdPlay = holdPlay }
    var isPlayHeld: Bool { playGate != nil }
    func releasePlay() {
        holdPlay = false
        playGate?.resume()
        playGate = nil
    }

    func play(playlistURI: String) async throws {
        calls.append(.play(playlistURI))
        if holdPlay { await withCheckedContinuation { playGate = $0 } }
        if let playError { throw playError }
    }

    var plays: [String] {
        calls.compactMap { if case let .play(uri) = $0 { uri } else { nil } }
    }

    func enqueueNext(fromPlaylist uri: String) async throws {
        if let enqueueError { throw enqueueError }
        calls.append(.enqueue(uri))
    }

    func state() async throws -> PlaybackState? {
        calls.append(.state)
        if let stateError { throw stateError }
        return nextState
    }

    func skipToNext() async throws { calls.append(.skip) }
    func skipToPrevious() async throws { calls.append(.previous) }
    func pause() async throws { calls.append(.pause) }
    func resume() async throws { calls.append(.resume) }

    var enqueues: [String] {
        calls.compactMap { if case let .enqueue(uri) = $0 { uri } else { nil } }
    }
}

@Suite("PlaybackCoordinator — 전환 타이밍")
struct PlaybackCoordinatorTests {
    let slow = BpmBand(id: "band2", lowBpm: 162, highBpm: 166, playlistURI: "spotify:playlist:slow")
    let fast = BpmBand(id: "band4", lowBpm: 173, highBpm: 177, playlistURI: "spotify:playlist:fast")

    func playing(_ track: String, progress: Int, duration: Int = 200_000,
                 context: String = "spotify:playlist:slow") -> PlaybackState {
        PlaybackState(isPlaying: true, progressMs: progress, durationMs: duration, trackName: track,
                      trackURI: "spotify:track:\(track)", contextURI: context)
    }

    @Test("세션 시작은 첫 밴드 플레이리스트를 컨텍스트로 재생")
    func beginPlaysContext() async throws {
        let mock = MockPlaybackController()
        let coordinator = PlaybackCoordinator(controller: mock)
        try await coordinator.begin(with: slow)
        #expect(await mock.calls == [.play("spotify:playlist:slow")])
    }

    @Test("목표가 바뀌면 곡 중간이라도 다음 곡을 바로 예약한다 — 지금 곡은 끊지 않는다")
    func enqueuesMidSongWithoutInterrupting() async throws {
        let mock = MockPlaybackController()
        let coordinator = PlaybackCoordinator(controller: mock)
        try await coordinator.begin(with: slow)
        await coordinator.setTarget(fast)
        await mock.set(state: playing("a", progress: 60_000))  // 140초 남음
        let r = await coordinator.tick()
        #expect(r.enqueuedBandID == "band4")
        #expect(await mock.enqueues == ["spotify:playlist:fast"])
        #expect(!(await mock.calls.contains(.skip)))
        #expect(await mock.calls.filter { if case .play = $0 { true } else { false } }.count == 1)  // begin의 play뿐
    }

    @Test("같은 곡 동안에는 목표 밴드 곡을 한 번만 큐에 넣는다")
    func enqueuesOncePerTrack() async throws {
        let mock = MockPlaybackController()
        let coordinator = PlaybackCoordinator(controller: mock)
        try await coordinator.begin(with: slow)
        await coordinator.setTarget(fast)

        await mock.set(state: playing("a", progress: 30_000))
        let first = await coordinator.tick()
        await mock.set(state: playing("a", progress: 187_000))  // 같은 곡, 13초 남음
        let second = await coordinator.tick()

        #expect(first.enqueuedBandID == "band4")
        #expect(second.enqueuedBandID == nil)
        #expect(await mock.enqueues == ["spotify:playlist:fast"])
    }

    @Test("컨텍스트 곡을 확인한 뒤 같은 곡 안에서 목표가 바뀌면 바로 예약한다")
    func targetChangeAfterHandledContextTrack() async throws {
        let mock = MockPlaybackController()
        let coordinator = PlaybackCoordinator(controller: mock)
        try await coordinator.begin(with: slow)
        await mock.set(state: playing("a", progress: 10_000))
        await coordinator.tick()  // 목표 = 컨텍스트 → 예약 없음
        #expect(await mock.enqueues.isEmpty)

        await coordinator.setTarget(fast)
        await mock.set(state: playing("a", progress: 50_000))  // 같은 곡
        #expect(await coordinator.tick().enqueuedBandID == "band4")
    }

    @Test("이미 예약한 뒤 목표가 또 바뀌면 그 곡이 나온 다음부터 새 목표를 예약한다")
    func retargetAfterEnqueue() async throws {
        let top = BpmBand(id: "band5", lowBpm: 180, highBpm: 185, playlistURI: "spotify:playlist:top")
        let mock = MockPlaybackController()
        let coordinator = PlaybackCoordinator(controller: mock)
        try await coordinator.begin(with: slow)
        await coordinator.setTarget(fast)
        await mock.set(state: playing("a", progress: 10_000))
        await coordinator.tick()  // fast 예약

        await coordinator.setTarget(top)
        await mock.set(state: playing("a", progress: 90_000))  // 같은 곡: 큐에서 뺄 수 없으니 더 넣지 않는다
        #expect(await coordinator.tick().enqueuedBandID == nil)

        await mock.set(state: playing("q1", progress: 3_000))  // 예약한 fast 곡이 나옴 → 이제 top 예약
        #expect(await coordinator.tick().enqueuedBandID == "band5")
        #expect(await mock.enqueues == ["spotify:playlist:fast", "spotify:playlist:top"])
    }

    @Test("목표가 컨텍스트와 같으면 큐에 넣지 않는다 — 컨텍스트가 이어서 재생")
    func noEnqueueWhenTargetIsContext() async throws {
        let mock = MockPlaybackController()
        let coordinator = PlaybackCoordinator(controller: mock)
        try await coordinator.begin(with: slow)
        await mock.set(state: playing("a", progress: 185_000))
        await coordinator.tick()
        #expect(await mock.enqueues.isEmpty)
    }

    @Test("목표가 컨텍스트와 다른 동안은 곡마다 계속 넣는다 (큐에 넣은 곡이 끝나면 컨텍스트로 돌아가므로)")
    func keepsEnqueuingWhileTargetDiffers() async throws {
        let mock = MockPlaybackController()
        let coordinator = PlaybackCoordinator(controller: mock)
        try await coordinator.begin(with: slow)
        await coordinator.setTarget(fast)
        for track in ["a", "q1", "q2"] {  // q1·q2는 큐에서 나온 곡이지만 컨텍스트는 여전히 slow
            await mock.set(state: playing(track, progress: 185_000))
            await coordinator.tick()
        }
        #expect(await mock.enqueues.count == 3)

        await coordinator.setTarget(slow)  // 다시 느린 밴드로 → 컨텍스트가 이어받는다
        await mock.set(state: playing("q3", progress: 185_000))
        await coordinator.tick()
        #expect(await mock.enqueues.count == 3)
    }

    @Test("큐 추가가 실패하면 같은 곡에서 다음 틱에 다시 시도한다")
    func retriesFailedEnqueue() async throws {
        let mock = MockPlaybackController()
        let coordinator = PlaybackCoordinator(controller: mock)
        try await coordinator.begin(with: slow)
        await coordinator.setTarget(fast)
        await mock.set(state: playing("a", progress: 181_000))
        await mock.set(enqueueError: URLError(.notConnectedToInternet))
        let failed = await coordinator.tick()
        #expect(failed.enqueuedBandID == nil)
        #expect(failed.enqueueFailed)
        #expect(failed.state?.trackName == "a")

        await mock.set(enqueueError: nil)
        await mock.set(state: playing("a", progress: 186_000))
        let retried = await coordinator.tick()
        #expect(retried.enqueuedBandID == "band4")
        #expect(!retried.enqueueFailed)
    }

    @Test("상태 읽기 실패는 예약 실패로 표시하지 않는다")
    func stateFailureIsNotEnqueueFailure() async throws {
        let mock = MockPlaybackController()
        let coordinator = PlaybackCoordinator(controller: mock)
        try await coordinator.begin(with: slow)
        await coordinator.setTarget(fast)
        await mock.set(stateError: URLError(.timedOut))
        #expect(!(await coordinator.tick().enqueueFailed))
    }

    @Test("활성 기기가 없으면 상태로 알리고 계속 폴링한다")
    func noActiveDevice() async throws {
        let mock = MockPlaybackController()
        let coordinator = PlaybackCoordinator(controller: mock)
        try await coordinator.begin(with: slow)
        await mock.set(state: nil)
        let r = await coordinator.tick()
        #expect(r.status == .noActiveDevice)
        #expect(r.nextDelaySec == 5)
    }

    @Test("429는 Retry-After와 지수 백오프 중 긴 쪽을 기다리고, 성공하면 초기화")
    func rateLimitBackoff() async throws {
        let mock = MockPlaybackController()
        let coordinator = PlaybackCoordinator(controller: mock)
        try await coordinator.begin(with: slow)

        await mock.set(stateError: PlaybackError.rateLimited(retryAfterSec: 2))
        let delays = [await coordinator.tick(), await coordinator.tick(), await coordinator.tick()].map(\.nextDelaySec)
        #expect(delays == [5, 10, 20])

        await mock.set(stateError: PlaybackError.rateLimited(retryAfterSec: 30))
        #expect(await coordinator.tick().nextDelaySec == 40)

        await mock.set(state: playing("a", progress: 0))
        #expect(await coordinator.tick().nextDelaySec == 5)
        await mock.set(stateError: PlaybackError.rateLimited(retryAfterSec: nil))
        #expect(await coordinator.tick().nextDelaySec == 5)
    }

    @Test("시연용 바로 넘기기: 목표 밴드 곡을 큐에 넣은 뒤 건너뛴다, 실패하면 건너뛰지 않는다")
    func skipToTarget() async throws {
        let mock = MockPlaybackController()
        let coordinator = PlaybackCoordinator(controller: mock)
        try await coordinator.begin(with: slow)
        await coordinator.setTarget(fast)
        try await coordinator.skipToTarget()
        #expect(await mock.calls.suffix(2) == [.enqueue("spotify:playlist:fast"), .skip])

        await mock.set(enqueueError: PlaybackError.noActiveDevice)
        await #expect(throws: PlaybackError.noActiveDevice) { try await coordinator.skipToTarget() }
        #expect(await mock.calls.last == .skip)  // 새 skip이 추가되지 않음
        #expect(await coordinator.status == .noActiveDevice)
    }

    @Test("적응형 폴링: 최대 30초 쉬고, 곡 끝이 가까우면 곡이 바뀐 직후에 깨어난다")
    func adaptivePolling() async throws {
        let mock = MockPlaybackController()
        let coordinator = PlaybackCoordinator(controller: mock, settings: .init(adaptivePolling: true))
        try await coordinator.begin(with: slow)

        await mock.set(state: playing("a", progress: 20_000))   // 180초 남음
        #expect(await coordinator.tick().nextDelaySec == 30)
        await mock.set(state: playing("a", progress: 188_000))  // 12초 남음 → 곡 끝 1초 뒤
        #expect(await coordinator.tick().nextDelaySec == 13)
        await mock.set(state: playing("a", progress: 198_000))  // 2초 남음 → 최소 5초
        #expect(await coordinator.tick().nextDelaySec == 5)
    }

    /// 지난 실기기 러닝: 워치 요청이 느려 곡 끝 20초 구간을 매번 놓쳤다 → 첫 구간 곡만 나왔다.
    @Test("워치 요청이 매번 25초씩 늦어도 목표가 바뀐 곡이 끝나기 전에 다음 곡을 예약한다",
          arguments: [61_000, 200_000, 333_000])
    func slowNetworkStillEnqueuesBeforeTrackEnds(durationMs: Int) async throws {
        let mock = MockPlaybackController()
        let coordinator = PlaybackCoordinator(controller: mock, settings: .init(adaptivePolling: true))
        try await coordinator.begin(with: slow)
        var progress = 0
        var targetChanged = false
        var enqueued = false
        while progress < durationMs {
            if !targetChanged && progress >= durationMs / 3 {  // 곡 중간에 심박이 올라 목표가 바뀜
                await coordinator.setTarget(fast)
                targetChanged = true
            }
            await mock.set(state: playing("a", progress: progress, duration: durationMs))
            let r = await coordinator.tick()
            if r.enqueuedBandID != nil { enqueued = true; break }
            progress += Int(r.nextDelaySec * 1000) + 25_000  // 요청 지연 25초 가정
        }
        #expect(enqueued)
    }

    @Test("틱 결과에 재생 상태를 담아 화면이 쓸 수 있게 한다")
    func tickCarriesState() async throws {
        let mock = MockPlaybackController()
        let coordinator = PlaybackCoordinator(controller: mock)
        try await coordinator.begin(with: slow)
        await mock.set(state: playing("a", progress: 10_000))
        #expect(await coordinator.tick().state?.trackName == "a")
    }

    @Test("일시정지 중에는 큐에 넣지 않는다")
    func pausedDoesNothing() async throws {
        let mock = MockPlaybackController()
        let coordinator = PlaybackCoordinator(controller: mock)
        try await coordinator.begin(with: slow)
        await coordinator.setTarget(fast)
        await mock.set(state: PlaybackState(isPlaying: false, progressMs: 190_000, durationMs: 200_000,
                                            trackName: "a", trackURI: "spotify:track:a",
                                            contextURI: "spotify:playlist:slow"))
        let r = await coordinator.tick()
        #expect(r.status == .paused)
        #expect(await mock.enqueues.isEmpty)
    }

    @Test("선곡 엔진 → 코디네이터: 급변 시나리오에서 빠른 밴드 곡이 큐에 들어간다")
    func engineToCoordinator() async throws {
        let config = HeartRateScenario.referenceConfig
        let bands = BpmBand.defaultBands(baselineCadence: config.baselineCadence).map {
            var b = $0
            b.playlistURI = "spotify:playlist:\($0.id)"
            return b
        }
        let engine = SelectionEngine(config: config, params: SelectionParams(), bands: bands, mode: .free)
        let mock = MockPlaybackController()
        let coordinator = PlaybackCoordinator(controller: mock)

        let origin = Date(timeIntervalSinceReferenceDate: 0)
        var started = false
        for (i, point) in HeartRateScenario.suddenChange().points.enumerated() {
            let d = engine.ingest(HeartRateSample(bpm: point.bpm, timestamp: origin.addingTimeInterval(point.t)))
            if !started {
                try await coordinator.begin(with: d.targetBand)
                started = true
            } else {
                await coordinator.setTarget(d.targetBand)
            }
            // 40초짜리 곡이 계속 이어진다고 가정 (8틱마다 곡이 바뀜)
            let track = i / 8
            await mock.set(state: PlaybackState(isPlaying: true, progressMs: (i % 8) * 5_000, durationMs: 40_000,
                                                trackName: "t\(track)", trackURI: "spotify:track:t\(track)",
                                                contextURI: "spotify:playlist:band2"))
            await coordinator.tick()
        }
        let enqueues = await mock.enqueues
        #expect(await mock.calls.first == .play("spotify:playlist:band2"))
        #expect(enqueues.contains("spotify:playlist:band4"))
    }
}

@Suite("PlaybackCoordinator — 워치 음악 조작")
struct PlaybackCoordinatorUserControlTests {
    let slow = BpmBand(id: "band2", lowBpm: 162, highBpm: 166, playlistURI: "spotify:playlist:slow")
    let fast = BpmBand(id: "band4", lowBpm: 173, highBpm: 177, playlistURI: "spotify:playlist:fast")

    func playing(_ track: String, progress: Int = 30_000, context: String = "spotify:playlist:slow") -> PlaybackState {
        PlaybackState(isPlaying: true, progressMs: progress, durationMs: 200_000, trackName: track,
                      trackURI: "spotify:track:\(track)", contextURI: context)
    }

    /// 목표 = 컨텍스트로 시작해 "a"가 재생 중인 코디네이터.
    func started() async throws -> (MockPlaybackController, PlaybackCoordinator) {
        let mock = MockPlaybackController()
        let coordinator = PlaybackCoordinator(controller: mock)
        try await coordinator.begin(with: slow)
        await mock.set(state: playing("a"))
        return (mock, coordinator)
    }

    @Test("다음 곡: 목표 = 지금 플레이리스트면 그냥 넘긴다")
    func skipWhenTargetIsContext() async throws {
        let (mock, coordinator) = try await started()
        await coordinator.tick()
        #expect(try await coordinator.skipForward() == nil)
        #expect(await mock.enqueues.isEmpty)
        #expect(await mock.calls.last == .skip)
    }

    @Test("다음 곡: 목표가 바뀌었고 이미 예약했으면 그냥 넘긴다 — 중복 예약 안 함")
    func skipWhenAlreadyQueued() async throws {
        let (mock, coordinator) = try await started()
        await coordinator.setTarget(fast)
        #expect(await coordinator.tick().enqueuedBandID == "band4")
        #expect(try await coordinator.skipForward() == nil)
        #expect(await mock.enqueues == ["spotify:playlist:fast"])
        #expect(await mock.calls.last == .skip)
    }

    @Test("다음 곡: 목표가 바뀌었는데 아직 예약 못 했으면 큐에 넣고 넘긴다")
    func skipEnqueuesWhenNotQueued() async throws {
        let (mock, coordinator) = try await started()
        await coordinator.tick()             // 목표 = 컨텍스트 → 예약 없음
        await coordinator.setTarget(fast)    // 다음 틱 전에 버튼
        #expect(try await coordinator.skipForward() == "band4")
        #expect(await mock.calls.suffix(2) == [.enqueue("spotify:playlist:fast"), .skip])
    }

    @Test("다음 곡: 폴링이 아직 못 본 새 곡이면 예전 예약을 믿지 않고 새로 예약한다")
    func skipChecksFreshTrack() async throws {
        let (mock, coordinator) = try await started()
        await coordinator.setTarget(fast)
        await coordinator.tick()                         // "a" 동안 fast 예약
        await mock.set(state: playing("q"))              // 예약한 곡이 재생 중 (큐는 비었음)
        #expect(try await coordinator.skipForward() == "band4")
        #expect(await mock.enqueues == ["spotify:playlist:fast", "spotify:playlist:fast"])
    }

    @Test("다음 곡을 넘긴 뒤에도 자동 예약은 그대로: 새 곡에서 목표 곡을 한 번 예약한다")
    func autoQueueAfterUserSkip() async throws {
        let (mock, coordinator) = try await started()
        await coordinator.setTarget(fast)
        await coordinator.tick()
        try await coordinator.skipForward()
        await mock.set(state: playing("q"))              // 넘긴 뒤 나온 목표 곡 (컨텍스트는 그대로)
        #expect(await coordinator.tick().enqueuedBandID == "band4")
        #expect(await coordinator.tick().enqueuedBandID == nil)
        #expect(await mock.enqueues.count == 2)
    }

    @Test("다음 곡: 큐 추가가 실패하면 넘기지 않고, 다음 틱이 다시 예약한다")
    func skipEnqueueFailure() async throws {
        let (mock, coordinator) = try await started()
        await coordinator.setTarget(fast)
        await mock.set(enqueueError: PlaybackError.rateLimited(retryAfterSec: nil))
        await #expect(throws: PlaybackError.rateLimited(retryAfterSec: nil)) { try await coordinator.skipForward() }
        #expect(!(await mock.calls.contains(.skip)))

        await mock.set(enqueueError: nil)
        #expect(await coordinator.tick().enqueuedBandID == "band4")
    }

    @Test("다음 곡: 활성 기기가 없으면 아무것도 하지 않는다")
    func skipWithoutDevice() async throws {
        let (mock, coordinator) = try await started()
        await mock.set(state: nil)
        await #expect(throws: PlaybackError.noActiveDevice) { try await coordinator.skipForward() }
        #expect(!(await mock.calls.contains(.skip)))
        #expect(await coordinator.status == .noActiveDevice)
    }

    @Test("이전 곡: 그냥 넘긴다. 예약이 없으면 돌아간 곡에서 평소대로 예약한다")
    func previousWithoutQueue() async throws {
        let (mock, coordinator) = try await started()
        await coordinator.tick()
        try await coordinator.skipToPrevious()
        #expect(await mock.calls.last == .previous)
        await coordinator.setTarget(fast)
        await mock.set(state: playing("z"))
        #expect(await coordinator.tick().enqueuedBandID == "band4")
    }

    @Test("이전 곡: 예약한 곡이 큐에 남아 있으면 돌아간 곡에서 다시 예약하지 않는다")
    func previousKeepsQueuedTrack() async throws {
        let (mock, coordinator) = try await started()
        await coordinator.setTarget(fast)
        await coordinator.tick()                         // "a" 동안 fast 예약
        try await coordinator.skipToPrevious()
        await mock.set(state: playing("z"))              // 앞 곡으로 돌아감
        #expect(await coordinator.tick().enqueuedBandID == nil)
        await mock.set(state: playing("q"))              // 예약한 곡이 나옴 → 다음 곡을 다시 예약
        #expect(await coordinator.tick().enqueuedBandID == "band4")
        #expect(await mock.enqueues.count == 2)
    }

    @Test("이전 곡이 지금 곡을 처음부터 틀었으면 예약은 그대로 두고, 다음 새 곡에서 평소대로 예약한다")
    func previousRestartsSameTrack() async throws {
        let (mock, coordinator) = try await started()
        await coordinator.setTarget(fast)
        await coordinator.tick()
        try await coordinator.skipToPrevious()
        await mock.set(state: playing("a", progress: 0)) // 같은 곡 처음부터
        #expect(await coordinator.tick().enqueuedBandID == nil)
        await mock.set(state: playing("q"))
        #expect(await coordinator.tick().enqueuedBandID == "band4")
    }

    @Test("음악 일시정지·재개: 재생 제어에 그대로 전달하고, 멈춘 동안은 예약하지 않는다")
    func pauseAndResume() async throws {
        let (mock, coordinator) = try await started()
        try await coordinator.pause()
        #expect(await mock.calls.last == .pause)
        #expect(await coordinator.status == .paused)

        await coordinator.setTarget(fast)
        await mock.set(state: PlaybackState(isPlaying: false, progressMs: 30_000, durationMs: 200_000, trackName: "a",
                                            trackURI: "spotify:track:a", contextURI: "spotify:playlist:slow"))
        #expect(await coordinator.tick().status == .paused)
        #expect(await mock.enqueues.isEmpty)

        try await coordinator.resume()
        #expect(await mock.calls.last == .resume)
        await mock.set(state: playing("a"))
        #expect(await coordinator.tick().enqueuedBandID == "band4")
    }
}

/// 테스트에서 시간을 직접 움직이는 시계.
final class TestClock: @unchecked Sendable {
    var date = Date(timeIntervalSinceReferenceDate: 0)
    func advance(_ sec: Double) { date = date.addingTimeInterval(sec) }
}

@Suite("PlaybackCoordinator — 재생 시작 자동 재시도")
struct PlaybackStartRetryTests {
    let slow = BpmBand(id: "band2", lowBpm: 162, highBpm: 166, playlistURI: "spotify:playlist:slow")
    let fast = BpmBand(id: "band4", lowBpm: 173, highBpm: 177, playlistURI: "spotify:playlist:fast")

    func make() -> (MockPlaybackController, PlaybackCoordinator, TestClock) {
        let mock = MockPlaybackController()
        let clock = TestClock()
        return (mock, PlaybackCoordinator(controller: mock, now: { clock.date }), clock)
    }

    @Test("기기가 없으면 심박수마다(5초) 다시 시도하고, 노래를 트는 순간 그때의 목표 구간으로 시작한다")
    func retriesUntilDeviceAppears() async {
        let (mock, coordinator, clock) = make()
        await mock.set(playError: PlaybackError.noActiveDevice)
        #expect(await coordinator.startPlayback(with: slow) == .willRetry)
        #expect(await coordinator.status == .noActiveDevice)
        clock.advance(5)
        #expect(await coordinator.startPlayback(with: slow) == .willRetry)

        await mock.set(playError: nil)  // 아이폰에서 노래를 틀었다
        clock.advance(5)
        #expect(await coordinator.startPlayback(with: fast) == .started)
        #expect(await mock.plays == ["spotify:playlist:slow", "spotify:playlist:slow", "spotify:playlist:fast"])
        #expect(await coordinator.status == .playing(trackName: nil, targetBandID: "band4"))
    }

    @Test("성공하면 재시도를 끝내고 평소 흐름으로 — 더는 재생을 다시 시작하지 않는다")
    func stopsAfterSuccess() async {
        let (mock, coordinator, clock) = make()
        #expect(await coordinator.startPlayback(with: slow) == .started)
        clock.advance(5)
        #expect(await coordinator.startPlayback(with: fast) == .alreadyStarted)
        #expect(await mock.plays.count == 1)
    }

    @Test("빨리 감는 시뮬레이션에서도 기기 없음 재시도는 4초 간격을 넘지 않는다")
    func deviceRetryInterval() async {
        let (mock, coordinator, clock) = make()
        await mock.set(playError: PlaybackError.noActiveDevice)
        await coordinator.startPlayback(with: slow)
        clock.advance(0.5)
        #expect(await coordinator.startPlayback(with: slow) == .skipped)
        clock.advance(3.5)
        #expect(await coordinator.startPlayback(with: slow) == .willRetry)
        #expect(await mock.plays.count == 2)
    }

    @Test("429: Spotify가 알려준 시간만큼 기다렸다가 다시 시도한다")
    func rateLimitedWaits() async {
        let (mock, coordinator, clock) = make()
        await mock.set(playError: PlaybackError.rateLimited(retryAfterSec: 30))
        #expect(await coordinator.startPlayback(with: slow) == .willRetry)
        #expect(await coordinator.status == .rateLimited(retryAfterSec: 30))
        clock.advance(25)
        #expect(await coordinator.startPlayback(with: slow) == .skipped)
        await mock.set(playError: nil)
        clock.advance(5)
        #expect(await coordinator.startPlayback(with: slow) == .started)
        #expect(await mock.plays.count == 2)
    }

    @Test("그 밖의 오류는 5→10→20초로 늘려 가며 다시 시도한다")
    func otherErrorsBackOff() async {
        struct Offline: Error {}
        let (mock, coordinator, clock) = make()
        await mock.set(playError: Offline())
        #expect(await coordinator.startPlayback(with: slow) == .willRetry)
        clock.advance(4.9)
        #expect(await coordinator.startPlayback(with: slow) == .skipped)
        clock.advance(0.1)
        #expect(await coordinator.startPlayback(with: slow) == .willRetry)
        clock.advance(9.9)
        #expect(await coordinator.startPlayback(with: slow) == .skipped)
        clock.advance(0.1)
        #expect(await coordinator.startPlayback(with: slow) == .willRetry)
        #expect(await mock.plays.count == 3)
    }

    @Test("로그인 만료·Premium 아님은 재시도를 멈추고 안내만 한다", arguments: [
        PlaybackError.authorizationRequired, PlaybackError.premiumRequired,
    ])
    func givesUp(error: PlaybackError) async {
        let (mock, coordinator, clock) = make()
        await mock.set(playError: error)
        #expect(await coordinator.startPlayback(with: slow) == .gaveUp)
        clock.advance(60)
        #expect(await coordinator.startPlayback(with: slow) == .gaveUp)
        #expect(await mock.plays.count == 1)
        #expect(await coordinator.status == (error == .premiumRequired ? .premiumRequired : .authorizationRequired))
    }

    @Test("앞 요청이 끝나기 전에는 새로 시도하지 않는다")
    func noOverlap() async throws {
        let (mock, coordinator, _) = make()
        await mock.set(holdPlay: true)
        let first = Task { await coordinator.startPlayback(with: slow) }
        while !(await mock.isPlayHeld) { await Task.yield() }

        #expect(await coordinator.startPlayback(with: fast) == .skipped)
        await mock.releasePlay()
        #expect(await first.value == .started)
        #expect(await mock.plays == ["spotify:playlist:slow"])
    }
}
