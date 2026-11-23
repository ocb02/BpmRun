import Foundation

public enum RunMode: Sendable, Equatable {
    /// 현재 존에 맞는 BPM을 그대로 매칭한다.
    case free
    /// Zone 2를 목표로 고정하고, 벗어나면 되돌리는 방향으로 BPM을 조정한다 (반대 방향 유도).
    case zone2Hold
    /// 시간표대로 고강도(Z4)·회복(Z2) 밴드를 번갈아 튼다. 심박수 지연을 기다리지 않는다.
    case interval(workSec: Int, restSec: Int)

    static let intervalWorkZone = Zone.z4
    static let intervalRestZone = Zone.z2
}

public struct SelectionDecision: Sendable, Equatable {
    /// 히스테리시스를 통과해 확정된 존.
    public let zone: Zone
    /// 스무딩 값의 여유값 없는 존 (표시·디버그용).
    public let rawZone: Zone
    public let smoothedHr: Double
    public let targetBand: BpmBand
    /// 밴드(=플레이리스트)가 바뀌었는가. 세션 첫 결정도 true.
    public let didSwitch: Bool
    /// 전환 이력 로그용.
    public let reason: String
    /// 세션 시작(첫 샘플) 이후 경과 초.
    public let elapsedSec: TimeInterval
}

/// 심박수 → [스무딩] → [존 판정] → [히스테리시스] → [모드별 변환] → 목표 밴드
///
/// 순수 로직만 담는다. 네트워크·HealthKit 호출 금지, 시계도 읽지 않는다 — 시간은 샘플의 timestamp만 쓴다.
/// `prototype/bpm_proto/engine.py`와 같은 입력에 같은 출력을 내야 한다 (`fixtures/`로 검증).
public final class SelectionEngine {
    public let config: ZoneConfig
    public let params: SelectionParams
    public let bands: [BpmBand]
    public let mode: RunMode

    private var window: [(t: TimeInterval, bpm: Double)] = []
    private var startTimestamp: Date?
    private var zone: Zone?
    private var lastZoneChangeT: TimeInterval = 0
    private var deviationDirection = 0
    private var deviationSince: TimeInterval = 0
    private var bandIndex: Int?

    /// - Precondition: `bands`가 비어 있지 않아야 한다. 매핑 화면에서 최소 1개를 보장할 것.
    public init(config: ZoneConfig, params: SelectionParams, bands: [BpmBand], mode: RunMode) {
        precondition(!bands.isEmpty, "밴드가 하나 이상 필요하다")
        self.config = config
        self.params = params
        self.bands = bands.sorted { $0.lowBpm < $1.lowBpm }
        self.mode = mode
    }

    /// 심박수 샘플 하나를 받아 현재 결정을 반환한다.
    public func ingest(_ sample: HeartRateSample) -> SelectionDecision {
        let t: TimeInterval
        if let startTimestamp {
            t = sample.timestamp.timeIntervalSince(startTimestamp)
        } else {
            startTimestamp = sample.timestamp
            t = 0
        }

        let hr = smooth(t: t, bpm: sample.bpm)
        let rawZone = config.zone(for: hr)

        guard let current = zone else {
            zone = rawZone
            lastZoneChangeT = t
            let (index, why) = bandIndex(for: rawZone, at: t)
            bandIndex = index
            return SelectionDecision(zone: rawZone, rawZone: rawZone, smoothedHr: hr, targetBand: bands[index],
                                     didSwitch: true, reason: "시작: \(why)", elapsedSec: t)
        }

        var committed = current
        var zoneNote: String?
        let qualified = qualifiedZone(hr: hr, current: current)
        let direction = qualified.rawValue > current.rawValue ? 1 : (qualified.rawValue < current.rawValue ? -1 : 0)
        if direction == 0 {
            deviationDirection = 0
        } else {
            if direction != deviationDirection {
                deviationDirection = direction
                deviationSince = t
            }
            let sustained = t - deviationSince >= Double(params.sustainSec)
            let held = t - lastZoneChangeT >= Double(params.minHoldSec)
            if sustained && held {
                zoneNote = String(format: "Z%d→Z%d (스무딩 %.1fbpm, %.0f초 지속)",
                                  current.rawValue, qualified.rawValue, hr, t - deviationSince)
                committed = qualified
                zone = qualified
                lastZoneChangeT = t
                deviationDirection = 0
            }
        }

        let (index, why) = bandIndex(for: committed, at: t)
        let didSwitch = index != bandIndex
        bandIndex = index
        let reason = zoneNote.map { "\($0): \(why)" } ?? why
        return SelectionDecision(zone: committed, rawZone: rawZone, smoothedHr: hr, targetBand: bands[index],
                                 didSwitch: didSwitch, reason: reason, elapsedSec: t)
    }

    // MARK: - 단계별 계산

    private func smooth(t: TimeInterval, bpm: Double) -> Double {
        window.append((t, bpm))
        let cutoff = t - Double(params.smoothingWindowSec)
        while let first = window.first, first.t <= cutoff {
            window.removeFirst()
        }
        var total = 0.0
        for s in window { total += s.bpm }
        return total / Double(window.count)
    }

    /// 경계 여유값을 넘었을 때만 인정하는 존. 여러 존을 한 번에 건너뛸 수 있다.
    private func qualifiedZone(hr: Double, current: Zone) -> Zone {
        let margin = params.boundaryMarginBpm
        let raw = config.zone(for: hr)
        var z = raw.rawValue
        if raw > current {
            while z > current.rawValue && hr < config.lowerBound(of: Zone(rawValue: z)!) + margin {
                z -= 1
            }
        } else if raw < current {
            while z < current.rawValue && hr > config.lowerBound(of: Zone(rawValue: z + 1)!) - margin {
                z += 1
            }
        }
        return Zone(rawValue: z)!
    }

    private func targetBpm(_ zone: Zone) -> Double {
        config.baselineCadence * params.cadenceMultiplier(for: zone)
    }

    private func bandIndex(for zone: Zone, at t: TimeInterval) -> (Int, String) {
        switch mode {
        case .free:
            return (bands.nearestIndex(to: targetBpm(zone)), "Z\(zone.rawValue)에 맞춤")

        case .zone2Hold:
            let base = bands.nearestIndex(to: targetBpm(.z2))
            if zone > .z2 {
                return (max(base - 1, 0), "Z\(zone.rawValue) 과열 → 템포 낮춰 페이스 늦추기")
            }
            if zone < .z2 {
                return (min(base + 1, bands.count - 1), "Z\(zone.rawValue) 저강도 → 템포 올려 페이스 높이기")
            }
            return (base, "Z2 유지 중")

        case let .interval(workSec, restSec):
            let cycle = Double(workSec + restSec)
            let inWork = t.truncatingRemainder(dividingBy: cycle) < Double(workSec)
            let target = inWork ? RunMode.intervalWorkZone : RunMode.intervalRestZone
            return (bands.nearestIndex(to: targetBpm(target)), inWork ? "인터벌 고강도" : "인터벌 회복")
        }
    }
}
