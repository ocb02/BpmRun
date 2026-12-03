# BpmRun

러너의 실시간 심박수에 맞춰 BPM이 맞는 Spotify 플레이리스트를 자동으로 전환해주는
애플워치 + 아이폰 앱. 대학 수업 기말 발표용 프로젝트.

기획·설계·의사결정 원본은 Obsidian 볼트 `프로젝트/bpm프로젝트/`에 있다.
구현 기준은 `설계/구현명세.md`. 이 파일은 그 요약이다.

## 저장소 구성

```
CLAUDE.md
scripts/              ← generate-secrets.sh: .env → BpmRun/BpmRun/Secrets.swift (Spotify Client ID)
prototype/            ← 1주차 Python 선곡 로직 프로토타입 (파라미터 확정용, 표준 라이브러리만)
fixtures/             ← Python이 내보낸 시나리오 CSV + 기대 결정 JSON. Swift 대조 기준
Packages/BpmCore/     ← 플랫폼 독립 Swift Package (선곡 엔진·재생 전환 코디네이터·프로토콜). Foundation만 import
Packages/BpmSpotify/  ← Spotify Web API 연동 (PKCE·토큰·엔드포인트·PlaybackController 구현). Spotify 코드는 여기만
BpmRun/               ← Xcode 프로젝트 (Xcode 27.2로 생성)
  BpmRun.xcodeproj/   ← project.xcproj는 Xcode 27의 텍스트 형식. 타겟·패키지·Capabilities는 Xcode GUI로 바꾼다
  BpmRun/             ← 아이폰 앱 타겟 소스 (폴더 동기화 — 파일을 넣으면 자동 포함)
                         AppModel(상태) · SimulationView · HistoryView · SettingsView · PlaylistMappingView · Theme
                         PhoneWatchBridge(워치 통신)
                         Secrets.swift ← scripts/generate-secrets.sh 가 .env로 생성. git 제외
  BpmRun Watch App/   ← 워치 앱 타겟 소스 (폴더 동기화)
                         WorkoutProvider(HKWorkoutSession) · WorkoutManager(엔진) · WatchBridge · ContentView(시작·러닝·조작)
```

번들 ID: `com.gimgyeonghyeon.BpmRun` (워치: `.watchkitapp`). 서명: 무료 Personal Team, 자동 서명.
무료 계정이라 기기 설치는 7일마다 만료된다 — 발표 1~2일 전 반드시 재설치.

## 핵심 구조

워치 앱이 `HKWorkoutSession`의 주인이 되어 심박수를 5초 간격으로 직접 받는다.
**러닝 중에는 워치가 선곡과 Spotify 제어를 모두 한다.** 운동 세션 덕분에 손목을 내려도 워치 앱이 계속 돌기 때문이다.
아이폰 앱은 로그인·설정·플레이리스트 연결·기록 표시만 맡고, 러닝 중에는 꺼져 있어도 된다 (리스크 R11 해결).

```
[워치] HKWorkoutSession → 심박수 → SelectionEngine → PlaybackCoordinator → Spotify Web API
       (인터넷은 셀룰러가 없으면 근처 아이폰 연결을 시스템이 빌려 씀)
   ↓ WatchConnectivity (화면·기록용: 시작·선곡 결과·지금 노래·종료)
[폰] 화면·기록 표시
   ↑ 러닝 전: 설정(최고 심박수·걸음 수·밴드+플레이리스트·Client ID), Spotify 토큰

[Spotify 앱] 재생 (보통 아이폰 Spotify + 이어폰. Web API는 지금 재생 중인 기기를 제어)

시뮬레이션 모드: [폰] SimulatedProvider → SelectionEngine → PlaybackCoordinator → Spotify (폰이 직접)
```

### Spotify 토큰 공유
- 아이폰·워치 모두 `SyncingTokenStore`(Keychain 기반)를 쓴다. 이 기기에서 저장(로그인·갱신)되면 상대에게
  transferUserInfo로 보내고, 받은 쪽은 만료가 더 늦을 때만 받는다 (`adopt`). 로그아웃은 빈 Data
- 워치 폴링은 적응형 (`adaptivePolling`): 최대 30초 쉬고, 곡이 끝날 무렵이면 곡이 바뀐 직후에 깨어난다

## 설계 원칙

1. **선곡 로직은 `Packages/BpmCore`에만 둔다.** 플랫폼 독립 Swift Package.
   `Foundation`만 import한다. HealthKit·WatchKit·UIKit을 import하지 않는다.
   이유: `swift test`로 Mac에서 검증 가능해야 한다. 실기기 없이 로직을 고칠 수 있어야 한다.
