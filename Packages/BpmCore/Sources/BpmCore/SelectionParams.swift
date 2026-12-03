import Foundation

/// 선곡 파라미터. 하드코딩하지 말고 주입한다.
///
/// 기본값은 1주차 Python 프로토타입의 1차 확정값 (합성 시나리오 기준, 2026-11-23).
/// 실제 러닝 데이터로 재검증 전이다. 근거: Obsidian `설계/선곡로직_설계.md` 8절.
public struct SelectionParams: Sendable, Equatable {
    /// 이동평균 창 (초).
    public var smoothingWindowSec: Int
    /// 존 전환 후 다시 전환하지 않는 최소 시간 (초). 0 = 끔.
    /// 2026-12-03 3분 룰 삭제로 기본값 180 → 0. 오르내림 방지는 경계 여유값과 지속 조건이 맡는다.
    /// 코드는 남겨 숫자 하나로 되돌릴 수 있게 한다. 근거: Obsidian `의사결정.md` 2026-12-03.
    public var minHoldSec: Int
    /// 존 경계를 이만큼 넘어야 전환을 인정 (bpm).
    public var boundaryMarginBpm: Double
    /// 새 존이 이 시간 이상 유지돼야 전환 (초).
    public var sustainSec: Int
    /// 존별 목표 케이던스 = 기준 케이던스 × 배수. Zone 1은 회복용 하위 구간.
    public var cadenceMultipliers: [Zone: Double]

    public init(
        smoothingWindowSec: Int = 45,
        minHoldSec: Int = 0,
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

    /// 고점 +10%는 유지하고 저점을 내려 5단계를 아래로 펼친다. Zone 3('기본 페이스')이 평소 케이던스(×1.00) 중심.
    /// 2026-12-03 재조정 (전: 0.96/1.00/1.04/1.07/1.10). 근거: Obsidian `의사결정.md` 2026-12-03.
    public static let defaultCadenceMultipliers: [Zone: Double] = [
        .z1: 0.88, .z2: 0.94, .z3: 1.00, .z4: 1.05, .z5: 1.10,
    ]

    public func cadenceMultiplier(for zone: Zone) -> Double {
        cadenceMultipliers[zone] ?? Self.defaultCadenceMultipliers[zone]!
    }
}
