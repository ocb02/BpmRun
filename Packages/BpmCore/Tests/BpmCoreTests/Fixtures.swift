import Foundation
@testable import BpmCore

/// 저장소 루트 `fixtures/` — `prototype/export_fixtures.py`가 만든다.
enum Fixtures {
    static let root: URL = {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { url.deleteLastPathComponent() }  // Fixtures.swift → BpmCoreTests → Tests → BpmCore → Packages → 루트
        return url.appendingPathComponent("fixtures")
    }()

    static let expectedNames = [
        "standard_run__free",
        "standard_run__zone2_hold",
        "boundary_oscillation__free",
        "sudden_change__free",
        "sudden_change__zone2_hold",
        "interval__interval",
        "staircase__free",
    ]

    static func scenarioCSV(_ name: String) throws -> [HeartRateScenario.Point] {
        let text = try String(contentsOf: root.appendingPathComponent("scenarios/\(name).csv"), encoding: .utf8)
        return text.split(whereSeparator: \.isNewline).dropFirst().map { line in
            let cols = line.split(separator: ",")
            return HeartRateScenario.Point(t: Double(cols[0])!, bpm: Double(cols[1])!)
        }
    }

    static func expected(_ name: String) throws -> Expected {
        let data = try Data(contentsOf: root.appendingPathComponent("expected/\(name).json"))
        return try JSONDecoder().decode(Expected.self, from: data)
    }

    struct Expected: Decodable {
        struct Config: Decodable { let hr_max: Double; let baseline_cadence: Double }
        struct Params: Decodable {
            let smoothing_window_sec: Double
            let min_hold_sec: Double
            let boundary_margin_bpm: Double
            let sustain_sec: Double
            let cadence_multipliers: [String: Double]
        }
        struct Mode: Decodable { let type: String; let work_sec: Int?; let rest_sec: Int? }
        struct Band: Decodable { let id: String; let low_bpm: Int; let high_bpm: Int }
        struct Decision: Decodable {
            let t: Double
            let zone: Int
            let raw_zone: Int
            let smoothed_hr: Double
            let band: String
            let did_switch: Bool
        }

        let scenario: String
        let config: Config
        let params: Params
        let mode: Mode
        let bands: [Band]
        let decisions: [Decision]

        var zoneConfig: ZoneConfig { ZoneConfig(hrMax: config.hr_max, baselineCadence: config.baseline_cadence) }

        var selectionParams: SelectionParams {
            var multipliers: [Zone: Double] = [:]
            for (key, value) in params.cadence_multipliers {
                multipliers[Zone(rawValue: Int(key)!)!] = value
            }
            return SelectionParams(
                smoothingWindowSec: Int(params.smoothing_window_sec),
                minHoldSec: Int(params.min_hold_sec),
                boundaryMarginBpm: params.boundary_margin_bpm,
                sustainSec: Int(params.sustain_sec),
                cadenceMultipliers: multipliers
            )
        }

        var runMode: RunMode {
            switch mode.type {
            case "free": .free
            case "zone2_hold": .zone2Hold
            case "interval": .interval(workSec: mode.work_sec!, restSec: mode.rest_sec!)
            default: fatalError("알 수 없는 모드 \(mode.type)")
            }
        }

        var bpmBands: [BpmBand] { bands.map { BpmBand(id: $0.id, lowBpm: $0.low_bpm, highBpm: $0.high_bpm) } }
    }
}

/// 테스트 공용: 시나리오를 엔진에 통과시킨다. 기준 시각은 0이라 timestamp 차이가 정확히 t가 된다.
func runEngine(
    _ points: [HeartRateScenario.Point],
    mode: RunMode,
    params: SelectionParams = SelectionParams(),
    config: ZoneConfig = HeartRateScenario.referenceConfig,
    bands: [BpmBand]? = nil
) -> [SelectionDecision] {
    let engine = SelectionEngine(
        config: config, params: params,
        bands: bands ?? BpmBand.defaultBands(baselineCadence: config.baselineCadence, params: params),
        mode: mode
    )
    let origin = Date(timeIntervalSinceReferenceDate: 0)
    return points.map { engine.ingest(HeartRateSample(bpm: $0.bpm, timestamp: origin.addingTimeInterval($0.t))) }
}

/// 첫 결정(재생 시작)을 뺀 플레이리스트 전환.
func switches(_ decisions: [SelectionDecision]) -> [SelectionDecision] {
    decisions.dropFirst().filter(\.didSwitch)
}
