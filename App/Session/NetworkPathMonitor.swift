import Foundation
import Network

/// Monitors live network interface handoffs (Wi-Fi <-> 5G/Cellular <-> Wired) so active LapDuo remote sessions
/// can seamlessly hot-switch routes (`LAN -> Domestic UDP P2P -> Cloud Tunnel -> 5G Relay`) without blackouts.
@MainActor
final class NetworkPathMonitor {
    enum InterfaceSignature: Equatable {
        case none
        case wifi
        case cellular
        case wired
        case other

        var displayName: String {
            switch self {
            case .none: return "离线"
            case .wifi: return "Wi-Fi"
            case .cellular: return "5G/蜂窝"
            case .wired: return "有线"
            case .other: return "网络"
            }
        }
    }

    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "com.lapduo.network.monitor", qos: .utility)
    private var lastSignature: InterfaceSignature?
    private var debounceTask: Task<Void, Never>?
    private var isStarted = false

    var onNetworkHandoff: ((InterfaceSignature, InterfaceSignature) -> Void)?

    func start() {
        guard !isStarted else { return }
        isStarted = true
        monitor.pathUpdateHandler = { [weak self] path in
            let sig = Self.signature(for: path)
            Task { @MainActor [weak self] in
                self?.handleUpdate(sig)
            }
        }
        monitor.start(queue: queue)
    }

    func stop() {
        debounceTask?.cancel()
        debounceTask = nil
        if isStarted {
            monitor.cancel()
            isStarted = false
        }
    }

    private func handleUpdate(_ next: InterfaceSignature) {
        guard let prev = lastSignature else {
            lastSignature = next
            return
        }
        guard prev != next else { return }
        lastSignature = next

        // Only trigger handoff reconnect once connectivity is back (avoid firing while briefly `.none`)
        guard next != .none else { return }

        debounceTask?.cancel()
        debounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard !Task.isCancelled, let self else { return }
            self.onNetworkHandoff?(prev, next)
        }
    }

    private nonisolated static func signature(for path: NWPath) -> InterfaceSignature {
        guard path.status == .satisfied else { return .none }
        if path.usesInterfaceType(.wifi) { return .wifi }
        if path.usesInterfaceType(.cellular) { return .cellular }
        if path.usesInterfaceType(.wiredEthernet) { return .wired }
        return .other
    }
}
