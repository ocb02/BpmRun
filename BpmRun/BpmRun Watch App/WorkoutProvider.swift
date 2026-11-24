import BpmCore
import Foundation
import HealthKit

/// 실제 심박수 공급자. 이 앱이 `HKWorkoutSession`의 주인이 되어 약 5초 간격으로 심박수를 받는다.
///
/// - 애플워치는 운동 세션을 하나만 돌린다. 다른 운동 앱이 세션을 시작하면 이 세션은 끝난다
///   (`errorAnotherWorkoutSessionStarted`) → `onStateChange(.ended)`로 알린다.
/// - 끝낼 때 워크아웃을 HealthKit에 저장한다 → 건강 앱·활동 링에 반영된다.
/// - 시뮬레이터의 심박수는 가짜값이다. 실기기 러닝으로만 검증된다.
final class WorkoutProvider: NSObject, HeartRateProvider {
    var onSample: (@Sendable (HeartRateSample) -> Void)?
    var onStateChange: ((HKWorkoutSessionState) -> Void)?
    /// 지금까지 달린 거리(미터). 운동 세션이 모으는 값을 그대로 전달한다 (위치 권한 없이, 워치 추정).
    var onDistance: ((Double) -> Void)?
    var onFailure: ((Error) -> Void)?

    private let healthStore = HKHealthStore()
    private var session: HKWorkoutSession?
    private var builder: HKLiveWorkoutBuilder?

    nonisolated static let heartRateType = HKQuantityType(.heartRate)
    nonisolated static let distanceType = HKQuantityType(.distanceWalkingRunning)
    static let readTypes: Set<HKObjectType> = [
        HKQuantityType(.heartRate),
        HKQuantityType(.activeEnergyBurned),
        HKQuantityType(.distanceWalkingRunning),
    ]
    static let shareTypes: Set<HKSampleType> = [HKObjectType.workoutType()]

    /// 일시정지를 빼고 흐른 시간.
    var elapsedTime: TimeInterval { builder?.elapsedTime ?? 0 }

    func requestAuthorization() async throws {
        try await healthStore.requestAuthorization(toShare: Self.shareTypes, read: Self.readTypes)
    }

    func start() async throws {
        let configuration = HKWorkoutConfiguration()
        configuration.activityType = .running
        configuration.locationType = .outdoor

        let session = try HKWorkoutSession(healthStore: healthStore, configuration: configuration)
        let builder = session.associatedWorkoutBuilder()
        builder.dataSource = HKLiveWorkoutDataSource(healthStore: healthStore, workoutConfiguration: configuration)
        session.delegate = self
        builder.delegate = self
        self.session = session
        self.builder = builder

        let start = Date()
        session.startActivity(with: start)
        try await builder.beginCollection(at: start)
    }

    func pause() { session?.pause() }
    func resume() { session?.resume() }

    /// 세션을 끝내고 워크아웃을 HealthKit에 저장한다.
    func stop() async {
        guard let session, let builder else { return }
        session.end()
        do {
            try await builder.endCollection(at: Date())
            _ = try await builder.finishWorkout()
        } catch {
            onFailure?(error)
        }
        self.session = nil
        self.builder = nil
    }
}

extension WorkoutProvider: HKWorkoutSessionDelegate {
    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didChangeTo toState: HKWorkoutSessionState,
                                    from fromState: HKWorkoutSessionState, date: Date) {
        Task { @MainActor in self.onStateChange?(toState) }
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: Error) {
        Task { @MainActor in self.onFailure?(error) }
    }
}

extension WorkoutProvider: HKLiveWorkoutBuilderDelegate {
    nonisolated func workoutBuilderDidCollectEvent(_ workoutBuilder: HKLiveWorkoutBuilder) {}

    nonisolated func workoutBuilder(_ workoutBuilder: HKLiveWorkoutBuilder, didCollectDataOf collectedTypes: Set<HKSampleType>) {
        if collectedTypes.contains(Self.distanceType),
           let meters = workoutBuilder.statistics(for: Self.distanceType)?.sumQuantity()?.doubleValue(for: .meter()) {
            Task { @MainActor in self.onDistance?(meters) }
        }
        guard collectedTypes.contains(Self.heartRateType),
              let quantity = workoutBuilder.statistics(for: Self.heartRateType)?.mostRecentQuantity() else { return }
        let bpm = quantity.doubleValue(for: HKUnit.count().unitDivided(by: .minute()))
        // 엔진은 시간이 앞으로만 가야 하므로 수신 시각을 쓴다
        let sample = HeartRateSample(bpm: bpm, timestamp: Date())
        Task { @MainActor in self.onSample?(sample) }
    }
}
