import BpmCore
import Foundation
import WatchConnectivity

/// 아이폰 쪽 WatchConnectivity. 워치에 설정·Spotify 토큰을 보내고, 워치의 러닝 이벤트·갱신된 토큰을 받는다.
/// 러닝 중 Spotify 제어는 워치가 직접 한다 — 아이폰 앱이 꺼져 있어도 노래가 바뀐다.
final class PhoneWatchBridge: NSObject {
    var onEvent: ((WatchToPhone) -> Void)?
    /// 워치에서 갱신한 토큰이 왔을 때. 빈 Data면 로그아웃.
    var onToken: ((Data) -> Void)?

    private var latestSettings: RunSettings?

    override init() {
        super.init()
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    private var isWatchReady: Bool {
        let session = WCSession.default
        return session.activationState == .activated && session.isPaired && session.isWatchAppInstalled
    }

    /// 러닝 시작 전에 워치가 읽을 설정. 최신 값만 유지되는 applicationContext로 보낸다.
    func send(settings: RunSettings) {
        guard settings != latestSettings else { return }
        latestSettings = settings
        pushContext()
    }

    /// Spotify 토큰 (빈 Data = 로그아웃). 순서대로 한 번씩 전달되는 transferUserInfo로 보낸다.
    func send(token: Data) {
        guard isWatchReady else { return }
        WCSession.default.transferUserInfo([WatchMessageCodec.tokenKey: token])
    }

    private func pushContext() {
        guard isWatchReady, let latestSettings else { return }
        try? WCSession.default.updateApplicationContext(
            WatchMessageCodec.pack(latestSettings, key: WatchMessageCodec.settingsKey))
    }

    private func deliver(event: Data?, token: Data?) {
        if let token { onToken?(token) }
        if let event = WatchMessageCodec.unpack(WatchToPhone.self, from: event) { onEvent?(event) }
    }
}

extension PhoneWatchBridge: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState,
                             error: Error?) {
        Task { @MainActor in self.pushContext() }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        // 다른 워치로 바뀌었을 때 다시 활성화
        session.activate()
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        let event = message[WatchMessageCodec.eventKey] as? Data
        let token = message[WatchMessageCodec.tokenKey] as? Data
        Task { @MainActor in self.deliver(event: event, token: token) }
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        let event = userInfo[WatchMessageCodec.eventKey] as? Data
        let token = userInfo[WatchMessageCodec.tokenKey] as? Data
        Task { @MainActor in self.deliver(event: event, token: token) }
    }
}
