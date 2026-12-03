"""가짜 심박수 시나리오 5종.

심박수 모델: 목표 심박수를 1차 지연(시정수 30초)으로 따라가고, 측정 잡음 ±2bpm을 더한 뒤 정수로 반올림한다.
5초 간격 = 애플워치 운동 세션의 실제 수신 간격.

난수는 아래 LCG로 고정한다. 같은 시드면 어떤 언어에서든 같은 수열이 나온다.
(Swift 대조는 fixtures/ 로 내보낸 CSV를 쓰므로 Swift가 이 난수를 재현할 필요는 없다.)
"""

from __future__ import annotations

import math
from dataclasses import dataclass

from .model import HeartRateSample, round_half_up

SAMPLE_INTERVAL_SEC = 5.0
HR_LAG_TAU_SEC = 30.0
NOISE_BPM = 2.0


class Lcg:
    """state = (state * 1103515245 + 12345) mod 2^31"""

    def __init__(self, seed: int) -> None:
        self.state = seed % 2**31

    def next_unit(self) -> float:
        self.state = (self.state * 1103515245 + 12345) % 2**31
        return self.state / 2**31


@dataclass(frozen=True)
class Scenario:
    name: str
    description: str
    samples: list[HeartRateSample]


def _simulate(target_at, duration_sec: float, start_hr: float, seed: int) -> list[HeartRateSample]:
    rng = Lcg(seed)
    alpha = 1.0 - math.exp(-SAMPLE_INTERVAL_SEC / HR_LAG_TAU_SEC)
    hr = start_hr
    samples = []
    n = int(duration_sec / SAMPLE_INTERVAL_SEC)
    for i in range(n + 1):
        t = i * SAMPLE_INTERVAL_SEC
        if i > 0:
            hr += (target_at(t) - hr) * alpha
        noise = (rng.next_unit() * 2.0 - 1.0) * NOISE_BPM
        samples.append(HeartRateSample(t=t, bpm=float(round_half_up(hr + noise))))
    return samples


def _piecewise(segments: list[tuple[float, float]]):
    """[(시작초, 목표심박), ...] — 다음 구간 시작 전까지 유지."""
    def target_at(t: float) -> float:
        value = segments[0][1]
        for start, hr in segments:
            if t >= start:
                value = hr
        return value
    return target_at


# 기준 사용자 (실측 전 가정값). hrMax 190 → Z2 114~ / Z3 133~ / Z4 152~ / Z5 171~
REF_HR_MAX = 190.0
REF_BASELINE_CADENCE = 164.0


def standard_run(seed: int = 1) -> Scenario:
    """워밍업 5분 → 본주 20분(템포·역치 오가기) → 쿨다운 5분."""
    segs = [
        (0, 125),      # 워밍업 Z2
        (300, 142),    # 본주 Z3
        (600, 160),    # Z4
        (840, 145),    # Z3
        (1080, 162),   # Z4
        (1260, 143),   # Z3
        (1500, 122),   # 쿨다운 Z2
        (1680, 105),   # Z1
    ]
    return Scenario("standard_run", "30분 표준 러닝", _simulate(_piecewise(segs), 1800, 95, seed))


def boundary_oscillation(seed: int = 2) -> Scenario:
    """Z2/Z3 경계(133) 주변을 20분간 오르내림 (진폭 ±5, 주기 150초)."""
    def target_at(t: float) -> float:
        return 133.0 + 5.0 * math.sin(2 * math.pi * t / 150.0)
    return Scenario("boundary_oscillation", "Z2/Z3 경계 진동 20분", _simulate(target_at, 1200, 133, seed))


SUDDEN_ONSET_SEC = 300.0
SUDDEN_END_SEC = 540.0


def sudden_change(seed: int = 3) -> Scenario:
    """Z2 평지 5분 → 오르막 4분(Z4) → 평지 6분."""
    segs = [(0, 125), (SUDDEN_ONSET_SEC, 165), (SUDDEN_END_SEC, 125)]
    return Scenario("sudden_change", "오르막 급변", _simulate(_piecewise(segs), 900, 125, seed))


INTERVAL_WORK_SEC = 180
INTERVAL_REST_SEC = 120
INTERVAL_CYCLES = 5


def interval(seed: int = 4) -> Scenario:
    """고강도 3분 / 회복 2분 × 5회. 세션 시작과 동시에 첫 고강도."""
    cycle = INTERVAL_WORK_SEC + INTERVAL_REST_SEC

    def target_at(t: float) -> float:
        return 165.0 if (t % cycle) < INTERVAL_WORK_SEC else 125.0
    return Scenario("interval", "인터벌 3분/2분 ×5", _simulate(target_at, cycle * INTERVAL_CYCLES - 5, 120, seed))


# 계단식 상승: 2분마다 한 존씩 오른다. 12-03 실주(심박 127 → 169, 전환 0번)를 본떴다.
STAIRCASE_SEGMENTS = [(0, 125), (60, 142), (180, 160), (300, 178)]  # Z2 → Z3 → Z4 → Z5


def staircase(seed: int = 5) -> Scenario:
    """Z2에서 시작해 Z3 → Z4 → Z5로 계속 오른다. 매 단계가 경계를 넘은 뒤 금방 따라와야 한다."""
    return Scenario("staircase", "계단식 상승", _simulate(_piecewise(STAIRCASE_SEGMENTS), 600, 120, seed))


def all_scenarios() -> list[Scenario]:
    return [standard_run(), boundary_oscillation(), sudden_change(), interval(), staircase()]
