import BpmCore
import Foundation
import Observation
import WatchConnectivity

/// 워치 쪽 WatchConnectivity. 아이폰에서 설정·Spotify 토큰을 받고, 러닝 이벤트를 보낸다.
@Observable
final class WatchBridge: NSObject {
    private(set) var settings: RunSettings?
    private(set) var isPhoneReachable = false

    /// 아이폰에서 토큰이 왔을 때. 빈 Data면 로그아웃.
    var onToken: ((Data) -> Void)?

    override init() {
        super.init()
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    /// 아이폰 앱이 열려 있으면 바로, 아니면 큐에 넣어 나중에 전달한다.
    func send(_ event: WatchToPhone) {
        let session = WCSession.default
        guard session.activationState == .activated else { return }
        let payload = WatchMessageCodec.pack(event, key: WatchMessageCodec.eventKey)
        if session.isReachable {
            session.sendMessage(payload, replyHandler: nil) { _ in
                session.transferUserInfo(payload)
            }
        } else {
            switch event {
            case .decision(_, _, _, false), .nowPlaying:
                break  // 화면 표시용은 늦게 도착하면 의미가 없으므로 버린다
            default:
                session.transferUserInfo(payload)
            }
        }
    }

    /// 워치에서 갱신한 Spotify 토큰을 아이폰에 돌려준다 (순서대로 한 번 전달).
    func send(token: Data) {
        let session = WCSession.default
        guard session.activationState == .activated else { return }
        session.transferUserInfo([WatchMessageCodec.tokenKey: token])
    }

    private func receive(settings: RunSettings?, token: Data?) {
        if let settings { self.settings = settings }
        if let token { onToken?(token) }
    }
}

extension WatchBridge: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState,
                             error: Error?) {
        let settings = WatchMessageCodec.unpack(
            RunSettings.self, from: session.receivedApplicationContext[WatchMessageCodec.settingsKey] as? Data)
        let reachable = session.isReachable
        Task { @MainActor in
            self.receive(settings: settings, token: nil)
            self.isPhoneReachable = reachable
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        let settings = WatchMessageCodec.unpack(RunSettings.self,
                                                from: applicationContext[WatchMessageCodec.settingsKey] as? Data)
        Task { @MainActor in self.receive(settings: settings, token: nil) }
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        let token = userInfo[WatchMessageCodec.tokenKey] as? Data
        Task { @MainActor in self.receive(settings: nil, token: token) }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        let settings = WatchMessageCodec.unpack(RunSettings.self, from: message[WatchMessageCodec.settingsKey] as? Data)
        let token = message[WatchMessageCodec.tokenKey] as? Data
        Task { @MainActor in self.receive(settings: settings, token: token) }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        let reachable = session.isReachable
        Task { @MainActor in self.isPhoneReachable = reachable }
    }
}
