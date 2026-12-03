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

/// 앱 전체 상태: 설정, Spotify 연결, 시뮬레이션.
///
/// 흐름: SimulatedProvider(가짜 심박수) → SelectionEngine(목표 밴드) → PlaybackCoordinator(Spotify 전환)
/// Spotify가 연결되지 않아도 시뮬레이션 화면은 동작한다 (발표 예비 시나리오).
@Observable
final class AppModel {
    // MARK: - 설정 (토큰이 아니므로 UserDefaults에 둔다)

    var hrMax: Double {
        didSet { defaults.set(hrMax, forKey: Keys.hrMax); pushSettingsToWatch() }
    }
    var baselineCadence: Double {
        didSet { defaults.set(baselineCadence, forKey: Keys.cadence); pushSettingsToWatch() }
    }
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
    /// 아이폰·워치가 같은 로그인을 나눠 쓴다. 여기서 저장(로그인·갱신)되면 워치로 보낸다.
    private let tokenStore = SyncingTokenStore(base: KeychainTokenStore())
    private(set) var isLoggedIn = false
    private(set) var myPlaylists: [SpotifyPlaylist] = []
    private(set) var isLoadingPlaylists = false
    private(set) var spotifyError: String?

    var canUseSpotify: Bool { isLoggedIn && mappedCount > 0 }

    // MARK: - 러닝 (시뮬레이션 또는 워치)

    enum RunSource { case simulation, watch }

    /// 지금 진행 중인 러닝의 심박수 출처. 진행 중이 아니면 nil.
    private(set) var runSource: RunSource?
    var isWatchRun: Bool { runSource == .watch }
    private(set) var isWatchPaused = false
    private let watchBridge = PhoneWatchBridge()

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
    private(set) var elapsedSec: TimeInterval = 0

    // MARK: - 기록

