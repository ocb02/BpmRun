import Foundation
import Testing
@testable import BpmCore

@Suite("워치 ↔ 아이폰 메시지")
struct WatchMessagesTests {
    @Test("메시지가 딕셔너리를 거쳐도 그대로 돌아온다")
    func roundTrip() {
        let events: [WatchToPhone] = [
            .runStarted(startDate: Date(timeIntervalSinceReferenceDate: 1000)),
            .decision(bandID: "band4", heartRate: 152, elapsedSec: 600, didSwitch: true),
            .nowPlaying(NowPlaying(title: "곡", bandRange: "170–177", notice: nil)),
            .runPaused, .runResumed, .runEnded,
        ]
        for event in events {
            let dict = WatchMessageCodec.pack(event, key: WatchMessageCodec.eventKey)
            let back = WatchMessageCodec.unpack(WatchToPhone.self, from: dict[WatchMessageCodec.eventKey] as? Data)
            #expect(back == event)
        }

        let now = NowPlaying(title: "곡", bandRange: "170–177", notice: nil)
        let dict = WatchMessageCodec.pack(now, key: WatchMessageCodec.nowPlayingKey)
        #expect(WatchMessageCodec.unpack(NowPlaying.self, from: dict[WatchMessageCodec.nowPlayingKey] as? Data) == now)
    }

    @Test("기본 설정: 최고 심박수 180, 걸음 수 165, 빈틈없는 5개 구간")
    func fallback() {
        let s = RunSettings.fallback
        #expect(s.hrMax == 180)
        #expect(s.bpmBands.map(\.rangeText) == ["142–150", "151–160", "161–169", "170–177", "178–185"])
    }

    @Test("워치가 받은 설정으로 만든 엔진은 아이폰 밴드 ID로 결과를 낸다")
    func engineFromSettings() {
        let s = RunSettings(hrMax: 180, baselineCadence: 165,
                            bands: RunSettings.fallback.bands.filter { $0.id != "band5" })
        let engine = SelectionEngine(config: s.zoneConfig, params: SelectionParams(), bands: s.bpmBands, mode: .free)
        let d = engine.ingest(HeartRateSample(bpm: 175, timestamp: Date()))
        // Z5지만 band5가 없으므로 가장 가까운 band4
        #expect(d.targetBand.id == "band4")
    }

    @Test("설정에 플레이리스트와 Client ID가 실려 워치가 Spotify를 직접 제어할 수 있다")
    func settingsCarrySpotify() {
        let s = RunSettings(hrMax: 180, baselineCadence: 165,
                            bands: [.init(id: "band2", lowBpm: 162, highBpm: 168, playlistURI: "spotify:playlist:p2")],
                            spotifyClientID: "cid")
        let back = WatchMessageCodec.unpack(RunSettings.self,
                                            from: WatchMessageCodec.pack(s, key: "k")["k"] as? Data)
        #expect(back == s)
        #expect(back?.bpmBands.first?.playlistURI == "spotify:playlist:p2")
        #expect(s.canControlSpotify)
        #expect(!RunSettings.fallback.canControlSpotify)
    }

    @Test("모르는 데이터는 nil")
    func garbage() {
        #expect(WatchMessageCodec.unpack(WatchToPhone.self, from: Data("x".utf8)) == nil)
        #expect(WatchMessageCodec.unpack(WatchToPhone.self, from: nil) == nil)
    }
}
