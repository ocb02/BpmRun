# 선곡 로직 Python 프로토타입 (1주차)

목표는 기능이 아니라 **파라미터 확정**과 **Swift 대조 기준 만들기**다. 표준 라이브러리만 쓴다.

```bash
python3 -m unittest discover -s tests -t .   # 테스트
python3 sweep.py                             # 파라미터 스윕 (시드 10종)
python3 export_fixtures.py                   # ../fixtures/ 에 Swift 대조용 데이터 내보내기
```

| 파일 | 내용 |
|---|---|
| `bpm_proto/model.py` | 존·밴드·파라미터·모드 타입 |
| `bpm_proto/engine.py` | `SelectionEngine` — 스무딩 → 존 → 히스테리시스 → 모드별 밴드 |
| `bpm_proto/scenarios.py` | 가짜 심박수 시나리오 5종 — 계단식 상승은 2026-12-03 추가 (1차 지연 30초 + 잡음 ±2, 5초 간격) |
| `bpm_proto/evaluate.py` | 통과 기준 계산 |

Swift로 옮길 때 지킬 것: 반올림은 `round_half_up`(= Swift `.rounded()`), 이동평균 창은 `t > 현재 - 창` 샘플만 포함, 합은 샘플 순서대로.
