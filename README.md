# BpmRun — 맞춤형 러닝 DJ 🏃‍♂️🎧

달리는 동안 **심박수에 맞춰 BPM이 맞는 Spotify 플레이리스트로 자동 전환**해 주는 애플워치 + 아이폰 앱입니다.
숭실대학교 「AI 바이브 코딩 활용 프로그램 만들기」 기말 프로젝트로 만들었습니다.

- 심박이 오르면 더 빠른 노래로, 내려가면 더 느린 노래로 바뀝니다.
- 곡을 중간에 끊지 않고, 지금 곡이 끝나면 다음 곡을 새 구간에서 이어 줍니다.
- 심박이 경계선에서 흔들려도 노래가 왔다 갔다 하지 않도록 여유값(3bpm)과 지속 조건(45초)을 둡니다.

---

## 어떻게 동작하나요

```
[애플워치] 운동 세션(HealthKit) → 5초마다 심박수
          → 선곡 엔진: 45초 평균 → 심박 존(Z1~Z5) 판단 → 목표 BPM 구간 결정
          → Spotify Web API: 그 구간의 플레이리스트 곡을 다음 곡으로 예약
              ↓ WatchConnectivity (화면·기록용)
[아이폰]  로그인 · 설정 · 플레이리스트 연결 · 러닝 기록 보기
```

- **러닝 중에는 워치가 선곡과 재생 제어를 모두 합니다.** 운동 세션 덕분에 손목을 내려도 워치 앱이 계속 돌아갑니다.
- 음악 재생은 Spotify 앱이 하고, BpmRun은 "어떤 플레이리스트를 틀지"만 정합니다.
- 곡 BPM은 Spotify API로 알 수 없어서(2024년 11월부터 신규 앱에 차단), **사용자가 BPM 구간별로 직접 만든 플레이리스트 5개**를 씁니다.

| 단계 | 이름 | 기본 케이던스 대비 |
|---|---|---|
| 1 | 워밍업 | ×0.88 |
| 2 | 가볍게 | ×0.94 |
| 3 | 기본 페이스 | ×1.00 |
| 4 | 빠르게 | ×1.05 |
| 5 | 전력 질주 | ×1.10 |

예: 평소 케이던스 165spm → 142–150 / 151–160 / 161–169 / 170–177 / 178–185 BPM

---

## 기술 스택

- **Swift / SwiftUI**, async-await — iOS 17+, watchOS 26.6+
- **HealthKit** `HKWorkoutSession` — 워치에서 실시간 심박수
- **WatchConnectivity** — 워치 ↔ 아이폰 설정·기록 전달
- **Spotify Web API + PKCE 로그인** (SDK 미사용), 토큰은 Keychain에 저장
- **Swift Package Manager**만 사용 (외부 라이브러리 없음)
- **Python 3** (표준 라이브러리만) — 선곡 로직 프로토타입, 파라미터 확정과 Swift 대조 기준

## 폴더 구조

```
Packages/BpmCore/     선곡 엔진·재생 전환 로직 (Foundation만 사용 → Mac에서 swift test 가능)
Packages/BpmSpotify/  Spotify 연동 (Spotify 코드는 여기에만)
BpmRun/               Xcode 프로젝트 (아이폰 앱 + 워치 앱)
prototype/            Python 선곡 로직 프로토타입
fixtures/             Python이 만든 시나리오·기대 결과 (Swift와 결과가 같은지 비교)
scripts/              .env → Secrets.swift 생성 스크립트
```

---

## 체험해 보기

### 방법 A. 선곡 로직만 돌려 보기 (누구나, 1분)

Mac/Windows/Linux 어디서나 Python 3만 있으면 됩니다. 설치할 패키지는 없습니다.

```bash
cd prototype
python3 sweep.py                                   # 시나리오별 전환 결과 보기
python3 -m unittest discover -s tests -t .         # 테스트
```

가짜 심박 시나리오 5종(30분 표준 러닝, 경계 진동, 급변, 인터벌, 계단식 상승)에서
노래 구간이 언제, 몇 번 바뀌는지 확인할 수 있습니다.

