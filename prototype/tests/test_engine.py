import unittest

from bpm_proto import scenarios as sc
from bpm_proto.engine import SelectionEngine
from bpm_proto.evaluate import REF_CONFIG, evaluate, simulate, switches
from bpm_proto.model import (
    FreeMode,
    HeartRateSample,
    SelectionParams,
    Zone2HoldMode,
    ZoneConfig,
    make_bands,
    nearest_band_index,
    round_half_up,
    tanaka_hr_max,
)

SEEDS = range(10)


class ZoneTests(unittest.TestCase):
    def test_zone_boundaries(self):
        cfg = ZoneConfig(hr_max=200, baseline_cadence=164)
        self.assertEqual(cfg.zone_of(119.9), 1)
        self.assertEqual(cfg.zone_of(120), 2)
        self.assertEqual(cfg.zone_of(140), 3)
        self.assertEqual(cfg.zone_of(160), 4)
        self.assertEqual(cfg.zone_of(180), 5)

    def test_tanaka(self):
        self.assertAlmostEqual(tanaka_hr_max(30), 187.0)

    def test_round_half_up_differs_from_bankers(self):
        self.assertEqual(round_half_up(2.5), 3)   # round(2.5) == 2
        self.assertEqual(round_half_up(170.56), 171)

    def test_bands_relative_to_baseline(self):
        bands = make_bands(164, SelectionParams().cadence_multipliers)
        self.assertEqual([(b.low_bpm, b.high_bpm) for b in bands],
                         [(142, 146), (152, 156), (162, 166), (170, 174), (178, 182)])
        # 평소 케이던스는 3단계('기본 페이스') 중심 (2026-12-03 재조정)
        self.assertEqual(nearest_band_index(bands, 164), 2)
        self.assertEqual(nearest_band_index(bands, 200), 4)


class HysteresisTests(unittest.TestCase):
    def setUp(self):
        self.params = SelectionParams()
        self.bands = make_bands(164, self.params.cadence_multipliers)

    def feed(self, engine, hr, start, end):
        out = []
        t = start
        while t <= end:
            out.append(engine.ingest(HeartRateSample(t, hr)))
            t += 5
        return out

    def test_margin_blocks_small_crossing(self):
        # Z3 하한 133, 여유값 3 → 135는 아직 Z2
        e = SelectionEngine(REF_CONFIG, self.params, self.bands, FreeMode())
        self.feed(e, 125, 0, 300)
        ds = self.feed(e, 135, 305, 900)
        self.assertTrue(all(d.zone == 2 for d in ds))

    def test_min_hold_blocks_early_switch(self):
        e = SelectionEngine(REF_CONFIG, self.params, self.bands, FreeMode())
        ds = self.feed(e, 145, 0, 400)
        self.assertEqual(ds[0].zone, 3)
        ds = self.feed(e, 160, 405, 900)  # 405초 시점에 Z4로 — 홀드는 이미 지남
        first = next(d for d in ds if d.did_switch)
        self.assertEqual(first.zone, 4)

        ds = self.feed(e, 145, 905, 1300)
        down = next(d for d in ds if d.did_switch)
        self.assertGreaterEqual(down.t - first.t, self.params.min_hold_sec)

    def test_sensor_glitch_does_not_switch(self):
        # 20초 이하의 튀는 값(광학 센서 오류 수준)은 크기와 상관없이 전환하지 않는다.
        # 참고: +45bpm이 30초 이상, +30bpm이 40초 이상 이어지면 실제 강도 변화로 보고 전환한다.
        for amp in (20, 30, 45):
            e = SelectionEngine(REF_CONFIG, self.params, self.bands, FreeMode())
            self.feed(e, 125, 0, 600)
            spike = self.feed(e, 125 + amp, 605, 620)
            after = self.feed(e, 125, 625, 900)
            self.assertFalse(any(d.did_switch for d in spike + after), amp)


class ScenarioCriteriaTests(unittest.TestCase):
    """선곡로직_설계 8절의 통과 기준. 잡음 시드 10종 모두에서 통과해야 한다."""

    def setUp(self):
        self.params = SelectionParams()
        self.reports = [evaluate(self.params, k) for k in SEEDS]

    def test_standard_run_switches_5_to_10(self):
        for r in self.reports:
            self.assertTrue(r.standard_ok, r)

    def test_boundary_oscillation_at_most_2(self):
        for r in self.reports:
            self.assertTrue(r.oscillation_ok, r)

    def test_sudden_change_reacts_within_2_min(self):
        for r in self.reports:
            self.assertTrue(r.sudden_ok, r)

    def test_zone2_hold_lowers_bpm_when_hr_rises(self):
        for r in self.reports:
            self.assertTrue(r.zone2_hold_ok, r)

    def test_interval_switches_on_schedule(self):
        for r in self.reports:
            self.assertTrue(r.interval_ok, r)


class Zone2HoldDirectionTests(unittest.TestCase):
    def test_direction_is_opposite_of_free_mode(self):
        params = SelectionParams()
        free, _ = simulate(sc.sudden_change(), params, FreeMode())
        hold, _ = simulate(sc.sudden_change(), params, Zone2HoldMode())
        free_up = switches(free)[0]
        hold_down = switches(hold)[0]
        self.assertGreater(free_up.target_band.low_bpm, free[0].target_band.low_bpm)
        self.assertLess(hold_down.target_band.low_bpm, hold[0].target_band.low_bpm)


if __name__ == "__main__":
    unittest.main()
