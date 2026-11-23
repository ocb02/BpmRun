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
