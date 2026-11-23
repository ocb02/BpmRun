import Charts
import SwiftUI

/// 노래 전환 기록: 심박수 선 위에 노래가 바뀐 지점.
struct HistoryView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if model.heartPoints.isEmpty {
                        Text("시뮬레이션을 시작하면 여기에 기록돼요.")
                            .foregroundStyle(Theme.secondary)
                            .frame(maxWidth: .infinity, minHeight: 200)
                    } else {
                        Text("\(Int(model.elapsedSec / 60))분 · \(model.events.count)번 바뀜")
                            .font(.subheadline)
                            .foregroundStyle(Theme.secondary)
                        chart
                        list
                        Text("오른쪽 숫자 = 바뀐 노래의 BPM")
                            .font(.caption)
                            .foregroundStyle(Theme.secondary)
                    }
                }
                .padding(.horizontal, 20)
            }
            .background(Theme.background)
            .navigationTitle("노래 전환 기록")
        }
    }

    private var chart: some View {
        Chart {
            ForEach(model.events) { event in
                RuleMark(x: .value("시간", event.elapsedSec / 60))
                    .foregroundStyle(Theme.music.opacity(0.7))
                    .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [3, 4]))
            }
            ForEach(model.heartPoints) { point in
                LineMark(x: .value("시간", point.elapsedSec / 60), y: .value("심박수", point.bpm))
                    .foregroundStyle(Theme.heart)
                    .lineStyle(StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
            }
        }
        .chartYScale(domain: 80...190)
        .chartXAxisLabel("분")
        .frame(height: 180)
        .padding(16)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 20))
        .accessibilityLabel("심박수 변화와 노래가 바뀐 지점")
    }

    private var list: some View {
        VStack(spacing: 0) {
            ForEach(model.events) { event in
                HStack(spacing: 14) {
                    Text(event.elapsedSec.clockText)
                        .font(.body.monospacedDigit())
                        .foregroundStyle(Theme.secondary)
                        .frame(width: 52, alignment: .leading)
                    Text("심박 \(event.heartRate)").foregroundStyle(Theme.text)
                    Spacer()
                    Text(event.rangeText).font(.body.bold().monospacedDigit()).foregroundStyle(Theme.music)
                }
                .padding(.vertical, 12)
                .accessibilityElement(children: .combine)
                if event != model.events.last {
                    Divider().overlay(Theme.line)
                }
            }
        }
    }
}
