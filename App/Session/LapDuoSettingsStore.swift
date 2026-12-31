import Combine
import Foundation
import LapDuoCore

enum StreamQualityPreset: String, CaseIterable, Codable {
    case auto = "auto"
    case hd = "hd"
    case smooth = "smooth"

    var title: String {
        switch self {
        case .auto: return "智能超清"
        case .hd: return "原画超清"
        case .smooth: return "极速流畅"
        }
    }
}

/// Persists saved remote Windows hosts, user-customized AI Macro buttons, and tactile preferences.
/// Uses backward-compatible JSON keys so future app upgrades via 全能签 never lose saved hosts or macros.
@MainActor
final class LapDuoSettingsStore: ObservableObject {
    @Published var savedHosts: [HostPairingPayload] {
        didSet { persistJSON(savedHosts, key: Keys.savedHosts) }
    }

    @Published var aiMacros: [AIMacroButton] {
        didSet { persistJSON(aiMacros, key: Keys.aiMacros) }
    }

    @Published var hapticProfile: HapticIntensityProfile {
        didSet {
            UserDefaults.standard.set(hapticProfile.rawValue, forKey: Keys.hapticProfile)
            TapticEngineManager.shared.profile = hapticProfile
        }
    }

    @Published var trackpadSensitivity: Double {
        didSet { UserDefaults.standard.set(trackpadSensitivity, forKey: Keys.trackpadSensitivity) }
    }

    @Published var forceLaptopSplit: Bool {
        didSet { UserDefaults.standard.set(forceLaptopSplit, forKey: Keys.forceLaptopSplit) }
    }

    @Published var preferLaptopSplitWhenFlat: Bool {
        didSet { UserDefaults.standard.set(preferLaptopSplitWhenFlat, forKey: Keys.preferLaptopSplitWhenFlat) }
    }

    @Published var streamFPS: Int {
        didSet { UserDefaults.standard.set(streamFPS, forKey: Keys.streamFPS) }
    }

    @Published var streamQuality: Int {
        didSet { UserDefaults.standard.set(streamQuality, forKey: Keys.streamQuality) }
    }

    @Published var qualityPreset: StreamQualityPreset {
        didSet { UserDefaults.standard.set(qualityPreset.rawValue, forKey: Keys.qualityPreset) }
    }

    @Published var coverDeckExpanded: Bool {
        didSet { UserDefaults.standard.set(coverDeckExpanded, forKey: Keys.coverDeckExpanded) }
    }

    @Published var autoSyncClipboardOnForeground: Bool {
        didSet { UserDefaults.standard.set(autoSyncClipboardOnForeground, forKey: Keys.autoSyncClipboardOnForeground) }
    }

    @Published var quickApps: [QuickAppShortcut] {
        didSet { persistJSON(quickApps, key: Keys.quickApps) }
    }

    @Published var wechatNotificationsEnabled: Bool {
        didSet { UserDefaults.standard.set(wechatNotificationsEnabled, forKey: Keys.wechatNotificationsEnabled) }
    }

    @Published var quickPhrases: [QuickPhraseItem] {
        didSet { persistJSON(quickPhrases, key: Keys.quickPhrases) }
    }

    @Published var customHotkeys: [CustomHotkeyItem] {
        didSet { persistJSON(customHotkeys, key: Keys.customHotkeys) }
    }

    @Published var barkPushURL: String {
        didSet { UserDefaults.standard.set(barkPushURL, forKey: Keys.barkPushURL) }
    }

    private enum Keys {
        static let savedHosts = "com.lapduo.savedHosts.v1"
        static let aiMacros = "com.lapduo.aiMacros.v1"
        static let hapticProfile = "com.lapduo.hapticProfile.v1"
        static let trackpadSensitivity = "com.lapduo.trackpadSensitivity.v1"
        static let forceLaptopSplit = "com.lapduo.forceLaptopSplit.v1"
        static let preferLaptopSplitWhenFlat = "com.lapduo.preferLaptopSplitWhenFlat.v1"
        static let streamFPS = "com.lapduo.streamFPS.v1"
        static let streamQuality = "com.lapduo.streamQuality.v1"
        static let qualityPreset = "com.lapduo.qualityPreset.v1"
        static let coverDeckExpanded = "com.lapduo.coverDeckExpanded.v1"
        static let autoSyncClipboardOnForeground = "com.lapduo.autoSyncClipboard.v3"
        static let quickApps = "com.lapduo.quickApps.v3"
        static let wechatNotificationsEnabled = "com.lapduo.wechatNotify.v31"
        static let quickPhrases = "com.lapduo.quickPhrases.v31"
        static let customHotkeys = "com.lapduo.customHotkeys.v31"
        static let barkPushURL = "com.lapduo.barkPushURL.v32"
    }

