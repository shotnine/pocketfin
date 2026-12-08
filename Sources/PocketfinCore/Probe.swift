import Foundation

/// What a lightweight container probe found out about a media file.
public struct ProbeResult: Codable, Sendable {
    public var duration: Double?
    public var streams: [StreamInfo] = []
    // Tags (filled in by the platform's audio tag reader where available).
    public var title: String?
    public var artist: String?
    public var albumArtist: String?
    public var album: String?
    public var track: Int?
    public var disc: Int?
    public var year: Int?
    public var genre: String?

    public init() {}
}

public struct StreamInfo: Codable, Sendable {
    public enum Kind: String, Codable, Sendable { case video = "Video", audio = "Audio", subtitle = "Subtitle" }
    public var kind: Kind
    public var codec: String
    public var language: String?
    public var title: String?
    public var isDefault: Bool = false
    public var isForced: Bool = false
    public var width: Int?
    public var height: Int?
    public var channels: Int?
    public var sampleRate: Int?
    /// Display rotation in degrees (phone videos are stored landscape with a 90° matrix).
    public var rotation: Int?

    /// Width and height as the video is shown, after rotation.
    public var displaySize: (width: Int, height: Int)? {
        guard let w = width, let h = height else { return nil }
        if let r = rotation, abs(r) % 180 == 90 { return (h, w) }
        return (w, h)
    }

    public init(kind: Kind, codec: String) { self.kind = kind; self.codec = codec }
}

/// Reads byte ranges from a file.
struct FileReader {
    let handle: FileHandle
    let size: UInt64

    init?(url: URL) {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        handle = h
        size = (try? h.seekToEnd()) ?? 0
    }

    func read(at offset: UInt64, count: Int) -> Data {
        guard offset < size, count > 0 else { return Data() }
        try? handle.seek(toOffset: offset)
        return (try? handle.read(upToCount: count)) ?? Data()
    }

    func close() { try? handle.close() }
}

extension Data {
    func be(_ off: Int, _ n: Int) -> UInt64 {
        guard off >= 0, off + n <= count else { return 0 }
        var v: UInt64 = 0
        for i in 0..<n { v = (v << 8) | UInt64(self[startIndex + off + i]) }
        return v
    }

    func fourCC(_ off: Int) -> String {
        guard off >= 0, off + 4 <= count else { return "" }
        return String(decoding: self[(startIndex + off)..<(startIndex + off + 4)], as: UTF8.self)
    }
}

public enum Prober {
    static let videoExtensions: Set<String> = ["mp4", "m4v", "mkv", "mov", "avi", "webm", "ts", "m2ts", "mts", "wmv", "mpg", "mpeg", "flv", "3gp", "ogv"]
    static let audioExtensions: Set<String> = ["mp3", "m4a", "m4b", "aac", "flac", "ogg", "oga", "opus", "wav", "aiff", "aif", "wma", "alac"]

    public static func probe(_ url: URL) -> ProbeResult? {
        switch url.pathExtension.lowercased() {
        case "mp4", "m4v", "mov", "m4a", "m4b", "3gp": return MP4Probe.probe(url)
        case "mkv", "webm", "mka": return MKVProbe.probe(url)
        default: return nil
        }
    }
}

// MARK: - MP4 / QuickTime

enum MP4Probe {
    static func probe(_ url: URL) -> ProbeResult? {
        guard let r = FileReader(url: url) else { return nil }
        defer { r.close() }
        // Walk top-level boxes to find moov (it may be at the end of the file).
        var off: UInt64 = 0
        while off + 8 <= r.size {
            let hdr = r.read(at: off, count: 16)
            guard hdr.count >= 8 else { break }
            var size = hdr.be(0, 4)
            let type = hdr.fourCC(4)
            var headerLen: UInt64 = 8
            if size == 1 { size = hdr.be(8, 8); headerLen = 16 } else if size == 0 { size = r.size - off }
            guard size >= headerLen else { break }
            if type == "moov" {
                let len = size - headerLen
                guard len < 64 << 20 else { return nil }
                return parseMoov(r.read(at: off + headerLen, count: Int(len)))
            }
            off += size
        }
        return nil
    }

    /// Iterates child boxes of `data` in [start, end): (type, payloadStart, payloadEnd).
    static func boxes(_ d: Data, _ start: Int, _ end: Int) -> [(String, Int, Int)] {
        var out: [(String, Int, Int)] = []
        var p = start
        while p + 8 <= end {
            var size = Int(d.be(p, 4))
            let type = d.fourCC(p + 4)
            var h = 8
            if size == 1 { size = Int(d.be(p + 8, 8)); h = 16 } else if size == 0 { size = end - p }
            guard size >= h, p + size <= end else { break }
            out.append((type, p + h, p + size))
            p += size
        }
        return out
    }

