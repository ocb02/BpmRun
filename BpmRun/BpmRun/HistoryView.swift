import BpmCore
import Charts
import SwiftUI

/// 러닝 기록 목록. 누르면 그 러닝의 '노래 전환 기록'(심박수 선 위에 노래가 바뀐 지점)을 연다.
///
/// - 지난 러닝: 워치로 달린 러닝들. 한 건씩 파일에 저장돼 앱을 다시 켜도 남는다 (발표 시연용)
/// - 시뮬레이션 / 지금 러닝: 메모리에만 있는 기록. 맨 위에 따로 보여준다
struct HistoryView: View {
    @Environment(AppModel.self) private var model

    enum Route: Hashable { case live, saved(Date) }

    var body: some View {
        NavigationStack {
            List {
                if let live = model.liveRecord, !live.isEmpty {
                    Section {
                        NavigationLink(value: Route.live) {
                            RunRow(title: model.isRunning ? "\(liveTitle) · 진행 중" : liveTitle, record: live)
                        }
                    }
                    .listRowBackground(Theme.card)
                }
                if !model.savedRuns.isEmpty {
                    Section("지난 러닝") {
                        ForEach(model.savedRuns) { run in
                            NavigationLink(value: Route.saved(run.id)) {
                                RunRow(title: run.startDate.runDateText, record: run)
                            }
                        }
                    }
                    .listRowBackground(Theme.card)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .overlay {
                if isEmpty {
                    Text("워치로 러닝하거나 시뮬레이션을 시작하면 여기에 기록돼요.")
                        .foregroundStyle(Theme.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 40)
                }
            }
            .navigationTitle("러닝 기록")
            .navigationDestination(for: Route.self) { route in
                RunDetailScreen(route: route)
            }
        }
    }

    private var isEmpty: Bool {
        model.savedRuns.isEmpty && (model.liveRecord?.isEmpty ?? true)
    }

    private var liveTitle: String { model.isWatchRun ? "지금 러닝" : "시뮬레이션" }
}

/// 목록 한 줄: 날짜 · 시간 · 거리 · 평균 페이스.
private struct RunRow: View {
    let title: String
    let record: RunRecord

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.body.weight(.semibold)).foregroundStyle(Theme.text)
            Text("\(record.exerciseSec.clockText) · \(record.distanceText) · \(record.paceText)")
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(Theme.secondary)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

/// 러닝 하나의 '노래 전환 기록' 화면. 진행 중인 기록은 들어오는 대로 갱신된다.
private struct RunDetailScreen: View {
    @Environment(AppModel.self) private var model
    let route: HistoryView.Route

    var body: some View {
        ScrollView {
            if let record, !record.isEmpty {
                RunRecordDetail(record: record, isSaved: isSaved, newestFirst: !isSaved)
                    .padding(.horizontal, 20)
            } else {
                Text("기록이 없어요.")
                    .foregroundStyle(Theme.secondary)
                    .frame(maxWidth: .infinity, minHeight: 200)
            }
        }
        .background(Theme.background)
        .navigationTitle("노래 전환 기록")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var isSaved: Bool { route != .live }

    private var record: RunRecord? {
        switch route {
        case .live: model.liveRecord
        case let .saved(id): model.savedRuns.first { $0.id == id }
        }
    }
}

/// 기록 하나: 요약 · 그래프 · 바뀐 지점 목록.
private struct RunRecordDetail: View {
    let record: RunRecord
    /// 저장된 실제 러닝이면 날짜를 함께 보여준다.
    let isSaved: Bool
    /// 진행 중인 기록은 최근 전환이 위로, 지난 기록은 시간 순서대로.
    let newestFirst: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if isSaved {
                Text(record.startDate.runDateText)
                    .font(.subheadline)
                    .foregroundStyle(Theme.secondary)
            }
            stats
            chart
            if !record.switches.isEmpty {
                list
                Text(record.manualSkipCount > 0
                     ? "오른쪽 = 바뀐 노래 구간과 BPM · 직접 넘김 = 워치에서 다음 곡을 누른 곳 (\(record.manualSkipCount)곡)"
                     : "오른쪽 = 바뀐 노래 구간과 BPM")
                    .font(.caption)
                    .foregroundStyle(Theme.secondary)
            }
        }
    }

    /// 상단 요약: 시간 · 거리 · 평균 페이스 · 노래 전환 횟수(선곡 엔진이 바꾼 것만). 거리를 모르면(시뮬레이션) "—".
    private var stats: some View {
        HStack(alignment: .top, spacing: 8) {
            StatTile(label: "시간", value: record.exerciseSec.clockText, unit: nil)
            StatTile(label: "거리", value: record.pace?.distanceText ?? "—", unit: record.pace == nil ? nil : "km")
            StatTile(label: "평균 페이스", value: record.pace?.paceText ?? "—", unit: record.pace == nil ? nil : "/km")
            StatTile(label: "노래 전환", value: "\(record.automaticSwitchCount)", unit: "번")
        }
        .padding(16)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 20))
    }

    /// 실제 러닝은 80 아래·190 위로 나갈 수 있어 그때만 범위를 넓힌다.
    private var yDomain: ClosedRange<Double> {
        let rates = record.samples.map(\.heartRate)
        let low = min(80, (rates.min() ?? 80) - 5)
        let high = max(190, (rates.max() ?? 190) + 5)
        return low...high
    }

    private var chart: some View {
        Chart {
            ForEach(Array(record.switches.enumerated()), id: \.offset) { _, change in
                // 직접 넘긴 곡은 회색 점선으로 구분한다
                RuleMark(x: .value("시간", change.elapsedSec / 60))
                    .foregroundStyle(change.isManual ? Theme.secondary.opacity(0.6) : Theme.music.opacity(0.7))
                    .lineStyle(StrokeStyle(lineWidth: 1.5, dash: change.isManual ? [1, 3] : [3, 4]))
            }
            ForEach(Array(record.samples.enumerated()), id: \.offset) { _, sample in
                LineMark(x: .value("시간", sample.elapsedSec / 60), y: .value("심박수", sample.heartRate))
                    .foregroundStyle(Theme.heart)
                    .lineStyle(StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
            }
        }
        .chartYScale(domain: yDomain)
        .chartXAxisLabel("분")
        .frame(height: 180)
        .padding(16)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 20))
        .accessibilityLabel("심박수 변화와 노래가 바뀐 지점")
    }

    private var list: some View {
        let switches = newestFirst ? Array(record.switches.reversed()) : record.switches
        return VStack(spacing: 0) {
            ForEach(Array(switches.enumerated()), id: \.offset) { index, change in
                HStack(spacing: 14) {
                    Text(change.elapsedSec.clockText)
                        .font(.body.monospacedDigit())
                        .foregroundStyle(Theme.secondary)
                        .frame(width: 52, alignment: .leading)
                    Text("심박 \(Int(change.heartRate))").foregroundStyle(Theme.text)
                    if change.isManual {
                        Label("직접 넘김", systemImage: "forward.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Theme.secondary)
                    }
                    Spacer()
                    if let name = BpmBand.name(forID: change.bandID) {
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(name).font(.body.bold()).foregroundStyle(Theme.music)
                            Text(change.bandRange).font(.caption.monospacedDigit()).foregroundStyle(Theme.secondary)
                        }
                    } else {
                        Text(change.bandRange).font(.body.bold().monospacedDigit()).foregroundStyle(Theme.music)
                    }
                }
                .padding(.vertical, 12)
                .accessibilityElement(children: .combine)
                if index < switches.count - 1 {
                    Divider().overlay(Theme.line)
                }
            }
        }
    }
}

/// 요약 숫자 하나.
private struct StatTile: View {
    let label: String
    let value: String
    let unit: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption).foregroundStyle(Theme.secondary).lineLimit(1)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value).font(Theme.number(20)).foregroundStyle(Theme.text)
                if let unit {
                    Text(unit).font(.caption2.weight(.medium)).foregroundStyle(Theme.secondary)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

private extension RunRecord {
    /// 목록용 거리. 시뮬레이션은 "—".
    var distanceText: String { pace.map { "\($0.distanceText) km" } ?? "거리 —" }
    /// 목록용 평균 페이스. 시뮬레이션은 "—".
    var paceText: String { pace.map { "\($0.paceText)/km" } ?? "페이스 —" }
}

private extension Date {
    /// "12월 1일 (월) 오후 7:30"
    var runDateText: String {
        formatted(.dateTime.month().day().weekday().hour().minute().locale(Locale(identifier: "ko_KR")))
    }
}
