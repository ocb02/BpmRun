import BpmCore
import SwiftUI

/// 발표 시연 화면: 심박수 → 그에 맞는 노래.
struct SimulationView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model

        ScrollView {
            VStack(spacing: 14) {
                header
                heartCard(heartRate: $model.heartRate)
                Image(systemName: "arrow.down")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Theme.secondary.opacity(0.6))
                    .accessibilityHidden(true)
                musicCard
                if let message = model.statusMessage {
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(Theme.warn)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if !model.canUseSpotify {
                    Text(model.isLoggedIn
                         ? "연결된 플레이리스트가 없어 화면만 동작해요. 설정에서 연결하세요."
                         : "Spotify에 연결되지 않아 화면만 동작해요. 설정에서 연결하세요.")
                        .font(.footnote)
                        .foregroundStyle(Theme.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if model.isRunning && !model.isWatchRun {
                    Button("시뮬레이션 끝내기") { Task { await model.stop() } }
                        .font(.subheadline)
                        .foregroundStyle(Theme.secondary)
                        .frame(minHeight: 44)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .background(Theme.background)
    }

    private var header: some View {
        HStack {
            if model.isWatchRun {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.isWatchPaused ? "일시정지" : "워치로 러닝 중")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(model.isWatchPaused ? Theme.heart : Theme.secondary)
                    Text(model.elapsedSec.clockText).font(Theme.number(32))
                }
            } else {
                Text("시뮬레이션").font(.title.bold())
            }
            Spacer()
            StatusPill(text: model.isLoggedIn ? "Spotify 연결됨" : "Spotify 미연결",
                       color: model.isLoggedIn ? Theme.ok : Theme.secondary)
        }
        .foregroundStyle(Theme.text)
    }

    private func heartCard(heartRate: Binding<Double>) -> some View {
        Card {
            CardLabel(title: "심박수", systemImage: "heart.fill", tint: Theme.heart)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("\(Int(model.heartRate))")
                    .font(Theme.number(96))
                    .contentTransition(.numericText())
                    .animation(.snappy, value: Int(model.heartRate))
                Text("회/분").font(.callout.weight(.medium)).foregroundStyle(Theme.secondary)
            }
            .foregroundStyle(Theme.text)
            .accessibilityElement(children: .combine)

            if !model.isWatchRun {
                simulationControls(heartRate: heartRate)
            }
        }
    }

    @ViewBuilder
    private func simulationControls(heartRate: Binding<Double>) -> some View {
            Slider(value: heartRate, in: 90...185, step: 1) { editing in
                if editing && !model.isRunning { Task { await model.start() } }
            }
            .accessibilityLabel("심박수 조절")
            .disabled(model.isAutoPlaying)

            HStack(spacing: 8) {
                Button { Task { await model.toggleAutoPlay() } } label: {
                    Text(model.isAutoPlaying ? "정지" : "자동 재생")
                        .font(.body.bold())
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .foregroundStyle(Theme.background)
                        .background(Theme.text, in: RoundedRectangle(cornerRadius: 12))
                }
                Button { Task { await model.skipToTarget() } } label: {
                    Text("다음 곡으로")
                        .font(.body.bold())
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .foregroundStyle(Theme.text)
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.line))
                }
            }
            .buttonStyle(.plain)
    }

    private var musicCard: some View {
        Card {
            CardLabel(title: "지금 재생", systemImage: "music.note", tint: Theme.music)
            VStack(alignment: .leading, spacing: 4) {
                Text(model.nowPlayingTitle ?? titlePlaceholder)
                    .font(.title3.bold())
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
            }
            if let band = model.nowPlayingBand {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(band.rangeText).font(Theme.number(40)).foregroundStyle(Theme.music)
                    Text("BPM 노래").font(.subheadline.weight(.medium)).foregroundStyle(Theme.secondary)
                }
                .accessibilityElement(children: .combine)
            }
            if let progress = model.playbackProgress {
                ProgressView(value: progress)
                    .tint(Theme.text)
                    .accessibilityLabel("곡 진행")
            }
            Divider().overlay(Theme.line)
            HStack(alignment: .firstTextBaseline) {
                Text("다음 곡").foregroundStyle(Theme.secondary)
                Spacer()
                Text(nextText)
                    .fontWeight(.bold)
                    .foregroundStyle(isChanging ? Theme.music : Theme.tertiary)
                    .multilineTextAlignment(.trailing)
            }
            .font(.subheadline)
        }
    }

    private var titlePlaceholder: String {
        if !model.isRunning { return "시작하면 노래가 나와요" }
        return model.canUseSpotify ? "재생 준비 중" : "화면 미리보기 (노래 없음)"
    }

    private var isChanging: Bool {
        guard let target = model.targetBand, let playing = model.nowPlayingBand else { return false }
        return target.id != playing.id
    }

    private var nextText: String {
        guard let target = model.targetBand else { return "—" }
        return isChanging ? "\(target.rangeText) BPM 노래로 바뀜" : "지금 템포 그대로"
    }
}
