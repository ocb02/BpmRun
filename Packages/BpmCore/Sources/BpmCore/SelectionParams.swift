import Foundation

/// 선곡 파라미터. 하드코딩하지 말고 주입한다.
///
/// 기본값은 1주차 Python 프로토타입의 1차 확정값 (합성 시나리오 기준, 2026-11-23).
/// 실제 러닝 데이터로 재검증 전이다. 근거: Obsidian `설계/선곡로직_설계.md` 8절.
public struct SelectionParams: Sendable, Equatable {
    /// 이동평균 창 (초).
    public var smoothingWindowSec: Int
    /// 존 전환 후 다시 전환하지 않는 최소 시간 (초).
    public var minHoldSec: Int
    /// 존 경계를 이만큼 넘어야 전환을 인정 (bpm).
    public var boundaryMarginBpm: Double
    /// 새 존이 이 시간 이상 유지돼야 전환 (초).
    public var sustainSec: Int
    /// 존별 목표 케이던스 = 기준 케이던스 × 배수. Zone 1은 회복용 하위 구간.
    public var cadenceMultipliers: [Zone: Double]

    public init(
        smoothingWindowSec: Int = 45,
        minHoldSec: Int = 180,
        boundaryMarginBpm: Double = 3,
        sustainSec: Int = 45,
        cadenceMultipliers: [Zone: Double] = SelectionParams.defaultCadenceMultipliers
    ) {
        self.smoothingWindowSec = smoothingWindowSec
        self.minHoldSec = minHoldSec
        self.boundaryMarginBpm = boundaryMarginBpm
        self.sustainSec = sustainSec
        self.cadenceMultipliers = cadenceMultipliers
    }

    public static let defaultCadenceMultipliers: [Zone: Double] = [
        .z1: 0.96, .z2: 1.00, .z3: 1.04, .z4: 1.07, .z5: 1.10,
    ]

    public func cadenceMultiplier(for zone: Zone) -> Double {
        cadenceMultipliers[zone] ?? Self.defaultCadenceMultipliers[zone]!
    }
}
