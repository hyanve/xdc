import Foundation
import Combine

public enum SharedContainer {
    public static let appGroupIdentifier = "group.com.xdc.shared"

    /// Resolves the App Group container on iOS when entitled & actually writable;
    /// on macOS (single app without Share Extension) or unsigned builds, uses standard Application Support.
    public static func containerDirectory(fileManager: FileManager = .default) -> URL {
        #if os(iOS)
        if let groupURL = fileManager.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier) {
            let storageDir = groupURL.appendingPathComponent("XDCStorage", isDirectory: true)
            if ensureWritableDirectory(storageDir, fileManager: fileManager) {
                return storageDir
            }
        }
        #endif
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        return appSupport.appendingPathComponent("XDC", isDirectory: true)
    }

    public static func sharedUserDefaults() -> UserDefaults {
        #if os(iOS)
        let fm = FileManager.default
        if let groupURL = fm.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier),
           ensureWritableDirectory(groupURL.appendingPathComponent("XDCStorage", isDirectory: true), fileManager: fm),
           let groupDefaults = UserDefaults(suiteName: appGroupIdentifier) {
            return groupDefaults
        }
        #endif
        return .standard
    }

    private static func ensureWritableDirectory(_ url: URL, fileManager: FileManager) -> Bool {
        do {
            try fileManager.createDirectory(at: url, withIntermediateDirectories: true)
            let probe = url.appendingPathComponent(".xdc_probe_\(UUID().uuidString)")
            try Data().write(to: probe, options: .atomic)
            try? fileManager.removeItem(at: probe)
            return true
        } catch {
            return false
        }
    }
}

public enum WeChatSizePreset: String, Codable, CaseIterable, Sendable, Identifiable {
    case compact1MB = "1mb"
    case recommended28MB = "2.8mb"
    case high48MB = "4.8mb"
    case unlimited = "unlimited"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .compact1MB: return "微信防静图推荐 (≤ 1.0 MB)"
        case .recommended28MB: return "高清动图表情 (≤ 2.8 MB)"
        case .high48MB: return "超高画质 (≤ 4.8 MB)"
        case .unlimited: return "原画不限体积"
        }
    }

    public var shortTitle: String {
        switch self {
        case .compact1MB: return "≤ 1 MB"
        case .recommended28MB: return "≤ 2.8 MB"
        case .high48MB: return "≤ 4.8 MB"
        case .unlimited: return "不限"
        }
    }

    public var maxBytes: Int? {
        switch self {
        case .compact1MB: return 1_000_000
        case .recommended28MB: return 2_800_000
        case .high48MB: return 4_800_000
        case .unlimited: return nil
        }
    }

    public var defaultMaxDimension: Int {
        switch self {
        case .compact1MB: return 360
        case .recommended28MB: return 480
        case .high48MB: return 540
        case .unlimited: return 720
        }
    }
}

public enum GIFFrameRatePreset: String, Codable, CaseIterable, Sendable, Identifiable {
    case auto = "auto"
    case fps10 = "10"
    case fps12 = "12"
    case fps15 = "15"
    case fps20 = "20"
    case fps25 = "25"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .auto: return "自动流畅 (推荐 16~20 fps)"
        case .fps10: return "10 fps (省体积)"
        case .fps12: return "12 fps (均衡)"
        case .fps15: return "15 fps (流畅)"
        case .fps20: return "20 fps (丝滑)"
        case .fps25: return "25 fps (极致丝滑·GIF上限)"
        }
    }

    public var shortTitle: String {
        switch self {
        case .auto: return "自动"
        case .fps10: return "10 fps"
        case .fps12: return "12 fps"
        case .fps15: return "15 fps"
        case .fps20: return "20 fps"
        case .fps25: return "25 fps"
        }
    }

    public var targetFPS: Double? {
        switch self {
        case .auto: return nil
        case .fps10: return 10
        case .fps12: return 12
        case .fps15: return 15
        case .fps20: return 20
        case .fps25: return 25
        }
    }
}

public struct AppSettingsSnapshot: Codable, Sendable, Equatable {
    public static let defaultFxEmbedBaseURL = "https://api.fxtwitter.com"

    public var fxEmbedBaseURL: String
    public var enableSyndicationFallback: Bool
    public var wechatSizePreset: WeChatSizePreset
    public var gifFrameRatePreset: GIFFrameRatePreset
    public var autoConvertTwitterGIF: Bool

    public init(
        fxEmbedBaseURL: String = Self.defaultFxEmbedBaseURL,
        enableSyndicationFallback: Bool = true,
        wechatSizePreset: WeChatSizePreset = .recommended28MB,
        gifFrameRatePreset: GIFFrameRatePreset = .auto,
        autoConvertTwitterGIF: Bool = true
    ) {
        self.fxEmbedBaseURL = fxEmbedBaseURL
        self.enableSyndicationFallback = enableSyndicationFallback
        self.wechatSizePreset = wechatSizePreset
        self.gifFrameRatePreset = gifFrameRatePreset
        self.autoConvertTwitterGIF = autoConvertTwitterGIF
    }

    public var normalizedFxEmbedBaseURL: URL {
        Self.normalizeBaseURL(fxEmbedBaseURL) ?? URL(string: Self.defaultFxEmbedBaseURL)!
    }

    public static func normalizeBaseURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let withScheme: String
        if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") {
            withScheme = trimmed
        } else {
            withScheme = "https://\(trimmed)"
        }
        let cleaned = withScheme.replacingOccurrences(of: "/+$", with: "", options: .regularExpression)
        guard let url = URL(string: cleaned), let host = url.host, !host.isEmpty else {
            return nil
        }
        return url
    }
}

