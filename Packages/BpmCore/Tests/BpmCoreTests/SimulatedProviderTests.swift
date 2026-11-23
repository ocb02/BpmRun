import Foundation
import Testing
@testable import BpmCore

private final class Collector: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [HeartRateSample] = []

    func add(_ s: HeartRateSample) { lock.withLock { items.append(s) } }
    var samples: [HeartRateSample] { lock.withLock { items } }
}

@Suite("SimulatedProvider")
struct SimulatedProviderTests {
    @Test("시나리오를 빨리 감아도 timestamp는 시나리오 시간 간격을 유지한다")
    func replaysScenario() async throws {
        let scenario = HeartRateScenario.suddenChange()
        let provider = SimulatedProvider(source: .scenario(scenario), speed: 20_000)
        let collector = Collector()
        provider.onSample = { collector.add($0) }

        try await provider.start()
        for _ in 0..<400 where provider.isRunning {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(!provider.isRunning)

        let got = collector.samples
        #expect(got.map(\.bpm) == scenario.points.map(\.bpm))
        let offsets = got.map { $0.timestamp.timeIntervalSince(got[0].timestamp) }
        #expect(offsets == scenario.points.map(\.t))
    }

    @Test("수동 모드는 setManualBpm 값을 내보내고 stop으로 멈춘다")
    func manualMode() async throws {
        let provider = SimulatedProvider(source: .manual(initialBpm: 120), speed: 1_000)
        let collector = Collector()
        provider.onSample = { collector.add($0) }

        try await provider.start()
        try await Task.sleep(nanoseconds: 30_000_000)
        provider.setManualBpm(160)
        try await Task.sleep(nanoseconds: 30_000_000)
        await provider.stop()

        let countAtStop = collector.samples.count
        try await Task.sleep(nanoseconds: 30_000_000)
        let got = collector.samples
        #expect(got.count == countAtStop)
        #expect(got.first?.bpm == 120)
        #expect(got.last?.bpm == 160)
        #expect(!provider.isRunning)
    }

    @Test("엔진에 연결하면 시뮬레이션만으로 전환이 일어난다 (발표 시연 경로)")
    func drivesEngine() async throws {
        let config = HeartRateScenario.referenceConfig
        let engine = SelectionEngine(config: config, params: SelectionParams(),
                                     bands: BpmBand.defaultBands(baselineCadence: config.baselineCadence),
                                     mode: .free)
        let provider = SimulatedProvider(source: .scenario(.suddenChange()), speed: 20_000)
        let collector = Collector()
        provider.onSample = { collector.add($0) }
        try await provider.start()
        for _ in 0..<400 where provider.isRunning {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let decisions = collector.samples.map(engine.ingest)
        #expect(!switches(decisions).isEmpty)
    }
}