    static func child(_ d: Data, _ s: Int, _ e: Int, _ name: String) -> (Int, Int)? {
        boxes(d, s, e).first { $0.0 == name }.map { ($0.1, $0.2) }
    }

    static func parseMoov(_ d: Data) -> ProbeResult {
        var res = ProbeResult()
        for (type, s, e) in boxes(d, 0, d.count) {
            if type == "mvhd" {
                let v = d.be(s, 1)
                let (ts, dur) = v == 1 ? (d.be(s + 20, 4), d.be(s + 24, 8)) : (d.be(s + 12, 4), d.be(s + 16, 4))
                if ts > 0 { res.duration = Double(dur) / Double(ts) }
            } else if type == "trak" {
                if let st = parseTrak(d, s, e) { res.streams.append(st) }
            }
        }
        return res
    }

    static func parseTrak(_ d: Data, _ s: Int, _ e: Int) -> StreamInfo? {
        guard let (ms, me) = child(d, s, e, "mdia") else { return nil }
        var language: String?
        if let (hs, _) = child(d, ms, me, "mdhd") {
            let v = d.be(hs, 1)
            let langOff = hs + (v == 1 ? 32 : 20)
            let packed = d.be(langOff, 2)
            if packed != 0, packed != 0x7FFF {
                let chars = [(packed >> 10) & 31, (packed >> 5) & 31, packed & 31].map { Character(UnicodeScalar(UInt8($0 + 0x60))) }
                language = Languages.code(String(chars))
            }
        }
        guard let (hs, _) = child(d, ms, me, "hdlr") else { return nil }
        let handler = d.fourCC(hs + 8)
        guard let (ns, ne) = child(d, ms, me, "minf"),
              let (ss, se) = child(d, ns, ne, "stbl"),
              let (ds, de) = child(d, ss, se, "stsd") else { return nil }
        // stsd: version/flags(4) + entry count(4), then sample entries (boxes).
        guard let (fourcc, es, _) = boxes(d, ds + 8, de).first else { return nil }
        var st: StreamInfo
        switch handler {
        case "vide":
            st = StreamInfo(kind: .video, codec: videoCodec(fourcc))
            // VisualSampleEntry: 6 reserved + 2 dref + 16 predefined/reserved, then width, height.
            st.width = Int(d.be(es + 24, 2)); st.height = Int(d.be(es + 26, 2))
        case "soun":
            st = StreamInfo(kind: .audio, codec: audioCodec(fourcc))
            st.channels = Int(d.be(es + 16, 2))
            st.sampleRate = Int(d.be(es + 24, 2))
        case "sbtl", "subt", "text", "clcp":
            st = StreamInfo(kind: .subtitle, codec: fourcc == "wvtt" ? "webvtt" : "mov_text")
        default:
            return nil
        }
        st.language = language
        // tkhd flags bit 0 = enabled; treat the first enabled track of a kind as default later.
        if let (ts, _) = child(d, s, e, "tkhd") {
            st.isDefault = d.be(ts + 1, 3) & 1 == 1
            if st.kind == .video {
                // Matrix {a b u, c d v, x y w} in 16.16 fixed point; a = cos, b = sin of the rotation.
                let m = ts + (d.be(ts, 1) == 1 ? 52 : 40)
                let a = Int32(bitPattern: UInt32(d.be(m, 4)))
                let b = Int32(bitPattern: UInt32(d.be(m + 4, 4)))
                if a != 0 || b != 0 {
                    let deg = Int((atan2(Double(b), Double(a)) * 180 / .pi).rounded())
                    if deg != 0 { st.rotation = deg }
                }
            }
        }
        return st
    }

    static func videoCodec(_ f: String) -> String {
        switch f {
        case "avc1", "avc3": return "h264"
        case "hvc1", "hev1": return "hevc"
        case "dvh1", "dvhe": return "hevc"
        case "av01": return "av1"
        case "vp09": return "vp9"
        case "mp4v": return "mpeg4"
        case "jpeg", "mjpa": return "mjpeg"
        case "apch", "apcn", "apcs", "apco", "ap4h": return "prores"
        default: return f.trimmingCharacters(in: .whitespaces).lowercased()
        }
    }

    static func audioCodec(_ f: String) -> String {
        switch f {
        case "mp4a": return "aac"
        case "ac-3": return "ac3"
        case "ec-3": return "eac3"
        case "alac": return "alac"
        case "Opus": return "opus"
        case "fLaC": return "flac"
        case ".mp3": return "mp3"
        case "lpcm", "sowt", "twos": return "pcm_s16le"
        default: return f.trimmingCharacters(in: .whitespaces).lowercased()
        }
    }
}

