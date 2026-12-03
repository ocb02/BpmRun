import BpmCore
import BpmSpotify
import Foundation
import HealthKit
import Observation

/// 워치의 러닝 흐름: 운동 세션 → 심박수 → SelectionEngine → Spotify 직접 제어.
///
/// 러닝 중에는 워치가 선곡도 Spotify 호출도 모두 한다. 운동 세션 덕분에 손목을 내려도 앱이 계속 돌기 때문이다.
/// 아이폰 앱은 꺼져 있어도 된다 (리스크 R11 해결). 아이폰에는 화면·기록용 이벤트만 보낸다.
/// 인터넷은 셀룰러가 없으면 근처 아이폰의 연결을 시스템이 빌려 쓴다.
@Observable
final class WorkoutManager {
    enum Phase: Equatable { case idle, starting, running, paused, ending }

    private(set) var phase: Phase = .idle
    private(set) var heartRate: Double?
    /// 지금까지 달린 거리(미터). 평균 페이스 = 경과 시간 ÷ 거리.
    private(set) var distanceMeters: Double = 0
    private(set) var targetBand: BpmBand?
    private(set) var nowPlaying: NowPlaying?
    private(set) var errorMessage: String?
    /// Spotify 음악이 재생 중인가 (음악 페이지 ⏯). 아직 모르면 nil.
    /// 누르면 바로 바뀌고, 요청이 실패하면 되돌린다.
    private(set) var isMusicPlaying: Bool?
    /// 다음 곡·이전 곡 요청이 진행 중이다. 그동안 두 버튼을 잠가 중복 요청을 막는다.
    private(set) var isSkipping = false

    let bridge: WatchBridge
    private let provider = WorkoutProvider()
    private let tokenStore = SyncingTokenStore(base: KeychainTokenStore())
    private var engine: SelectionEngine?
    private var sampleCount = 0
    /// 이번 러닝의 전체 기록. 종료 시 아이폰에 보내 '노래 전환 기록'으로 남긴다.
    private var record: RunRecord?

    // Spotify
    private var bands: [BpmBand] = []
    private var coordinator: PlaybackCoordinator?
    private var pollTask: Task<Void, Never>?
    private var hasBegunPlayback = false
    /// 지금 나오는 노래의 구간 (화면 표시용).
    private(set) var nowBand: BpmBand?
    private var pendingBand: BpmBand?
    private var lastTrackURI: String?
    /// 이전 곡으로 돌아가는 동안 맡아 둔 예약 곡의 밴드. 돌아간 곡이 아니라 그다음 곡 몫이다.
    private var heldPendingBand: BpmBand?
    /// 음악 조작 횟수. 조작 전에 시작한 폴링 결과로 ⏯ 상태를 덮어쓰지 않으려고 센다.
    private var musicCommandCount = 0
    /// 폴링 사이의 대기. 음악을 조작하면 깨워서 화면을 빨리 갱신한다.
    private var pollSleep: Task<Void, Never>?
    private var refreshRequested = false

    /// 음악 조작 뒤 Spotify 상태가 바뀔 때까지 기다렸다가 읽는 시간.
    private static let refreshDelaySec = 1.0

    /// 화면 표시용 심박수를 아이폰에 보내는 간격 (샘플 3개 ≈ 15초).
    private static let displayUpdateEvery = 3

    init(bridge: WatchBridge) {
        self.bridge = bridge
        provider.onStateChange = { [weak self] state in self?.handle(state) }
        provider.onDistance = { [weak self] meters in self?.distanceMeters = meters }
        provider.onFailure = { [weak self] error in
            self?.errorMessage = "운동 기록 오류: \(error.localizedDescription)"
        }
        let handle: @MainActor (HeartRateSample) -> Void = { [weak self] sample in self?.ingest(sample) }
        provider.onSample = { sample in
            Task { @MainActor in handle(sample) }
        }

        // 토큰: 아이폰에서 오면 받고, 워치에서 갱신하면 아이폰에 돌려준다
        let store = tokenStore
        bridge.onToken = { data in
            if data.isEmpty {
                try? store.adoptLogout()
            } else if let token = try? JSONDecoder().decode(SpotifyToken.self, from: data) {
                _ = try? store.adopt(token)
            }
        }
        let sendToken: @MainActor (Data) -> Void = { [weak bridge] data in bridge?.send(token: data) }
        tokenStore.onSave = { token in
            let data = token.flatMap { try? JSONEncoder().encode($0) } ?? Data()
            Task { @MainActor in sendToken(data) }
        }
    }

