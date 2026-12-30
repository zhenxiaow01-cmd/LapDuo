import CryptoKit
import Darwin
import Foundation
import LapDuoCore

/// Direct Domestic UDP P2P Transport for iPhone Duo (`UDPP2PTransport.swift`)
/// - Uses a single bound non-blocking BSD IPv4 UDP socket (`DispatchSourceRead`) so STUN discovery
///   and P2P hole-punching share the exact same NAT mapping.
/// - Queries domestic China STUN servers (`stun.douyucdn.cn`, `stun.hitv.com`, `stun.chat.bilibili.com`,
///   `stun.miwifi.com`) in parallel (~18-40ms), exchanges X25519 keys + candidates via MQTT signaling,
///   punches simultaneously (with symmetric-NAT port prediction spray), and runs ChaCha20-Poly1305 AEAD
///   encrypted reliable control + zero-HoL fragmented `LDF2` video frames.
final class UDPP2PTransport: @unchecked Sendable {
    private static let stunServers: [(host: String, port: UInt16)] = [
        ("stun.douyucdn.cn", 18000),
        ("stun.hitv.com", 3478),
        ("stun.chat.bilibili.com", 3478),
        ("stun.miwifi.com", 3478)
    ]

    private let queue = DispatchQueue(label: "com.lapduo.udp.p2p", qos: .userInteractive)
    private let sessionID: String
    private let privateKey = Curve25519.KeyAgreement.PrivateKey()
    var publicKeyBase64: String {
        privateKey.publicKey.rawRepresentation.base64EncodedString()
    }

    private var fd: Int32 = -1
    private var readSource: DispatchSourceRead?
    private var maintTimer: DispatchSourceTimer?
    private var isClosed = false

    private var keys: UDPP2PSessionKeys?
    private var peerAddr: sockaddr_in?
    private var isConnected = false
    private var punchContinuation: CheckedContinuation<Bool, Never>?

    private var pktSeq: UInt32 = 0
    private var ctrlTxSeq: UInt32 = 0
    private var ctrlUnacked: [UInt32: (pkt: Data, lastSent: TimeInterval, retries: Int)] = [:]
    private var ctrlRxSeen: Set<UInt32> = []
    private var ctrlRxHigh: UInt32 = 0

    private struct FragBuffer {
        let total: Int
        var frags: [Int: Data]
        let createdAt: TimeInterval
    }
    private var reassembly: [UInt32: FragBuffer] = [:]
    private var lastRxTime: TimeInterval = ProcessInfo.processInfo.systemUptime
    private var lastKeepaliveTime: TimeInterval = ProcessInfo.processInfo.systemUptime

    private var stunWaiters: [Data: CheckedContinuation<(String, Int)?, Never>] = [:]

    private let onBinaryFrame: @Sendable (Data) -> Void
    private let onJSONText: @Sendable (String) -> Void
    private let onDisconnect: @Sendable (String) -> Void
    private let onFrameDropped: (@Sendable () -> Void)?
    private var lastDropNotifyTime: TimeInterval = 0

    init(
        sessionID: String,
        onBinaryFrame: @escaping @Sendable (Data) -> Void,
        onJSONText: @escaping @Sendable (String) -> Void,
        onDisconnect: @escaping @Sendable (String) -> Void,
        onFrameDropped: (@Sendable () -> Void)? = nil
    ) {
        self.sessionID = sessionID
        self.onBinaryFrame = onBinaryFrame
        self.onJSONText = onJSONText
        self.onDisconnect = onDisconnect
        self.onFrameDropped = onFrameDropped
    }

    // MARK: - Socket Open & STUN Discovery