2. **오디오를 직접 다루지 않는다.** 재생·디코딩은 Spotify 앱이 한다.
   우리는 "이 플레이리스트 틀어줘"만 요청한다. 템포 조정·믹싱은 하지 않는다.
3. **심박수 공급자는 프로토콜로 추상화한다.** `HeartRateProvider`.
   `SimulatedProvider`(발표 시연용)와 `WorkoutProvider`(실제)가 같은 인터페이스를 쓴다.
4. **Spotify 전용 코드를 퍼뜨리지 않는다.** `PlaybackController` 프로토콜 뒤에 둔다.
   Spotify API 정책이 자주 바뀌므로 교체 가능해야 한다.
5. **파라미터를 하드코딩하지 않는다.** `SelectionParams`로 주입한다.
6. **선곡 엔진을 바꾸면 Python 프로토타입도 같이 바꾼다.** `prototype/export_fixtures.py`로
   `fixtures/`를 다시 만들고, Swift 대조 테스트가 통과해야 한다. 두 구현이 갈라지면 안 된다.

## 기술 스택

- Swift / SwiftUI, async-await (콜백 혼용 금지)
- 앱 배포 대상: **iOS 17.0 / watchOS 26.6** (실기기: iPhone 15 = iOS 26.6.2, Apple Watch Series 7 = watchOS 26.6.1).
  Xcode 27.2 템플릿 기본값 27.2로 두면 실기기에 설치되지 않는다. 패키지는 iOS 17 / watchOS 10부터 지원
  - Apple Watch Series 7이 watchOS 27을 받지 못할 수 있으니 watchOS 26 API 안에서 작성한다
- 프로젝트 설정 (2026-11-23, Xcode GUI로 설정 완료)
  - 패키지: BpmSpotify → 아이폰 타겟 (BpmCore는 의존성으로 함께 import 가능), BpmCore → 워치 타겟
  - 워치: HealthKit (`BpmRun Watch App/BpmRun Watch App.entitlements`), `WKBackgroundModes = workout-processing` (`BpmRun-Watch-App-Info.plist`)
  - 아이폰: URL 스킴 `bpmrun` (`BpmRun/Info.plist`) — Spotify 로그인 콜백
  - HealthKit 사용 목적 문구는 워치·아이폰 Info.plist 모두에 있다 (없으면 권한 요청 시 크래시)
- 워치 ↔ 아이폰 (`BpmCore/WatchMessages.swift`)
  - 아이폰 → 워치: `RunSettings`(최고 심박수·걸음 수·밴드+플레이리스트·Client ID)를 applicationContext로, 토큰은 transferUserInfo로
  - 워치 → 아이폰: `WatchToPhone`(시작·선곡 결과·지금 노래·일시정지·종료·러닝 기록). 화면·기록용일 뿐 제어하지 않는다
  - 러닝 기록(`BpmCore/RunRecord.swift`): 워치가 5초 간격 심박수 + 전환 지점을 모아 종료 시 통째로 보낸다.
    종료 시 운동 세션의 거리·운동 시간(일시정지 제외)도 담는다. 평균 페이스 = 운동 시간 ÷ 거리 (`RunPace`, 워치 화면과 공용)
    아이폰은 러닝마다 `Application Support/BpmRun/runs/run-<시작 ms>.json`으로 쌓아 '기록' 탭 목록에 보여준다.
    예전 `last-run.json`은 처음 불러올 때 목록으로 옮긴다.
    시뮬레이션은 저장하지 않고(리허설이 실제 기록에 섞이지 않게, 거리는 "—"), 1분 미만 러닝·중복 도착은 무시한다
  - 러닝 중 Spotify 제어는 워치만 한다. 아이폰이 Spotify를 부르는 건 시뮬레이션 모드뿐
- 의존성: Swift Package Manager만. CocoaPods 쓰지 않는다
- Spotify: **Web API 직접 호출 + PKCE**. iOS SDK는 쓰지 않는다

## Spotify 제약 (중요)

- `GET /audio-features`, `GET /audio-analysis`, `GET /recommendations`는
  **2024년 11월부터 신규 앱에 차단됐다 (403).** 호출 코드를 작성하지 말 것.
  곡 BPM은 사용자가 미리 만든 플레이리스트로 대체한다.
- 사용 가능: `/me/player/play`(본문 없음 = 재개), `/me/player/queue`, `/me/player`, `/me/player/shuffle`,
  `/me/player/next`, `/me/player/previous`, `/me/player/pause`,
  `/me/player/devices`, `/me/playlists`, `/playlists/{id}/items`, `/me`
