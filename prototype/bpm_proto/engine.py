"""선곡 엔진.

심박수 → [스무딩] → [존 판정] → [히스테리시스] → [모드별 변환] → 목표 밴드

순수 로직만 담는다. 네트워크·센서·시계 호출 없음 — 시간은 샘플의 t만 쓴다.
Swift `SelectionEngine.ingest(_:)`가 이 클래스와 같은 입력에 같은 출력을 내야 한다.
"""

from __future__ import annotations

from collections import deque

from .model import (
    BpmBand,
    FreeMode,
    HeartRateSample,
    IntervalMode,
    SelectionDecision,
    SelectionParams,
    Zone2HoldMode,
    ZoneConfig,
    nearest_band_index,
)


class SelectionEngine:
    def __init__(self, config: ZoneConfig, params: SelectionParams, bands: list[BpmBand], mode) -> None:
        if not bands:
            raise ValueError("밴드가 하나 이상 필요하다")
        self.config = config
        self.params = params
        self.bands = sorted(bands, key=lambda b: b.low_bpm)
        self.mode = mode

        self._window: deque[HeartRateSample] = deque()
        self._start_t: float | None = None
        self._zone: int | None = None
        self._last_zone_change_t = 0.0
        self._deviation_dir = 0
        self._deviation_since = 0.0
        self._band_index: int | None = None

    # ---- 단계별 계산 ----

    def _smooth(self, sample: HeartRateSample) -> float:
        self._window.append(sample)
        cutoff = sample.t - self.params.smoothing_window_sec
        while self._window and self._window[0].t <= cutoff:
            self._window.popleft()
        total = 0.0
        for s in self._window:
            total += s.bpm
        return total / len(self._window)

    def _qualified_zone(self, hr: float, current: int) -> int:
        """경계 여유값을 넘었을 때만 인정하는 존. 여러 존을 한 번에 건너뛸 수 있다."""
        margin = self.params.boundary_margin_bpm
        raw = self.config.zone_of(hr)
        z = raw
        if raw > current:
            while z > current and hr < self.config.zone_lower(z) + margin:
                z -= 1
        elif raw < current:
            while z < current and hr > self.config.zone_lower(z + 1) - margin:
                z += 1
        return z

    def _target_bpm(self, zone: int) -> float:
        return self.config.baseline_cadence * self.params.cadence_multipliers[zone]

    def _band_for(self, zone: int, t: float) -> tuple[int, str]:
        mode = self.mode
        if isinstance(mode, FreeMode):
            return nearest_band_index(self.bands, self._target_bpm(zone)), f"Z{zone}에 맞춤"

        if isinstance(mode, Zone2HoldMode):
            base = nearest_band_index(self.bands, self._target_bpm(2))
            if zone > 2:
                return max(base - 1, 0), f"Z{zone} 과열 → 템포 낮춰 페이스 늦추기"
            if zone < 2:
                return min(base + 1, len(self.bands) - 1), f"Z{zone} 저강도 → 템포 올려 페이스 높이기"
            return base, "Z2 유지 중"

        if isinstance(mode, IntervalMode):
            # 심박수 지연을 기다리지 않고 시간표대로 밴드를 먼저 바꾼다.
            cycle = mode.work_sec + mode.rest_sec
            elapsed = t - (self._start_t or 0.0)
            in_work = (elapsed % cycle) < mode.work_sec
            target_zone = mode.work_zone if in_work else mode.rest_zone
            label = "인터벌 고강도" if in_work else "인터벌 회복"
            return nearest_band_index(self.bands, self._target_bpm(target_zone)), label

        raise TypeError(f"알 수 없는 모드: {mode!r}")

    # ---- 공개 API ----

    def ingest(self, sample: HeartRateSample) -> SelectionDecision:
        t = sample.t
        hr = self._smooth(sample)
        raw_zone = self.config.zone_of(hr)

        if self._zone is None:
            self._start_t = t
            self._zone = raw_zone
            self._last_zone_change_t = t
            idx, why = self._band_for(self._zone, t)
            self._band_index = idx
            return SelectionDecision(t, self._zone, raw_zone, hr, self.bands[idx], True, f"시작: {why}")

        zone_note = ""
        q = self._qualified_zone(hr, self._zone)
        direction = (q > self._zone) - (q < self._zone)
        if direction == 0:
            self._deviation_dir = 0
        else:
            if direction != self._deviation_dir:
                self._deviation_dir = direction
                self._deviation_since = t
            sustained = t - self._deviation_since >= self.params.sustain_sec
            held = t - self._last_zone_change_t >= self.params.min_hold_sec
            if sustained and held:
                zone_note = f"Z{self._zone}→Z{q} (스무딩 {hr:.1f}bpm, {t - self._deviation_since:.0f}초 지속)"
                self._zone = q
                self._last_zone_change_t = t
                self._deviation_dir = 0

        idx, why = self._band_for(self._zone, t)
        did_switch = idx != self._band_index
        self._band_index = idx
        reason = why if not zone_note else f"{zone_note}: {why}"
        return SelectionDecision(t, self._zone, raw_zone, hr, self.bands[idx], did_switch, reason)


def run(engine: SelectionEngine, samples) -> list[SelectionDecision]:
    return [engine.ingest(s) for s in samples]
