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

/// 러닝 중: 왼쪽으로 넘기면 일시정지·종료.
struct RunPager: View {
    @State private var page = 0

    var body: some View {
        TabView(selection: $page) {
            RunView().tag(0)
            ControlsView(onDone: { page = 0 }).tag(1)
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
                let stats = RunStats(meters: workout.distanceMeters, elapsed: workout.elapsedTime)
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
        let range = now?.bandRange ?? workout.targetBand?.rangeText
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Image(systemName: "music.note").foregroundStyle(WatchTheme.music).accessibilityHidden(true)
                Text(range.map { "\($0) BPM" } ?? "노래 고르는 중")
                    .font(.system(size: 15, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(WatchTheme.music)
            }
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

/// 거리·평균 페이스 표시. 평균 페이스 = 경과 시간(일시정지 제외) ÷ 거리.
struct RunStats {
    let meters: Double
    let elapsed: TimeInterval

    /// 너무 짧은 거리로 나누면 페이스가 터무니없이 나오므로 50m부터 보여준다.
    private var secondsPerKm: Int? {
        guard meters >= 50, elapsed > 0 else { return nil }
        let pace = elapsed / (meters / 1000)
        return pace < 60 * 60 ? Int(pace.rounded()) : nil
    }

    var distanceText: String { String(format: "%.2f", meters / 1000) }

    var paceText: String {
        guard let s = secondsPerKm else { return "--'--\"" }
        return String(format: "%d'%02d\"", s / 60, s % 60)
    }

    var accessibilityText: String {
        let distance = "거리 \(distanceText)킬로미터"
        guard let s = secondsPerKm else { return distance + ", 평균 페이스 측정 중" }
        return distance + ", 평균 페이스 킬로미터당 \(s / 60)분 \(s % 60)초"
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