// MARK: - Matroska / WebM

enum MKVProbe {
    static let segmentID: UInt64 = 0x18538067
    static let seekHeadID: UInt64 = 0x114D9B74
    static let infoID: UInt64 = 0x1549A966
    static let tracksID: UInt64 = 0x1654AE6B
    static let clusterID: UInt64 = 0x1F43B675

    /// Reads an EBML element id (with its marker bits kept, as ids are written in specs).
    static func readID(_ d: Data, _ p: inout Int) -> UInt64? {
        guard p < d.count else { return nil }
        let first = d[d.startIndex + p]
        var len = 1
        var mask: UInt8 = 0x80
        while len <= 4, first & mask == 0 { len += 1; mask >>= 1 }
        guard len <= 4, p + len <= d.count else { return nil }
        let v = d.be(p, len)
        p += len
        return v
    }

    /// Reads an EBML size (marker bit removed). Returns UInt64.max for "unknown".
    static func readSize(_ d: Data, _ p: inout Int) -> UInt64? {
        guard p < d.count else { return nil }
        let first = d[d.startIndex + p]
        var len = 1
        var mask: UInt8 = 0x80
        while len <= 8, first & mask == 0 { len += 1; mask >>= 1 }
        guard len <= 8, p + len <= d.count else { return nil }
        var v = UInt64(first & (mask &- 1))
        var allOnes = v == UInt64(mask &- 1)
        for i in 1..<len {
            let b = d[d.startIndex + p + i]
            if b != 0xFF { allOnes = false }
            v = (v << 8) | UInt64(b)
        }
        p += len
        return allOnes ? UInt64.max : v
    }

    struct Element { let id: UInt64; let start: Int; let end: Int }

    static func children(_ d: Data, _ s: Int, _ e: Int) -> [Element] {
        var out: [Element] = []
        var p = s
        while p < e {
            guard let id = readID(d, &p), let size = readSize(d, &p) else { break }
            let end = size == UInt64.max ? e : min(e, p + Int(min(size, UInt64(Int.max / 2))))
            out.append(Element(id: id, start: p, end: end))
            p = end
        }
        return out
    }

    static func uint(_ d: Data, _ el: Element) -> UInt64 { d.be(el.start, min(8, el.end - el.start)) }
    static func float(_ d: Data, _ el: Element) -> Double {
        switch el.end - el.start {
        case 4: return Double(Float(bitPattern: UInt32(d.be(el.start, 4))))
        case 8: return Double(bitPattern: d.be(el.start, 8))
        default: return 0
        }
    }
    static func string(_ d: Data, _ el: Element) -> String {
        String(decoding: d[(d.startIndex + el.start)..<(d.startIndex + el.end)], as: UTF8.self)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\0"))
    }

    static func probe(_ url: URL) -> ProbeResult? {
        guard let r = FileReader(url: url) else { return nil }
        defer { r.close() }
        let head = r.read(at: 0, count: 64)
        var p = 0
        guard readID(head, &p) == 0x1A45DFA3, let hsize = readSize(head, &p) else { return nil }
        var off = UInt64(p) + hsize
        // Segment header
        let segHead = r.read(at: off, count: 16)
        p = 0
        guard readID(segHead, &p) == segmentID, readSize(segHead, &p) != nil else { return nil }
        let segData = off + UInt64(p)
        off = segData

        var info: Data?
        var tracks: Data?
        var seeks: [UInt64: UInt64] = [:]

        func readElement(at o: UInt64) -> (UInt64, UInt64, UInt64)? { // id, dataOffset, size
            let h = r.read(at: o, count: 12)
            var q = 0
            guard let id = readID(h, &q), let size = readSize(h, &q) else { return nil }
            return (id, o + UInt64(q), size)
        }

        var steps = 0
        while off < r.size, steps < 64, info == nil || tracks == nil {
            steps += 1
            guard let (id, dataOff, size) = readElement(at: off) else { break }
            if id == clusterID || size == UInt64.max { break }
            if size < 8 << 20 {
                switch id {
                case infoID: info = r.read(at: dataOff, count: Int(size))
                case tracksID: tracks = r.read(at: dataOff, count: Int(size))
                case seekHeadID:
                    let sh = r.read(at: dataOff, count: Int(size))
                    for seek in children(sh, 0, sh.count) where seek.id == 0x4DBB {
                        var sid: UInt64?; var pos: UInt64?
                        for c in children(sh, seek.start, seek.end) {
                            if c.id == 0x53AB { sid = uint(sh, c) }
                            if c.id == 0x53AC { pos = uint(sh, c) }
                        }
                        if let sid, let pos { seeks[sid] = pos }
                    }
                default: break
                }
            }
            off = dataOff + size
        }
        // Tracks/Info after the clusters: follow the SeekHead.
        for (want, isInfo) in [(infoID, true), (tracksID, false)] where (isInfo ? info : tracks) == nil {
            if let pos = seeks[want], let (id, dataOff, size) = readElement(at: segData + pos), id == want, size < 8 << 20 {
                let data = r.read(at: dataOff, count: Int(size))
                if isInfo { info = data } else { tracks = data }
            }
        }

        var res = ProbeResult()
        if let info {
            var scale: Double = 1_000_000
            var dur: Double?
            for el in children(info, 0, info.count) {
                if el.id == 0x2AD7B1 { scale = Double(uint(info, el)) }
                if el.id == 0x4489 { dur = float(info, el) }
                if el.id == 0x7BA9, res.title == nil { res.title = string(info, el) }
            }
            if let dur { res.duration = dur * scale / 1e9 }
        }
        if let tracks {
            for entry in children(tracks, 0, tracks.count) where entry.id == 0xAE {
                if let st = parseTrack(tracks, entry) { res.streams.append(st) }
            }
        }
        return res
    }

