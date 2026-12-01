import Foundation

/// 거리·평균 페이스 표시. 평균 페이스 = 운동 시간(일시정지 제외) ÷ 거리.
/// 워치 러닝 화면과 아이폰 기록 화면이 같은 규칙으로 보여준다.
public struct RunPace: Sendable, Equatable {
    public let meters: Double
    public let seconds: TimeInterval

    public init(meters: Double, seconds: TimeInterval) {
        self.meters = meters
        self.seconds = seconds
    }

    /// 너무 짧은 거리로 나누면 페이스가 터무니없이 나오므로 50m부터, 1km에 60분 미만일 때만 보여준다.
    public var secondsPerKm: Int? {
        guard meters >= 50, seconds > 0 else { return nil }
        let pace = seconds / (meters / 1000)
        return pace < 60 * 60 ? Int(pace.rounded()) : nil
    }

    /// 3210 → "3.21"
    public var distanceText: String { String(format: "%.2f", meters / 1000) }

    /// 333초/km → "5'33\"", 모르면 "--'--\""
    public var paceText: String {
        guard let s = secondsPerKm else { return "--'--\"" }
        return String(format: "%d'%02d\"", s / 60, s % 60)
    }

    public var accessibilityText: String {
        let distance = "거리 \(distanceText)킬로미터"
        guard let s = secondsPerKm else { return distance + ", 평균 페이스 측정 중" }
        return distance + ", 평균 페이스 킬로미터당 \(s / 60)분 \(s % 60)초"
    }
}
