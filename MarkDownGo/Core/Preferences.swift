import Foundation

/// User-facing preferences, stored in `UserDefaults` so SwiftUI's `@AppStorage` can bind to the same
/// keys without a second source of truth.
public enum PreferenceKey {
    public static let fontSize = "mdg.fontSize"
    public static let softWrap = "mdg.softWrap"
    public static let lineNumbers = "mdg.lineNumbers"
    public static let imageMode = "mdg.imageMode"
    public static let language = "mdg.language"
    public static let appearance = "mdg.appearance"
    public static let theme = "mdg.theme"
    public static let quickLookMode = "mdg.quickLookMode"
    /// Container holding the extension's read-only settings snapshot.
    public static let extensionDomain = "com.sparkconch.MarkDownGo.quicklook"
}

/// Light / dark / follow the system. Mapped to `NSAppearance` in the app layer (Core stays AppKit-free).
public enum AppearanceMode: String, CaseIterable {
    case system
    case light
    case dark
}

public enum InterfaceLanguage: String, CaseIterable {
    case system
    case english = "en"
    case chinese = "zh-Hans"
}

public enum Preferences {
    public static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            PreferenceKey.fontSize: 15.0,
            PreferenceKey.softWrap: true,
            PreferenceKey.lineNumbers: true,
            PreferenceKey.imageMode: ImageStore.Mode.directory.rawValue,
            PreferenceKey.language: InterfaceLanguage.system.rawValue,
            PreferenceKey.appearance: AppearanceMode.system.rawValue,
            PreferenceKey.theme: Theme.fallback.id,
            PreferenceKey.quickLookMode: QuickLookMode.rendered.rawValue,
        ])
    }

    public static var fontSize: Double { (UserDefaults.standard.object(forKey: PreferenceKey.fontSize) as? Double) ?? 15 }
    public static var softWrap: Bool { UserDefaults.standard.bool(forKey: PreferenceKey.softWrap) }
    public static var lineNumbers: Bool { UserDefaults.standard.bool(forKey: PreferenceKey.lineNumbers) }

    public static var imageMode: ImageStore.Mode {
        ImageStore.Mode(rawValue: UserDefaults.standard.string(forKey: PreferenceKey.imageMode) ?? "") ?? .directory
    }

    public static var appearance: AppearanceMode {
        AppearanceMode(rawValue: UserDefaults.standard.string(forKey: PreferenceKey.appearance) ?? "") ?? .system
    }

    public static var theme: Theme {
        Theme.named(UserDefaults.standard.string(forKey: PreferenceKey.theme) ?? Theme.fallback.id)
    }

    public static var quickLookMode: QuickLookMode {
        QuickLookMode(rawValue: UserDefaults.standard.string(forKey: PreferenceKey.quickLookMode) ?? "") ?? .rendered
    }

    public static var language: InterfaceLanguage {
        InterfaceLanguage(rawValue: UserDefaults.standard.string(forKey: PreferenceKey.language) ?? "") ?? .system
    }

    /// System panels use AppleLanguages on next launch; our own labels update immediately.
    public static func applyLanguage(_ language: InterfaceLanguage) {
        if language == .system {
            UserDefaults.standard.removeObject(forKey: "AppleLanguages")
        } else {
            UserDefaults.standard.set([language.rawValue], forKey: "AppleLanguages")
        }
    }

    public static let didChange = Notification.Name("mdg.preferencesDidChange")

    public static func notifyChanged(_ key: String) {
        NotificationCenter.default.post(name: didChange, object: key)
    }

    /// Ad-hoc builds have no App Group. Both processes use the extension's own container.
    public static var extensionConfigURL: URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        // Inside the sandbox the home directory *is* the container's Data folder; outside it we
        // have to reach into the container by name. Both spellings must resolve to one file.
        let containerData = home.path.contains("/Library/Containers/")
            ? home
            : home.appendingPathComponent("Library/Containers/\(PreferenceKey.extensionDomain)/Data", isDirectory: true)
        return containerData
            .appendingPathComponent("Library/Application Support/MarkDownGo", isDirectory: true)
            .appendingPathComponent("config.json")
    }

    /// Written by the host whenever the theme or preview mode changes.
    @discardableResult
    public static func writeExtensionConfig() -> Bool {
        guard let url = extensionConfigURL else { return false }
        let payload: [String: String] = [
            PreferenceKey.theme: theme.id,
            PreferenceKey.quickLookMode: quickLookMode.rawValue,
        ]
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            let data = try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    /// Read side, used by the QuickLook extension.
    public static func extensionSettings() -> (QuickLookMode, Theme) {
        guard let url = extensionConfigURL, let data = try? Data(contentsOf: url),
              let values = try? JSONDecoder().decode([String: String].self, from: data)
        else { return (.rendered, .fallback) }
        return (QuickLookMode(rawValue: values[PreferenceKey.quickLookMode] ?? "") ?? .rendered,
                Theme.named(values[PreferenceKey.theme] ?? Theme.fallback.id))
    }
}
