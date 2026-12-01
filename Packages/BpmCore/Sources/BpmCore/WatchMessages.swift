import Foundation

// 워치 ↔ 아이폰 메시지. WatchConnectivity 딕셔너리에 JSON Data로 실어 보낸다.
// 원칙: 심박수 raw 값을 매번 보내지 않는다. 노래 구간이 바뀔 때 + 화면 표시용으로 15초마다.

/// 아이폰 → 워치: 러닝 시작 전에 필요한 설정. applicationContext로 보낸다 (최신 값만 유지).
public struct RunSettings: Codable, Sendable, Equatable {
    public struct Band: Codable, Sendable, Equatable {
        public let id: String
        public let lowBpm: Int
        public let highBpm: Int
        /// 연결된 Spotify 플레이리스트. 워치가 직접 재생 제어할 때 쓴다.
        public let playlistURI: String?

        public init(id: String, lowBpm: Int, highBpm: Int, playlistURI: String? = nil) {
            self.id = id
            self.lowBpm = lowBpm
            self.highBpm = highBpm
            self.playlistURI = playlistURI
        }
    }

    public let hrMax: Double
    public let baselineCadence: Double
    /// 선곡에 쓸 밴드. 아이폰이 정한다 (Spotify를 쓰면 플레이리스트가 연결된 밴드만).
    public let bands: [Band]
    /// 워치가 토큰을 갱신할 때 필요한 Spotify Client ID (비밀값 아님 — PKCE 공개 클라이언트). 없으면 화면만.
    public let spotifyClientID: String?

    public init(hrMax: Double, baselineCadence: Double, bands: [Band], spotifyClientID: String? = nil) {
        self.hrMax = hrMax
        self.baselineCadence = baselineCadence
        self.bands = bands
        self.spotifyClientID = spotifyClientID
    }

    /// 워치가 Spotify를 직접 제어할 수 있는가 (토큰 유무는 따로 확인).
    public var canControlSpotify: Bool {
        spotifyClientID != nil && bands.contains { $0.playlistURI != nil }
    }

    /// 아이폰에서 받은 설정이 없을 때 (실측 기본값 180 / 165).
    public static let fallback: RunSettings = {
        let bands = BpmBand.contiguousBands(baselineCadence: 165)
        return RunSettings(hrMax: 180, baselineCadence: 165,
                           bands: bands.map { Band(id: $0.id, lowBpm: $0.lowBpm, highBpm: $0.highBpm) })
    }()

    public var zoneConfig: ZoneConfig { ZoneConfig(hrMax: hrMax, baselineCadence: baselineCadence) }

    public var bpmBands: [BpmBand] {
        bands.map { BpmBand(id: $0.id, lowBpm: $0.lowBpm, highBpm: $0.highBpm, playlistURI: $0.playlistURI) }
    }
}

/// 워치 → 아이폰. 러닝 중 Spotify 제어는 워치가 직접 하고, 아이폰은 받은 내용을 화면·기록에만 쓴다.
public enum WatchToPhone: Codable, Sendable, Equatable {
    case runStarted(startDate: Date)
    /// 선곡 결과. `didSwitch`가 false면 화면 표시용 심박수 갱신이다.
    case decision(bandID: String, heartRate: Double, elapsedSec: Double, didSwitch: Bool)
    /// 워치가 Spotify에서 읽은 지금 노래.
    case nowPlaying(NowPlaying)
    case runPaused
    case runResumed
    case runEnded
    /// 끝난 러닝의 전체 기록. 종료 직후 한 번 보낸다 (아이폰이 꺼져 있으면 다음 실행 때 도착).
    case runRecord(RunRecord)
}

/// 지금 재생 중인 노래 (워치 → 아이폰).
public struct NowPlaying: Codable, Sendable, Equatable {
    public let title: String?
    public let bandRange: String?
    /// "Spotify 앱에서 노래를 재생해 주세요" 같은 안내. 없으면 nil.
    public let notice: String?

    public init(title: String?, bandRange: String?, notice: String?) {
        self.title = title
        self.bandRange = bandRange
        self.notice = notice
    }
}

/// WatchConnectivity 딕셔너리 ↔ 메시지. 딕셔너리에는 plist 타입만 들어가므로 JSON Data로 싼다.
public enum WatchMessageCodec {
    public static let settingsKey = "settings"
    public static let nowPlayingKey = "nowPlaying"
    public static let eventKey = "event"
    /// Spotify 토큰 (BpmSpotify의 SpotifyToken JSON). 값이 빈 Data면 로그아웃.
    public static let tokenKey = "spotifyToken"

    public static func pack<T: Encodable>(_ value: T, key: String) -> [String: Any] {
        guard let data = try? JSONEncoder().encode(value) else { return [:] }
        return [key: data]
    }

    public static func unpack<T: Decodable>(_ type: T.Type, from data: Data?) -> T? {
        guard let data else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }
}