### 방법 B. 앱 직접 설치하기 (iOS 개발 경험자용)

#### 준비물

- Mac + Xcode 27.2 이상
- 아이폰 (애플워치가 없으면 아이폰의 **시뮬레이션 모드**로만 체험)
- Apple ID (무료 계정이면 설치 후 7일 동안 사용 가능)
- **Spotify Premium** 계정 (재생 제어에 필요)

#### 1) Spotify 개발자 앱 만들기

1. [Spotify for Developers 대시보드](https://developer.spotify.com/dashboard)에서 앱을 만듭니다.
2. **Redirect URI**에 `bpmrun://callback`을 추가하고, API는 **Web API**를 선택합니다.
3. 개발 모드 앱은 **User Management에 등록한 사용자만** 쓸 수 있습니다. 본인 계정을 등록하세요.

#### 2) Client ID 넣기

```bash
cp .env.example .env          # 그다음 .env에 Client ID와 Redirect URI를 적습니다
sh scripts/generate-secrets.sh
```

`.env`와 생성된 `Secrets.swift`는 git에 올라가지 않습니다. 절대 커밋하지 마세요.

#### 3) Xcode에서 서명 바꾸기

`BpmRun/BpmRun.xcodeproj`를 열고 두 타겟(**BpmRun**, **BpmRun Watch App**) 모두
Signing & Capabilities에서 본인 Team을 선택한 뒤 번들 ID를 바꿉니다.

- 아이폰: `com.<내아이디>.BpmRun`
- 워치: `com.<내아이디>.BpmRun.watchkitapp`
- 워치 타겟 Build Settings의 `WKCompanionAppBundleIdentifier`도 아이폰 번들 ID와 같게 바꿉니다.

아이폰(과 워치)을 연결하고 실행하면 설치됩니다.

#### 4) BPM 플레이리스트 만들기

앱의 설정 화면에 표시되는 BPM 구간 5개에 맞춰 Spotify에서 플레이리스트를 **직접** 만듭니다.
그다음 앱의 플레이리스트 화면에서 구간마다 하나씩 연결합니다.

- **내가 만든 플레이리스트(또는 공동작업)만** 연결할 수 있습니다. 팔로우한 남의 플레이리스트는 Spotify 정책상 읽을 수 없습니다.

#### 5) 달리기

- **애플워치**: 아이폰 Spotify를 재생 중으로 두고(이어폰 연결), 워치 앱에서 시작을 누르고 달립니다.
- **시뮬레이션**: 아이폰 앱의 시뮬레이션 화면에서 가짜 30분 러닝 심박으로 선곡이 어떻게 바뀌는지 볼 수 있습니다. 시뮬레이션은 기록에 저장되지 않습니다.

---

## 테스트

```bash
cd Packages/BpmCore && swift test       # 선곡 엔진·재생 전환
cd Packages/BpmSpotify && swift test    # Spotify 연동 (가짜 네트워크)
cd prototype && python3 -m unittest discover -s tests -t .
```

통과 기준 예시: 30분 표준 러닝에서 전환 5~10회, 경계에서 심박이 흔들릴 때 전환 2회 이하,
심박 급변 시 2분 안에 전환. 모든 시나리오에서 Python과 Swift의 결정이 샘플 단위로 같아야 합니다.

## 한계

- **Spotify 개발 모드 제한**: 앱 하나당 등록된 소수의 사용자만 쓸 수 있어 일반 배포는 어렵습니다.
- 곡 BPM을 자동으로 알 수 없어 플레이리스트를 직접 만들어야 합니다.
- 템포를 바꾸거나 곡을 섞지는 않습니다. 플레이리스트를 고르는 것까지만 합니다.
- 워치 앱의 실제 심박 처리는 실기기 러닝으로만 검증할 수 있습니다.

## 만든 사람

김경현 · 숭실대학교 벤처중소기업학과
기획·설계·검증 기준은 직접 정하고, 구현은 Claude Code와 함께 했습니다.
