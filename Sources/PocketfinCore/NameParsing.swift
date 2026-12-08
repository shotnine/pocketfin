import Foundation

enum NameParsing {
    private static func re(_ p: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: p, options: [.caseInsensitive])
    }

    private static let yearRE = re(#"[\(\[ ._-]((?:19|20)\d{2})(?:[\)\] ._-]|$)"#)
    private static let qualityRE = re(#"[ ._\[\(-](2160p|1080p|1080i|720p|576p|480p|4k|uhd|bluray|blu-ray|bdrip|brrip|bdremux|remux|web-?dl|webrip|web|hdtv|dvdrip|dvdscr|hdrip|x264|x265|h\.?264|h\.?265|hevc|xvid|divx|proper|repack|10bit|hdr10?|dv|atmos|dts|aac|ac3|ddp?5\.1|extended|unrated|imax)(?:[ ._\]\)-]|$)"#)
    private static let bracketTailRE = re(#"\s*[\[\{][^\]\}]*[\]\}]\s*$"#)
    private static let bracketHeadRE = re(#"^\s*\[[^\]]*\]\s*"#)

    private static func range(_ r: NSRange, in s: String) -> Range<String.Index>? { Range(r, in: s) }

    /// "The.Matrix.1999.1080p.BluRay" -> ("The Matrix", 1999)
    static func cleanTitle(_ raw: String) -> (title: String, year: Int?) {
        var s = raw
        let ns = { NSRange(s.startIndex..., in: s) }
        s = bracketHeadRE.stringByReplacingMatches(in: s, range: ns(), withTemplate: "")
        let dotted = !s.contains(" ") || s.filter({ $0 == "." }).count >= 3
        var year: Int?
        // Year (not at the very start, so "2001 A Space Odyssey" keeps its title).
        if let m = yearRE.matches(in: s, range: ns()).last(where: { $0.range.location > 0 }),
           let yr = range(m.range(at: 1), in: s), let full = range(m.range, in: s) {
            year = Int(s[yr])
            s = String(s[..<full.lowerBound])
        }
        if let m = qualityRE.firstMatch(in: s, range: ns()), m.range.location > 0, let r = range(m.range, in: s) {
            s = String(s[..<r.lowerBound])
        }
        while let m = bracketTailRE.firstMatch(in: s, range: ns()), m.range.location > 0, let r = range(m.range, in: s) {
            s = String(s[..<r.lowerBound])
        }
        if dotted { s = s.replacingOccurrences(of: ".", with: " ") }
        s = s.replacingOccurrences(of: "_", with: " ")
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: " -.([{,"))
        while s.contains("  ") { s = s.replacingOccurrences(of: "  ", with: " ") }
        return (s.isEmpty ? raw : s, year)
    }

    static func sortName(_ name: String) -> String {
        var s = name.lowercased()
        for article in ["the ", "a ", "an "] where s.hasPrefix(article) && s.count > article.count {
            s.removeFirst(article.count)
            break
        }
        return s
    }

    struct EpisodeMatch {
        var season: Int?
        var episode: Int?
        var endEpisode: Int?
        var seriesPart: String   // text before the match
        var titlePart: String    // text after the match
    }

    private static let sxe = re(#"s(\d{1,2})[ ._-]?e(\d{1,4})(?:[ ._-]?-?e(\d{1,4}))?"#)
    private static let nxn = re(#"(?:^|[ ._\-\[])(\d{1,2})x(\d{2,3})(?:[ ._\-\]]|$)"#)
    private static let epOnly = re(#"(?:^|[ ._\-])(?:e|ep|episode)[ ._-]?(\d{1,4})(?:[ ._\-]|$)"#)
    private static let leadingNum = re(#"^(\d{1,4})(?:[ ._\-]|$)"#)

    static func episode(fromFilename name: String) -> EpisodeMatch? {
        let r = NSRange(name.startIndex..., in: name)
        func parts(_ m: NSTextCheckingResult) -> (String, String) {
            let full = Range(m.range, in: name)!
            return (String(name[..<full.lowerBound]), String(name[full.upperBound...]))
        }
        func int(_ m: NSTextCheckingResult, _ i: Int) -> Int? {
            guard m.range(at: i).location != NSNotFound, let rr = Range(m.range(at: i), in: name) else { return nil }
            return Int(name[rr])
        }
        if let m = sxe.firstMatch(in: name, range: r) {
            let (a, b) = parts(m)
            return EpisodeMatch(season: int(m, 1), episode: int(m, 2), endEpisode: int(m, 3), seriesPart: a, titlePart: b)
        }
        if let m = nxn.firstMatch(in: name, range: r) {
            let (a, b) = parts(m)
            return EpisodeMatch(season: int(m, 1), episode: int(m, 2), seriesPart: a, titlePart: b)
        }
        if let m = epOnly.firstMatch(in: name, range: r) {
            let (a, b) = parts(m)
            return EpisodeMatch(season: nil, episode: int(m, 1), seriesPart: a, titlePart: b)
        }
        if let m = leadingNum.firstMatch(in: name, range: r) {
            let (a, b) = parts(m)
            return EpisodeMatch(season: nil, episode: int(m, 1), seriesPart: a, titlePart: b)
        }
        return nil
    }

    private static let seasonFolderRE = re(#"^(?:season|series|staffel|saison|temporada|seizoen)[ ._-]*(\d{1,4})\b"#)
    private static let shortSeasonRE = re(#"^s(\d{1,2})$"#)

    static func season(fromFolder name: String) -> Int? {
        let lower = name.lowercased().trimmingCharacters(in: .whitespaces)
        if lower == "specials" || lower == "special" || lower == "season 0" { return 0 }
        let r = NSRange(name.startIndex..., in: name)
        for rx in [seasonFolderRE, shortSeasonRE] {
            if let m = rx.firstMatch(in: name, range: r), let rr = Range(m.range(at: 1), in: name) { return Int(name[rr]) }
        }
        return nil
    }

    /// Cleans the text after "S01E02" into an episode title ("- The Pilot.720p" -> "The Pilot").
    static func episodeTitle(_ tail: String) -> String? {
        let trimmed = tail.trimmingCharacters(in: CharacterSet(charactersIn: " -._"))
        guard !trimmed.isEmpty else { return nil }
        // Nothing but release tags ("720p.WEB-DL")?
        let padded = " " + trimmed
        if let m = qualityRE.firstMatch(in: padded, range: NSRange(padded.startIndex..., in: padded)), m.range.location == 0 {
            return nil
        }
        let t = cleanTitle(trimmed).title.trimmingCharacters(in: CharacterSet(charactersIn: " -._"))
        return t.isEmpty ? nil : t
    }

    private static let trackNumRE = re(#"^(?:(\d)[-.])?(\d{1,3})[ ._\-]+(?:-\s*)?"#)

    /// "01 - Song Name" -> (disc nil, track 1, "Song Name")
    static func track(fromFilename name: String) -> (disc: Int?, track: Int?, title: String) {
        let r = NSRange(name.startIndex..., in: name)
        if let m = trackNumRE.firstMatch(in: name, range: r), let full = Range(m.range, in: name) {
            let disc = Range(m.range(at: 1), in: name).flatMap { Int(name[$0]) }
            let track = Range(m.range(at: 2), in: name).flatMap { Int(name[$0]) }
            let rest = String(name[full.upperBound...]).trimmingCharacters(in: .whitespaces)
            return (disc, track, rest.isEmpty ? name : rest)
        }
        return (nil, nil, name)
    }
}

/// Minimal Kodi/Jellyfin-style .nfo reader.
struct NFO {
    var title: String?
    var originalTitle: String?
    var plot: String?
    var tagline: String?
    var year: Int?
    var premiered: Date?
    var rating: Double?
    var mpaa: String?
    var genres: [String] = []
    var studios: [String] = []
    var season: Int?
    var episode: Int?

    init?(url: URL) {
        guard let data = try? Data(contentsOf: url), data.count < 2 << 20 else { return nil }
        let xml = String(decoding: data, as: UTF8.self)
        guard xml.contains("<") else { return nil }
        title = NFO.value(xml, "title")
        originalTitle = NFO.value(xml, "originaltitle")
        plot = NFO.value(xml, "plot") ?? NFO.value(xml, "outline")
        tagline = NFO.value(xml, "tagline")
        year = NFO.value(xml, "year").flatMap { Int($0) }
        let dateStr = NFO.value(xml, "premiered") ?? NFO.value(xml, "aired") ?? NFO.value(xml, "releasedate")
        if let d = dateStr {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = TimeZone(identifier: "UTC")
            f.dateFormat = "yyyy-MM-dd"
            premiered = f.date(from: String(d.prefix(10)))
            if year == nil, let p = premiered { year = Calendar(identifier: .gregorian).component(.year, from: p) }
        }
        rating = NFO.value(xml, "rating").flatMap { Double($0) } ?? NFO.value(xml, "value").flatMap { Double($0) }
        mpaa = NFO.value(xml, "mpaa")
        genres = NFO.values(xml, "genre")
        studios = NFO.values(xml, "studio")
        season = NFO.value(xml, "season").flatMap { Int($0) }
        episode = NFO.value(xml, "episode").flatMap { Int($0) }
    }

    static func values(_ xml: String, _ tag: String) -> [String] {
        var out: [String] = []
        var search = xml.startIndex..<xml.endIndex
        while let open = xml.range(of: "<\(tag)>", options: .caseInsensitive, range: search),
              let close = xml.range(of: "</\(tag)>", options: .caseInsensitive, range: open.upperBound..<xml.endIndex) {
            let v = decode(String(xml[open.upperBound..<close.lowerBound]))
            if !v.isEmpty { out.append(v) }
            search = close.upperBound..<xml.endIndex
        }
        return out
    }

    static func value(_ xml: String, _ tag: String) -> String? { values(xml, tag).first }

    static func decode(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("<![CDATA["), t.hasSuffix("]]>") { t = String(t.dropFirst(9).dropLast(3)) }
        return t.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&#39;", with: "'").replacingOccurrences(of: "&amp;", with: "&")
    }
}