    static func parseTrack(_ d: Data, _ entry: Element) -> StreamInfo? {
        var type: UInt64 = 0
        var codecID = ""
        var lang: String? = "eng" // Matroska default
        var bcp47: String?
        var name: String?
        var isDefault = true
        var forced = false
        var w: Int?, h: Int?, ch: Int?, sr: Int?
        for el in children(d, entry.start, entry.end) {
            switch el.id {
            case 0x83: type = uint(d, el)
            case 0x86: codecID = string(d, el)
            case 0x22B59C: lang = string(d, el)
            case 0x22B59D: bcp47 = string(d, el)
            case 0x536E: name = string(d, el)
            case 0x88: isDefault = uint(d, el) != 0
            case 0x55AA: forced = uint(d, el) != 0
            case 0xE0:
                for v in children(d, el.start, el.end) {
                    if v.id == 0xB0 { w = Int(uint(d, v)) }
                    if v.id == 0xBA { h = Int(uint(d, v)) }
                }
            case 0xE1:
                for a in children(d, el.start, el.end) {
                    if a.id == 0x9F { ch = Int(uint(d, a)) }
                    if a.id == 0xB5 { sr = Int(float(d, a)) }
                }
            default: break
            }
        }
        let kind: StreamInfo.Kind
        switch type {
        case 1: kind = .video
        case 2: kind = .audio
        case 17: kind = .subtitle
        default: return nil
        }
        var st = StreamInfo(kind: kind, codec: codec(codecID))
        st.language = Languages.code(bcp47 ?? lang)
        st.title = name
        st.isDefault = isDefault
        st.isForced = forced
        st.width = w; st.height = h; st.channels = ch; st.sampleRate = sr
        return st
    }

    static func codec(_ id: String) -> String {
        let map: [(String, String)] = [
            ("V_MPEG4/ISO/AVC", "h264"), ("V_MPEGH/ISO/HEVC", "hevc"), ("V_AV1", "av1"), ("V_VP9", "vp9"),
            ("V_VP8", "vp8"), ("V_MPEG2", "mpeg2video"), ("V_MPEG4/ISO", "mpeg4"), ("V_MS/VFW", "mpeg4"),
            ("V_THEORA", "theora"),
            ("A_AAC", "aac"), ("A_EAC3", "eac3"), ("A_AC3", "ac3"), ("A_DTS", "dts"), ("A_TRUEHD", "truehd"),
            ("A_OPUS", "opus"), ("A_VORBIS", "vorbis"), ("A_FLAC", "flac"), ("A_MPEG/L3", "mp3"),
            ("A_MPEG/L2", "mp2"), ("A_PCM", "pcm_s16le"), ("A_ALAC", "alac"),
            ("S_TEXT/UTF8", "subrip"), ("S_TEXT/ASS", "ass"), ("S_TEXT/SSA", "ssa"), ("S_TEXT/WEBVTT", "webvtt"),
            ("S_HDMV/PGS", "PGSSUB"), ("S_VOBSUB", "dvdsub"), ("S_DVBSUB", "dvbsub"),
        ]
        for (prefix, name) in map where id.hasPrefix(prefix) { return name }
        return id.lowercased()
    }
}