@MainActor
public final class SettingsStore: ObservableObject {
    public static let shared = SettingsStore()

    private enum Keys {
        static let fxEmbedBaseURL = "xdc.fxEmbedBaseURL"
        static let enableSyndicationFallback = "xdc.enableSyndicationFallback"
        static let wechatSizePreset = "xdc.wechatSizePreset"
        static let gifFrameRatePreset = "xdc.gifFrameRatePreset"
        static let autoConvertTwitterGIF = "xdc.autoConvertTwitterGIF"
        static let hideDockIcon = "xdc.hideDockIcon"
    }

    private let defaults: UserDefaults

    @Published public var fxEmbedBaseURL: String {
        didSet { defaults.set(fxEmbedBaseURL, forKey: Keys.fxEmbedBaseURL) }
    }

    @Published public var enableSyndicationFallback: Bool {
        didSet { defaults.set(enableSyndicationFallback, forKey: Keys.enableSyndicationFallback) }
    }

    @Published public var wechatSizePreset: WeChatSizePreset {
        didSet { defaults.set(wechatSizePreset.rawValue, forKey: Keys.wechatSizePreset) }
    }

    @Published public var gifFrameRatePreset: GIFFrameRatePreset {
        didSet { defaults.set(gifFrameRatePreset.rawValue, forKey: Keys.gifFrameRatePreset) }
    }

    @Published public var autoConvertTwitterGIF: Bool {
        didSet { defaults.set(autoConvertTwitterGIF, forKey: Keys.autoConvertTwitterGIF) }
    }

    #if os(macOS)
    @Published public var hideDockIcon: Bool {
        didSet { defaults.set(hideDockIcon, forKey: Keys.hideDockIcon) }
    }
    #endif

    public init(defaults: UserDefaults? = nil) {
        let store = defaults ?? SharedContainer.sharedUserDefaults()
        self.defaults = store
        self.fxEmbedBaseURL = store.string(forKey: Keys.fxEmbedBaseURL) ?? AppSettingsSnapshot.defaultFxEmbedBaseURL
        if store.object(forKey: Keys.enableSyndicationFallback) != nil {
            self.enableSyndicationFallback = store.bool(forKey: Keys.enableSyndicationFallback)
        } else {
            self.enableSyndicationFallback = true
        }
        if let rawPreset = store.string(forKey: Keys.wechatSizePreset),
           let preset = WeChatSizePreset(rawValue: rawPreset) {
            self.wechatSizePreset = preset
        } else {
            self.wechatSizePreset = .recommended28MB
        }
        if let rawFPS = store.string(forKey: Keys.gifFrameRatePreset),
           let fpsPreset = GIFFrameRatePreset(rawValue: rawFPS) {
            self.gifFrameRatePreset = fpsPreset
        } else {
            self.gifFrameRatePreset = .auto
        }
        if store.object(forKey: Keys.autoConvertTwitterGIF) != nil {
            self.autoConvertTwitterGIF = store.bool(forKey: Keys.autoConvertTwitterGIF)
        } else {
            self.autoConvertTwitterGIF = true
        }
        #if os(macOS)
        if store.object(forKey: Keys.hideDockIcon) != nil {
            self.hideDockIcon = store.bool(forKey: Keys.hideDockIcon)
        } else {
            self.hideDockIcon = false
        }
        #endif
    }

    public var snapshot: AppSettingsSnapshot {
        AppSettingsSnapshot(
            fxEmbedBaseURL: fxEmbedBaseURL,
            enableSyndicationFallback: enableSyndicationFallback,
            wechatSizePreset: wechatSizePreset,
            gifFrameRatePreset: gifFrameRatePreset,
            autoConvertTwitterGIF: autoConvertTwitterGIF
        )
    }

    public func reloadFromStorage() {
        let savedBase = defaults.string(forKey: Keys.fxEmbedBaseURL) ?? AppSettingsSnapshot.defaultFxEmbedBaseURL
        if savedBase != fxEmbedBaseURL { fxEmbedBaseURL = savedBase }
        if defaults.object(forKey: Keys.enableSyndicationFallback) != nil {
            let val = defaults.bool(forKey: Keys.enableSyndicationFallback)
            if val != enableSyndicationFallback { enableSyndicationFallback = val }
        }
        if let rawPreset = defaults.string(forKey: Keys.wechatSizePreset),
           let preset = WeChatSizePreset(rawValue: rawPreset),
           preset != wechatSizePreset {
            wechatSizePreset = preset
        }
        if let rawFPS = defaults.string(forKey: Keys.gifFrameRatePreset),
           let fpsPreset = GIFFrameRatePreset(rawValue: rawFPS),
           fpsPreset != gifFrameRatePreset {
            gifFrameRatePreset = fpsPreset
        }
        if defaults.object(forKey: Keys.autoConvertTwitterGIF) != nil {
            let val = defaults.bool(forKey: Keys.autoConvertTwitterGIF)
            if val != autoConvertTwitterGIF { autoConvertTwitterGIF = val }
        }
        #if os(macOS)
        if defaults.object(forKey: Keys.hideDockIcon) != nil {
            let val = defaults.bool(forKey: Keys.hideDockIcon)
            if val != hideDockIcon { hideDockIcon = val }
        }
        #endif
    }

    public func resetFxEmbedToPublicDefault() {
        fxEmbedBaseURL = AppSettingsSnapshot.defaultFxEmbedBaseURL
    }
}
