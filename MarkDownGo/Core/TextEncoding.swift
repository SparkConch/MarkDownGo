import Foundation

/// Text file encoding detection and round-trip-safe persistence.
/// A BOM is authoritative. Otherwise prefer strict UTF-8, then legacy encodings that reproduce
/// the original bytes. Some CJK encodings are ambiguous; prefer GB18030 in those cases.
public enum TextEncoding: Equatable {
    case utf8
    case utf16LE
    case utf16BE
    case gb18030
    case big5
    case shiftJIS
    case eucJP
    case eucKR
    case windows1252

    /// Ordered probe list. GB18030 before Big5/Shift-JIS: it is a superset of ASCII with a dense
    /// two-byte space, and misreading a Chinese file as Big5 is the worse failure.
    public static let detectionOrder: [TextEncoding] = [.utf8, .gb18030, .big5, .shiftJIS, .eucJP, .eucKR, .windows1252]

    public var cfEncoding: String.Encoding {
        switch self {
        case .utf8: return .utf8
        case .utf16LE: return .utf16LittleEndian
        case .utf16BE: return .utf16BigEndian
        case .gb18030: return Self.legacy(.GB_18030_2000)
        case .big5: return Self.legacy(.big5)
        case .shiftJIS: return Self.legacy(.shiftJIS)
        case .eucJP: return Self.legacy(.EUC_JP)
        case .eucKR: return Self.legacy(.EUC_KR)
        case .windows1252: return .windowsCP1252
        }
    }

    /// CFStringEncoding and NSStringEncoding are different numbering schemes; the conversion
    /// function is the only correct bridge between them.
    private static func legacy(_ encoding: CFStringEncodings) -> String.Encoding {
        let cf = CFStringEncoding(encoding.rawValue)
        return String.Encoding(rawValue: UInt(CFStringConvertEncodingToNSStringEncoding(cf)))
    }

    private var bom: [UInt8] {
        switch self {
        case .utf8: return [0xEF, 0xBB, 0xBF]
        case .utf16LE: return [0xFF, 0xFE]
        case .utf16BE: return [0xFE, 0xFF]
        default: return []
        }
    }

    /// Strictly decode a file, removing an authoritative BOM from the returned body while retaining
    /// its metadata for a byte-faithful save. Invalid input is never made editable through replacement.
    public static func decode(_ data: Data) throws -> (text: String, encoding: TextEncoding, hasBOM: Bool) {
        for encoding in [TextEncoding.utf8, .utf16LE, .utf16BE] where data.starts(with: encoding.bom) {
            let body = data.dropFirst(encoding.bom.count)
            // Foundation can silently truncate an odd final UTF-16 byte. Compare the bytes,
            // not the presence of U+FFFD, which can itself be legitimate document text.
            guard let text = String(data: body, encoding: encoding.cfEncoding),
                  encoding == .utf8 || text.data(using: encoding.cfEncoding) == body else {
                throw CocoaError(.fileReadInapplicableStringEncoding)
            }
            return (text, encoding, true)
        }
        for encoding in detectionOrder {
            guard let text = String(data: data, encoding: encoding.cfEncoding) else { continue }
            if encoding == .utf8 { return (text, encoding, false) }
            if encoding == .windows1252 && data.contains(where: { [0x81, 0x8D, 0x8F, 0x90, 0x9D].contains($0) }) {
                continue
            }
            if text.data(using: encoding.cfEncoding) == data { return (text, encoding, false) }
        }
        throw CocoaError(.fileReadInapplicableStringEncoding)
    }

    /// Detect the encoding of `data` for legacy callers that only need a label. Use `decode(_:)`
    /// when content is going to be opened; it rejects malformed input instead of choosing a fallback.
    public static func detect(_ data: Data) -> TextEncoding {
        (try? decode(data).encoding) ?? .windows1252
    }

    /// Encode `text` losslessly in this encoding, or nil when the text contains characters it
    /// cannot represent (callers fall back to UTF-8).
    public func encode(_ text: String, hasBOM: Bool = false) -> Data? {
        let body: Data
        if self == .utf8 {
            body = Data(text.utf8)
        } else {
            guard let data = text.data(using: cfEncoding, allowLossyConversion: false),
                  String(data: data, encoding: cfEncoding)?.utf8.elementsEqual(text.utf8) == true else { return nil }
            body = data
        }
        return hasBOM ? Data(bom) + body : body
    }
}
