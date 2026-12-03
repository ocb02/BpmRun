"""Swift(BpmCore) 대조용 픽스처를 저장소 루트 fixtures/ 에 내보낸다.

    python3 export_fixtures.py

- fixtures/scenarios/<시나리오>.csv   입력 심박수 (t,bpm)
- fixtures/expected/<시나리오>__<모드>.json   같은 입력에 대한 Python 엔진의 결정 전체

Swift 테스트는 CSV를 SelectionEngine에 넣고, 매 샘플의 zone·band·did_switch가 JSON과 같은지,
smoothed_hr가 1e-9 이내인지 확인한다.
"""

import csv
import json
from dataclasses import asdict
from pathlib import Path

from bpm_proto import scenarios as sc
from bpm_proto.evaluate import REF_CONFIG, simulate
from bpm_proto.model import FreeMode, IntervalMode, SelectionParams, Zone2HoldMode

ROOT = Path(__file__).resolve().parent.parent / "fixtures"


def mode_payload(mode):
    if isinstance(mode, IntervalMode):
        return {"type": "interval", "work_sec": mode.work_sec, "rest_sec": mode.rest_sec,
                "work_zone": mode.work_zone, "rest_zone": mode.rest_zone}
    return {"type": "zone2_hold" if isinstance(mode, Zone2HoldMode) else "free"}


def main() -> None:
    params = SelectionParams()
    (ROOT / "scenarios").mkdir(parents=True, exist_ok=True)
    (ROOT / "expected").mkdir(parents=True, exist_ok=True)

    interval_mode = IntervalMode(sc.INTERVAL_WORK_SEC, sc.INTERVAL_REST_SEC)
    cases = [
        (sc.standard_run(), FreeMode()),
        (sc.standard_run(), Zone2HoldMode()),
        (sc.boundary_oscillation(), FreeMode()),
        (sc.sudden_change(), FreeMode()),
        (sc.sudden_change(), Zone2HoldMode()),
        (sc.interval(), interval_mode),
        (sc.staircase(), FreeMode()),
    ]

    written = set()
    for scenario, mode in cases:
        if scenario.name not in written:
            with open(ROOT / "scenarios" / f"{scenario.name}.csv", "w", newline="") as f:
                w = csv.writer(f)
                w.writerow(["t", "bpm"])
                for s in scenario.samples:
                    w.writerow([f"{s.t:g}", f"{s.bpm:g}"])
            written.add(scenario.name)

        decisions, bands = simulate(scenario, params, mode)
        payload = {
            "scenario": scenario.name,
            "config": asdict(REF_CONFIG),
            "params": {
                "smoothing_window_sec": params.smoothing_window_sec,
                "min_hold_sec": params.min_hold_sec,
                "boundary_margin_bpm": params.boundary_margin_bpm,
                "sustain_sec": params.sustain_sec,
                "cadence_multipliers": {str(k): v for k, v in sorted(params.cadence_multipliers.items())},
            },
            "mode": mode_payload(mode),
            "bands": [{"id": b.id, "low_bpm": b.low_bpm, "high_bpm": b.high_bpm} for b in bands],
            "decisions": [
                {"t": d.t, "zone": d.zone, "raw_zone": d.raw_zone, "smoothed_hr": d.smoothed_hr,
                 "band": d.target_band.id, "did_switch": d.did_switch}
                for d in decisions
            ],
        }
        name = f"{scenario.name}__{mode_payload(mode)['type']}.json"
        with open(ROOT / "expected" / name, "w") as f:
            json.dump(payload, f, ensure_ascii=False, indent=1)
        n_sw = sum(d.did_switch for d in decisions[1:])
        print(f"{name:45} 샘플 {len(decisions):4}  전환 {n_sw}")


if __name__ == "__main__":
    main()
