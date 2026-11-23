import BpmCore
import BpmSpotify
import Foundation
import Observation

/// 밴드 하나에 연결한 내 플레이리스트.
struct PlaylistChoice: Codable, Equatable {
    let uri: String
    let name: String
    let trackCount: Int?
}

/// 노래가 바뀐 기록 한 줄.
struct SwitchEvent: Identifiable, Equatable {
    let id = UUID()
    let elapsedSec: TimeInterval
    let heartRate: Int
    let rangeText: String
}

/// 그래프용 심박수 점.
struct HeartPoint: Identifiable, Equatable {
    let id: Int
    let elapsedSec: TimeInterval
    let bpm: Double
}

/// 앱 전체 상태: 설정, Spotify 연결, 시뮬레이션.
///
/// 흐름: SimulatedProvider(가짜 심박수) → SelectionEngine(목표 밴드) → PlaybackCoordinator(Spotify 전환)
/// Spotify가 연결되지 않아도 시뮬레이션 화면은 동작한다 (발표 예비 시나리오).
@Observable
final class AppModel {
    // MARK: - 설정 (토큰이 아니므로 UserDefaults에 둔다)

    var hrMax: Double { didSet { defaults.set(hrMax, forKey: Keys.hrMax) } }
    var baselineCadence: Double { didSet { defaults.set(baselineCadence, forKey: Keys.cadence) } }
    private(set) var mappings: [PlaylistChoice?]

    static let bandCount = 5

    /// 지금 설정 기준의 밴드 5개. 연결한 플레이리스트 URI가 들어 있다.
    var bands: [BpmBand] {
        BpmBand.contiguousBands(baselineCadence: baselineCadence).enumerated().map { index, band in
            var band = band
            band.playlistURI = mappings[index]?.uri
            return band
        }
    }

    var mappedCount: Int { mappings.compactMap { $0 }.count }

    // MARK: - Spotify

    let hasSpotifyConfig: Bool
    private let spotifyConfig: SpotifyAppConfig
    private let client: SpotifyClient?
    private let playback: SpotifyPlaybackController?
    private(set) var isLoggedIn = false
    private(set) var myPlaylists: [SpotifyPlaylist] = []
    private(set) var isLoadingPlaylists = false
    private(set) var spotifyError: String?

    var canUseSpotify: Bool { isLoggedIn && mappedCount > 0 }

    // MARK: - 시뮬레이션

    /// 시나리오 시간을 이만큼 빨리 감는다. 엔진이 보는 시간은 실제 러닝과 같은 5초 간격이다.
    let simulationSpeed: Double = 10
    var heartRate: Double = 120 {
        didSet { provider?.setManualBpm(heartRate) }
    }
    private(set) var isRunning = false
    private(set) var isAutoPlaying = false
    private(set) var targetBand: BpmBand?
    private(set) var nowPlayingBand: BpmBand?
    private(set) var nowPlayingTitle: String?
    private(set) var playbackProgress: Double?
    private(set) var statusMessage: String?
    private(set) var events: [SwitchEvent] = []
    private(set) var heartPoints: [HeartPoint] = []
    private(set) var elapsedSec: TimeInterval = 0

    private var engine: SelectionEngine?
    private var provider: SimulatedProvider?
    private var coordinator: PlaybackCoordinator?
    private var pollTask: Task<Void, Never>?
    private var autoTask: Task<Void, Never>?
    private var pendingBand: BpmBand?
    private var lastTrackURI: String?
    private var hasBegunPlayback = false

    private let defaults: UserDefaults

    private enum Keys {
        static let hrMax = "settings.hrMax"
        static let cadence = "settings.baselineCadence"
        static let mappings = "settings.playlistMappings"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        // 실측값 (2026-11-23): 최고 심박수 180, 평소 걸음 수 165
        hrMax = defaults.object(forKey: Keys.hrMax) as? Double ?? 180
        baselineCadence = defaults.object(forKey: Keys.cadence) as? Double ?? 165
        if let data = defaults.data(forKey: Keys.mappings),
           let saved = try? JSONDecoder().decode([PlaylistChoice?].self, from: data),
           saved.count == Self.bandCount {
            mappings = saved
        } else {
            mappings = Array(repeating: nil, count: Self.bandCount)
        }