- 재생 제어는 Premium 계정 + 활성 기기 필요
- `GET /me/player` 폴링은 5~10초 간격. 429 시 `Retry-After` 준수, 지수 백오프
- 곡 중간에 `play`로 끊지 않는다. 목표 밴드가 컨텍스트와 다르면 **지금 곡이 재생되는 동안 아무 때나** 다음 곡을 큐에 예약한다 (`PlaybackCoordinator`)
  - 예전에는 곡 끝 20초 전에 넣었는데, 실기기에서 워치 요청이 느려 그 구간을 매번 놓쳤다 (2026-11-24)
  - 큐에 넣은 곡이 끝나면 원래 컨텍스트로 돌아가므로, 목표 밴드가 컨텍스트와 다른 동안은 곡마다 한 곡씩 넣는다
- 2026-02 개발 모드 변경: 곡 목록은 `GET /playlists/{id}/items` (항목 키 `item`).
  **내가 소유하거나 공동작업하는 플레이리스트만** 곡 목록을 읽을 수 있다. 팔로우한 공개 플레이리스트는 403
- `GET /me`의 `product` 필드가 사라졌다 → Premium 여부는 재생 API의 `PREMIUM_REQUIRED` 오류로 판단

## 하지 말 것

- GPS 경로 지도 (`CLLocationManager`, `HKWorkoutRouteBuilder`)
- 플레이리스트 자동 추천, 외부 BPM DB 조회
- 워치 단독 모드 (폰 없이 동작)
- 소셜·공유, 온보딩 튜토리얼, 다국어 (한국어만)
- 차단된 Spotify 엔드포인트 호출
- HealthKit 간접 수신(C안)·BLE 심박 스트랩(B안) 관련 코드 — 기각됨
- 요청하지 않은 기능 추가. 범위를 넓히기 전에 물어볼 것

## 비밀 정보

- `.env`는 절대 커밋하지 않는다. `.env.example`만 커밋한다
- 아이폰 앱은 `BpmRun/BpmRun/Secrets.swift`(git 제외)에서 Client ID를 읽는다. 처음 빌드 전·`.env` 변경 후
  `sh scripts/generate-secrets.sh` 실행. 값을 출력하지 않는다
- 액세스·리프레시 토큰은 Keychain에 저장한다. UserDefaults 금지
- 로그에 토큰을 출력하지 않는다

## 테스트

```bash
cd Packages/BpmCore && swift test                                  # 선곡 엔진·코디네이터
cd Packages/BpmSpotify && swift test                               # Spotify 연동 (가짜 네트워크)
cd prototype && python3 -m unittest discover -s tests -t .         # Python
```

- 통과 기준
  - 30분 표준 러닝 시나리오 → 플레이리스트 전환 5~10회
  - 경계 진동 시나리오 → 전환 2회 이하
  - 급변 시나리오 → 전환까지 2분 이내
  - 계단식 상승 시나리오 → 한 칸씩 끝(Z5)까지, 각 전환이 경계를 넘은 뒤 90초 이내
    (최소 유지 시간 `minHoldSec` 기본값 0 = 3분 룰 삭제, 2026-12-03. 오르내림 방지는 경계 여유값 3bpm·지속 45초)
  - Zone 2 유지 모드 → 심박 상승 시 목표 BPM이 **낮아짐** (엔진 회귀 테스트로만 유지. 앱에서는 쓰지 않음)
  - `fixtures/`의 모든 케이스에서 Swift와 Python의 결정이 샘플 단위로 일치
- `WorkoutProvider`는 실기기 러닝으로만 검증된다.
  시뮬레이터의 심박수는 가짜값이므로 신뢰하지 말 것

## 작업 방식

- 커밋은 기능 단위로 작게
- Xcode GUI 작업(타겟 생성, Capabilities, 서명)은 사람이 한다.
  필요하면 무엇을 설정해야 하는지 알려줄 것
- 빌드는 `xcodebuild`로 확인 가능. 실기기 설치는 사람이 한다
- 화면 확인은 iOS 시뮬레이터(iPhone 18 Pro)로 직접 실행해 스크린샷으로 본다. Spotify 로그인은 사용자 계정이라 하지 않는다
  예: `cd BpmRun && xcodebuild -project BpmRun.xcodeproj -scheme "BpmRun Watch App" -destination "generic/platform=watchOS" CODE_SIGNING_ALLOWED=NO build`
- 앱 타겟은 Swift 5 모드 + 기본 MainActor 격리(Xcode 27 템플릿 기본값). 패키지는 Swift 6 모드
- 파라미터나 설계가 애매하면 추측하지 말고 물어볼 것
