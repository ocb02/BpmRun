import Foundation

/// 발표 시연용 심박수 공급자. 시나리오 재생 또는 수동 조작(슬라이더).
///
/// 샘플 timestamp는 "시작 시각 + 시나리오 시간"이다. `speed`를 올려도 엔진이 보는 시간은
/// 실제 러닝과 같은 5초 간격이므로, 빨리 감아도 선곡 결과는 같다.
public final class SimulatedProvider: HeartRateProvider, @unchecked Sendable {
    public enum Source: Sendable {
        /// 시나리오를 처음부터 끝까지 재생한다. 끝나면 마지막 값을 반복하지 않고 멈춘다.
        case scenario(HeartRateScenario)
        /// `setManualBpm`으로 바꾼 값을 5초(시나리오 시간)마다 내보낸다.
        case manual(initialBpm: Double)
    }

    public let source: Source
    /// 재생 배속. 1 = 실시간, 10 = 10배속.
    public let speed: Double

    private let lock = NSLock()
    private var _onSample: (@Sendable (HeartRateSample) -> Void)?
    private var manualBpm: Double
    private var task: Task<Void, Never>?

    public init(source: Source, speed: Double = 1) {
        precondition(speed > 0, "speed는 0보다 커야 한다")
        self.source = source
        self.speed = speed
        if case let .manual(initialBpm) = source {
            manualBpm = initialBpm
        } else {
            manualBpm = 0
        }
    }

    public var onSample: (@Sendable (HeartRateSample) -> Void)? {
        get { lock.withLock { _onSample } }
        set { lock.withLock { _onSample = newValue } }
    }

    /// 수동 모드에서 다음 샘플부터 이 값을 쓴다. 시나리오 모드에서는 무시된다.
    public func setManualBpm(_ bpm: Double) {
        lock.withLock { manualBpm = bpm }
    }

    public var isRunning: Bool {
        lock.withLock { task != nil }
    }

    public func start() async throws {
        await stop()
        let start = Date()
        let newTask = Task<Void, Never> { [weak self] in
            guard let self else { return }
            await self.run(start: start)
        }
        lock.withLock { task = newTask }
    }

    public func stop() async {
        let running = lock.withLock {
            let t = task
            task = nil
            return t
        }
        running?.cancel()
        await running?.value
    }

    private func run(start: Date) async {
        let interval = HeartRateScenario.sampleIntervalSec
        let sleepNanos = UInt64(interval / speed * 1_000_000_000)

        switch source {
        case let .scenario(scenario):
            for (i, point) in scenario.points.enumerated() {
                if Task.isCancelled { return }
                if i > 0 {
                    try? await Task.sleep(nanoseconds: sleepNanos)
                    if Task.isCancelled { return }
                }
                emit(HeartRateSample(bpm: point.bpm, timestamp: start.addingTimeInterval(point.t)))
            }
            lock.withLock { task = nil }

        case .manual:
            var i = 0
            while !Task.isCancelled {
                if i > 0 {
                    try? await Task.sleep(nanoseconds: sleepNanos)
                    if Task.isCancelled { return }
                }
                let bpm = lock.withLock { manualBpm }
                emit(HeartRateSample(bpm: bpm, timestamp: start.addingTimeInterval(Double(i) * interval)))
                i += 1
            }
        }
    }

    private func emit(_ sample: HeartRateSample) {
        onSample?(sample)
    }
}