        let config = SpotifyAppConfig(clientID: Secrets.spotifyClientID, redirectURI: Secrets.spotifyRedirectURI)
        spotifyConfig = config
        hasSpotifyConfig = !config.clientID.isEmpty
        if hasSpotifyConfig {
            let client = SpotifyClient(config: config)
            self.client = client
            self.playback = SpotifyPlaybackController(client: client)
        } else {
            self.client = nil
            self.playback = nil
        }
        Task { await refreshLoginState() }
    }

    // MARK: - Spotify 로그인

    func refreshLoginState() async {
        guard let client else { return }
        isLoggedIn = await client.isLoggedIn
        if isLoggedIn && myPlaylists.isEmpty { await loadPlaylists() }
    }

    func makeAuthorizationRequest() -> AuthorizationRequest? {
        guard hasSpotifyConfig else { return nil }
        return AuthorizationRequest(config: spotifyConfig)
    }

    func completeLogin(_ request: AuthorizationRequest, callback: URL) async {
        guard let client else { return }
        do {
            try await client.completeLogin(request, callback: callback)
            spotifyError = nil
            isLoggedIn = true
            await loadPlaylists()
        } catch {
            spotifyError = "로그인하지 못했어요. 다시 시도해 주세요."
        }
    }

    func reportLoginFailure() {
        spotifyError = "로그인 창이 닫혔어요."
    }

    func logout() async {
        try? await client?.logout()
        isLoggedIn = false
        myPlaylists = []
    }

    /// 매핑에 쓸 수 있는 플레이리스트: 내가 만들었거나 공동작업하는 것만 (Spotify 개발 모드 제한).
    func loadPlaylists() async {
        guard let client, isLoggedIn else { return }
        isLoadingPlaylists = true
        defer { isLoadingPlaylists = false }
        do {
            let me = try await client.currentUserID()
            myPlaylists = try await client.myPlaylists().filter { $0.ownerID == me || $0.collaborative }
            spotifyError = nil
        } catch SpotifyError.notLoggedIn {
            isLoggedIn = false
        } catch {
            spotifyError = "플레이리스트를 불러오지 못했어요."
        }
    }

    func setMapping(_ choice: PlaylistChoice?, at index: Int) {
        mappings[index] = choice
        if let data = try? JSONEncoder().encode(mappings) {
            defaults.set(data, forKey: Keys.mappings)
        }
    }

    // MARK: - 시뮬레이션

    func start() async {
        guard !isRunning else { return }
        events = []
        heartPoints = []
        elapsedSec = 0
        targetBand = nil
        nowPlayingBand = nil
        nowPlayingTitle = nil
        playbackProgress = nil
        statusMessage = nil
        pendingBand = nil
        lastTrackURI = nil
        hasBegunPlayback = false

        let useSpotify = canUseSpotify
        let allBands = bands
        // Spotify를 쓸 때는 플레이리스트가 연결된 밴드만 고르게 한다
        let usable = useSpotify ? allBands.filter { $0.playlistURI != nil } : allBands
        engine = SelectionEngine(config: ZoneConfig(hrMax: hrMax, baselineCadence: baselineCadence),
                                 params: SelectionParams(), bands: usable, mode: .free)

        if useSpotify, let playback {
            coordinator = PlaybackCoordinator(controller: playback)
            isRunning = true
            statusMessage = "플레이리스트 곡 목록을 불러오는 중…"
            do {
                try await playback.preload(playlistURIs: usable.compactMap(\.playlistURI))
                statusMessage = nil
            } catch {
                statusMessage = "곡 목록을 불러오지 못했어요. 그대로 진행합니다."
            }
        } else {
            coordinator = nil
            isRunning = true
        }

        let provider = SimulatedProvider(source: .manual(initialBpm: heartRate), speed: simulationSpeed)
        // 공급자는 백그라운드에서 부른다 → 메인 액터로 옮겨 처리
        let handle: @MainActor (HeartRateSample) -> Void = { [weak self] sample in self?.ingest(sample) }
        provider.onSample = { sample in
            Task { @MainActor in handle(sample) }
        }
        self.provider = provider
        try? await provider.start()
        if coordinator != nil { startPolling() }
    }

