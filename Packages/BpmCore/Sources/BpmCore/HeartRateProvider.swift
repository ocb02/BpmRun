import Foundation

public struct HeartRateSample: Sendable, Equatable {
    public let bpm: Double
    public let timestamp: Date

    public init(bpm: Double, timestamp: Date) {
        self.bpm = bpm
        self.timestamp = timestamp
    }
}

/// 심박수 공급자.
/// - `SimulatedProvider` (BpmCore): 시나리오 재생 + 수동 조작. 발표 시연용
/// - `WorkoutProvider` (watchOS 타겟): `HKWorkoutSession` 기반 실제 수신
public protocol HeartRateProvider: AnyObject {
    var onSample: (@Sendable (HeartRateSample) -> Void)? { get set }
    func start() async throws
    func stop() async
}
