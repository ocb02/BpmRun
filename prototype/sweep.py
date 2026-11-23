"""파라미터 스윕: 잡음 시드 10종 모두에서 통과 기준을 만족하는 조합을 찾는다.

    python3 sweep.py
"""

from itertools import product

from bpm_proto.evaluate import evaluate
from bpm_proto.model import SelectionParams

WINDOWS = (30, 45, 60)
HOLDS = (120, 150, 180, 240)
MARGINS = (2, 3, 4, 5)
SUSTAINS = (30, 45, 60)
SEEDS = range(10)
INITIAL = (45, 180, 3, 45)


def main() -> None:
    rows = []
    for w, h, m, s in product(WINDOWS, HOLDS, MARGINS, SUSTAINS):
        p = SelectionParams(smoothing_window_sec=w, min_hold_sec=h, boundary_margin_bpm=m, sustain_sec=s)
        reports = [evaluate(p, k) for k in SEEDS]
        passed = sum(r.all_ok for r in reports)
        sw = [r.standard_switches for r in reports]
        osc = max(r.oscillation_switches for r in reports)
        react = [r.sudden_reaction_sec for r in reports if r.sudden_reaction_sec is not None]
        rows.append(((w, h, m, s), passed, min(sw), max(sw), osc, max(react) if react else None))

    ok = [r for r in rows if r[1] == len(SEEDS)]
    print(f"조합 {len(rows)}개 중 시드 {len(SEEDS)}종 전부 통과: {len(ok)}개\n")
    print("window hold margin sustain | 표준전환(최소~최대) 경계진동(최대) 급변반응(최대초)")
    for (w, h, m, s), _, lo, hi, osc, react in ok:
        mark = "  ← 초기값" if (w, h, m, s) == INITIAL else ""
        print(f"{w:6} {h:4} {m:6} {s:7} | {lo:2}~{hi:<2} {osc:14} {react:14.0f}{mark}")

    init = next(r for r in rows if r[0] == INITIAL)
    print(f"\n초기값 {INITIAL}: 시드 {init[1]}/{len(SEEDS)} 통과")


if __name__ == "__main__":
    main()
