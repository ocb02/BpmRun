import BpmCore
import SwiftUI

/// 목업(https://claude.ai/artifact/CcDTAUkNg5inSvdXN6nWGx)의 워치 색. 아이폰 Theme와 같은 값.
enum WatchTheme {
    static let card = Color(red: 0x1F / 255, green: 0x22 / 255, blue: 0x29 / 255)
    static let secondary = Color(red: 0x9B / 255, green: 0xA1 / 255, blue: 0xAC / 255)
    static let tertiary = Color(red: 0xC9 / 255, green: 0xCD / 255, blue: 0xD4 / 255)
    static let heart = Color(red: 0xFF / 255, green: 0x6B / 255, blue: 0x6B / 255)
    static let music = Color(red: 0x5A / 255, green: 0xA9 / 255, blue: 0xFF / 255)
    static let onAccent = Color(red: 0x0E / 255, green: 0x0F / 255, blue: 0x12 / 255)
}

struct ContentView: View {
    @Environment(WorkoutManager.self) private var workout

    var body: some View {
        switch workout.phase {
        case .idle, .starting:
            StartView()
        case .running, .paused, .ending:
            RunPager()
        }
    }
}

/// 시작 화면: 버튼 하나.
struct StartView: View {
    @Environment(WorkoutManager.self) private var workout

