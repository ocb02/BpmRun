import Foundation

/// 심박수 존 (%HRmax 기준 5단계).
public enum Zone: Int, Sendable, CaseIterable, Comparable, Codable {
    case z1 = 1, z2, z3, z4, z5

    /// 존 하한 (%HRmax). Zone 1은 0부터.
    public var lowerFractionOfHrMax: Double {
        switch self {
        case .z1: 0.0
        case .z2: 0.60
        case .z3: 0.70
        case .z4: 0.80
        case .z5: 0.90
        }
    }

    public static func < (lhs: Zone, rhs: Zone) -> Bool { lhs.rawValue < rhs.rawValue }
}

public struct ZoneConfig: Sendable, Equatable {
    /// 실측값 우선. `resolveHrMax`로 정한다.
    public let hrMax: Double
    /// 본인 평소 케이던스 (spm).
    public let baselineCadence: Double

    public init(hrMax: Double, baselineCadence: Double) {
        self.hrMax = hrMax
        self.baselineCadence = baselineCadence
    }

    public func lowerBound(of zone: Zone) -> Double {
        hrMax * zone.lowerFractionOfHrMax
    }

    /// 여유값 없이 판정한 존.
    public func zone(for hr: Double) -> Zone {
        var result = Zone.z1
        for z in Zone.allCases where hr >= lowerBound(of: z) {
            result = z
        }
        return result
    }

    /// Tanaka 등(2001): 208 - 0.7 × 나이. `220 - 나이`는 쓰지 않는다.
    public static func tanakaHrMax(age: Double) -> Double {
        208.0 - 0.7 * age
    }

    /// HRmax 3단 우선순위: HealthKit 관측 최고 심박수 → 사용자 입력 → Tanaka 추정.
    public static func resolveHrMax(observed: Double?, manual: Double?, age: Double?) -> Double? {
        if let observed { return observed }
        if let manual { return manual }
        if let age { return tanakaHrMax(age: age) }
        return nil
    }
}

/// Python `round_half_up`과 같은 반올림. 두 구현의 결과를 맞추기 위해 이걸 쓴다.
@inline(__always)
func roundHalfUp(_ x: Double) -> Int {
    Int((x + 0.5).rounded(.down))
}
