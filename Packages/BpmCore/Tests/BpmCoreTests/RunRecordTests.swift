import Foundation
import Testing
@testable import BpmCore

@Suite("러닝 기록 저장")
struct RunRecordTests {
    private let bands = BpmBand.contiguousBands(baselineCadence: 165)

    private func makeStore() -> RunRecordStore {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        return RunRecordStore(directoryURL: base.appendingPathComponent("runs"),
                              legacyFileURL: base.appendingPathComponent("last-run.json"))
    }

    private func record(start: TimeInterval, minutes: Int) -> RunRecord {
        var r = RunRecord(startDate: Date(timeIntervalSinceReferenceDate: start))
        for i in 0...(minutes * 12) {
            r.append(elapsedSec: Double(i * 5), heartRate: 140, band: bands[1], didSwitch: i == 0)
        }
        return r
    }

    @Test("첫 결정은 전환으로 치지 않고, 이후 전환만 기록한다")
    func appendSkipsFirstDecision() {
        var r = RunRecord(startDate: Date())
        r.append(elapsedSec: 0, heartRate: 120, band: bands[0], didSwitch: true)
        r.append(elapsedSec: 5, heartRate: 125, band: bands[0], didSwitch: false)
        r.append(elapsedSec: 10, heartRate: 150, band: bands[2], didSwitch: true)
        #expect(r.samples.count == 3)
        #expect(r.switches == [.init(elapsedSec: 10, heartRate: 150, bandID: bands[2].id,
                                     bandRange: bands[2].rangeText)])
        #expect(r.durationSec == 10)
    }

    @Test("직접 넘긴 곡은 마지막 심박수 시점에 수동 표시로 남고, 자동 전환과 따로 센다")
    func manualSkip() throws {
        var r = RunRecord(startDate: Date(timeIntervalSinceReferenceDate: 0))
        r.appendManualSkip(band: bands[1])  // 첫 심박수 전 → 남기지 않음
        r.append(elapsedSec: 0, heartRate: 120, band: bands[0], didSwitch: true)
        r.append(elapsedSec: 5, heartRate: 150, band: bands[2], didSwitch: true)
        r.appendManualSkip(band: bands[2])
        #expect(r.switches.count == 2)
        #expect(r.switches[1] == .init(elapsedSec: 5, heartRate: 150, bandID: bands[2].id,
                                       bandRange: bands[2].rangeText, manual: true))
        #expect(r.automaticSwitchCount == 1)
        #expect(r.manualSkipCount == 1)

        let decoded = try JSONDecoder().decode(RunRecord.self, from: JSONEncoder().encode(r))
        #expect(decoded == r)
    }

    @Test("수동 표시가 없는 예전 기록의 전환은 자동 전환으로 읽힌다")
    func legacySwitchIsAutomatic() throws {
        let json = #"{"startDate":0,"samples":[{"elapsedSec":0,"heartRate":120}],"switches":[{"elapsedSec":0,"heartRate":120,"bandID":"b","bandRange":"160–165"}]}"#
        let r = try JSONDecoder().decode(RunRecord.self, from: Data(json.utf8))
        #expect(r.switches.first?.isManual == false)
        #expect(r.automaticSwitchCount == 1)
    }

    @Test("5단계 이름: 낮은 BPM부터 워밍업 → 전력 질주, 모르는 id는 이름 없이 BPM 범위만")
    func bandNames() {
        #expect(bands.map(\.name) == ["워밍업", "가볍게", "기본 페이스", "빠르게", "전력 질주"])
        #expect(bands.map(\.step) == [1, 2, 3, 4, 5])
        #expect(zip(bands, bands.dropFirst()).allSatisfy { $0.highBpm < $1.lowBpm })
        #expect(BpmBand.name(forID: "band3") == "기본 페이스")
        #expect(BpmBand.name(forID: "band6") == nil)
        #expect(BpmBand.name(forID: "custom") == nil)
        let custom = BpmBand(id: "custom", lowBpm: 150, highBpm: 155)
        #expect(custom.displayName == "150–155 BPM")
        #expect(bands[2].displayName == "기본 페이스")
    }

    @Test("저장한 기록을 그대로 불러온다")
    func saveAndLoad() throws {
        let store = makeStore()
        #expect(store.loadAll().isEmpty)
        var r = record(start: 1000, minutes: 30)
        r.finish(activeDurationSec: 1750, distanceMeters: 5012)
        #expect(try store.save(r))
        #expect(store.loadAll() == [r])
    }

    @Test("러닝마다 쌓이고, 최근에 시작한 것부터 나온다")
    func keepsEveryRunNewestFirst() throws {
        let store = makeStore()
        let middle = record(start: 5000, minutes: 10)
        let oldest = record(start: 1000, minutes: 30)
        let newest = record(start: 9000, minutes: 5)
        // 아이폰이 꺼져 있던 동안 쌓인 기록은 순서가 뒤바뀌어 올 수 있다
        for r in [middle, oldest, newest] { #expect(try store.save(r)) }
        #expect(store.loadAll() == [newest, middle, oldest])
    }

    @Test("같은 러닝이 두 번 도착해도 한 건만 남는다")
    func ignoresDuplicate() throws {
        let store = makeStore()
        let r = record(start: 1000, minutes: 30)
        #expect(try store.save(r))
        #expect(try !store.save(r))
        #expect(store.loadAll().count == 1)
    }

    @Test("1분이 안 되는 러닝은 저장하지 않는다 (실수로 시작한 러닝)")
    func ignoresShortRuns() throws {
        let store = makeStore()
        var short = RunRecord(startDate: Date(timeIntervalSinceReferenceDate: 9000))
        short.append(elapsedSec: 0, heartRate: 90, band: bands[0], didSwitch: true)
        short.append(elapsedSec: 30, heartRate: 95, band: bands[0], didSwitch: false)
        #expect(try !store.save(short))
        #expect(store.loadAll().isEmpty)
    }

    @Test("예전 last-run.json은 목록의 한 건으로 옮긴다")
    func migratesLegacyFile() throws {
        let store = makeStore()
        let legacy = try #require(store.legacyFileURL)
        let old = record(start: 1000, minutes: 30)
        try FileManager.default.createDirectory(at: legacy.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try JSONEncoder().encode(old).write(to: legacy)

        #expect(store.loadAll() == [old])
        #expect(!FileManager.default.fileExists(atPath: legacy.path))
        let newer = record(start: 5000, minutes: 10)
        try store.save(newer)
        #expect(store.loadAll() == [newer, old])
    }

    @Test("거리가 없는 예전 기록도 읽힌다")
    func decodesRecordWithoutDistance() throws {
        let json = #"{"startDate":1000,"samples":[{"elapsedSec":0,"heartRate":120}],"switches":[]}"#
        let r = try JSONDecoder().decode(RunRecord.self, from: Data(json.utf8))
        #expect(r.distanceMeters == nil)
        #expect(r.pace == nil)
        #expect(r.samples.count == 1)
    }

    @Test("평균 페이스는 일시정지를 뺀 운동 시간으로 계산한다")
    func paceUsesActiveDuration() {
        var r = record(start: 1000, minutes: 30)  // 심박수 기준 30분 (일시정지 포함)
        #expect(r.exerciseSec == 1800)
        r.finish(activeDurationSec: 1500, distanceMeters: 5000)  // 25분에 5km
        #expect(r.exerciseSec == 1500)
        #expect(r.pace?.secondsPerKm == 300)
        #expect(r.pace?.paceText == "5'00\"")
        #expect(r.pace?.distanceText == "5.00")
    }

    @Test("거리가 너무 짧거나 너무 느리면 페이스를 보여주지 않는다")
    func paceGuards() {
        #expect(RunPace(meters: 40, seconds: 60).paceText == "--'--\"")
        #expect(RunPace(meters: 100, seconds: 3600).secondsPerKm == nil)  // 1km에 10시간
        #expect(RunPace(meters: 3210, seconds: 1070).paceText == "5'33\"")
    }

    @Test("30분 기록이 워치 메시지로 오간다")
    func travelsAsWatchMessage() {
        var r = record(start: 1000, minutes: 30)
        r.finish(activeDurationSec: 1800, distanceMeters: 5000)
        let event = WatchToPhone.runRecord(r)
        let dict = WatchMessageCodec.pack(event, key: WatchMessageCodec.eventKey)
        let data = dict[WatchMessageCodec.eventKey] as? Data
        #expect(WatchMessageCodec.unpack(WatchToPhone.self, from: data) == event)
        // sendMessage 한도(약 64KB) 안쪽이어야 바로 전달된다. 넘으면 transferUserInfo로 보낸다
        #expect((data?.count ?? .max) < 64_000)
    }
}
