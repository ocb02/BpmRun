import Foundation

/// 곡 BPM 구간 하나 = 사용자가 만든 플레이리스트 하나.
public struct BpmBand: Sendable, Identifiable, Equatable, Codable {
    public let id: String
    public let lowBpm: Int
    public let highBpm: Int
    public var playlistURI: String?

    public init(id: String, lowBpm: Int, highBpm: Int, playlistURI: String? = nil) {
        self.id = id
        self.lowBpm = lowBpm
        self.highBpm = highBpm
        self.playlistURI = playlistURI
    }

    /// 구간 밖이면 가장 가까운 끝까지의 거리, 안이면 0.
    public func distance(to bpm: Double) -> Double {
        if bpm < Double(lowBpm) { return Double(lowBpm) - bpm }
        if bpm > Double(highBpm) { return bpm - Double(highBpm) }
        return 0
    }

    /// 존별 목표 케이던스를 중심으로 만든 기본 밴드 (낮은 BPM 순).
    /// 실제 앱에서는 사용자가 만든 플레이리스트에 맞춰 밴드를 정한다.
    public static func defaultBands(
        baselineCadence: Double,
        params: SelectionParams = SelectionParams(),
        halfWidth: Int = 2
    ) -> [BpmBand] {
        Zone.allCases
            .map { zone in
                let center = roundHalfUp(baselineCadence * params.cadenceMultiplier(for: zone))
                return BpmBand(id: "band\(zone.rawValue)", lowBpm: center - halfWidth, highBpm: center + halfWidth)
            }
            .sorted { $0.lowBpm < $1.lowBpm }
    }
}

extension BpmBand {
    /// 빈틈없이 이어진 밴드 (낮은 BPM 순). 플레이리스트를 만들 때 쓰는 구간이다.
    /// 경계는 이웃한 존별 목표 케이던스의 중간값. 양 끝은 목표 ± `edgeMargin`.
    /// 예: 기준 165 → 142–150 / 151–160 / 161–169 / 170–177 / 178–185
    public static func contiguousBands(
        baselineCadence: Double,
        params: SelectionParams = SelectionParams(),
        edgeMargin: Int = 3
    ) -> [BpmBand] {
        let centers = Zone.allCases.map { baselineCadence * params.cadenceMultiplier(for: $0) }.sorted()
        return centers.indices.map { i in
            let low = i == 0
                ? roundHalfUp(centers[i]) - edgeMargin
                : Int(((centers[i - 1] + centers[i]) / 2).rounded(.up))
            let high = i == centers.count - 1
                ? roundHalfUp(centers[i]) + edgeMargin
                : Int(((centers[i] + centers[i + 1]) / 2).rounded(.up)) - 1
            return BpmBand(id: "band\(i + 1)", lowBpm: low, highBpm: high)
        }
    }

    /// 화면 표시용 "142–150".
    public var rangeText: String { "\(lowBpm)–\(highBpm)" }

    /// 5단계 구간 이름, 낮은 BPM부터. 발표 자료와 같은 이름이다.
    public static let stepNames = ["워밍업", "가볍게", "기본 페이스", "빠르게", "전력 질주"]

    /// 단계 번호 1~5. 밴드 id("band1"…"band5", 낮은 BPM부터)에서 읽는다. 모르는 id면 nil.
    public static func step(forID id: String) -> Int? {
        guard id.hasPrefix("band"), let n = Int(id.dropFirst(4)), stepNames.indices.contains(n - 1) else { return nil }
        return n
    }

    /// 단계 이름 ("기본 페이스"). 모르는 id면 nil → 화면은 BPM 범위만 보여준다.
    /// 러닝 기록의 전환 지점처럼 id만 남은 곳에서도 쓴다.
    public static func name(forID id: String) -> String? {
        step(forID: id).map { stepNames[$0 - 1] }
    }

    public var step: Int? { Self.step(forID: id) }
    public var name: String? { Self.name(forID: id) }
    /// 이름이 있으면 이름, 없으면 "161–169 BPM".
    public var displayName: String { name ?? "\(rangeText) BPM" }
}

extension Array where Element == BpmBand {
    /// 목표 BPM을 포함하는 밴드, 없으면 가장 가까운 밴드의 인덱스. 동률이면 낮은 쪽.
    func nearestIndex(to targetBpm: Double) -> Int {
        var best = 0
        var bestDistance = self[0].distance(to: targetBpm)
        for i in indices.dropFirst() {
            let d = self[i].distance(to: targetBpm)
            if d < bestDistance {
                best = i
                bestDistance = d
            }
        }
        return best
    }
}
