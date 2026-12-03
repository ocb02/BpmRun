import Foundation
import Testing
@testable import BpmCore

@Suite("존·밴드 기초")
struct ZoneAndBandTests {
    @Test func zoneBoundaries() {
        let config = ZoneConfig(hrMax: 200, baselineCadence: 164)
        #expect(config.zone(for: 119.9) == .z1)
        #expect(config.zone(for: 120) == .z2)
        #expect(config.zone(for: 140) == .z3)
        #expect(config.zone(for: 160) == .z4)
        #expect(config.zone(for: 180) == .z5)
    }

    @Test func hrMaxPriority() {
        #expect(ZoneConfig.tanakaHrMax(age: 30) == 187)
        #expect(ZoneConfig.resolveHrMax(observed: 192, manual: 185, age: 30) == 192)
        #expect(ZoneConfig.resolveHrMax(observed: nil, manual: 185, age: 30) == 185)
        #expect(ZoneConfig.resolveHrMax(observed: nil, manual: nil, age: 30) == 187)
        #expect(ZoneConfig.resolveHrMax(observed: nil, manual: nil, age: nil) == nil)
    }

    @Test func roundHalfUpIsNotBankers() {
        #expect(roundHalfUp(2.5) == 3)
        #expect(roundHalfUp(170.56) == 171)
    }

    @Test("빈틈없는 밴드: 기준 165 → 플레이리스트 구간표와 같다")
    func contiguousBands() {
        let bands = BpmBand.contiguousBands(baselineCadence: 165)
        #expect(bands.map(\.rangeText) == ["142–150", "151–160", "161–169", "170–177", "178–185"])
        for (a, b) in zip(bands, bands.dropFirst()) {
            #expect(b.lowBpm == a.highBpm + 1)
        }
    }

    @Test func bandsRelativeToBaseline() {
        let bands = BpmBand.defaultBands(baselineCadence: 164)
        #expect(bands.map { [$0.lowBpm, $0.highBpm] } == [[142, 146], [152, 156], [162, 166], [170, 174], [178, 182]])
        // 평소 케이던스는 3단계('기본 페이스') 중심 (2026-12-03 재조정)
        #expect(bands.nearestIndex(to: 164) == 2)
        #expect(bands.nearestIndex(to: 200) == 4)
    }
}

@Suite("히스테리시스")
struct HysteresisTests {
    let config = HeartRateScenario.referenceConfig

    /// 일정한 심박수를 start...end (5초 간격)로 넣는다.
    func steady(_ hr: Double, _ start: Double, _ end: Double) -> [HeartRateScenario.Point] {
        stride(from: start, through: end, by: 5).map { .init(t: $0, bpm: hr) }
    }

    @Test("경계 여유값보다 작게 넘으면 전환하지 않는다")
    func marginBlocksSmallCrossing() {
        // Z3 하한 133, 여유값 3 → 135는 아직 Z2
        let ds = runEngine(steady(125, 0, 300) + steady(135, 305, 900), mode: .free)
        #expect(ds.allSatisfy { $0.zone == .z2 })
    }

    @Test("최소 유지 시간은 기본으로 꺼져 있다 — 시작 직후에도 바로 전환 (2026-12-03 3분 룰 삭제)")
    func minHoldIsOffByDefault() throws {
        #expect(SelectionParams().minHoldSec == 0)
        let ds = runEngine(steady(145, 0, 30) + steady(160, 35, 300), mode: .free)
        let first = try #require(switches(ds).first)
        #expect(first.zone == .z4)
        #expect(first.elapsedSec < 180)
    }

    @Test("최소 유지 시간을 주면 그 안에는 되돌아가지 않는다 (되돌릴 때를 위해 남겨 둔 장치)")
    func minHoldBlocksEarlySwitchWhenSet() {
        let ds = runEngine(steady(145, 0, 400) + steady(160, 405, 900) + steady(145, 905, 1300), mode: .free,
                           params: SelectionParams(minHoldSec: 180))
        let sw = switches(ds)
        #expect(ds[0].zone == .z3)
        #expect(sw.count == 2)
        #expect(sw[0].zone == .z4)
        #expect(sw[1].elapsedSec - sw[0].elapsedSec >= 180)
    }

