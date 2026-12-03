"""검증 지표 계산. 테스트·리포트·파라미터 스윕이 같은 함수를 쓴다."""

from __future__ import annotations

from dataclasses import dataclass

from . import scenarios as sc
from .engine import SelectionEngine, run
from .model import (
    FreeMode,
    IntervalMode,
    SelectionDecision,
    SelectionParams,
    Zone2HoldMode,
    ZoneConfig,
    make_bands,
    nearest_band_index,
)

REF_CONFIG = ZoneConfig(hr_max=sc.REF_HR_MAX, baseline_cadence=sc.REF_BASELINE_CADENCE)

# 통과 기준 (선곡로직_설계 8절 / 구현명세 7절)
STANDARD_SWITCH_RANGE = (5, 10)
OSCILLATION_MAX_SWITCHES = 2
SUDDEN_MAX_REACTION_SEC = 120.0
STAIRCASE_MAX_REACTION_SEC = 90.0  # 2026-12-03 3분 룰 삭제와 함께 추가


def switches(decisions: list[SelectionDecision]) -> list[SelectionDecision]:
    """첫 결정(재생 시작)을 뺀 플레이리스트 전환."""
    return [d for d in decisions[1:] if d.did_switch]


def simulate(scenario: sc.Scenario, params: SelectionParams, mode, config: ZoneConfig = REF_CONFIG):
    bands = make_bands(config.baseline_cadence, params.cadence_multipliers)
    engine = SelectionEngine(config, params, bands, mode)
    return run(engine, scenario.samples), bands


@dataclass
class Report:
    standard_switches: int
    oscillation_switches: int
    sudden_reaction_sec: float | None
    zone2_hold_ok: bool
    interval_ok: bool
    staircase_reaction_sec: float | None  # 단계별 반응 시간 중 최댓값. 한 단계라도 못 따라가면 None

    @property
    def standard_ok(self) -> bool:
        lo, hi = STANDARD_SWITCH_RANGE
        return lo <= self.standard_switches <= hi

    @property
    def oscillation_ok(self) -> bool:
        return self.oscillation_switches <= OSCILLATION_MAX_SWITCHES

    @property
    def sudden_ok(self) -> bool:
        return self.sudden_reaction_sec is not None and self.sudden_reaction_sec <= SUDDEN_MAX_REACTION_SEC

    @property
    def staircase_ok(self) -> bool:
        return self.staircase_reaction_sec is not None and self.staircase_reaction_sec <= STAIRCASE_MAX_REACTION_SEC

    @property
    def all_ok(self) -> bool:
        return (self.standard_ok and self.oscillation_ok and self.sudden_ok and self.zone2_hold_ok
                and self.interval_ok and self.staircase_ok)


def sudden_reaction_sec(decisions: list[SelectionDecision]) -> float | None:
    for d in switches(decisions):
        if d.t >= sc.SUDDEN_ONSET_SEC:
            return d.t - sc.SUDDEN_ONSET_SEC
    return None


def staircase_reaction_secs(decisions: list[SelectionDecision]) -> list[float] | None:
    """계단식 상승에서 존마다 '스무딩 심박이 경계를 처음 넘은 시각 → 그 존으로 전환한 시각'.

    시작 존부터 한 칸씩 끝 존(Z5)까지 올라야 한다. 건너뛰거나 내려가거나 끝까지 못 가면 None.
    """
    start = decisions[0].zone
    sw = switches(decisions)
    if [d.zone for d in sw] != list(range(start + 1, 6)):
        return None
    out = []
    for d in sw:
        crossed = next(x.t for x in decisions if x.raw_zone >= d.zone)
        out.append(d.t - crossed)
    return out


def zone2_hold_ok(decisions: list[SelectionDecision], bands, params: SelectionParams, config: ZoneConfig = REF_CONFIG) -> bool:
    """오르막(Z4)에서 목표 밴드가 Z2 밴드보다 낮아지고, 평지로 돌아오면 Z2 밴드로 복귀해야 한다."""
    z2 = nearest_band_index(bands, config.baseline_cadence * params.cadence_multipliers[2])
    z2_low = bands[z2].low_bpm
    if decisions[0].target_band.low_bpm != z2_low:
        return False
    during_hill = [d for d in decisions if sc.SUDDEN_ONSET_SEC <= d.t < sc.SUDDEN_END_SEC]
    went_down = any(d.target_band.low_bpm < z2_low for d in during_hill)
    never_up = all(d.target_band.low_bpm <= z2_low for d in during_hill)
    back = decisions[-1].target_band.low_bpm == z2_low
    return went_down and never_up and back


def interval_ok(decisions: list[SelectionDecision]) -> bool:
    """구간 경계마다 정확히 한 번씩, 경계 시각에 바로 전환해야 한다."""
    cycle = sc.INTERVAL_WORK_SEC + sc.INTERVAL_REST_SEC
    boundaries = []
    for c in range(sc.INTERVAL_CYCLES):
        boundaries.append(c * cycle + sc.INTERVAL_WORK_SEC)
        if c > 0:
            boundaries.append(c * cycle)
    boundaries.sort()
    got = [d.t for d in switches(decisions)]
    return got == [float(b) for b in boundaries]


def evaluate(params: SelectionParams, seed_offset: int = 0) -> Report:
    """seed_offset를 바꾸면 같은 시나리오에 다른 잡음이 들어간다 (견고성 확인용)."""
    k = seed_offset * 10
    standard, _ = simulate(sc.standard_run(1 + k), params, FreeMode())
    osc, _ = simulate(sc.boundary_oscillation(2 + k), params, FreeMode())
    sudden_s = sc.sudden_change(3 + k)
    sudden, _ = simulate(sudden_s, params, FreeMode())
    hold, hold_bands = simulate(sudden_s, params, Zone2HoldMode())
    itv, _ = simulate(sc.interval(4 + k), params, IntervalMode(sc.INTERVAL_WORK_SEC, sc.INTERVAL_REST_SEC))
    stair, _ = simulate(sc.staircase(5 + k), params, FreeMode())
    stair_reactions = staircase_reaction_secs(stair)
    return Report(
        standard_switches=len(switches(standard)),
        oscillation_switches=len(switches(osc)),
        sudden_reaction_sec=sudden_reaction_sec(sudden),
        zone2_hold_ok=zone2_hold_ok(hold, hold_bands, params),
        interval_ok=interval_ok(itv),
        staircase_reaction_sec=max(stair_reactions) if stair_reactions else None,
    )
