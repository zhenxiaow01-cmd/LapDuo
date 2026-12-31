import Foundation
import LapDuoCore

/// Public WSS MQTT brokers verified reachable on direct 5G / Wi-Fi without VPN.
enum AnywhereBrokerConfig {
    static let brokerURLs: [URL] = [
        URL(string: "wss://broker.emqx.io:8084/mqtt")!,
        URL(string: "wss://test.mosquitto.org:8081/mqtt")!
    ]
}

/// Resolves a 9-digit Device ID (`本机识别码`) to its encrypted live endpoint directory record,
/// and provides a 100% NAT-proof 5G WSS binary relay channel when direct LAN / Cloudflare tunnel is unreachable.
actor AnywhereRelayTransport {
    private var wsTask: URLSessionWebSocketTask?
    private var urlSession: URLSession?
    private var keepAliveTask: Task<Void, Never>?
    private var receiveTask: Task<Void, Never>?
    private var isClosed = false

    private let deviceID: String
    private let sessionID: String
    private let c2hTopic: String
    private let h2cTopic: String

    init(deviceID: String) {
        let clean = DeviceIDHelper.normalize(deviceID)
        self.deviceID = clean
        let randHex = String(format: "%08x", UInt32.random(in: 1...UInt32.max))
        self.sessionID = randHex
        self.c2hTopic = DeviceIDHelper.clientToHostTopic(forDeviceID: clean, sessionID: randHex)
        self.h2cTopic = DeviceIDHelper.hostToClientTopic(forDeviceID: clean, sessionID: randHex)
    }

    // MARK: - Static 9-Digit ID Directory Resolver

    static func resolveDirectory(deviceID: String, timeoutSeconds: Double = 3.6) async -> AnywhereDirectoryRecord? {
        await queryDirectoryCommand(commandType: "discover", deviceID: deviceID, timeoutSeconds: timeoutSeconds)
    }

    /// V3.0 Live Workstation Pulse: fetches encrypted live desktop thumbnail + CPU/MEM + active app name over 5G/Wi-Fi.
    static func fetchLivePreview(deviceID: String, timeoutSeconds: Double = 3.4) async -> AnywhereDirectoryRecord? {
        await queryDirectoryCommand(commandType: "live_preview", deviceID: deviceID, timeoutSeconds: timeoutSeconds)
    }

    /// V3.2 Bark APNs Remote Sync: pushes the user's Bark URL to the Windows Host over 5G MQTT even from Home Hub.
    static func syncBarkConfigOverMQTT(
        deviceID: String,
        pin: String,
        deviceToken: String?,
        barkUrl: String,
        testPush: Bool,
        timeoutSeconds: Double = 6.0
    ) async -> (ok: Bool, message: String) {
        struct BarkSyncReq: Encodable {
            let type = "set_bark_remote"
            let pin: String
            let deviceToken: String?
            let barkUrl: String
            let testPush: Bool
        }
        struct BarkSyncResp: Decodable {
            let ok: Bool?
            let message: String?
        }
        guard let reqPayload = try? JSONEncoder().encode(BarkSyncReq(pin: pin, deviceToken: deviceToken, barkUrl: barkUrl, testPush: testPush)) else {
            return (false, "编码失败")
        }
        for brokerURL in AnywhereBrokerConfig.brokerURLs {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = timeoutSeconds
            let session = URLSession(configuration: cfg)
            let task = session.webSocketTask(with: brokerURL, protocols: ["mqtt"])
            task.resume()
            defer {
                task.cancel(with: .normalClosure, reason: nil)
                session.invalidateAndCancel()
            }
            let sid = String(format: "bk%06x", UInt32.random(in: 1...0x00FFFFFF))
            let reqTopic = DeviceIDHelper.clientToHostTopic(forDeviceID: deviceID, sessionID: sid)
            let respTopic = DeviceIDHelper.hostToClientTopic(forDeviceID: deviceID, sessionID: sid)
            do {
                try await task.send(.data(MQTTWireCodec.encodeConnect(clientId: "ld_\(sid)", keepAliveSeconds: 20)))
                let result: (Bool, String)? = try await withThrowingTaskGroup(of: (Bool, String)?.self) { group in
                    group.addTask {
                        var sent = false
                        while !Task.isCancelled {
                            let msg = try await task.receive()
                            guard case .data(let bin) = msg else { continue }
                            for pkt in MQTTWireCodec.decodePackets(from: bin) {
                                switch pkt {
                                case .connAck(let rc) where rc == 0:
                                    try await task.send(.data(MQTTWireCodec.encodeSubscribe(packetId: 1, topic: respTopic)))
                                case .subAck:
                                    if !sent {
                                        sent = true
                                        try await task.send(.data(MQTTWireCodec.encodePublish(topic: reqTopic, payload: reqPayload, retain: false)))
                                    }
                                case .publish(let t, let payload, _) where t == respTopic:
                                    if let parsed = try? JSONDecoder().decode(BarkSyncResp.self, from: payload) {
                                        return (parsed.ok == true, parsed.message ?? "已同步")
                                    }
                                default:
                                    break
                                }
                            }
                        }
                        return nil
                    }
                    group.addTask {
                        try await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                        return nil
                    }
                    let first = try await group.next() ?? nil
                    group.cancelAll()
                    return first
                }
                if let result { return result }
            } catch {
                continue
            }
        }
        return (false, "未连上电脑被控端，请确认电脑在线")
    }

    private static func queryDirectoryCommand(commandType: String, deviceID: String, timeoutSeconds: Double) async -> AnywhereDirectoryRecord? {
        for brokerURL in AnywhereBrokerConfig.brokerURLs {
            if let found = await resolveOnBroker(brokerURL: brokerURL, commandType: commandType, deviceID: deviceID, timeoutSeconds: timeoutSeconds) {
                return found
            }
        }
        return nil
    }

    private static func resolveOnBroker(brokerURL: URL, commandType: String, deviceID: String, timeoutSeconds: Double) async -> AnywhereDirectoryRecord? {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeoutSeconds
        let session = URLSession(configuration: config)
        let task = session.webSocketTask(with: brokerURL, protocols: ["mqtt"])
        task.maximumMessageSize = 2 * 1024 * 1024
        task.resume()

        defer {
            task.cancel(with: .normalClosure, reason: nil)
            session.invalidateAndCancel()
        }

        let probeId = String(format: "p%07x", UInt32.random(in: 1...0x0FFFFFFF))
        let clientId = "ld_dir_\(probeId)"
        let reqTopic = DeviceIDHelper.clientToHostTopic(forDeviceID: deviceID, sessionID: probeId)
        let respTopic = DeviceIDHelper.hostToClientTopic(forDeviceID: deviceID, sessionID: probeId)

        do {
            try await task.send(.data(MQTTWireCodec.encodeConnect(clientId: clientId, keepAliveSeconds: 20)))

            return try await withThrowingTaskGroup(of: AnywhereDirectoryRecord?.self) { group in
                group.addTask {
                    while !Task.isCancelled {
                        let msg = try await task.receive()
                        guard case .data(let bin) = msg else { continue }
                        for pkt in MQTTWireCodec.decodePackets(from: bin) {
                            switch pkt {
                            case .connAck(let rc) where rc == 0:
                                try await task.send(.data(MQTTWireCodec.encodeSubscribe(packetId: 1, topic: respTopic)))
                                let ping = Data("{\"type\":\"\(commandType)\"}".utf8)
                                try await task.send(.data(MQTTWireCodec.encodePublish(topic: reqTopic, payload: ping, retain: false)))
                            case .subAck:
                                let ping = Data("{\"type\":\"\(commandType)\"}".utf8)
                                try await task.send(.data(MQTTWireCodec.encodePublish(topic: reqTopic, payload: ping, retain: false)))
                            case .publish(let t, let payload, _) where t == respTopic:
                                if let record = AnywhereDirectoryRecord.open(payload, deviceID: deviceID) {
                                    return record
                                }
                            default:
                                break
                            }
                        }
                    }
                    return nil
                }

                group.addTask {
                    try await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                    return nil
                }

                let first = try await group.next() ?? nil
                group.cancelAll()
                return first
            }
        } catch {
            return nil
        }
    }

    // MARK: - Static P2P Signaling Exchange (`p2p_offer` -> `p2p_answer`)

    static func exchangeP2PSignaling(
        deviceID: String,
        sessionID: String,
        pubKeyBase64: String,
        candidates: [UDPP2PCandidate],
        timeoutSeconds: Double = 4.5
    ) async -> UDPP2PAnswer? {
        for brokerURL in AnywhereBrokerConfig.brokerURLs {
            if let ans = await exchangeP2POnBroker(
                brokerURL: brokerURL,
                deviceID: deviceID,
                sessionID: sessionID,
                pubKeyBase64: pubKeyBase64,
                candidates: candidates,
                timeoutSeconds: timeoutSeconds
            ) {
                return ans
            }
        }
        return nil
    }

    private struct P2POfferEnvelope: Encodable {
        let type: String = "p2p_offer"
        let sessionId: String
        let pubKey: String
        let candidates: [UDPP2PCandidate]
    }

    private static func exchangeP2POnBroker(
        brokerURL: URL,
        deviceID: String,
        sessionID: String,
        pubKeyBase64: String,
        candidates: [UDPP2PCandidate],
        timeoutSeconds: Double
    ) async -> UDPP2PAnswer? {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeoutSeconds
        let session = URLSession(configuration: config)
        let task = session.webSocketTask(with: brokerURL, protocols: ["mqtt"])
        task.maximumMessageSize = 1 * 1024 * 1024
        task.resume()

        defer {
            task.cancel(with: .normalClosure, reason: nil)
            session.invalidateAndCancel()
        }

        let reqTopic = DeviceIDHelper.clientToHostTopic(forDeviceID: deviceID, sessionID: sessionID)
        let respTopic = DeviceIDHelper.hostToClientTopic(forDeviceID: deviceID, sessionID: sessionID)
        guard let offerData = try? JSONEncoder().encode(
            P2POfferEnvelope(sessionId: sessionID, pubKey: pubKeyBase64, candidates: candidates)
        ) else {
            return nil
        }

        do {
            try await task.send(.data(MQTTWireCodec.encodeConnect(clientId: "ld_sig_\(sessionID)", keepAliveSeconds: 20)))

            return try await withThrowingTaskGroup(of: UDPP2PAnswer?.self) { group in
                group.addTask {
                    var sentOffer = false
                    while !Task.isCancelled {
                        let msg = try await task.receive()
                        guard case .data(let bin) = msg else { continue }
                        for pkt in MQTTWireCodec.decodePackets(from: bin) {
                            switch pkt {
                            case .connAck(let rc) where rc == 0:
                                try await task.send(.data(MQTTWireCodec.encodeSubscribe(packetId: 1, topic: respTopic)))
                            case .subAck:
                                if !sentOffer {
                                    sentOffer = true
                                    try await task.send(.data(MQTTWireCodec.encodePublish(topic: reqTopic, payload: offerData, retain: false)))
                                }
                            case .publish(let t, let payload, _) where t == respTopic:
                                if let answer = try? JSONDecoder().decode(UDPP2PAnswer.self, from: payload),
                                   answer.type == "p2p_answer" {
                                    return answer
                                }
                            default:
                                break
                            }
                        }
                    }
                    return nil
                }

                group.addTask {
                    try await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                    return nil
                }

                let first = try await group.next() ?? nil
                group.cancelAll()
                return first
            }
        } catch {
            return nil
        }
    }

    // MARK: - Live Bidirectional 5G WSS Relay Session

    func connect(
        onBinaryFrame: @escaping @Sendable (Data) -> Void,
        onJSONText: @escaping @Sendable (String) -> Void,
        onDisconnect: @escaping @Sendable (String) -> Void
    ) async -> Bool {
        for brokerURL in AnywhereBrokerConfig.brokerURLs {
            if await openRelayOnBroker(
                brokerURL: brokerURL,
                onBinaryFrame: onBinaryFrame,
                onJSONText: onJSONText,
                onDisconnect: onDisconnect
            ) {
                return true
            }
        }
        return false
    }

    private func openRelayOnBroker(
        brokerURL: URL,
        onBinaryFrame: @escaping @Sendable (Data) -> Void,
        onJSONText: @escaping @Sendable (String) -> Void,
        onDisconnect: @escaping @Sendable (String) -> Void
    ) async -> Bool {
        isClosed = false
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 8
        let session = URLSession(configuration: config)
        let task = session.webSocketTask(with: brokerURL, protocols: ["mqtt"])
        task.maximumMessageSize = 8 * 1024 * 1024
        task.resume()

        let clientId = "ld_ios_\(sessionID)"
        do {
            try await task.send(.data(MQTTWireCodec.encodeConnect(clientId: clientId, keepAliveSeconds: 30)))
            let firstMsg = try await task.receive()
            guard case .data(let data) = firstMsg else {
                task.cancel()
                session.invalidateAndCancel()
                return false
            }
            let pkts = MQTTWireCodec.decodePackets(from: data)
            guard pkts.contains(.connAck(returnCode: 0)) else {
                task.cancel()
                session.invalidateAndCancel()
                return false
            }

            try await task.send(.data(MQTTWireCodec.encodeSubscribe(packetId: 2, topic: h2cTopic)))
        } catch {
            task.cancel()
            session.invalidateAndCancel()
            return false
        }

        self.urlSession = session
        self.wsTask = task

        let subscribedTopic = self.h2cTopic
        self.receiveTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    let msg = try await task.receive()
                    guard case .data(let raw) = msg else { continue }
                    for pkt in MQTTWireCodec.decodePackets(from: raw) {
                        if case .publish(let topic, let payload, _) = pkt, topic == subscribedTopic {
                            let prefix4 = payload.count >= 4 ? Array(payload.prefix(4)) : []
                            if (payload.count > LapDuoBinaryFrame.headerSize && prefix4 == LapDuoBinaryFrame.magic)
                                || (payload.count >= LapDuoTileFrame.headerSize && prefix4 == LapDuoTileFrame.magic) {
                                onBinaryFrame(payload)
                            } else if let str = String(data: payload, encoding: .utf8) {
                                onJSONText(str)
                            }
                        }
                    }
                } catch {
                    let closed = await self?.checkClosed() ?? true
                    if !closed {
                        onDisconnect("异地中继连接已断开")
                    }
                    break
                }
            }
        }

        self.keepAliveTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                if Task.isCancelled { break }
                try? await task.send(.data(MQTTWireCodec.encodePingReq()))
            }
        }
        return true
    }

    func sendJSON(_ jsonText: String) async {
        guard !isClosed, let task = wsTask else { return }
        let pub = MQTTWireCodec.encodePublish(topic: c2hTopic, payload: Data(jsonText.utf8), retain: false)
        try? await task.send(.data(pub))
    }

    func close() {
        isClosed = true
        keepAliveTask?.cancel()
        keepAliveTask = nil
        receiveTask?.cancel()
        receiveTask = nil
        wsTask?.cancel(with: .goingAway, reason: nil)
        wsTask = nil
        urlSession?.invalidateAndCancel()
        urlSession = nil
    }

    private func checkClosed() -> Bool {
        isClosed
    }
}
