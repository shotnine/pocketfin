import Foundation

/// A JSON object as built for responses (serialised with JSONSerialization).
public typealias JSONObject = [String: Any]

/// Jellyfin uses 32 lowercase hex characters (a GUID in "N" format) for ids.
enum IDs {
    /// A stable 128-bit id from a string (two FNV-1a 64 lanes with different seeds).
    static func stable(_ s: String) -> String {
        var a: UInt64 = 0xcbf29ce484222325
        var b: UInt64 = 0x84222325cbf29ce4 ^ 0x9e3779b97f4a7c15
        for byte in s.utf8 {
            a ^= UInt64(byte); a = a &* 0x100000001b3
            b ^= UInt64(byte) &+ 0x5b; b = b &* 0x100000001b3
            b = (b << 7) | (b >> 57)
        }
        a ^= a >> 33; a = a &* 0xff51afd7ed558ccd; a ^= a >> 33
        b ^= b >> 29; b = b &* 0xc4ceb9fe1a85ec53; b ^= b >> 32
        return hex(a) + hex(b)
    }

    static func random() -> String {
        hex(UInt64.random(in: .min ... .max)) + hex(UInt64.random(in: .min ... .max))
    }

    private static func hex(_ v: UInt64) -> String {
        let s = String(v, radix: 16)
        return String(repeating: "0", count: 16 - s.count) + s
    }

    /// Accepts dashed or upper-case GUIDs from clients.
    static func normalize(_ s: String) -> String {
        s.lowercased().replacingOccurrences(of: "-", with: "")
    }
}

/// 1 tick = 100 ns, as in .NET.
enum Ticks {
    static let perSecond: Int64 = 10_000_000
    static func from(seconds: Double) -> Int64 { Int64(seconds * Double(perSecond)) }
}

enum JSON {
    static func data(_ value: Any) -> Data {
        (try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .withoutEscapingSlashes])) ?? Data("{}".utf8)
    }

    static func parse(_ data: Data) -> Any? {
        guard !data.isEmpty else { return nil }
        return try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
    }
}

extension Dictionary where Key == String, Value == Any {
    /// Case-insensitive lookup, as ASP.NET binds JSON bodies.
    func ci(_ key: String) -> Any? {
        if let v = self[key] { return v }
        let k = key.lowercased()
        return first { $0.key.lowercased() == k }?.value
    }

    func ciString(_ key: String) -> String? {
        switch ci(key) {
        case let s as String: return s
        case let n as NSNumber: return n.stringValue
        default: return nil
        }
    }

    func ciInt64(_ key: String) -> Int64? {
        switch ci(key) {
        case let n as NSNumber: return n.int64Value
        case let s as String: return Int64(s)
        default: return nil
        }
    }

    func ciBool(_ key: String) -> Bool? {
        switch ci(key) {
        case let b as Bool: return b
        case let n as NSNumber: return n.boolValue
        case let s as String: return s.lowercased() == "true"
        default: return nil
        }
    }
}

enum DateFormat {
    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let lock = NSLock()
    private static let rfc1123: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "GMT")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        return f
    }()

    static func http(_ d: Date) -> String {
        lock.lock(); defer { lock.unlock() }
        return rfc1123.string(from: d)
    }

    /// .NET style: 2026-12-07T12:00:00.0000000Z
    static func string(_ d: Date) -> String {
        lock.lock(); defer { lock.unlock() }
        let s = iso.string(from: d) // 2026-12-07T12:00:00.000Z
        return s.replacingOccurrences(of: "Z", with: "0000Z")
    }

    /// Reads what clients send: with or without fractional seconds.
    static func parse(_ s: String) -> Date? {
        lock.lock(); defer { lock.unlock() }
        return iso.date(from: s) ?? ISO8601DateFormatter().date(from: s)
    }
}

/// A tiny lock-protected box.
final class Locked<T>: @unchecked Sendable {
    private var value: T
    private let lock = NSLock()
    init(_ v: T) { value = v }
    func get() -> T { lock.lock(); defer { lock.unlock() }; return value }
    func set(_ v: T) { lock.lock(); value = v; lock.unlock() }
    @discardableResult
    func mutate<R>(_ f: (inout T) -> R) -> R { lock.lock(); defer { lock.unlock() }; return f(&value) }
}