    @Test("20초 이하 센서 튐은 크기와 상관없이 전환하지 않는다", arguments: [20.0, 30.0, 45.0])
    func sensorGlitchDoesNotSwitch(amplitude: Double) {
        let ds = runEngine(steady(125, 0, 600) + steady(125 + amplitude, 605, 620) + steady(125, 625, 900), mode: .free)
        #expect(switches(ds).isEmpty)
    }
}

/// 선곡로직_설계 8절 / 구현명세 7절의 통과 기준.
@Suite("시나리오 통과 기준")
struct ScenarioCriteriaTests {
    @Test("30분 표준 러닝 → 전환 5~10회")
    func standardRun() {
        let n = switches(runEngine(HeartRateScenario.standardRun().points, mode: .free)).count
        #expect((5...10).contains(n), "전환 \(n)회")
    }

    @Test("경계 진동 → 전환 2회 이하")
    func boundaryOscillation() {
        let n = switches(runEngine(HeartRateScenario.boundaryOscillation().points, mode: .free)).count
        #expect(n <= 2, "전환 \(n)회")
    }

    @Test("급변 → 2분 안에 반응")
    func suddenChange() throws {
        let ds = runEngine(HeartRateScenario.suddenChange().points, mode: .free)
        let first = try #require(switches(ds).first { $0.elapsedSec >= HeartRateScenario.suddenOnsetSec })
        let reaction = first.elapsedSec - HeartRateScenario.suddenOnsetSec
        #expect(reaction <= 120, "반응 \(reaction)초")
        #expect(first.targetBand.lowBpm > ds[0].targetBand.lowBpm)
    }

    @Test("Zone 2 유지 → 심박이 오르면 목표 BPM이 낮아지고, 내려오면 복귀")
    func zone2HoldLowersBpm() throws {
        let ds = runEngine(HeartRateScenario.suddenChange().points, mode: .zone2Hold)
        let z2Low = ds[0].targetBand.lowBpm
        let hill = ds.filter {
            $0.elapsedSec >= HeartRateScenario.suddenOnsetSec && $0.elapsedSec < HeartRateScenario.suddenEndSec
        }
        #expect(ds[0].zone == .z2)
        #expect(hill.contains { $0.targetBand.lowBpm < z2Low })
        #expect(hill.allSatisfy { $0.targetBand.lowBpm <= z2Low })
        #expect(ds.last?.targetBand.lowBpm == z2Low)
    }

    @Test("계단식 상승 → 한 칸씩 끝까지, 경계를 넘은 뒤 90초 안에 전환 (2026-12-03 추가)")
    func staircaseFollowsEachStep() throws {
        let ds = runEngine(try Fixtures.scenarioCSV("staircase"), mode: .free)
        let sw = switches(ds)
        #expect(ds[0].zone == .z2)
        #expect(sw.map(\.zone) == [.z3, .z4, .z5])
        for d in sw {
            // 스무딩 심박이 그 존 경계를 처음 넘은 시각부터
            let crossed = try #require(ds.first { $0.rawZone >= d.zone }).elapsedSec
            #expect(d.elapsedSec - crossed <= 90, "\(d.zone) 반응 \(d.elapsedSec - crossed)초")
        }
    }

    @Test("인터벌 → 구간 경계에서 심박수를 기다리지 않고 바로 전환")
    func intervalSwitchesOnSchedule() {
        let mode = RunMode.interval(workSec: HeartRateScenario.intervalWorkSec,
                                    restSec: HeartRateScenario.intervalRestSec)
        let ds = runEngine(HeartRateScenario.interval().points, mode: mode)
        let cycle = Double(HeartRateScenario.intervalWorkSec + HeartRateScenario.intervalRestSec)
        var boundaries: [Double] = []
        for c in 0..<HeartRateScenario.intervalCycles {
            if c > 0 { boundaries.append(Double(c) * cycle) }
            boundaries.append(Double(c) * cycle + Double(HeartRateScenario.intervalWorkSec))
        }
        #expect(switches(ds).map(\.elapsedSec) == boundaries)
    }
}
