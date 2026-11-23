import Foundation

/// 가짜 심박수 시나리오. `prototype/bpm_proto/scenarios.py`의 이식본으로, 같은 시드면 같은 값을 낸다.
///
/// 심박수 모델: 목표 심박수를 1차 지연(시정수 30초)으로 따라가고, 측정 잡음 ±2bpm을 더해 정수로 반올림.
/// 간격 5초 = 애플워치 운동 세션의 실제 수신 간격.
public struct HeartRateScenario: Sendable, Identifiable {
    public struct Point: Sendable, Equatable {
        /// 시나리오 시작 기준 초.
        public let t: TimeInterval
        public let bpm: Double
    }

    public let id: String
    public let title: String
    public let points: [Point]

    public var durationSec: TimeInterval { points.last?.t ?? 0 }

    public static let sampleIntervalSec: TimeInterval = 5
    static let lagTauSec = 30.0
    static let noiseBpm = 2.0

    /// 시나리오가 가정한 사용자 (실측 전 임시값). Z2 114~ / Z3 133~ / Z4 152~ / Z5 171~
    public static let referenceConfig = ZoneConfig(hrMax: 190, baselineCadence: 164)

    public static let suddenOnsetSec: TimeInterval = 300
    public static let suddenEndSec: TimeInterval = 540
    public static let intervalWorkSec = 180
    public static let intervalRestSec = 120
    public static let intervalCycles = 5

    public static var all: [HeartRateScenario] {
        [standardRun(), boundaryOscillation(), suddenChange(), interval()]
    }

    /// 워밍업 5분 → 본주 20분(템포·역치 오가기) → 쿨다운 5분.
    public static func standardRun(seed: UInt64 = 1) -> HeartRateScenario {
        let segments: [(TimeInterval, Double)] = [
            (0, 125), (300, 142), (600, 160), (840, 145), (1080, 162), (1260, 143), (1500, 122), (1680, 105),
        ]
        return HeartRateScenario(id: "standard_run", title: "30분 표준 러닝",
                                 points: simulate(piecewise(segments), duration: 1800, startHr: 95, seed: seed))
    }

    /// Z2/Z3 경계(133) 주변을 20분간 오르내림 (진폭 ±5, 주기 150초).
    public static func boundaryOscillation(seed: UInt64 = 2) -> HeartRateScenario {
        let target: (TimeInterval) -> Double = { t in 133.0 + 5.0 * sin(2 * Double.pi * t / 150.0) }
        return HeartRateScenario(id: "boundary_oscillation", title: "Z2/Z3 경계 진동 20분",
                                 points: simulate(target, duration: 1200, startHr: 133, seed: seed))
    }

    /// Z2 평지 5분 → 오르막 4분(Z4) → 평지 6분.
    public static func suddenChange(seed: UInt64 = 3) -> HeartRateScenario {
        let segments: [(TimeInterval, Double)] = [(0, 125), (suddenOnsetSec, 165), (suddenEndSec, 125)]
        return HeartRateScenario(id: "sudden_change", title: "오르막 급변",
                                 points: simulate(piecewise(segments), duration: 900, startHr: 125, seed: seed))
    }

    /// 고강도 3분 / 회복 2분 × 5회. 세션 시작과 동시에 첫 고강도.
    public static func interval(seed: UInt64 = 4) -> HeartRateScenario {
        let cycle = Double(intervalWorkSec + intervalRestSec)
        let work = Double(intervalWorkSec)
        let target: (TimeInterval) -> Double = { t in t.truncatingRemainder(dividingBy: cycle) < work ? 165.0 : 125.0 }
        return HeartRateScenario(id: "interval", title: "인터벌 3분/2분 ×5",
                                 points: simulate(target, duration: cycle * Double(intervalCycles) - 5,
                                                  startHr: 120, seed: seed))
    }

    /// 시작 시각을 정해 실제 샘플로 바꾼다.
    public func samples(startingAt start: Date) -> [HeartRateSample] {
        points.map { HeartRateSample(bpm: $0.bpm, timestamp: start.addingTimeInterval($0.t)) }
    }

    // MARK: - 생성

    private static func piecewise(_ segments: [(TimeInterval, Double)]) -> (TimeInterval) -> Double {
        { t in
            var value = segments[0].1
            for (start, hr) in segments where t >= start {
                value = hr
            }
            return value
        }
    }

    private static func simulate(
        _ targetAt: (TimeInterval) -> Double, duration: TimeInterval, startHr: Double, seed: UInt64
    ) -> [Point] {
        var rng = Lcg(seed: seed)
        let alpha = 1.0 - exp(-sampleIntervalSec / lagTauSec)
        var hr = startHr
        let n = Int(duration / sampleIntervalSec)
        var points: [Point] = []
        points.reserveCapacity(n + 1)
        for i in 0...n {
            let t = Double(i) * sampleIntervalSec
            if i > 0 {
                hr += (targetAt(t) - hr) * alpha
            }
            let noise = (rng.nextUnit() * 2.0 - 1.0) * noiseBpm
            points.append(Point(t: t, bpm: Double(roundHalfUp(hr + noise))))
        }
        return points
    }
}

/// state = (state * 1103515245 + 12345) mod 2^31 — Python 프로토타입과 같은 수열.
struct Lcg {
    private var state: UInt64

    init(seed: UInt64) { state = seed % (1 << 31) }

    mutating func nextUnit() -> Double {
        state = (state &* 1_103_515_245 &+ 12345) % (1 << 31)
        return Double(state) / Double(1 << 31)
    }
}
