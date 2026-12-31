import Foundation
import LapDuoCore
import QuartzCore
import UIKit
import UserNotifications

/// WeChat-Only Notification Manager (`LapDuo 3.1`):
/// - Strictly displays & delivers notifications originating ONLY from PC WeChat (`Weixin.exe` / `WeChat.exe`).
/// - Listens via encrypted MQTT (`lapduo/v2/wxnotify/<token>`) while on the Home Hub AND receives instant
///   push events from active remote sessions, with smart deduplication so each message alerts exactly once.
/// - Drives native iOS `UNUserNotificationCenter` banners + in-app Emerald WeChat Pill with 1-tap jump to WeChat.
@MainActor
final class WeChatNotificationManager: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    static let shared = WeChatNotificationManager()

    @Published var recentMessages: [WeChatNotificationEvent] = []
    @Published var unreadCount: Int = 0
    @Published var activeBanner: WeChatNotificationEvent?
    @Published var authorizationStatus: UNAuthorizationStatus = .notDetermined
    @Published var isListeningBackgroundChannel: Bool = false

    var onTapOpenWeChat: (() -> Void)?

    private var seenKeys: [String: TimeInterval] = [:]
    private var bannerHideTask: Task<Void, Never>?
    private var listenerTask: Task<Void, Never>?
    private var listeningDeviceID: String = ""

    override private init() {
        super.init()
        UNUserNotificationCenter.current().delegate = self
        refreshAuthorizationStatus()
    }

    func refreshAuthorizationStatus() {
        UNUserNotificationCenter.current().getNotificationSettings { [weak self] settings in
            let st = settings.authorizationStatus
            Task { @MainActor [weak self] in
                self?.authorizationStatus = st
            }
        }
    }

    func requestAuthorization() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.refreshAuthorizationStatus()
            }
        }
    }

    func markAllRead() {
        unreadCount = 0
        UNUserNotificationCenter.current().setBadgeCount(0) { _ in }
    }

    func clearHistory() {
        recentMessages.removeAll()
        unreadCount = 0
        activeBanner = nil
        UNUserNotificationCenter.current().setBadgeCount(0) { _ in }
    }

    func dismissBanner() {
        bannerHideTask?.cancel()
        bannerHideTask = nil
        activeBanner = nil
    }

    /// Ingests a WeChat-only event from either an active remote session OR the Home Hub encrypted MQTT channel.
    func receiveWeChatEvent(_ event: WeChatNotificationEvent, enabled: Bool) {
        guard enabled else { return }
        let now = CACurrentMediaTime()
        let contentKey = "\(event.sender)|\(event.preview)"
        if let prevIdTs = seenKeys[event.id], now - prevIdTs < 30.0 {
            return
        }
        if let prevContentTs = seenKeys[contentKey], now - prevContentTs < 10.0 {
            return
        }
        seenKeys[event.id] = now
        seenKeys[contentKey] = now
        if seenKeys.count > 120 {
            let cutoff = now - 90.0
            seenKeys = seenKeys.filter { $0.value >= cutoff }
        }

        recentMessages.insert(event, at: 0)
        if recentMessages.count > 40 {
            recentMessages = Array(recentMessages.prefix(40))
        }
        unreadCount += 1

        // 1. In-app Emerald WeChat Floating Banner + Crisp Taptic Alert
        TapticEngineManager.shared.aiMacroFire()
        activeBanner = event
        bannerHideTask?.cancel()
        bannerHideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 5_500_000_000)
            guard !Task.isCancelled else { return }
            if self?.activeBanner?.id == event.id {
                self?.activeBanner = nil
            }
        }

        // 2. Native iOS Local Notification (visible on lock screen / background / Notification Center)
        let content = UNMutableNotificationContent()
        content.title = "微信 · \(event.sender)"
        content.body = event.preview
        content.sound = .default
        content.userInfo = ["action": "open_wechat", "sender": event.sender]
        let req = UNNotificationRequest(identifier: "lapduo_wx_\(event.id)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req) { _ in }
    }

    // MARK: - Home-Hub Encrypted MQTT Listener (Receives WeChat alerts even BEFORE entering remote desktop!)

    func updateListener(deviceID: String?, enabled: Bool) {
        let clean = DeviceIDHelper.normalize(deviceID ?? "")
        guard enabled, clean.count == 9 else {
            stopListener()
            return
        }
        if listeningDeviceID == clean && listenerTask != nil {
            return
        }
        stopListener()
        listeningDeviceID = clean
        listenerTask = Task { [weak self] in
            await self?.runMQTTListenerLoop(deviceID: clean)
        }
    }

    func stopListener() {
        listenerTask?.cancel()
        listenerTask = nil
        listeningDeviceID = ""
        isListeningBackgroundChannel = false
    }

    private func runMQTTListenerLoop(deviceID: String) async {
        let topic = DeviceIDHelper.wechatNotifyTopic(forDeviceID: deviceID)
        var brokerIdx = 0
        while !Task.isCancelled {
            let url = AnywhereBrokerConfig.brokerURLs[brokerIdx % AnywhereBrokerConfig.brokerURLs.count]
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = 10
            let session = URLSession(configuration: cfg)
            let task = session.webSocketTask(with: url, protocols: ["mqtt"])
            task.maximumMessageSize = 1 * 1024 * 1024
            task.resume()

            let cid = "ld_wx_\(String(format: "%08x", UInt32.random(in: 1...UInt32.max)))"
            var keepAlive: Task<Void, Never>?
            do {
                try await task.send(.data(MQTTWireCodec.encodeConnect(clientId: cid, keepAliveSeconds: 30)))
                var subscribed = false
                while !Task.isCancelled {
                    let msg = try await task.receive()
                    guard case .data(let raw) = msg else { continue }
                    for pkt in MQTTWireCodec.decodePackets(from: raw) {
                        switch pkt {
                        case .connAck(let rc) where rc == 0:
                            if !subscribed {
                                subscribed = true
                                try await task.send(.data(MQTTWireCodec.encodeSubscribe(packetId: 7, topic: topic)))
                                isListeningBackgroundChannel = true
                                keepAlive = Task {
                                    while !Task.isCancelled {
                                        try? await Task.sleep(nanoseconds: 24_000_000_000)
                                        try? await task.send(.data(MQTTWireCodec.encodePingReq()))
                                    }
                                }
                            }
                        case .publish(let t, let payload, _) where t == topic:
                            if let evt = AnywhereDirectoryRecord.openGenericJSON(WeChatNotificationEvent.self, from: payload, deviceID: deviceID) {
                                self.receiveWeChatEvent(evt, enabled: true)
                            }
                        default:
                            break
                        }
                    }
                }
            } catch {
                // Retry on next broker after gentle backoff
            }
            keepAlive?.cancel()
            isListeningBackgroundChannel = false
            task.cancel(with: .normalClosure, reason: nil)
            session.invalidateAndCancel()
            brokerIdx += 1
            try? await Task.sleep(nanoseconds: 3_000_000_000)
        }
    }

    // MARK: - UNUserNotificationCenterDelegate

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        // In foreground we already show our sleek Emerald WeChat pill with 1-tap Jump; play subtle sound only
        completionHandler([.sound])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        Task { @MainActor in
            WeChatNotificationManager.shared.onTapOpenWeChat?()
        }
        completionHandler()
    }
}