enum MimeTypes {
    static func forExtension(_ ext: String) -> String {
        switch ext.lowercased() {
        case "mp4", "m4v": return "video/mp4"
        case "mkv": return "video/x-matroska"
        case "mov": return "video/quicktime"
        case "avi": return "video/x-msvideo"
        case "webm": return "video/webm"
        case "ts", "m2ts", "mts": return "video/mp2t"
        case "wmv": return "video/x-ms-wmv"
        case "mpg", "mpeg": return "video/mpeg"
        case "flv": return "video/x-flv"
        case "3gp": return "video/3gpp"
        case "mp3": return "audio/mpeg"
        case "m4a", "m4b", "aac": return "audio/mp4"
        case "flac": return "audio/flac"
        case "ogg", "oga": return "audio/ogg"
        case "opus": return "audio/opus"
        case "wav": return "audio/wav"
        case "aiff", "aif": return "audio/aiff"
        case "wma": return "audio/x-ms-wma"
        case "jpg", "jpeg": return "image/jpeg"
        case "png": return "image/png"
        case "webp": return "image/webp"
        case "gif": return "image/gif"
        case "srt": return "application/x-subrip"
        case "vtt": return "text/vtt"
        case "ass", "ssa": return "text/x-ssa"
        default: return "application/octet-stream"
        }
    }
}

enum Languages {
    private static let twoToThree: [String: String] = [
        "en": "eng", "de": "ger", "fr": "fre", "es": "spa", "it": "ita", "pt": "por", "nl": "dut",
        "sv": "swe", "no": "nor", "nb": "nob", "da": "dan", "fi": "fin", "pl": "pol", "ru": "rus",
        "ja": "jpn", "zh": "chi", "ko": "kor", "ar": "ara", "he": "heb", "tr": "tur", "el": "gre",
        "hu": "hun", "cs": "cze", "ro": "rum", "hi": "hin", "th": "tha", "vi": "vie", "id": "ind",
        "uk": "ukr", "fa": "per", "ms": "may", "hr": "hrv", "sr": "srp", "bg": "bul", "sk": "slo",
    ]
    private static let names: [String: String] = [
        "eng": "English", "ger": "German", "deu": "German", "fre": "French", "fra": "French",
        "spa": "Spanish", "ita": "Italian", "por": "Portuguese", "dut": "Dutch", "nld": "Dutch",
        "swe": "Swedish", "nor": "Norwegian", "nob": "Norwegian", "dan": "Danish", "fin": "Finnish",
        "pol": "Polish", "rus": "Russian", "jpn": "Japanese", "chi": "Chinese", "zho": "Chinese",
        "kor": "Korean", "ara": "Arabic", "heb": "Hebrew", "tur": "Turkish", "gre": "Greek",
        "ell": "Greek", "hun": "Hungarian", "cze": "Czech", "ces": "Czech", "rum": "Romanian",
        "ron": "Romanian", "hin": "Hindi", "tha": "Thai", "vie": "Vietnamese", "ind": "Indonesian",
        "ukr": "Ukrainian", "per": "Persian", "fas": "Persian", "may": "Malay", "hrv": "Croatian",
        "srp": "Serbian", "bul": "Bulgarian", "slo": "Slovak", "slk": "Slovak",
    ]

    /// Normalises "en", "eng", "en-US" to a 3-letter code, or nil when it doesn't look like a language.
    static func code(_ raw: String?) -> String? {
        guard var s = raw?.lowercased(), !s.isEmpty, s != "und" else { return nil }
        if let dash = s.firstIndex(where: { $0 == "-" || $0 == "_" }) { s = String(s[..<dash]) }
        if s.count == 2 { return twoToThree[s] }
        if s.count == 3, s.allSatisfy({ $0.isLetter }) { return s }
        return nil
    }

    static func displayName(_ code: String?) -> String? {
        guard let c = code else { return nil }
        return names[c] ?? c.uppercased()
    }
}