    /// 지금(또는 방금 끝낸) 시뮬레이션·진행 중인 워치 러닝의 기록. 메모리에만 있다.
    private(set) var liveRecord: RunRecord?
    /// 지난 워치 러닝들, 최근 것부터. 워치가 러닝을 끝내며 보낸 전체 기록을 한 건씩 파일로 쌓아 둔다.
    /// 시뮬레이션은 저장하지 않는다 — 발표 리허설이 실제 러닝 기록에 섞이지 않게.
    private(set) var savedRuns: [RunRecord] = []
    private let runStore = RunRecordStore.standard()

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
        savedRuns = runStore.loadAll()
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
            let client = SpotifyClient(config: config, store: tokenStore)
            self.client = client
            self.playback = SpotifyPlaybackController(client: client)
        } else {
            self.client = nil
            self.playback = nil
        }
        watchBridge.onEvent = { [weak self] event in self?.handleWatch(event) }
        watchBridge.onToken = { [weak self] data in self?.receiveTokenFromWatch(data) }
        let sendToken: @MainActor (Data) -> Void = { [weak watchBridge] data in watchBridge?.send(token: data) }
        tokenStore.onSave = { token in
            let data = token.flatMap { try? JSONEncoder().encode($0) } ?? Data()
            Task { @MainActor in sendToken(data) }
        }
        pushSettingsToWatch()
        Task { await refreshLoginState() }
    }

    /// 지금 토큰을 워치에 보낸다 (앱 시작 시 한 번 — 이전에 로그인해 둔 경우).
    private func sendCurrentTokenToWatch() {
        guard let token = (try? tokenStore.load()) ?? nil, let data = try? JSONEncoder().encode(token) else { return }
        watchBridge.send(token: data)
    }

    /// 워치가 갱신한 토큰. 더 새것일 때만 받는다.
    private func receiveTokenFromWatch(_ data: Data) {
        if data.isEmpty {
            try? tokenStore.adoptLogout()
            isLoggedIn = false
        } else if let token = try? JSONDecoder().decode(SpotifyToken.self, from: data) {
            _ = try? tokenStore.adopt(token)
        }
    }

    /// 워치가 러닝 시작 시 읽을 설정. Spotify를 쓸 수 있으면 플레이리스트가 연결된 밴드만 보낸다.
    private func pushSettingsToWatch() {
        let all = bands
        let usable = canUseSpotify ? all.filter { $0.playlistURI != nil } : all
        watchBridge.send(settings: RunSettings(
            hrMax: hrMax, baselineCadence: baselineCadence,
            bands: usable.map {
                RunSettings.Band(id: $0.id, lowBpm: $0.lowBpm, highBpm: $0.highBpm, playlistURI: $0.playlistURI)
            },
            spotifyClientID: canUseSpotify ? spotifyConfig.clientID : nil))
    }

    // MARK: - Spotify 로그인

    func refreshLoginState() async {
        guard let client else { return }
        isLoggedIn = await client.isLoggedIn
        pushSettingsToWatch()
        if isLoggedIn { sendCurrentTokenToWatch() }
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
            pushSettingsToWatch()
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
        pushSettingsToWatch()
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
        saveMappings()
    }

    /// 모든 단계의 플레이리스트 연결을 해제한다. Spotify의 플레이리스트 자체는 건드리지 않는다.
    func clearMappings() {
        mappings = Array(repeating: nil, count: Self.bandCount)
        saveMappings()
    }

    private func saveMappings() {
        if let data = try? JSONEncoder().encode(mappings) {
            defaults.set(data, forKey: Keys.mappings)
        }
        pushSettingsToWatch()
    }

    // MARK: - 러닝 준비 (시뮬레이션·워치 공통)

    /// 기록을 비우고 Spotify 재생을 준비한다. 선곡에 쓸 밴드를 돌려준다.
    private func prepareRun(source: RunSource, startDate: Date = Date()) async -> [BpmBand] {
        liveRecord = RunRecord(startDate: startDate)
        elapsedSec = 0
        targetBand = nil
        nowPlayingBand = nil
        nowPlayingTitle = nil
        playbackProgress = nil
        statusMessage = nil
        pendingBand = nil
        lastTrackURI = nil
        hasBegunPlayback = false
        isWatchPaused = false
        runSource = source
        isRunning = true

        let useSpotify = canUseSpotify
        let all = bands
        // Spotify를 쓸 때는 플레이리스트가 연결된 밴드만 고르게 한다
        let usable = useSpotify ? all.filter { $0.playlistURI != nil } : all
        // 워치 러닝: Spotify는 워치가 직접 제어한다. 아이폰은 화면·기록만
        if source == .simulation, useSpotify, let playback {
            coordinator = PlaybackCoordinator(controller: playback)
            statusMessage = "플레이리스트 곡 목록을 불러오는 중…"
            do {
                try await playback.preload(playlistURIs: usable.compactMap(\.playlistURI))
                statusMessage = nil
            } catch {
                statusMessage = "곡 목록을 불러오지 못했어요. 그대로 진행합니다."
            }
        } else {
            coordinator = nil
        }
        return usable
    }

    // MARK: - 시뮬레이션

    func start() async {
        guard !isRunning else { return }
        let usable = await prepareRun(source: .simulation)
        engine = SelectionEngine(config: ZoneConfig(hrMax: hrMax, baselineCadence: baselineCadence),
                                 params: SelectionParams(), bands: usable, mode: .free)

        let provider = SimulatedProvider(source: .manual(initialBpm: heartRate), speed: simulationSpeed)
        // 공급자는 백그라운드에서 부른다 → 메인 액터로 옮겨 처리
        let handle: @MainActor (HeartRateSample) -> Void = { [weak self] sample in self?.ingest(sample) }
        provider.onSample = { sample in
            Task { @MainActor in handle(sample) }
        }
        self.provider = provider
        try? await provider.start()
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
        isWatchPaused = false
        runSource = nil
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
        guard !isWatchRun else { return }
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

    // MARK: - 워치 러닝

    /// 워치가 보낸 이벤트. 러닝 중 선곡 판단은 워치가 하고, 아이폰은 Spotify만 제어한다.
    private func handleWatch(_ event: WatchToPhone) {
        switch event {
        case let .runStarted(startDate):
            Task {
                if isRunning { await stop() }
                _ = await prepareRun(source: .watch, startDate: startDate)
            }
        case let .decision(bandID, bpm, elapsed, didSwitch):
            guard isWatchRun, let band = bands.first(where: { $0.id == bandID }) else { return }
            heartRate = bpm
            applyDecision(band: band, heartRate: bpm, elapsed: elapsed, didSwitch: didSwitch)
        case let .nowPlaying(now):
            guard isWatchRun else { return }
            nowPlayingTitle = now.title
            nowPlayingBand = bands.first { $0.rangeText == now.bandRange } ?? nowPlayingBand
            statusMessage = now.notice
        case .runPaused:
            isWatchPaused = true
        case .runResumed:
            isWatchPaused = false
        case .runEnded:
            guard isWatchRun else { return }
            // 아이폰이 받은 건 화면용으로 띄엄띄엄한 기록이다. 전체 기록은 .runRecord로 따로 온다
            liveRecord = nil
            Task { await stop() }
        case let .runRecord(record):
            saveRun(record)
        }
    }

    /// 워치가 보낸 러닝 전체 기록을 목록에 더한다.
    private func saveRun(_ record: RunRecord) {
        do {
            guard try runStore.save(record) else { return }
            savedRuns.append(record)
            savedRuns.sort { $0.startDate > $1.startDate }
        } catch {
            statusMessage = "러닝 기록을 저장하지 못했어요."
        }
    }

    // MARK: - 내부

    private func ingest(_ sample: HeartRateSample) {
        guard isRunning, runSource == .simulation, let engine else { return }
        let decision = engine.ingest(sample)
        applyDecision(band: decision.targetBand, heartRate: sample.bpm,
                      elapsed: decision.elapsedSec, didSwitch: decision.didSwitch)
    }

    /// 선곡 결과 하나를 화면·기록·Spotify에 반영한다 (시뮬레이션·워치 공통).
    private func applyDecision(band: BpmBand, heartRate bpm: Double, elapsed: TimeInterval, didSwitch: Bool) {
        elapsedSec = elapsed
        liveRecord?.append(elapsedSec: elapsed, heartRate: bpm, band: band, didSwitch: didSwitch)

        let isFirst = targetBand == nil
        let targetChanged = didSwitch || isFirst
        if targetChanged { targetBand = band }

        guard let coordinator else {
            // Spotify 없이 화면만: 첫 결정·자동 재생·워치 러닝에서는 바로 반영
            // 워치 러닝이면 지금 노래는 워치가 .nowPlaying으로 알려준다
            if targetChanged && !isWatchRun && (isFirst || isAutoPlaying) { nowPlayingBand = band }
            return
        }
        if hasBegunPlayback {
            if targetChanged { Task { await coordinator.setTarget(band) } }
            return
        }
        // 아직 재생 전(Spotify가 꺼져 있었다): 심박수마다 그 순간의 목표 구간으로 다시 시도한다.
        // 빨리 감기여도 최소 4초 간격·429 대기·로그인 만료 시 중단은 코디네이터가 지킨다
        Task {
            let attempt = await coordinator.startPlayback(with: band)
            guard self.coordinator === coordinator else { return }
            switch attempt {
            case .started:
                hasBegunPlayback = true
                if let targetBand { await coordinator.setTarget(targetBand) }
                nowPlayingBand = band
                statusMessage = nil
                if pollTask == nil { startPolling() }
            case .willRetry, .gaveUp:
                let status = await coordinator.status
                statusMessage = message(for: status)
                if case .authorizationRequired = status { isLoggedIn = false }
            case .alreadyStarted, .skipped:
                break
            }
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
        statusMessage = result.enqueueFailed ? "다음 곡 예약에 실패해 다시 시도하는 중이에요." : message(for: result.status)
        if case .authorizationRequired = result.status { isLoggedIn = false }
        if let state = result.state {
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
        // 이번 틱에 예약한 곡은 지금 곡 다음에 나온다 → 곡 바뀜 처리 뒤에 기록한다
        if let id = result.enqueuedBandID {
            pendingBand = bands.first { $0.id == id }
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