    func openSocket() -> Bool {
        queue.sync {
            let sock = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
            guard sock >= 0 else { return false }

            var yes: Int32 = 1
            setsockopt(sock, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
            var bufSize: Int32 = 2 * 1024 * 1024
            setsockopt(sock, SOL_SOCKET, SO_RCVBUF, &bufSize, socklen_t(MemoryLayout<Int32>.size))
            setsockopt(sock, SOL_SOCKET, SO_SNDBUF, &bufSize, socklen_t(MemoryLayout<Int32>.size))
            // Suppress SIGPIPE on iOS
            setsockopt(sock, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))

            let flags = fcntl(sock, F_GETFL, 0)
            _ = fcntl(sock, F_SETFL, flags | O_NONBLOCK)

            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = 0
            addr.sin_addr = in_addr(s_addr: INADDR_ANY)

            let bindRes = withUnsafePointer(to: &addr) { ptr -> Int32 in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                    Darwin.bind(sock, saPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard bindRes == 0 else {
                Darwin.close(sock)
                return false
            }

            self.fd = sock
            let src = DispatchSource.makeReadSource(fileDescriptor: sock, queue: queue)
            src.setEventHandler { [weak self] in
                self?.drainReadableSocket()
            }
            src.resume()
            self.readSource = src
            return true
        }
    }

    func discoverSTUNCandidates(timeoutSeconds: Double = 2.0) async -> [UDPP2PCandidate] {
        await withTaskGroup(of: (String, Int)?.self) { group in
            for server in Self.stunServers {
                group.addTask { [weak self] in
                    await self?.probeSTUN(host: server.host, port: server.port, timeout: timeoutSeconds)
                }
            }

            var seen = Set<String>()
            var candidates: [UDPP2PCandidate] = []
            for await item in group {
                if let (ip, port) = item {
                    let key = "\(ip):\(port)"
                    if !seen.contains(key) {
                        seen.insert(key)
                        candidates.append(UDPP2PCandidate(ip: ip, port: port, kind: "srflx"))
                    }
                }
            }
            return candidates
        }
    }

    private func probeSTUN(host: String, port: UInt16, timeout: Double) async -> (String, Int)? {
        guard let targetAddr = Self.resolveIPv4(host: host, port: port) else { return nil }
        var txBytes = [UInt8](repeating: 0, count: 12)
        for i in 0..<12 { txBytes[i] = UInt8.random(in: 0...255) }
        let txid = Data(txBytes)
        let req = UDPP2PCodec.buildSTUNBindingRequest(txid: txid)

        return await withCheckedContinuation { cont in
            queue.async { [weak self] in
                guard let self, !self.isClosed, self.fd >= 0 else {
                    cont.resume(returning: nil)
                    return
                }
                self.stunWaiters[txid] = cont
                self.sendRaw(req, to: targetAddr)

                // Fast retry at 400ms
                self.queue.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                    guard let self, !self.isClosed, self.stunWaiters[txid] != nil else { return }
                    self.sendRaw(req, to: targetAddr)
                }

                // Timeout
                self.queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
                    if let pending = self?.stunWaiters.removeValue(forKey: txid) {
                        pending.resume(returning: nil)
                    }
                }
            }
        }
    }

    // MARK: - Key Exchange & Hole Punching

    func configurePeerPublicKey(base64: String) -> Bool {
        guard let raw = Data(base64Encoded: base64),
              let derived = try? UDPP2PCodec.deriveSessionKeys(
                myPrivateKey: privateKey,
                peerPublicKeyRaw: raw,
                sessionID: sessionID
              ) else {
            return false
        }
        queue.sync {
            self.keys = derived
        }
        return true
    }

    func punch(peerCandidates: [UDPP2PCandidate], timeoutSeconds: Double = 4.2) async -> Bool {
        var targets: [sockaddr_in] = []
        var seen = Set<String>()
        var srflx: [UDPP2PCandidate] = []

        for c in peerCandidates {
            let key = "\(c.ip):\(c.port)"
            if c.port >= 1 && c.port <= 65535 && !seen.contains(key),
               let sa = Self.makeIPv4Addr(ip: c.ip, port: UInt16(c.port)) {
                seen.insert(key)
                targets.append(sa)
                if c.kind == "srflx" { srflx.append(c) }
            }
        }

        // Symmetric-NAT port prediction spray around primary public IP:Port
        if let first = srflx.first {
            var offsets = [1, 2, 3, 4, -1, -2, 5, 6, 8, 10]
            if srflx.count >= 2 && srflx[1].ip == first.ip {
                let d = srflx[1].port - first.port
                if d != 0 && abs(d) <= 64 {
                    offsets = [d, d * 2, -d, 1, 2, -1, 3, 4]
                }
            }
            for off in offsets {
                let p = first.port + off
                let key = "\(first.ip):\(p)"
                if p >= 1024 && p <= 65535 && !seen.contains(key),
                   let sa = Self.makeIPv4Addr(ip: first.ip, port: UInt16(p)) {
                    seen.insert(key)
                    targets.append(sa)
                }
            }
        }

        guard !targets.isEmpty else { return false }

        let succeeded = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            queue.async { [weak self] in
                guard let self, !self.isClosed, self.fd >= 0, let keys = self.keys else {
                    cont.resume(returning: false)
                    return
                }
                if self.isConnected {
                    cont.resume(returning: true)
                    return
                }
                self.punchContinuation = cont

                let startTime = ProcessInfo.processInfo.systemUptime
                var attempt = 0
                let timer = DispatchSource.makeTimerSource(queue: self.queue)
                timer.schedule(deadline: .now(), repeating: .milliseconds(130))
                timer.setEventHandler { [weak self] in
                    guard let self else {
                        timer.cancel()
                        return
                    }
                    if self.isClosed || self.isConnected {
                        timer.cancel()
                        return
                    }
                    if (ProcessInfo.processInfo.systemUptime - startTime) >= timeoutSeconds {
                        timer.cancel()
                        if let c = self.punchContinuation {
                            self.punchContinuation = nil
                            c.resume(returning: false)
                        }
                        return
                    }
                    attempt += 1
                    let seq = self.nextSeq()
                    let tok = UDPP2PCodec.makeProbeToken(
                        punchKey: keys.punchKey,
                        sessionTag: keys.sessionTag,
                        ptype: UDPP2PPacketType.probe.rawValue,
                        seq: seq
                    )
                    var pkt = UDPP2PCodec.packOuterHeader(
                        ptype: UDPP2PPacketType.probe.rawValue,
                        flags: 0,
                        seq: seq,
                        sessionTag: keys.sessionTag
                    )
                    pkt.append(tok)
                    let burst = (attempt <= 3) ? Array(targets.prefix(4)) : targets
                    for sa in burst {
                        self.sendRaw(pkt, to: sa)
                    }
                }
                timer.resume()
            }
        }

