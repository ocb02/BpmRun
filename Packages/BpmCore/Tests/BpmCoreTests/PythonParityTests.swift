import Foundation
import Testing
@testable import BpmCore

/// 1주차 합격선: "선곡 로직이 Python·Swift 양쪽에서 같은 결과를 낸다".
@Suite("Python 프로토타입과 대조")
struct PythonParityTests {
    @Test("엔진 결정이 샘플 단위로 일치", arguments: Fixtures.expectedNames)
    func engineMatchesPython(name: String) throws {
        let expected = try Fixtures.expected(name)
        let points = try Fixtures.scenarioCSV(expected.scenario)
        let decisions = runEngine(points, mode: expected.runMode, params: expected.selectionParams,
                                  config: expected.zoneConfig, bands: expected.bpmBands)

        #expect(decisions.count == expected.decisions.count)
        for (got, want) in zip(decisions, expected.decisions) {
            #expect(got.elapsedSec == want.t, "t=\(want.t)")
            #expect(got.zone.rawValue == want.zone, "t=\(want.t)")
            #expect(got.rawZone.rawValue == want.raw_zone, "t=\(want.t)")
            #expect(got.targetBand.id == want.band, "t=\(want.t)")
            #expect(got.didSwitch == want.did_switch, "t=\(want.t)")
            #expect(abs(got.smoothedHr - want.smoothed_hr) <= 1e-9, "t=\(want.t)")
        }
    }

    @Test("기본 밴드 생성이 일치", arguments: Fixtures.expectedNames)
    func defaultBandsMatchPython(name: String) throws {
        let expected = try Fixtures.expected(name)
        let bands = BpmBand.defaultBands(baselineCadence: expected.config.baseline_cadence,
                                         params: expected.selectionParams)
        #expect(bands == expected.bpmBands)
    }

    @Test("Swift 시나리오 생성기가 Python CSV와 같은 값을 낸다", arguments: HeartRateScenario.all)
    func scenarioGeneratorMatchesPython(scenario: HeartRateScenario) throws {
        let csv = try Fixtures.scenarioCSV(scenario.id)
        #expect(scenario.points == csv)
    }
}

extension HeartRateScenario: CustomTestStringConvertible {
    public var testDescription: String { id }
}