    var body: some View {
        VStack(spacing: 12) {
            Button {
                Task { await workout.start() }
            } label: {
                Group {
                    if workout.phase == .starting {
                        ProgressView().tint(WatchTheme.onAccent)
                    } else {
                        Text("시작").font(.title3.bold())
                    }
                }
                .frame(width: 110, height: 110)
                .foregroundStyle(WatchTheme.onAccent)
                .background(WatchTheme.heart, in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(workout.phase == .starting)
            .accessibilityLabel("러닝 시작")

            Text(workout.errorMessage ?? "심박수에 맞춰 노래를 골라요")
                .font(.caption2)
                .foregroundStyle(workout.errorMessage == nil ? WatchTheme.secondary : WatchTheme.heart)
                .multilineTextAlignment(.center)
        }
    }
}

/// 러닝 중: 러닝 화면 → 음악 조작 → 일시정지·종료 (왼쪽으로 넘긴다).
struct RunPager: View {
    @State private var page = 0

    var body: some View {
        TabView(selection: $page) {
            RunView().tag(0)
            MusicView().tag(1)
            ControlsView(onDone: { page = 0 }).tag(2)
        }
        .tabViewStyle(.page)
    }
}

/// 러닝 중 화면: 경과 시간, 심박수, 거리·평균 페이스, 지금 노래.
struct RunView: View {
    @Environment(WorkoutManager.self) private var workout

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                Text(clock(workout.elapsedTime))
                    .font(.system(size: 16, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(workout.phase == .paused ? WatchTheme.heart : WatchTheme.secondary)
            }
            .accessibilityLabel("경과 시간")

            HStack(spacing: 6) {
                Image(systemName: "heart.fill").foregroundStyle(WatchTheme.heart).accessibilityHidden(true)
                Text(workout.heartRate.map { "\(Int($0))" } ?? "--")
                    .font(.system(size: 48, weight: .bold, design: .rounded).monospacedDigit())
                    .minimumScaleFactor(0.6)
                    .contentTransition(.numericText())
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("심박수 \(workout.heartRate.map { "\(Int($0))" } ?? "측정 중")")

            // 평균 페이스는 경과 시간이 바뀌므로 1초마다 다시 그린다
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                let stats = RunPace(meters: workout.distanceMeters, seconds: workout.elapsedTime)
                Text("\(stats.distanceText) km · \(stats.paceText)/km")
                    .font(.system(size: 16, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(WatchTheme.tertiary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .accessibilityLabel(stats.accessibilityText)
            }

            Spacer(minLength: 4)

            musicBox
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 4)
    }

    private var musicBox: some View {
        let now = workout.nowPlaying
        return VStack(alignment: .leading, spacing: 2) {
            BandLabel(band: workout.nowBand ?? workout.targetBand)
            Text(subtitle(now))
                .font(.caption2)
                .foregroundStyle(WatchTheme.tertiary)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(WatchTheme.card, in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .combine)
    }

    private func subtitle(_ now: NowPlaying?) -> String {
        if let notice = now?.notice { return notice }
        if let title = now?.title { return title }
        return "재생 준비 중"
    }

    private func clock(_ t: TimeInterval) -> String {
        let s = Int(t)
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
                         : String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// 음악 조작: 지금 곡 + BPM 구간 + ⏮ ⏯ ⏭. 러닝 일시정지와는 따로 동작한다.
/// 다음 곡은 항상 지금 목표 구간의 다른 곡이 나온다. 볼륨은 이어폰·아이폰으로 조절한다.
struct MusicView: View {
    @Environment(WorkoutManager.self) private var workout

    var body: some View {
        let now = workout.nowPlaying
        let enabled = workout.canControlMusic
        VStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                BandLabel(band: workout.nowBand ?? workout.targetBand)
                Text(now?.title ?? (enabled ? "재생 준비 중" : "음악 없음"))
                    .font(.system(size: 17, weight: .semibold))
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                // 음악을 멈춘 건 ⏯ 버튼이 보여주므로 그때는 안내를 숨긴다
                if let notice = now?.notice, workout.isMusicPlaying != false {
                    Text(notice)
                        .font(.caption2)
                        .foregroundStyle(WatchTheme.tertiary)
                        .lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)

            Spacer(minLength: 0)

            HStack(spacing: 6) {
                sideButton("backward.fill", label: "이전 곡", action: workout.previousTrack)
                playPauseButton
                sideButton("forward.fill", label: "다음 곡", action: workout.nextTrack)
            }
            .disabled(!enabled)
            .opacity(enabled ? 1 : 0.4)
        }
        .padding(.horizontal, 4)
    }

    private var playPauseButton: some View {
        let playing = workout.isMusicPlaying ?? true
        return Button(action: workout.toggleMusic) {
            Image(systemName: playing ? "pause.fill" : "play.fill")
                .font(.system(size: 26, weight: .bold))
                .frame(width: 64, height: 64)
                .foregroundStyle(WatchTheme.onAccent)
                .background(WatchTheme.music, in: Circle())
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(playing ? "음악 일시정지" : "음악 재생")
    }

    private func sideButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Group {
                if workout.isSkipping {
                    ProgressView().tint(WatchTheme.tertiary)
                } else {
                    Image(systemName: symbol).font(.system(size: 20, weight: .bold))
                }
            }
            .frame(width: 52, height: 52)
            .foregroundStyle(WatchTheme.tertiary)
            .background(WatchTheme.card, in: Circle())
        }
        .buttonStyle(.plain)
        .disabled(workout.isSkipping)
        .accessibilityLabel(label)
    }
}

/// 지금 노래 구간: "♪ 기본 페이스 162–168". 이름이 주인공, BPM 범위는 보조.
struct BandLabel: View {
    let band: BpmBand?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Image(systemName: "music.note").foregroundStyle(WatchTheme.music).accessibilityHidden(true)
            if let band {
                Text(band.name ?? "\(band.rangeText) BPM")
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                    .foregroundStyle(WatchTheme.music)
                if band.name != nil {
                    Text(band.rangeText)
                        .font(.system(size: 12, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(WatchTheme.secondary)
                }
            } else {
                Text("노래 고르는 중")
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                    .foregroundStyle(WatchTheme.music)
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(band.map { b in b.name.map { "\($0), \(b.rangeText) BPM" } ?? "\(b.rangeText) BPM" } ?? "노래 고르는 중")
    }
}

/// 일시정지·종료.
struct ControlsView: View {
    @Environment(WorkoutManager.self) private var workout
    let onDone: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            Button {
                workout.togglePause()
                onDone()
            } label: {
                Label(workout.phase == .paused ? "다시 시작" : "일시정지",
                      systemImage: workout.phase == .paused ? "play.fill" : "pause.fill")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .tint(WatchTheme.tertiary)

            Button {
                Task { await workout.end() }
            } label: {
                Label("종료", systemImage: "xmark")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .tint(WatchTheme.heart)
            .disabled(workout.phase == .ending)
        }
    }
}