        if succeeded {
            queue.async { [weak self] in
                self?.startMaintenanceTimer()
            }
        }
        return succeeded
    }

    // MARK: - Outbound Reliable JSON

    func sendJSON(_ jsonString: String) {
        let utf8 = Data(jsonString.utf8)
        queue.async { [weak self] in
            guard let self, !self.isClosed, let keys = self.keys, let peer = self.peerAddr else { return }
            self.ctrlTxSeq &+= 1
            let cseq = self.ctrlTxSeq
            let pt = UDPP2PCodec.encodeCtrlMessage(ctrlSeq: cseq, jsonUTF8: utf8)
            guard let pkt = try? UDPP2PCodec.sealPacket(
                aeadKey: keys.aeadKey,
                isHost: false,
                ptype: UDPP2PPacketType.ctrlMsg.rawValue,
                flags: 0,
                seq: self.nextSeq(),
                sessionTag: keys.sessionTag,
                plaintext: pt
            ) else {
                return
            }
            self.ctrlUnacked[cseq] = (pkt, ProcessInfo.processInfo.systemUptime, 0)
            self.sendRaw(pkt, to: peer)
        }
    }

    func close() {
        queue.async { [weak self] in
            guard let self, !self.isClosed else { return }
            self.isClosed = true
            self.maintTimer?.cancel()
            self.maintTimer = nil
            self.readSource?.cancel()
            self.readSource = nil
            if self.fd >= 0 {
                Darwin.close(self.fd)
                self.fd = -1
            }
            for (_, cont) in self.stunWaiters {
                cont.resume(returning: nil)
            }
            self.stunWaiters.removeAll()
            if let cont = self.punchContinuation {
                self.punchContinuation = nil
                cont.resume(returning: false)
            }
            self.ctrlUnacked.removeAll()
            self.reassembly.removeAll()
        }
    }

    // MARK: - Socket I/O & Packet Handling (Runs on `queue`)

    private func nextSeq() -> UInt32 {
        pktSeq &+= 1
        if pktSeq == 0 { pktSeq = 1 }
        return pktSeq
    }

    private func sendRaw(_ data: Data, to addr: sockaddr_in) {
        guard fd >= 0, !isClosed else { return }
        var dst = addr
        data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            withUnsafePointer(to: &dst) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                    _ = Darwin.sendto(fd, base, data.count, 0, saPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
    }

    private func drainReadableSocket() {
        guard fd >= 0, !isClosed else { return }
        var buf = [UInt8](repeating: 0, count: 4096)
        while true {
            var srcAddr = sockaddr_in()
            var addrLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = withUnsafeMutablePointer(to: &srcAddr) { ptr -> ssize_t in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                    Darwin.recvfrom(fd, &buf, buf.count, 0, saPtr, &addrLen)
                }
            }
            if n <= 0 { break }
            let packet = Data(buf[0..<Int(n)])
            handleDatagram(packet, from: srcAddr)
        }
    }

    private func handleDatagram(_ data: Data, from addr: sockaddr_in) {
        // 1. STUN response
        if UDPP2PCodec.isSTUNResponse(data), data.count >= 20 {
            let txid = data.subdata(in: 8..<20)
            if let cont = stunWaiters.removeValue(forKey: txid) {
                cont.resume(returning: UDPP2PCodec.parseSTUNBindingResponse(data, expectedTxid: txid))
            }
            return
        }

        guard let keys, let hdr = UDPP2PCodec.unpackOuterHeader(data), hdr.sessionTag == keys.sessionTag else {
            return
        }

        // 2. Hole-punch PROBE / PROBE_ACK
        if hdr.ptype == UDPP2PPacketType.probe.rawValue || hdr.ptype == UDPP2PPacketType.probeAck.rawValue {
            guard data.count >= UDPP2PCodec.outerHeaderSize + 16 else { return }
            let expected = UDPP2PCodec.makeProbeToken(
                punchKey: keys.punchKey,
                sessionTag: keys.sessionTag,
                ptype: hdr.ptype,
                seq: hdr.seq
            )
            guard data.subdata(in: UDPP2PCodec.outerHeaderSize..<(UDPP2PCodec.outerHeaderSize + 16)) == expected else {
                return
            }
            lastRxTime = ProcessInfo.processInfo.systemUptime
            if peerAddr == nil || !isConnected {
                peerAddr = addr
            }
            if hdr.ptype == UDPP2PPacketType.probe.rawValue {
                let ackSeq = nextSeq()
                let ackTok = UDPP2PCodec.makeProbeToken(
                    punchKey: keys.punchKey,
                    sessionTag: keys.sessionTag,
                    ptype: UDPP2PPacketType.probeAck.rawValue,
                    seq: ackSeq
                )
                var ackPkt = UDPP2PCodec.packOuterHeader(
                    ptype: UDPP2PPacketType.probeAck.rawValue,
                    flags: 0,
                    seq: ackSeq,
                    sessionTag: keys.sessionTag
                )
                ackPkt.append(ackTok)
                sendRaw(ackPkt, to: addr)
            }
            if hdr.ptype == UDPP2PPacketType.probeAck.rawValue {
                peerAddr = addr
                markConnected()
            }
            return
        }

        // 3. Encrypted AEAD packet from Host (`peerIsHost: true`)
        guard let opened = UDPP2PCodec.openPacket(aeadKey: keys.aeadKey, peerIsHost: true, data: data) else {
            return
        }
        lastRxTime = ProcessInfo.processInfo.systemUptime
        peerAddr = addr
        if !isConnected {
            markConnected()
        }

        switch opened.header.ptype {
        case UDPP2PPacketType.keepalive.rawValue:
            return

        case UDPP2PPacketType.ctrlAck.rawValue:
            if let acked = UDPP2PCodec.parseCtrlSeq(opened.plaintext) {
                ctrlUnacked.removeValue(forKey: acked)
            }

        case UDPP2PPacketType.ctrlMsg.rawValue:
            guard let cseq = UDPP2PCodec.parseCtrlSeq(opened.plaintext) else { return }
            sendCtrlAck(cseq)
            if ctrlRxSeen.contains(cseq) || (ctrlRxHigh > 512 && cseq < ctrlRxHigh - 512) {
                return
            }
            ctrlRxSeen.insert(cseq)
            if cseq > ctrlRxHigh {
                ctrlRxHigh = cseq
                if ctrlRxSeen.count > 1024 {
                    let cutoff = ctrlRxHigh - 512
                    ctrlRxSeen = ctrlRxSeen.filter { $0 >= cutoff }
                }
            }
            let jsonData = opened.plaintext.subdata(in: 4..<opened.plaintext.count)
            if let text = String(data: jsonData, encoding: .utf8) {
                onJSONText(text)
            }

        case UDPP2PPacketType.frameFrag.rawValue:
            guard let frag = UDPP2PCodec.parseFrameFragment(opened.plaintext) else { return }
            if frag.total == 1 {
                onBinaryFrame(frag.chunk)
                return
            }
            let now = ProcessInfo.processInfo.systemUptime
            var entry = reassembly[frag.frameID] ?? FragBuffer(total: frag.total, frags: [:], createdAt: now)
            entry.frags[frag.index] = frag.chunk
            if entry.frags.count == entry.total {
                reassembly.removeValue(forKey: frag.frameID)
                var full = Data()
                for i in 0..<entry.total {
                    if let c = entry.frags[i] { full.append(c) }
                }
                // Drop older incomplete frames so video never lags, and notify caller to request recovery if needed
                var droppedOlder = false
                for oldKey in reassembly.keys where oldKey < frag.frameID {
                    reassembly.removeValue(forKey: oldKey)
                    droppedOlder = true
                }
                if droppedOlder && (now - lastDropNotifyTime) >= 0.75 {
                    lastDropNotifyTime = now
                    onFrameDropped?()
                }
                onBinaryFrame(full)
            } else {
                reassembly[frag.frameID] = entry
            }

        default:
            break
        }
    }

    private func markConnected() {
        isConnected = true
        lastRxTime = ProcessInfo.processInfo.systemUptime
        if let cont = punchContinuation {
            punchContinuation = nil
            cont.resume(returning: true)
        }
    }

    private func sendCtrlAck(_ cseq: UInt32) {
        guard let keys, let peer = peerAddr else { return }
        guard let pkt = try? UDPP2PCodec.sealPacket(
            aeadKey: keys.aeadKey,
            isHost: false,
            ptype: UDPP2PPacketType.ctrlAck.rawValue,
            flags: 0,
            seq: nextSeq(),
            sessionTag: keys.sessionTag,
            plaintext: UDPP2PCodec.encodeCtrlAck(ctrlSeq: cseq)
        ) else {
            return
        }
        sendRaw(pkt, to: peer)
    }

    private func startMaintenanceTimer() {
        maintTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .milliseconds(60), repeating: .milliseconds(60))
        timer.setEventHandler { [weak self] in
            self?.runMaintenanceTick()
        }
        timer.resume()
        maintTimer = timer
    }

    private func runMaintenanceTick() {
        guard !isClosed, let keys, let peer = peerAddr else { return }
        let now = ProcessInfo.processInfo.systemUptime

        // 1. Retransmit unacked reliable control messages
        for (cseq, item) in ctrlUnacked {
            if item.retries >= 10 {
                ctrlUnacked.removeValue(forKey: cseq)
            } else if (now - item.lastSent) >= (0.12 * pow(1.4, Double(min(item.retries, 4)))) {
                sendRaw(item.pkt, to: peer)
                ctrlUnacked[cseq] = (item.pkt, now, item.retries + 1)
            }
        }

        // 2. Prune incomplete video frames older than 240ms and request instant recovery
        var prunedAny = false
        for (fid, buf) in reassembly where (now - buf.createdAt) > 0.24 {
            reassembly.removeValue(forKey: fid)
            prunedAny = true
        }
        if prunedAny && (now - lastDropNotifyTime) >= 0.65 {
            lastDropNotifyTime = now
            onFrameDropped?()
        }

        // 3. NAT pinhole keepalive every 10s
        if (now - lastKeepaliveTime) >= 10.0 {
            lastKeepaliveTime = now
            if let ka = try? UDPP2PCodec.sealPacket(
                aeadKey: keys.aeadKey,
                isHost: false,
                ptype: UDPP2PPacketType.keepalive.rawValue,
                flags: 0,
                seq: nextSeq(),
                sessionTag: keys.sessionTag,
                plaintext: Data()
            ) {
                sendRaw(ka, to: peer)
            }
        }

        // 4. Dead-peer timeout (25s)
        if (now - lastRxTime) >= 25.0 {
            let disc = onDisconnect
            close()
            disc("UDP P2P 连接已超时")
        }
    }

    // MARK: - IPv4 Helpers

    private static func makeIPv4Addr(ip: String, port: UInt16) -> sockaddr_in? {
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        let res = ip.withCString { inet_pton(AF_INET, $0, &addr.sin_addr) }
        return (res == 1) ? addr : nil
    }

    private static func resolveIPv4(host: String, port: UInt16) -> sockaddr_in? {
        if let direct = makeIPv4Addr(ip: host, port: port) {
            return direct
        }
        var hints = addrinfo()
        hints.ai_family = AF_INET
        hints.ai_socktype = SOCK_DGRAM
        var resPtr: UnsafeMutablePointer<addrinfo>?
        let status = getaddrinfo(host, nil, &hints, &resPtr)
        guard status == 0, let first = resPtr else { return nil }
        defer { freeaddrinfo(resPtr) }
        var curr: UnsafeMutablePointer<addrinfo>? = first
        while let node = curr {
            if node.pointee.ai_family == AF_INET, let sa = node.pointee.ai_addr {
                var sin = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
                sin.sin_port = port.bigEndian
                return sin
            }
            curr = node.pointee.ai_next
        }
        return nil
    }
}
