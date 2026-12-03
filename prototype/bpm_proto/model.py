"""선곡 로직의 데이터 타입과 존·밴드 계산.

Swift(BpmCore)로 그대로 옮길 것을 전제로 작성한다.
- 반올림은 Python의 round()(은행가 반올림) 대신 round_half_up()을 쓴다. Swift의 .rounded()와 같은 결과를 낸다.
- dict 순서 같은 Python 고유 동작에 기대지 않는다.
"""

from __future__ import annotations

import math
from dataclasses import dataclass, field


def round_half_up(x: float) -> int:
    return int(math.floor(x + 0.5))


# 존 하한 (%HRmax). Zone 1은 0부터.
ZONE_LOWER_PCT = {1: 0.0, 2: 0.60, 3: 0.70, 4: 0.80, 5: 0.90}
ZONES = (1, 2, 3, 4, 5)


@dataclass(frozen=True)
class HeartRateSample:
    t: float    # 초. 세션 시작 기준
    bpm: float


@dataclass(frozen=True)
class ZoneConfig:
    hr_max: float             # 실측 우선, 없으면 tanaka_hr_max(age)
    baseline_cadence: float   # spm. 본인 평소 케이던스

    def zone_lower(self, zone: int) -> float:
        return self.hr_max * ZONE_LOWER_PCT[zone]

    def zone_of(self, hr: float) -> int:
        """여유값 없이 판정한 존."""
        result = 1
        for z in ZONES:
            if hr >= self.zone_lower(z):
                result = z
        return result


def tanaka_hr_max(age: float) -> float:
    return 208.0 - 0.7 * age


def default_cadence_multipliers() -> dict[int, float]:
    # 기준값 대비 존별 목표 케이던스. 고점 +10%는 유지하고 저점을 내려 5단계를 아래로 펼친다.
    # Zone 3('기본 페이스')이 평소 케이던스(×1.00) 중심. 2026-12-03 재조정 (전: 0.96/1.00/1.04/1.07/1.10)
    return {1: 0.88, 2: 0.94, 3: 1.00, 4: 1.05, 5: 1.10}


@dataclass
class SelectionParams:
    smoothing_window_sec: float = 45.0
    # 존 전환 후 다시 전환하지 않는 시간. 0 = 끔 (2026-12-03 3분 룰 삭제, 전: 180).
    # 오르내림 방지는 경계 여유값과 지속 조건이 맡는다. 코드는 남겨 숫자 하나로 되돌릴 수 있게 한다.
    min_hold_sec: float = 0.0
    boundary_margin_bpm: float = 3.0
    sustain_sec: float = 45.0
    cadence_multipliers: dict[int, float] = field(default_factory=default_cadence_multipliers)


@dataclass(frozen=True)
class BpmBand:
    id: str
    low_bpm: int
    high_bpm: int

    @property
    def center(self) -> float:
        return (self.low_bpm + self.high_bpm) / 2.0

    def distance(self, bpm: float) -> float:
        if bpm < self.low_bpm:
            return self.low_bpm - bpm
        if bpm > self.high_bpm:
            return bpm - self.high_bpm
        return 0.0


def make_bands(baseline_cadence: float, multipliers: dict[int, float], half_width: int = 2) -> list[BpmBand]:
    """존별 목표 케이던스를 중심으로 밴드를 만든다 (낮은 BPM 순).

    실제 앱에서는 사용자가 만든 플레이리스트에 맞춰 밴드를 정한다. 이건 기본값·테스트용.
    """
    bands = []
    for z in ZONES:
        center = round_half_up(baseline_cadence * multipliers[z])
        bands.append(BpmBand(id=f"band{z}", low_bpm=center - half_width, high_bpm=center + half_width))
    bands.sort(key=lambda b: b.low_bpm)
    return bands


def nearest_band_index(bands: list[BpmBand], target_bpm: float) -> int:
    """목표 BPM을 포함하는 밴드, 없으면 가장 가까운 밴드. 동률이면 낮은 쪽."""
    best = 0
    best_d = bands[0].distance(target_bpm)
    for i in range(1, len(bands)):
        d = bands[i].distance(target_bpm)
        if d < best_d:
            best, best_d = i, d
    return best


# ---- 러닝 모드 ----

@dataclass(frozen=True)
class FreeMode:
    pass


@dataclass(frozen=True)
class Zone2HoldMode:
    pass


@dataclass(frozen=True)
class IntervalMode:
    work_sec: int
    rest_sec: int
    work_zone: int = 4
    rest_zone: int = 2


@dataclass(frozen=True)
class SelectionDecision:
    t: float
    zone: int              # 히스테리시스를 통과해 확정된 존
    raw_zone: int          # 스무딩 값의 여유값 없는 존 (표시·디버그용)
    smoothed_hr: float
    target_band: BpmBand
    did_switch: bool       # 밴드(=플레이리스트)가 바뀌었는가. 첫 결정도 True
    reason: str