    func stop() async {
        autoTask?.cancel()
        autoTask = nil
        isAutoPlaying = false
        pollTask?.cancel()
        pollTask = nil
        await provider?.stop()
        provider = nil
        coordinator = nil
        engine = nil
        isRunning = false
        statusMessage = nil
    }

    /// 표준 러닝 시나리오(워밍업 → 본주 → 쿨다운)를 빨리 감아 재생한다.
    func toggleAutoPlay() async {
        if isAutoPlaying {
            autoTask?.cancel()
            autoTask = nil
            isAutoPlaying = false
            return
        }
        let points = HeartRateScenario.standardRun().points
        if !isRunning {
            // 슬라이더 값이 아니라 시나리오 첫 값에서 시작해야 그래프가 튀지 않는다
            heartRate = points[0].bpm
            await start()
        }
        isAutoPlaying = true
        let step = HeartRateScenario.sampleIntervalSec / simulationSpeed
        autoTask = Task { [weak self] in
            for point in points {
                if Task.isCancelled { return }
                self?.heartRate = point.bpm
                try? await Task.sleep(for: .seconds(step))
            }
            self?.isAutoPlaying = false
        }
    }

    /// 곡 끝을 기다리지 않고 지금 심박수에 맞는 노래로 바로 넘긴다 (시연용).
    func skipToTarget() async {
        if !isRunning { await start() }
        guard let coordinator else {
            nowPlayingBand = targetBand
            return
        }
        do {
            try await coordinator.skipToTarget()
            pendingBand = targetBand
        } catch {
            statusMessage = message(for: await coordinator.status)
        }
    }

    // MARK: - 내부

    private func ingest(_ sample: HeartRateSample) {
        guard isRunning, let engine else { return }
        let decision = engine.ingest(sample)
        elapsedSec = decision.elapsedSec
        heartPoints.append(HeartPoint(id: heartPoints.count, elapsedSec: decision.elapsedSec, bpm: sample.bpm))

        guard decision.didSwitch else { return }
        let isFirst = targetBand == nil
        targetBand = decision.targetBand
        if !isFirst {
            events.insert(SwitchEvent(elapsedSec: decision.elapsedSec, heartRate: Int(sample.bpm),
                                      rangeText: decision.targetBand.rangeText), at: 0)
        }

        guard let coordinator else {
            // Spotify 없이 화면만: 첫 결정과 자동 재생 중에는 바로 반영
            if isFirst || isAutoPlaying { nowPlayingBand = decision.targetBand }
            return
        }
        let band = decision.targetBand
        if !hasBegunPlayback {
            hasBegunPlayback = true
            Task {
                do {
                    try await coordinator.begin(with: band)
                    nowPlayingBand = band
                } catch {
                    statusMessage = message(for: await coordinator.status)
                    hasBegunPlayback = false
                }
            }
        } else {
            Task { await coordinator.setTarget(band) }
        }
    }

    private func startPolling() {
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
        statusMessage = message(for: result.status)
        if case .authorizationRequired = result.status { isLoggedIn = false }
        if let id = result.enqueuedBandID {
            pendingBand = bands.first { $0.id == id }
        }
        guard let state = result.state else { return }
        nowPlayingTitle = state.trackName
        playbackProgress = state.durationMs > 0 ? Double(state.progressMs) / Double(state.durationMs) : nil
        if let track = state.trackURI, track != lastTrackURI {
            if lastTrackURI != nil {
                // 곡이 바뀌었다: 큐에 넣은 밴드 곡이거나, 원래 플레이리스트의 다음 곡
                nowPlayingBand = pendingBand ?? bands.first { $0.playlistURI == state.contextURI } ?? nowPlayingBand
            }
            pendingBand = nil
            lastTrackURI = track
        }
    }

    private func message(for status: PlaybackCoordinator.Status) -> String? {
        switch status {
        case .idle, .playing: nil
        case .paused: "Spotify가 일시정지 상태예요."
        case .noActiveDevice: "Spotify 앱에서 아무 노래나 한 번 재생해 주세요."
        case .rateLimited: "Spotify 요청이 많아 잠시 기다리는 중이에요."
        case .authorizationRequired: "Spotify에 다시 로그인해 주세요."
        case .premiumRequired: "Spotify Premium 계정이 필요해요."
        case let .failed(reason): "재생 오류: \(reason)"
        }
    }
}
