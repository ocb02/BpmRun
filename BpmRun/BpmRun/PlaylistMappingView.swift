import BpmCore
import BpmSpotify
import SwiftUI

/// BPM 구간마다 내 플레이리스트를 하나씩 연결한다.
struct PlaylistMappingView: View {
    @Environment(AppModel.self) private var model
    @State private var pickingIndex: Int?

    /// 같은 곡이 자주 반복되지 않도록 권장하는 최소 곡 수.
    static let recommendedTrackCount = 20

    var body: some View {
        List {
            Section {
                ForEach(Array(model.bands.enumerated()), id: \.offset) { index, band in
                    row(index: index, band: band)
                }
            } header: {
                Text("템포별로 내 플레이리스트를 하나씩 연결하세요.")
                    .textCase(nil)
            } footer: {
                Text("직접 만든 플레이리스트만 연결할 수 있어요.")
            }
            .listRowBackground(Theme.card)
        }
        .scrollContentBackground(.hidden)
        .background(Theme.background)
        .navigationTitle("플레이리스트")
        .refreshable { await model.loadPlaylists() }
        .task { if model.myPlaylists.isEmpty { await model.loadPlaylists() } }
        .sheet(item: $pickingIndex) { index in
            PlaylistPicker(index: index, band: model.bands[index])
        }
    }

    private func row(index: Int, band: BpmBand) -> some View {
        Button {
            pickingIndex = index
        } label: {
            HStack(spacing: 12) {
                // 구간 이름이 주인공, BPM 범위는 보조
                VStack(alignment: .leading, spacing: 2) {
                    Text(band.name ?? band.rangeText)
                        .font(.body.bold())
                        .foregroundStyle(model.mappings[index] == nil ? Theme.secondary : Theme.text)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    if band.name != nil {
                        Text("\(band.rangeText) BPM")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(Theme.secondary)
                    }
                }
                .frame(width: 104, alignment: .leading)
                .accessibilityElement(children: .combine)
                if let choice = model.mappings[index] {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(choice.name).foregroundStyle(Theme.tertiary).lineLimit(1)
                        if let count = choice.trackCount {
                            Text(count < Self.recommendedTrackCount ? "\(count)곡 · 더 넣어 주세요" : "\(count)곡")
                                .font(.caption)
                                .foregroundStyle(count < Self.recommendedTrackCount ? Theme.warn : Theme.secondary)
                        }
                    }
                    Spacer()
                    Text("변경").foregroundStyle(Theme.secondary)
                } else {
                    Text("연결 안 됨").foregroundStyle(Theme.secondary)
                    Spacer()
                    Text("연결").fontWeight(.bold).foregroundStyle(Theme.music)
                }
            }
            .frame(minHeight: 44)
        }
        .accessibilityHint("플레이리스트를 고릅니다")
    }
}

extension Int: @retroactive Identifiable {
    public var id: Int { self }
}

/// 플레이리스트 하나 고르기.
struct PlaylistPicker: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let index: Int
    let band: BpmBand

    var body: some View {
        NavigationStack {
            Group {
                if model.isLoadingPlaylists && model.myPlaylists.isEmpty {
                    ProgressView("불러오는 중…")
                } else if model.myPlaylists.isEmpty {
                    ContentUnavailableView("내 플레이리스트가 없어요",
                                           systemImage: "music.note.list",
                                           description: Text("Spotify에서 \(band.rangeText) BPM 노래로 '\(band.displayName)' 플레이리스트를 직접 만들어 주세요."))
                } else {
                    List {
                        ForEach(model.myPlaylists) { playlist in
                            Button {
                                model.setMapping(PlaylistChoice(uri: playlist.uri, name: playlist.name,
                                                                trackCount: playlist.trackCount), at: index)
                                dismiss()
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(playlist.name).foregroundStyle(Theme.text)
                                        if let count = playlist.trackCount {
                                            Text("\(count)곡").font(.caption).foregroundStyle(Theme.secondary)
                                        }
                                    }
                                    Spacer()
                                    if model.mappings[index]?.uri == playlist.uri {
                                        Image(systemName: "checkmark").foregroundStyle(Theme.music)
                                            .accessibilityLabel("선택됨")
                                    }
                                }
                                .frame(minHeight: 44)
                            }
                        }
                        .listRowBackground(Theme.card)
                        if model.mappings[index] != nil {
                            Button("연결 해제", role: .destructive) {
                                model.setMapping(nil, at: index)
                                dismiss()
                            }
                            .listRowBackground(Theme.card)
                        }
                    }
                    .scrollContentBackground(.hidden)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.background)
            .navigationTitle(band.name.map { "\($0) · \(band.rangeText) BPM" } ?? "\(band.rangeText) BPM")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("닫기") { dismiss() } }
            }
            .refreshable { await model.loadPlaylists() }
        }
        .preferredColorScheme(.dark)
    }
}
