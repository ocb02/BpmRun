import Foundation

/// 러닝 한 번의 기록: 심박수 시계열 + 노래 구간이 바뀐 지점.
///
/// 워치가 러닝 중 모든 선곡 결과(5초 간격)를 모아 두었다가 종료 시 아이폰에 통째로 보낸다.
/// 러닝 중 아이폰에 가는 메시지는 화면용이라 띄엄띄엄하고, 아이폰 앱이 꺼져 있으면 버려지기 때문이다.
public struct RunRecord: Codable, Sendable, Equatable, Identifiable {
    public struct HeartSample: Codable, Sendable, Equatable {
        public let elapsedSec: Double
        public let heartRate: Double
    }

    /// 노래가 바뀐 지점: 선곡 엔진이 목표 구간을 바꿨거나, 사용자가 워치에서 '다음 곡'을 눌렀다.
    public struct Switch: Codable, Sendable, Equatable {
        public let elapsedSec: Double
        public let heartRate: Double
        public let bandID: String
        /// 바뀐 노래 구간의 BPM 범위 ("169–174").
        public let bandRange: String
        /// 사용자가 '다음 곡' 버튼으로 넘겼다. 예전 기록에는 키가 없다 → nil = 자동 전환.
        public var manual: Bool? = nil

        public var isManual: Bool { manual ?? false }
    }

    public let startDate: Date
    public private(set) var samples: [HeartSample] = []
    public private(set) var switches: [Switch] = []
    /// 운동 시간(일시정지 제외). 워치 러닝이 끝날 때 채운다. 시뮬레이션·예전 기록은 nil.
    public private(set) var activeDurationSec: Double?
    /// 달린 거리(미터). 워치 운동 세션이 모은 값. 시뮬레이션·예전 기록은 nil → 화면에 "—".
    public private(set) var distanceMeters: Double?

    public init(startDate: Date) {
        self.startDate = startDate
    }

    public var id: Date { startDate }

    /// 첫 심박수부터 마지막 심박수까지 흐른 시간 (일시정지 포함).
    public var durationSec: Double { samples.last?.elapsedSec ?? 0 }
    /// 화면에 보여줄 러닝 시간. 일시정지를 뺀 운동 시간이 있으면 그것을 쓴다.
    public var exerciseSec: Double { activeDurationSec ?? durationSec }
    public var isEmpty: Bool { samples.isEmpty }

    /// 거리·평균 페이스. 거리를 모르는 기록(시뮬레이션)은 nil.
    public var pace: RunPace? {
        distanceMeters.map { RunPace(meters: $0, seconds: exerciseSec) }
    }

    /// 선곡 결과 하나를 기록한다. 첫 결과는 시작 구간을 정한 것이라 전환으로 치지 않는다.
    public mutating func append(elapsedSec: Double, heartRate: Double, band: BpmBand, didSwitch: Bool) {
        let isFirst = samples.isEmpty
        samples.append(HeartSample(elapsedSec: elapsedSec, heartRate: heartRate))
        if didSwitch && !isFirst {
            switches.append(Switch(elapsedSec: elapsedSec, heartRate: heartRate,
                                   bandID: band.id, bandRange: band.rangeText))
        }
    }

    /// 사용자가 '다음 곡'을 눌러 넘긴 지점. 넘긴 뒤 나오는 곡은 지금 목표 구간(`band`)의 곡이다.
    /// 시간·심박수는 마지막 심박수 샘플 것을 쓴다 (5초 안쪽). 첫 심박수 전이면 남기지 않는다.
    public mutating func appendManualSkip(band: BpmBand) {
        guard let last = samples.last else { return }
        switches.append(Switch(elapsedSec: last.elapsedSec, heartRate: last.heartRate,
                               bandID: band.id, bandRange: band.rangeText, manual: true))
    }

    /// 선곡 엔진이 구간을 바꾼 횟수 (직접 넘긴 곡 제외).
    public var automaticSwitchCount: Int { switches.count { !$0.isManual } }
    /// 사용자가 '다음 곡'으로 넘긴 횟수.
    public var manualSkipCount: Int { switches.count { $0.isManual } }

    /// 러닝이 끝날 때 운동 세션의 운동 시간·거리를 남긴다 (워치).
    public mutating func finish(activeDurationSec: Double, distanceMeters: Double) {
        self.activeDurationSec = activeDurationSec
        self.distanceMeters = distanceMeters
    }
}

/// 워치 러닝 기록을 한 건씩 JSON 파일로 쌓아 둔다 (아이폰).
///
/// `Application Support/BpmRun/runs/run-<시작 시각 ms>.json`. 예전 버전이 남긴 `last-run.json`(마지막 1건)은
/// 처음 불러올 때 목록으로 옮긴다.
public struct RunRecordStore: Sendable {
    /// 이보다 짧은 러닝은 저장하지 않는다. 실수로 시작했다 끈 러닝이 목록을 어지럽히지 않게.
    public static let minimumDurationSec: Double = 60

    public let directoryURL: URL
    /// 예전 버전의 마지막 러닝 파일. 있으면 목록으로 옮기고 지운다.
    public let legacyFileURL: URL?

    public init(directoryURL: URL, legacyFileURL: URL? = nil) {
        self.directoryURL = directoryURL
        self.legacyFileURL = legacyFileURL
    }

    /// Application Support/BpmRun/runs/
    public static func standard() -> RunRecordStore {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("BpmRun")
        return RunRecordStore(directoryURL: base.appendingPathComponent("runs"),
                              legacyFileURL: base.appendingPathComponent("last-run.json"))
    }

    /// 저장된 러닝 전부, 최근에 시작한 것부터. 읽지 못하는 파일은 건너뛴다.
    public func loadAll() -> [RunRecord] {
        migrateLegacy()
        let files = (try? FileManager.default.contentsOfDirectory(at: directoryURL, includingPropertiesForKeys: nil)) ?? []
        return files
            .filter { $0.pathExtension == "json" }
            .compactMap { try? JSONDecoder().decode(RunRecord.self, from: Data(contentsOf: $0)) }
            .sorted { $0.startDate > $1.startDate }
    }

    /// 충분히 길고 아직 없는 러닝이면 저장한다. 같은 러닝이 두 번 도착해도 한 건만 남는다.
    @discardableResult
    public func save(_ record: RunRecord) throws -> Bool {
        guard record.durationSec >= Self.minimumDurationSec else { return false }
        let url = fileURL(for: record)
        guard !FileManager.default.fileExists(atPath: url.path) else { return false }
        try write(record, to: url)
        return true
    }

    private func fileURL(for record: RunRecord) -> URL {
        let ms = Int64((record.startDate.timeIntervalSince1970 * 1000).rounded())
        return directoryURL.appendingPathComponent("run-\(ms).json")
    }

    private func write(_ record: RunRecord, to url: URL) throws {
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        try JSONEncoder().encode(record).write(to: url, options: .atomic)
    }

    /// 예전 `last-run.json`을 목록의 한 건으로 옮긴다. 옮기지 못하면 원본을 그대로 둔다.
    private func migrateLegacy() {
        guard let legacyFileURL, let data = try? Data(contentsOf: legacyFileURL),
              let record = try? JSONDecoder().decode(RunRecord.self, from: data) else { return }
        let url = fileURL(for: record)
        if !FileManager.default.fileExists(atPath: url.path) {
            guard (try? write(record, to: url)) != nil else { return }
        }
        try? FileManager.default.removeItem(at: legacyFileURL)
    }
}