    init() {
        let defaults = UserDefaults.standard

        if let data = defaults.data(forKey: Keys.savedHosts),
           let decoded = try? JSONDecoder().decode([HostPairingPayload].self, from: data) {
            self.savedHosts = decoded
        } else {
            self.savedHosts = []
        }

        if let data = defaults.data(forKey: Keys.aiMacros),
           let decoded = try? JSONDecoder().decode([AIMacroButton].self, from: data),
           !decoded.isEmpty {
            self.aiMacros = decoded
        } else {
            self.aiMacros = AIMacroButton.defaultPresets
        }

        let rawHaptic = defaults.string(forKey: Keys.hapticProfile) ?? HapticIntensityProfile.crispMechanical.rawValue
        let profile = HapticIntensityProfile(rawValue: rawHaptic) ?? .crispMechanical
        self.hapticProfile = profile
        TapticEngineManager.shared.profile = profile

        let sens = defaults.double(forKey: Keys.trackpadSensitivity)
        self.trackpadSensitivity = sens > 0.1 ? sens : 1.15

        if defaults.object(forKey: Keys.forceLaptopSplit) != nil {
            self.forceLaptopSplit = defaults.bool(forKey: Keys.forceLaptopSplit)
        } else {
            // Default true so even flat unfolded or single-screen preview shows the signature Upper-Screen + Lower-Deck split!
            self.forceLaptopSplit = true
        }

        if defaults.object(forKey: Keys.preferLaptopSplitWhenFlat) != nil {
            self.preferLaptopSplitWhenFlat = defaults.bool(forKey: Keys.preferLaptopSplitWhenFlat)
        } else {
            self.preferLaptopSplitWhenFlat = true
        }

        let fps = defaults.integer(forKey: Keys.streamFPS)
        self.streamFPS = (fps >= 20 && fps <= 60) ? max(fps, 32) : 35

        let qual = defaults.integer(forKey: Keys.streamQuality)
        self.streamQuality = (qual >= 55 && qual <= 95) ? max(qual, 78) : 80

        let rawPreset = defaults.string(forKey: Keys.qualityPreset) ?? StreamQualityPreset.auto.rawValue
        self.qualityPreset = StreamQualityPreset(rawValue: rawPreset) ?? .auto

        if defaults.object(forKey: Keys.coverDeckExpanded) != nil {
            self.coverDeckExpanded = defaults.bool(forKey: Keys.coverDeckExpanded)
        } else {
            // Default compact cover mode gives ~74% screen to direct-touch remote desktop + compact trackpad below
            self.coverDeckExpanded = false
        }

        if defaults.object(forKey: Keys.autoSyncClipboardOnForeground) != nil {
            self.autoSyncClipboardOnForeground = defaults.bool(forKey: Keys.autoSyncClipboardOnForeground)
        } else {
            self.autoSyncClipboardOnForeground = true
        }

        if let data = defaults.data(forKey: Keys.quickApps),
           let decoded = try? JSONDecoder().decode([QuickAppShortcut].self, from: data),
           !decoded.isEmpty {
            self.quickApps = decoded
        } else {
            self.quickApps = QuickAppShortcut.defaultShortcuts
        }

        if defaults.object(forKey: Keys.wechatNotificationsEnabled) != nil {
            self.wechatNotificationsEnabled = defaults.bool(forKey: Keys.wechatNotificationsEnabled)
        } else {
            self.wechatNotificationsEnabled = true
        }

        if let data = defaults.data(forKey: Keys.quickPhrases),
           let decoded = try? JSONDecoder().decode([QuickPhraseItem].self, from: data),
           !decoded.isEmpty {
            self.quickPhrases = decoded
        } else {
            self.quickPhrases = QuickPhraseItem.defaultPhrases
        }

        if let data = defaults.data(forKey: Keys.customHotkeys),
           let decoded = try? JSONDecoder().decode([CustomHotkeyItem].self, from: data),
           !decoded.isEmpty {
            self.customHotkeys = decoded
        } else {
            self.customHotkeys = CustomHotkeyItem.defaultHotkeys
        }

        self.barkPushURL = defaults.string(forKey: Keys.barkPushURL) ?? ""
    }

    func addPhrase(_ item: QuickPhraseItem) {
        quickPhrases.insert(item, at: 0)
    }

    func removePhrase(id: String) {
        quickPhrases.removeAll { $0.id == id }
    }

    func addHotkey(_ item: CustomHotkeyItem) {
        customHotkeys.insert(item, at: 0)
    }

    func removeHotkey(id: String) {
        customHotkeys.removeAll { $0.id == id }
    }

    func togglePinnedApp(title: String, query: String, sfSymbol: String = "macwindow") {
        let cleanQ = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !cleanQ.isEmpty else { return }
        if let idx = quickApps.firstIndex(where: { $0.query.lowercased() == cleanQ }) {
            quickApps.remove(at: idx)
        } else {
            let shortTitle = String(title.prefix(8))
            quickApps.append(QuickAppShortcut(title: shortTitle, sfSymbol: sfSymbol, query: cleanQ, accentHex: "10C59B"))
        }
    }

    func isAppPinned(query: String) -> Bool {
        let cleanQ = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return quickApps.contains { $0.query.lowercased() == cleanQ }
    }

    func upsertHost(_ payload: HostPairingPayload) {
        var list = savedHosts
        if let idx = list.firstIndex(where: { $0.id == payload.id }) {
            list[idx] = payload
        } else {
            list.insert(payload, at: 0)
        }
        savedHosts = list
    }

    func removeHost(_ payload: HostPairingPayload) {
        savedHosts.removeAll { $0.id == payload.id }
    }

    func resetMacrosToDefault() {
        aiMacros = AIMacroButton.defaultPresets
    }

    private func persistJSON<T: Encodable>(_ value: T, key: String) {
        if let data = try? JSONEncoder().encode(value) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}
