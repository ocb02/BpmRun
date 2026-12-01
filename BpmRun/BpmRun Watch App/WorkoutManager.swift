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
    private var nowBand: BpmBand?
    private var pendingBand: BpmBand?
    private var lastTrackURI: String?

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
        coordinator = nil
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
                guard let coordinator = self?.coordinator else { return }
                let result = await coordinator.tick()
                self?.apply(result)
                try? await Task.sleep(for: .seconds(result.nextDelaySec))
            }
        }
    }

    private func apply(_ result: PlaybackCoordinator.TickResult) {
        // 곡이 바뀌었으면 먼저 지금 곡의 밴드를 정한다. 이번 틱에 예약한 곡은 그다음 곡 몫이다
        if let state = result.state, let track = state.trackURI, track != lastTrackURI {
            if lastTrackURI != nil {
                nowBand = pendingBand ?? bands.first { $0.playlistURI == state.contextURI } ?? nowBand
            }
            pendingBand = nil
            lastTrackURI = track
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
        if decision.didSwitch || isFirst {
            targetBand = decision.targetBand
            applyToSpotify(decision.targetBand)
            if coordinator == nil {
                nowBand = decision.targetBand
                setNowPlaying(title: nil, notice: nowPlaying?.notice)
            }
        }
        if decision.didSwitch || sampleCount % Self.displayUpdateEvery == 0 {
            bridge.send(.decision(bandID: decision.targetBand.id, heartRate: sample.bpm,
                                  elapsedSec: decision.elapsedSec, didSwitch: decision.didSwitch))
        }
    }

    private func applyToSpotify(_ band: BpmBand) {
        guard let coordinator else { return }
        if hasBegunPlayback {
            Task { await coordinator.setTarget(band) }
            return
        }
        hasBegunPlayback = true
        Task {
            do {
                try await coordinator.begin(with: band)
                nowBand = band
                setNowPlaying(title: nil, notice: nil)
                startPolling()
            } catch {
                hasBegunPlayback = false
                setNowPlaying(title: nil, notice: Self.notice(for: await coordinator.status))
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