    var elapsedTime: TimeInterval { provider.elapsedTime }

    // MARK: - 러닝

    func start() async {
        guard phase == .idle else { return }
        phase = .starting
        errorMessage = nil
        heartRate = nil
        distanceMeters = 0
        targetBand = nil
        nowPlaying = nil
        nowBand = nil
        pendingBand = nil
        lastTrackURI = nil
        heldPendingBand = nil
        isMusicPlaying = nil
        isSkipping = false
        refreshRequested = false
        hasBegunPlayback = false
        sampleCount = 0

        let settings = bridge.settings ?? .fallback
        bands = settings.bpmBands
        engine = SelectionEngine(config: settings.zoneConfig, params: SelectionParams(), bands: bands, mode: .free)
        setUpSpotify(settings)

        do {
            try await provider.requestAuthorization()
            try await provider.start()
            phase = .running
            let startDate = Date()
            record = RunRecord(startDate: startDate)
            bridge.send(.runStarted(startDate: startDate))
        } catch {
            errorMessage = "운동을 시작하지 못했어요. 건강 데이터 권한을 확인해 주세요."
            coordinator = nil
            phase = .idle
        }
    }

    func togglePause() {
        switch phase {
        case .running: provider.pause()
        case .paused: provider.resume()
        default: break
        }
    }

    func end() async {
        guard phase == .running || phase == .paused else { return }
        phase = .ending
        pollTask?.cancel()
        pollTask = nil
        pollSleep?.cancel()
        pollSleep = nil
        coordinator = nil
        isMusicPlaying = nil
        // 러닝을 끝내도 음악은 계속 재생된다 (Spotify를 멈추지 않는다)
        // 세션을 끝내면 운동 시간이 사라지므로 먼저 읽는다
        let activeDuration = provider.elapsedTime
        let meters = distanceMeters
        await provider.stop()
        bridge.send(.runEnded)
        if var record, !record.isEmpty {
            record.finish(activeDurationSec: activeDuration, distanceMeters: meters)
            bridge.send(.runRecord(record))
        }
        record = nil
        engine = nil
        phase = .idle
    }

    // MARK: - Spotify

    private func setUpSpotify(_ settings: RunSettings) {
        coordinator = nil
        guard settings.canControlSpotify, let clientID = settings.spotifyClientID else {
            setNowPlaying(title: nil, notice: "아이폰에서 Spotify와 플레이리스트를 연결해 주세요")
            return
        }
        guard (try? tokenStore.load()) ?? nil != nil else {
            setNowPlaying(title: nil, notice: "아이폰 BpmRun에서 Spotify에 로그인해 주세요")
            return
        }
        let client = SpotifyClient(config: SpotifyAppConfig(clientID: clientID, redirectURI: "bpmrun://callback"),
                                   store: tokenStore)
        let playback = SpotifyPlaybackController(client: client)
        // 곡 끝이 멀면 폴링을 늦춰 워치 배터리를 아낀다
        coordinator = PlaybackCoordinator(controller: playback, settings: .init(adaptivePolling: true))
        let uris = bands.compactMap(\.playlistURI)
        Task { try? await playback.preload(playlistURIs: uris) }
    }

