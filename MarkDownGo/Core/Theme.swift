import AppKit
import Foundation

/// The app and Finder share one copy of the reading themes and offline renderers.
public struct Theme: Identifiable, Equatable {
    public let id: String
    /// Sidebar/preview swatch, so the picker can show the paper without rendering a document.
    public let paperHex: String
    public let inkHex: String

    public static let all: [Theme] = [
        Theme(id: "xuan", paperHex: "#FAF7F1", inkHex: "#1C1B18"),
        Theme(id: "zhu", paperHex: "#FCFAF6", inkHex: "#A8342A"),
        Theme(id: "ye", paperHex: "#17171B", inkHex: "#E9E5DB"),
    ]

    public static let fallback = all[0]

    public static func named(_ id: String) -> Theme {
        all.first { $0.id == id } ?? fallback
    }

    private final class ResourceToken {}
    public static let resources = Bundle(for: ResourceToken.self)

    public func css() -> String {
        ["layout", id].compactMap { name in
            guard let url = Self.resources.url(forResource: name, withExtension: "css", subdirectory: "Themes") else { return nil }
            return try? String(contentsOf: url, encoding: .utf8)
        }.joined(separator: "\n")
    }

    /// Paper and ink as AppKit colours, for the native WYSIWYG preview.
    public var paperColor: NSColor { NSColor(hex: paperHex) ?? .textBackgroundColor }
    public var inkColor: NSColor { NSColor(hex: inkHex) ?? .labelColor }
}

/// How QuickLook should present a Markdown file in Finder's preview pane.
public enum QuickLookMode: String, CaseIterable {
    case rendered
    /// Native styled text: markers stripped, same scanner as the editor, no WebKit involved.
    case wysiwyg
    case code

    public var localizationKey: String { "quicklook.mode.\(rawValue)" }
}

extension NSColor {
    /// `#RRGGBB` → NSColor. Lives here so the app and the QuickLook extension share one parser.
    public convenience init?(hex: String) {
        let value = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard value.count == 6, let number = UInt32(value, radix: 16) else { return nil }
        self.init(srgbRed: CGFloat((number >> 16) & 0xFF) / 255,
                  green: CGFloat((number >> 8) & 0xFF) / 255,
                  blue: CGFloat(number & 0xFF) / 255,
                  alpha: 1)
    }
}