    private func startPolling() {
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let coordinator = self?.coordinator, let commands = self?.musicCommandCount else { return }
                let result = await coordinator.tick()
                guard !Task.isCancelled, let self else { return }
                apply(result, updatesMusicState: commands == musicCommandCount)
                await waitForNextPoll(result.nextDelaySec)
            }
        }
    }

    /// 다음 폴링까지 쉰다. 그사이 음악을 조작하면(`pollSoon`) 일찍 깨어나 잠깐 뒤에 읽는다.
    private func waitForNextPoll(_ seconds: Double) async {
        var delay = refreshRequested ? Self.refreshDelaySec : seconds
        refreshRequested = false
        while !Task.isCancelled {
            let sleep = Task<Void, Never> { try? await Task.sleep(for: .seconds(delay)) }
            pollSleep = sleep
            await sleep.value
            pollSleep = nil
            guard refreshRequested else { return }
            refreshRequested = false
            delay = Self.refreshDelaySec
        }
    }

    /// 음악 조작 직후: 적응형 폴링이 최대 30초 쉬므로 깨워서 바뀐 곡을 곧바로 화면에 반영한다.
    private func pollSoon() {
        refreshRequested = true
        pollSleep?.cancel()
    }

    private func apply(_ result: PlaybackCoordinator.TickResult, updatesMusicState: Bool = true) {
        if updatesMusicState, let state = result.state {
            isMusicPlaying = state.isPlaying
        }
        // 곡이 바뀌었으면 먼저 지금 곡의 밴드를 정한다. 이번 틱에 예약한 곡은 그다음 곡 몫이다
        if let state = result.state, let track = state.trackURI, track != lastTrackURI {
            if lastTrackURI != nil {
                nowBand = pendingBand ?? bands.first { $0.playlistURI == state.contextURI } ?? nowBand
            }
            pendingBand = nil
            lastTrackURI = track
        }
        // 이전 곡 버튼 뒤: 돌아간 곡(또는 처음부터 다시 튼 지금 곡)을 확인했으니 맡아 둔 예약을 되돌린다
        if updatesMusicState, result.state?.trackURI != nil, let held = heldPendingBand {
            pendingBand = held
            heldPendingBand = nil
        }
        if let id = result.enqueuedBandID {
            pendingBand = bands.first { $0.id == id }
        }
        let notice = result.enqueueFailed ? "다음 곡 예약 실패 · 다시 시도 중" : Self.notice(for: result.status)
        setNowPlaying(title: result.state?.trackName ?? nowPlaying?.title, notice: notice)
    }

    private func setNowPlaying(title: String?, notice: String?) {
        let now = NowPlaying(title: title, bandRange: nowBand?.rangeText, notice: notice)
        guard now != nowPlaying else { return }
        nowPlaying = now
        if phase == .running || phase == .paused {
            bridge.send(.nowPlaying(now))
        }
    }

    // MARK: - 음악 조작 (음악 페이지)

    /// Spotify 재생을 시작한 뒤에만 조작할 수 있다.
    var canControlMusic: Bool { coordinator != nil && hasBegunPlayback }

    /// 음악 재생·일시정지. 러닝 일시정지와는 따로 동작한다. 화면은 누르는 즉시 바뀐다.
    func toggleMusic() {
        guard canControlMusic, let coordinator else { return }
        let wasPlaying = isMusicPlaying ?? true
        isMusicPlaying = !wasPlaying
        musicCommandCount += 1
        Task {
            do {
                if wasPlaying {
                    try await coordinator.pause()
                } else {
                    try await coordinator.resume()
                }
            } catch {
                isMusicPlaying = wasPlaying
                await showNotice(for: coordinator)
            }
            pollSoon()
        }
    }

    /// 다음 곡: 항상 지금 목표 구간의 다른 곡. 선곡 엔진의 구간 판단은 바꾸지 않는다.
    func nextTrack() {
        guard canControlMusic, !isSkipping, let coordinator else { return }
        isSkipping = true
        musicCommandCount += 1
        Task {
            do {
                let enqueuedBandID = try await coordinator.skipForward()
                if let enqueuedBandID {
                    pendingBand = bands.first { $0.id == enqueuedBandID }
                }
                if let targetBand {
                    record?.appendManualSkip(band: targetBand)
                }
                isMusicPlaying = true
            } catch {
                await showNotice(for: coordinator)
            }
            isSkipping = false
            pollSoon()
        }
    }

    /// 이전 곡: Spotify 기본 동작 (몇 초 지났으면 지금 곡을 처음부터).
    func previousTrack() {
        guard canControlMusic, !isSkipping, let coordinator else { return }
        isSkipping = true
        musicCommandCount += 1
        Task {
            do {
                try await coordinator.skipToPrevious()
                // 예약해 둔 곡은 큐에 남아 돌아간 곡 다음에 나온다
                if pendingBand != nil {
                    heldPendingBand = pendingBand
                    pendingBand = nil
                }
                isMusicPlaying = true
            } catch {
                await showNotice(for: coordinator)
            }
            isSkipping = false
            pollSoon()
        }
    }

    private func showNotice(for coordinator: PlaybackCoordinator) async {
        setNowPlaying(title: nowPlaying?.title, notice: Self.notice(for: await coordinator.status))
    }

    private static func notice(for status: PlaybackCoordinator.Status) -> String? {
        switch status {
        case .idle, .playing: nil
        case .paused: "Spotify 일시정지됨"
        case .noActiveDevice: "Spotify에서 노래를 한 번 재생해 주세요"
        case .rateLimited: "Spotify 잠시 대기 중"
        case .authorizationRequired: "아이폰에서 Spotify에 다시 로그인해 주세요"
        case .premiumRequired: "Spotify Premium이 필요해요"
        case .failed: "Spotify 연결 오류"
        }
    }

    // MARK: - 심박수

    private func ingest(_ sample: HeartRateSample) {
        guard phase == .running, let engine else { return }
        heartRate = sample.bpm
        let decision = engine.ingest(sample)
        sampleCount += 1
        record?.append(elapsedSec: decision.elapsedSec, heartRate: sample.bpm,
                       band: decision.targetBand, didSwitch: decision.didSwitch)
        let isFirst = targetBand == nil
        let targetChanged = decision.didSwitch || isFirst
        if targetChanged {
            targetBand = decision.targetBand
            if coordinator == nil {
                nowBand = decision.targetBand
                setNowPlaying(title: nil, notice: nowPlaying?.notice)
            }
        }
        applyToSpotify(decision.targetBand, targetChanged: targetChanged)
        if decision.didSwitch || sampleCount % Self.displayUpdateEvery == 0 {
            bridge.send(.decision(bandID: decision.targetBand.id, heartRate: sample.bpm,
                                  elapsedSec: decision.elapsedSec, didSwitch: decision.didSwitch))
        }
    }

    /// 재생이 붙은 뒤에는 구간이 바뀔 때만 목표를 넘긴다.
    /// 아직 재생 전이면(아이폰 Spotify가 꺼져 있었다) 심박수마다(5초) 그 순간의 목표 구간으로 재생 시작을 다시 시도한다.
    /// 겹침 방지·429 대기·로그인 만료 시 중단은 코디네이터가 판단한다.
    private func applyToSpotify(_ band: BpmBand, targetChanged: Bool) {
        guard let coordinator else { return }
        if hasBegunPlayback {
            if targetChanged { Task { await coordinator.setTarget(band) } }
            return
        }
        Task {
            let attempt = await coordinator.startPlayback(with: band)
            // 그사이 러닝이 끝났으면 무시한다
            guard self.coordinator === coordinator else { return }
            switch attempt {
            case .started:
                hasBegunPlayback = true
                // 요청하는 동안 구간이 바뀌었으면 새 목표를 넘긴다
                if let targetBand { await coordinator.setTarget(targetBand) }
                nowBand = band
                isMusicPlaying = true
                setNowPlaying(title: nil, notice: nil)
                startPolling()
            case .willRetry, .gaveUp:
                setNowPlaying(title: nil, notice: Self.notice(for: await coordinator.status))
            case .alreadyStarted, .skipped:
                break
            }
        }
    }

    private func handle(_ state: HKWorkoutSessionState) {
        switch state {
        case .running where phase == .paused:
            phase = .running
            bridge.send(.runResumed)
        case .paused where phase == .running:
            phase = .paused
            bridge.send(.runPaused)
        case .ended where phase == .running || phase == .paused:
            // 다른 운동 앱이 세션을 가져갔거나 시스템이 끝냄
            errorMessage = "다른 운동이 시작되어 러닝이 끝났어요."
            Task { await end() }
        default:
            break
        }
    }
}
