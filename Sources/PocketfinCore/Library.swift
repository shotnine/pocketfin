import Foundation

public enum ItemKind: String, Sendable {
    case collectionFolder = "CollectionFolder"
    case movie = "Movie"
    case series = "Series"
    case season = "Season"
    case episode = "Episode"
    case musicAlbum = "MusicAlbum"
    case audio = "Audio"
    case musicArtist = "MusicArtist"
    case folder = "Folder"
    case video = "Video"

    var isPlayable: Bool { self == .movie || self == .episode || self == .audio || self == .video }
    var mediaType: String {
        switch self {
        case .movie, .episode, .video: return "Video"
        case .audio: return "Audio"
        default: return "Unknown"
        }
    }
}

public enum LibraryType: String, Sendable, CaseIterable {
    case movies, tvshows, music, homevideos

    static func guess(folderName: String) -> LibraryType {
        let n = folderName.lowercased()
        if n.contains("movie") || n.contains("film") { return .movies }
        if n.contains("show") || n == "tv" || n.contains("series") || n.hasPrefix("tv ") || n.contains("anime") { return .tvshows }
        if n.contains("music") || n.contains("audio") || n.contains("song") || n.contains("album") { return .music }
        return .homevideos
    }
}

struct ImageRef {
    let url: URL
    let tag: String
}

struct ExternalSubtitle {
    let url: URL
    let codec: String     // srt, vtt, ass, ssa
    let language: String?
    let forced: Bool
    let sdh: Bool
}

public final class Item {
    public let id: String
    public var kind: ItemKind
    public var name: String
    var sortName: String
    var parentId: String?
    var libraryId: String
    var url: URL?
    var isFolder: Bool
    var childIds: [String] = []
    var collectionType: LibraryType?

    // Media
    var size: Int64?
    var container: String?
    var duration: Double?
    var streams: [StreamInfo] = []
    var externalSubs: [ExternalSubtitle] = []

    // Metadata
    var year: Int?
    var overview: String?
    var tagline: String?
    var genres: [String] = []
    var studios: [String] = []
    var communityRating: Double?
    var officialRating: String?
    var premiereDate: Date?
    var originalTitle: String?
    var indexNumber: Int?
    var indexNumberEnd: Int?
    var parentIndexNumber: Int?
    var seriesId: String?
    var seriesName: String?
    var seasonId: String?
    var seasonName: String?
    var album: String?
    var albumId: String?
    var albumArtist: String?
    var artists: [String] = []
    var images: [String: ImageRef] = [:]
    var dateCreated = Date()

    init(id: String, kind: ItemKind, name: String, libraryId: String, parentId: String?, url: URL?, isFolder: Bool) {
        self.id = id
        self.kind = kind
        self.name = name
        self.sortName = NameParsing.sortName(name)
        self.libraryId = libraryId
        self.parentId = parentId
        self.url = url
        self.isFolder = isFolder
    }

    func setName(_ n: String) { name = n; sortName = NameParsing.sortName(n) }

    var runTimeTicks: Int64? { duration.map { Ticks.from(seconds: $0) } }
}

/// An immutable view of the scanned library.
public final class LibrarySnapshot: @unchecked Sendable {
    public let items: [String: Item]
    public let libraries: [Item]
    public let scannedAt: Date

    init(items: [String: Item], libraries: [Item]) {
        self.items = items
        self.libraries = libraries
        self.scannedAt = Date()
    }

    static let empty = LibrarySnapshot(items: [:], libraries: [])

    func item(_ id: String) -> Item? { items[IDs.normalize(id)] }

    func children(of id: String) -> [Item] {
        guard let it = item(id) else { return [] }
        return it.childIds.compactMap { items[$0] }
    }

    func descendants(of id: String) -> [Item] {
        var out: [Item] = []
        var stack = children(of: id)
        var seen = Set<String>()
        while let it = stack.popLast() {
            guard seen.insert(it.id).inserted else { continue }
            out.append(it)
            stack.append(contentsOf: it.childIds.compactMap { items[$0] })
        }
        return out
    }

    func ancestors(of id: String) -> [Item] {
        var out: [Item] = []
        var cur = item(id)?.parentId
        while let p = cur, let it = items[p], out.count < 16 {
            out.append(it)
            cur = it.parentId
        }
        return out
    }

    public var counts: [(name: String, type: String, count: Int)] {
        libraries.map { lib in
            let n: Int
            switch lib.collectionType {
            case .movies: n = descendants(of: lib.id).filter { $0.kind == .movie }.count
            case .tvshows: n = lib.childIds.count
            case .music: n = lib.childIds.count
            default: n = descendants(of: lib.id).filter { $0.kind.isPlayable }.count
            }
            return (lib.name, lib.collectionType?.rawValue ?? "", n)
        }
    }

    /// Short label for a count ("12 movies").
    public static func unit(for type: String) -> String {
        switch type {
        case "movies": return "movies"
        case "tvshows": return "shows"
        case "music": return "albums"
        default: return "files"
        }
    }
}

/// Hooks implemented by the iOS app (AVFoundation / ImageIO); no-ops elsewhere.
public protocol MediaPlatform: Sendable {
    /// Duration and tags of an audio file.
    func audioInfo(_ url: URL) -> ProbeResult?
    /// Duration and tracks for video formats the built-in probes don't read.
    func videoInfo(_ url: URL) -> ProbeResult?
    func makeThumbnail(video: URL, to: URL) -> Bool
    func extractArtwork(audio: URL, to: URL) -> Bool
    func resizeImage(_ url: URL, maxWidth: Int?, maxHeight: Int?, quality: Int?) -> Data?
    /// Writes a 16:9 MP4 with the (rotated) video centred between black bars. Blocking.
    func makeTVVersion(video: URL, to: URL) -> Bool
}

public extension MediaPlatform {
    func makeTVVersion(video: URL, to: URL) -> Bool { false }
}

public struct NoMediaPlatform: MediaPlatform {
    public init() {}
    public func audioInfo(_ url: URL) -> ProbeResult? { nil }
    public func videoInfo(_ url: URL) -> ProbeResult? { nil }
    public func makeThumbnail(video: URL, to: URL) -> Bool { false }
    public func extractArtwork(audio: URL, to: URL) -> Bool { false }
    public func resizeImage(_ url: URL, maxWidth: Int?, maxHeight: Int?, quality: Int?) -> Data? { nil }
}

/// Remembers probe results across scans, keyed by path, size and modification time.
final class ProbeCache: @unchecked Sendable {
    struct Entry: Codable {
        var size: Int64
        var mtime: Double
        var result: ProbeResult?
        var thumb: Bool?
    }

    private let url: URL
    private var entries: [String: Entry] = [:]
    private var dirty = false
    private let lock = NSLock()

    init(url: URL) {
        self.url = url
        if let d = try? Data(contentsOf: url), let e = try? JSONDecoder().decode([String: Entry].self, from: d) { entries = e }
    }

    func get(_ key: String, size: Int64, mtime: Double) -> Entry? {
        lock.lock(); defer { lock.unlock() }
        guard let e = entries[key], e.size == size, abs(e.mtime - mtime) < 1 else { return nil }
        return e
    }

    func set(_ key: String, _ e: Entry) {
        lock.lock(); entries[key] = e; dirty = true; lock.unlock()
    }

    func save(keeping keys: Set<String>) {
        lock.lock(); defer { lock.unlock() }
        let before = entries.count
        entries = entries.filter { keys.contains($0.key) }
        guard dirty || entries.count != before else { return }
        dirty = false
        if let d = try? JSONEncoder().encode(entries) {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? d.write(to: url, options: .atomic)
        }
    }
}

/// Walks the media folder and builds a LibrarySnapshot.
final class Scanner {
    let root: URL
    let cacheDir: URL
    let platform: MediaPlatform
    let probeCache: ProbeCache

    private var items: [String: Item] = [:]
    private var dirListing: [String: [String: String]] = [:]   // folder path -> lowercase name -> actual name
    private var usedCacheKeys = Set<String>()

    static let imageExts = ["jpg", "jpeg", "png", "webp"]
    static let subtitleExts: Set<String> = ["srt", "vtt", "ass", "ssa"]
    static let ignoredFolders: Set<String> = ["inbox", ".trash", "@eadir", ".pocketfin", "extras", "featurettes", "behind the scenes", "deleted scenes", "trailers", "samples", "sample"]

    init(root: URL, cacheDir: URL, platform: MediaPlatform, probeCache: ProbeCache) {
        self.root = root.standardizedFileURL
        self.cacheDir = cacheDir
        self.platform = platform
        self.probeCache = probeCache
    }

    func relPath(_ url: URL) -> String {
        let p = url.standardizedFileURL.path
        let r = root.path
        return p.hasPrefix(r) ? String(p.dropFirst(r.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/")) : p
    }

    // MARK: Files

    struct FileEntry {
        let url: URL
        let name: String
        let base: String  // name without extension
        let ext: String
        let size: Int64
        let mtime: Date
        let created: Date
    }

    func listing(_ dir: URL) -> [String: String] {
        if let l = dirListing[dir.path] { return l }
        var l: [String: String] = [:]
        for n in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] { l[n.lowercased()] = n }
        dirListing[dir.path] = l
        return l
    }

    func subfolders(_ dir: URL) -> [URL] {
        let keys: [URLResourceKey] = [.isDirectoryKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
        return urls.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .filter { !Self.ignoredFolders.contains($0.lastPathComponent.lowercased()) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    func files(_ dir: URL, recursive: Bool) -> [FileEntry] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey, .creationDateKey]
        var out: [FileEntry] = []
        func add(_ u: URL) {
            guard let v = try? u.resourceValues(forKeys: Set(keys)), v.isDirectory != true else { return }
            let name = u.lastPathComponent
            let ext = u.pathExtension.lowercased()
            out.append(FileEntry(url: u, name: name, base: (name as NSString).deletingPathExtension, ext: ext,
                                 size: Int64(v.fileSize ?? 0), mtime: v.contentModificationDate ?? Date(),
                                 created: v.creationDate ?? v.contentModificationDate ?? Date()))
        }
        if recursive {
            guard let en = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return [] }
            for case let u as URL in en {
                if (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    if Self.ignoredFolders.contains(u.lastPathComponent.lowercased()) { en.skipDescendants() }
                    continue
                }
                add(u)
            }
        } else {
            for u in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? [] { add(u) }
        }
        return out.sorted { $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending }
    }

    static func isVideo(_ f: FileEntry) -> Bool { Prober.videoExtensions.contains(f.ext) && !isExtra(f) }
    static func isAudio(_ f: FileEntry) -> Bool { Prober.audioExtensions.contains(f.ext) }
    static func isExtra(_ f: FileEntry) -> Bool {
        let b = f.base.lowercased()
        return b == "sample" || b.hasSuffix("-sample") || b.hasSuffix(".sample") || b.hasSuffix("-trailer")
            || b.hasSuffix("-featurette") || b.hasSuffix("-extra") || b.hasSuffix("-behindthescenes") || b.hasSuffix("-deleted")
    }

    /// Finds the first existing image among candidate base names in a folder.
    func image(in dir: URL, names: [String]) -> ImageRef? {
        let l = listing(dir)
        for n in names {
            for ext in Self.imageExts {
                if let actual = l["\(n.lowercased()).\(ext)"] {
                    return imageRef(dir.appendingPathComponent(actual))
                }
            }
        }
        return nil
    }

    func imageRef(_ url: URL) -> ImageRef {
        let mtime = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)?.timeIntervalSince1970 ?? 0
        return ImageRef(url: url, tag: IDs.stable(url.path + "|\(mtime)"))
    }

    // MARK: Probing

    func probe(_ f: FileEntry, audio: Bool) -> ProbeResult? {
        let key = relPath(f.url)
        usedCacheKeys.insert(key)
        let mtime = f.mtime.timeIntervalSince1970
        if let e = probeCache.get(key, size: f.size, mtime: mtime) { return e.result }
        var r: ProbeResult?
        if audio {
            r = platform.audioInfo(f.url)
            if r == nil { r = Prober.probe(f.url) }
        } else {
            r = Prober.probe(f.url)
            if r == nil || r?.streams.isEmpty == true { r = platform.videoInfo(f.url) ?? r }
        }
        probeCache.set(key, ProbeCache.Entry(size: f.size, mtime: mtime, result: r, thumb: nil))
        return r
    }

    /// A generated poster (video frame or embedded album art), cached in cacheDir.
    func generatedImage(for f: FileEntry, id: String, audio: Bool) -> ImageRef? {
        let key = relPath(f.url)
        let mtime = f.mtime.timeIntervalSince1970
        let dest = cacheDir.appendingPathComponent("images/\(id).jpg")
        var entry = probeCache.get(key, size: f.size, mtime: mtime) ?? ProbeCache.Entry(size: f.size, mtime: mtime, result: nil, thumb: nil)
        if entry.thumb == nil {
            try? FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            entry.thumb = audio ? platform.extractArtwork(audio: f.url, to: dest) : platform.makeThumbnail(video: f.url, to: dest)
            probeCache.set(key, entry)
        }
        guard entry.thumb == true, FileManager.default.fileExists(atPath: dest.path) else { return nil }
        return imageRef(dest)
    }

    func applyMedia(_ item: Item, _ f: FileEntry, audio: Bool) {
        item.size = f.size
        item.container = f.ext
        item.dateCreated = f.created
        if let r = probe(f, audio: audio) {
            item.duration = r.duration
            item.streams = r.streams
        }
        if !audio { item.externalSubs = externalSubtitles(for: f) }
    }

    func externalSubtitles(for f: FileEntry) -> [ExternalSubtitle] {
        let dir = f.url.deletingLastPathComponent()
        let base = f.base.lowercased()
        var out: [ExternalSubtitle] = []
        for (lower, actual) in listing(dir).sorted(by: { $0.key < $1.key }) {
            let ext = (lower as NSString).pathExtension
            guard Self.subtitleExts.contains(ext) else { continue }
            let stem = (lower as NSString).deletingPathExtension
            guard stem == base || stem.hasPrefix(base + ".") else { continue }
            let flags = stem.dropFirst(base.count).split(separator: ".").map(String.init)
            var lang: String?
            for fl in flags { if let c = Languages.code(fl) { lang = c } }
            out.append(ExternalSubtitle(url: dir.appendingPathComponent(actual), codec: ext == "srt" ? "subrip" : ext, language: lang,
                                        forced: flags.contains("forced"), sdh: flags.contains("sdh") || flags.contains("cc") || flags.contains("hi")))
        }
        return out
    }

    func applyNFO(_ item: Item, _ nfo: NFO?) {
        guard let nfo else { return }
        if let t = nfo.title, !t.isEmpty { item.setName(t) }
        item.overview = nfo.plot ?? item.overview
        item.tagline = nfo.tagline
        item.year = nfo.year ?? item.year
        item.premiereDate = nfo.premiered
        item.communityRating = nfo.rating
        item.officialRating = nfo.mpaa
        item.originalTitle = nfo.originalTitle
        if !nfo.genres.isEmpty { item.genres = nfo.genres }
        if !nfo.studios.isEmpty { item.studios = nfo.studios }
    }

    func nfo(in dir: URL, names: [String]) -> NFO? {
        let l = listing(dir)
        for n in names { if let a = l["\(n.lowercased()).nfo"] { return NFO(url: dir.appendingPathComponent(a)) } }
        return nil
    }

    func add(_ item: Item) { items[item.id] = item }
    func link(_ child: Item, to parent: Item) {
        child.parentId = parent.id
        if !parent.childIds.contains(child.id) { parent.childIds.append(child.id) }
    }

    // MARK: Scan

    func scan() -> LibrarySnapshot {
        var libs: [Item] = []
        for folder in subfolders(root) {
            let type = LibraryType.guess(folderName: folder.lastPathComponent)
            let rel = relPath(folder)
            let lib = Item(id: IDs.stable("library:" + rel), kind: .collectionFolder, name: folder.lastPathComponent,
                           libraryId: "", parentId: nil, url: folder, isFolder: true)
            lib.libraryId = lib.id
            lib.collectionType = type
            lib.images["Primary"] = image(in: folder, names: ["folder", "poster", "cover"])
            add(lib)
            libs.append(lib)
            switch type {
            case .movies: scanMovies(lib, folder)
            case .tvshows: scanShows(lib, folder)
            case .music: scanMusic(lib, folder)
            case .homevideos: scanFolder(lib, parent: lib, folder)
            }
        }
        probeCache.save(keeping: usedCacheKeys)
        // Libraries' ages follow their newest content.
        let snap = LibrarySnapshot(items: items, libraries: libs)
        for lib in libs { lib.dateCreated = snap.descendants(of: lib.id).map(\.dateCreated).max() ?? lib.dateCreated }
        return snap
    }

    // Movies: a file per movie, optionally in its own folder.
    func scanMovies(_ lib: Item, _ folder: URL) {
        let all = files(folder, recursive: true)
        var videosByDir: [String: Int] = [:]
        for f in all where Self.isVideo(f) { videosByDir[f.url.deletingLastPathComponent().path, default: 0] += 1 }
        for f in all where Self.isVideo(f) {
            let dir = f.url.deletingLastPathComponent()
            let ownFolder = dir.standardizedFileURL.path != folder.standardizedFileURL.path && videosByDir[dir.path] == 1
            let parsed = NameParsing.cleanTitle(ownFolder ? dir.lastPathComponent : f.base)
            let m = Item(id: IDs.stable("movie:" + relPath(f.url)), kind: .movie, name: parsed.title,
                         libraryId: lib.id, parentId: lib.id, url: f.url, isFolder: false)
            m.year = parsed.year
            applyMedia(m, f, audio: false)
            applyNFO(m, ownFolder ? (nfo(in: dir, names: ["movie", f.base])) : nfo(in: dir, names: [f.base]))
            let primary = ownFolder ? ["poster", "folder", "cover", "movie", f.base + "-poster", f.base] : [f.base + "-poster", f.base]
            let backdrop = ownFolder ? ["fanart", "backdrop", "background", f.base + "-fanart"] : [f.base + "-fanart", f.base + "-backdrop"]
            m.images["Primary"] = image(in: dir, names: primary) ?? generatedImage(for: f, id: m.id, audio: false)
            m.images["Backdrop"] = image(in: dir, names: backdrop)
            m.images["Logo"] = image(in: dir, names: ownFolder ? ["logo", "clearlogo"] : [f.base + "-logo"])
            m.images["Thumb"] = image(in: dir, names: ownFolder ? ["landscape", "thumb"] : [f.base + "-landscape", f.base + "-thumb"])
            add(m)
            link(m, to: lib)
        }
    }

    // Shows: Shows/<Series>/[Season N/]S01E02 ... ; loose SxxEyy files are grouped by their parsed series name.
    func scanShows(_ lib: Item, _ folder: URL) {
        for seriesDir in subfolders(folder) {
            let parsed = NameParsing.cleanTitle(seriesDir.lastPathComponent)
            let series = Item(id: IDs.stable("series:" + relPath(seriesDir)), kind: .series, name: parsed.title,
                              libraryId: lib.id, parentId: lib.id, url: seriesDir, isFolder: true)
            series.year = parsed.year
            applyNFO(series, nfo(in: seriesDir, names: ["tvshow"]))
            series.images["Primary"] = image(in: seriesDir, names: ["poster", "folder", "cover", "show"])
            series.images["Backdrop"] = image(in: seriesDir, names: ["fanart", "backdrop", "background"])
            series.images["Logo"] = image(in: seriesDir, names: ["logo", "clearlogo"])
            series.images["Thumb"] = image(in: seriesDir, names: ["landscape", "thumb"])
            let eps = files(seriesDir, recursive: true).filter(Self.isVideo)
            guard !eps.isEmpty else { continue }
            add(series)
            link(series, to: lib)
            for f in eps { addEpisode(f, series: series, seriesDir: seriesDir, lib: lib) }
            finishSeries(series)
        }
        // Loose episode files directly in the library folder.
        var loose: [String: Item] = [:]
        for f in files(folder, recursive: false) where Self.isVideo(f) {
            let ep = NameParsing.episode(fromFilename: f.base)
            let seriesName = NameParsing.cleanTitle(ep?.seriesPart ?? f.base).title
            let key = seriesName.lowercased()
            let series = loose[key] ?? {
                let s = Item(id: IDs.stable("series:loose:" + key), kind: .series, name: seriesName,
                             libraryId: lib.id, parentId: lib.id, url: nil, isFolder: true)
                s.images["Primary"] = image(in: folder, names: [seriesName + "-poster", seriesName])
                add(s); link(s, to: lib); loose[key] = s
                return s
            }()
            addEpisode(f, series: series, seriesDir: nil, lib: lib)
        }
        loose.values.forEach(finishSeries)
    }

    func addEpisode(_ f: FileEntry, series: Item, seriesDir: URL?, lib: Item) {
        let dir = f.url.deletingLastPathComponent()
        let match = NameParsing.episode(fromFilename: f.base)
        var seasonNum = match?.season
        var seasonDir: URL?
        if let sd = seriesDir {
            var d = dir
            while d.standardizedFileURL.path.count > sd.standardizedFileURL.path.count {
                if let n = NameParsing.season(fromFolder: d.lastPathComponent) {
                    if seasonNum == nil { seasonNum = n }
                    seasonDir = d
                    break
                }
                d = d.deletingLastPathComponent()
            }
        }
        let season = seasonNum ?? 1
        let seasonId = IDs.stable("season:\(series.id):\(season)")
        let seasonItem: Item = items[seasonId] ?? {
            let s = Item(id: seasonId, kind: .season, name: season == 0 ? "Specials" : "Season \(season)",
                         libraryId: lib.id, parentId: series.id, url: seasonDir, isFolder: true)
            s.indexNumber = season
            s.sortName = String(format: "%04d", season)
            s.seriesId = series.id
            s.seriesName = series.name
            var img: ImageRef?
            if let sd = seasonDir { img = image(in: sd, names: ["poster", "folder", "cover"]) }
            if img == nil, let sd = seriesDir {
                img = image(in: sd, names: [season == 0 ? "season-specials-poster" : String(format: "season%02d-poster", season)])
            }
            s.images["Primary"] = img
            add(s)
            link(s, to: series)
            return s
        }()
        if seasonItem.url == nil, let sd = seasonDir { seasonItem.url = sd }

        let ep = Item(id: IDs.stable("episode:" + relPath(f.url)), kind: .episode, name: f.base,
                      libraryId: lib.id, parentId: seasonItem.id, url: f.url, isFolder: false)
        ep.indexNumber = match?.episode
        ep.indexNumberEnd = match?.endEpisode
        ep.parentIndexNumber = season
        ep.setName(match.flatMap { NameParsing.episodeTitle($0.titlePart) } ?? (match?.episode.map { "Episode \($0)" } ?? NameParsing.cleanTitle(f.base).title))
        ep.sortName = String(format: "%04d%04d", season, ep.indexNumber ?? 9999) + ep.sortName
        ep.seriesId = series.id
        ep.seriesName = series.name
        ep.seasonId = seasonItem.id
        ep.seasonName = seasonItem.name
        applyMedia(ep, f, audio: false)
        if let n = nfo(in: dir, names: [f.base]) {
            applyNFO(ep, n)
            if let e = n.episode { ep.indexNumber = e }
        }
        ep.images["Primary"] = image(in: dir, names: [f.base + "-thumb", f.base]) ?? generatedImage(for: f, id: ep.id, audio: false)
        add(ep)
        link(ep, to: seasonItem)
    }

    func finishSeries(_ series: Item) {
        let seasons = series.childIds.compactMap { items[$0] }.sorted { ($0.indexNumber ?? 0) < ($1.indexNumber ?? 0) }
        series.childIds = seasons.map(\.id)
        var newest = Date.distantPast
        for s in seasons {
            let eps = s.childIds.compactMap { items[$0] }.sorted {
                ($0.indexNumber ?? Int.max, $0.sortName) < ($1.indexNumber ?? Int.max, $1.sortName)
            }
            s.childIds = eps.map(\.id)
            s.dateCreated = eps.map(\.dateCreated).max() ?? s.dateCreated
            newest = max(newest, s.dateCreated)
        }
        if newest > .distantPast { series.dateCreated = newest }
    }

    // Music: every folder holding audio files is an album.
    func scanMusic(_ lib: Item, _ folder: URL) {
        var byDir: [String: [FileEntry]] = [:]
        for f in files(folder, recursive: true) where Self.isAudio(f) { byDir[f.url.deletingLastPathComponent().path, default: []].append(f) }
        var artists: [String: Item] = [:]
        func artist(_ name: String, dir: URL?) -> Item {
            let key = name.lowercased()
            if let a = artists[key] { return a }
            let a = Item(id: IDs.stable("artist:" + key), kind: .musicArtist, name: name, libraryId: lib.id, parentId: lib.id, url: dir, isFolder: true)
            if let d = dir { a.images["Primary"] = image(in: d, names: ["artist", "folder", "poster"]) }
            artists[key] = a
            add(a)
            return a
        }
        func mostCommon(_ xs: [String?]) -> String? {
            let c = xs.compactMap { $0?.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            return Dictionary(grouping: c, by: { $0 }).max { $0.value.count < $1.value.count }?.key
        }

        for (dirPath, tracks) in byDir.sorted(by: { $0.key < $1.key }) {
            let dir = URL(fileURLWithPath: dirPath)
            let parentDir = dir.deletingLastPathComponent()
            let parentIsRoot = parentDir.standardizedFileURL.path == folder.standardizedFileURL.path
            let probes = tracks.map { probe($0, audio: true) }
            let albumName = mostCommon(probes.map { $0?.album }) ?? (dir.standardizedFileURL.path == folder.standardizedFileURL.path ? "Unknown Album" : dir.lastPathComponent)
            let trackArtists = Set(probes.compactMap { $0?.artist?.lowercased() })
            let albumArtistName = mostCommon(probes.map { $0?.albumArtist })
                ?? (trackArtists.count == 1 ? mostCommon(probes.map { $0?.artist }) : nil)
                ?? (!parentIsRoot && dir.standardizedFileURL.path != folder.standardizedFileURL.path ? parentDir.lastPathComponent : (trackArtists.count > 1 ? "Various Artists" : "Unknown Artist"))
            let album = Item(id: IDs.stable("album:" + relPath(dir)), kind: .musicAlbum, name: NameParsing.cleanTitle(albumName).title,
                             libraryId: lib.id, parentId: lib.id, url: dir, isFolder: true)
            if albumName != NameParsing.cleanTitle(albumName).title, probes.contains(where: { $0?.album != nil }) { album.setName(albumName) }
            album.year = probes.compactMap { $0?.year }.first ?? NameParsing.cleanTitle(albumName).year
            album.albumArtist = albumArtistName
            album.genres = Array(Set(probes.compactMap { $0?.genre })).sorted()
            let aa = artist(albumArtistName, dir: parentIsRoot ? nil : parentDir)
            album.artists = [albumArtistName]
            album.images["Primary"] = image(in: dir, names: ["cover", "folder", "front", "album", "albumart", "albumartlarge"])
            add(album)
            link(album, to: lib)

            var total: Double = 0
            for (f, p) in zip(tracks, probes) {
                let fromName = NameParsing.track(fromFilename: f.base)
                let t = Item(id: IDs.stable("track:" + relPath(f.url)), kind: .audio, name: p?.title ?? fromName.title,
                             libraryId: lib.id, parentId: album.id, url: f.url, isFolder: false)
                applyMedia(t, f, audio: true)
                t.indexNumber = p?.track ?? fromName.track
                t.parentIndexNumber = p?.disc ?? fromName.disc ?? 1
                t.sortName = String(format: "%03d%04d", t.parentIndexNumber ?? 1, t.indexNumber ?? 9999) + t.sortName
                t.album = album.name
                t.albumId = album.id
                t.albumArtist = albumArtistName
                let artistName = p?.artist ?? albumArtistName
                t.artists = [artistName]
                _ = artist(artistName, dir: nil)
                t.year = p?.year ?? album.year
                if let g = p?.genre { t.genres = [g] }
                total += t.duration ?? 0
                if album.images["Primary"] == nil, let img = generatedImage(for: f, id: album.id, audio: true) {
                    album.images["Primary"] = img
                }
                add(t)
                link(t, to: album)
            }
            album.duration = total > 0 ? total : nil
            album.dateCreated = tracks.map(\.created).max() ?? Date()
            album.childIds = album.childIds.compactMap { items[$0] }.sorted { $0.sortName < $1.sortName }.map(\.id)
            _ = aa
        }
        // Artists aren't folder children of the library; they are found through /Artists.
    }

    // Home videos / anything else: mirror the folder tree.
    @discardableResult
    func scanFolder(_ lib: Item, parent: Item, _ dir: URL) -> Bool {
        var hasMedia = false
        for sub in subfolders(dir) {
            let f = Item(id: IDs.stable("folder:" + relPath(sub)), kind: .folder, name: sub.lastPathComponent,
                         libraryId: lib.id, parentId: parent.id, url: sub, isFolder: true)
            f.images["Primary"] = image(in: sub, names: ["folder", "poster", "cover"])
            if scanFolder(lib, parent: f, sub) {
                add(f)
                link(f, to: parent)
                hasMedia = true
            }
        }
        for file in files(dir, recursive: false) {
            let video = Self.isVideo(file)
            guard video || Self.isAudio(file) else { continue }
            let it = Item(id: IDs.stable("file:" + relPath(file.url)), kind: video ? .video : .audio,
                          name: NameParsing.cleanTitle(file.base).title, libraryId: lib.id, parentId: parent.id, url: file.url, isFolder: false)
            it.year = NameParsing.cleanTitle(file.base).year
            applyMedia(it, file, audio: !video)
            if !video, let p = probe(file, audio: true) {
                if let t = p.title { it.setName(t) }
                if let a = p.artist { it.artists = [a] }
                it.album = p.album
            }
            it.images["Primary"] = image(in: dir, names: [file.base + "-thumb", file.base + "-poster", file.base])
                ?? generatedImage(for: file, id: it.id, audio: !video)
            add(it)
            link(it, to: parent)
            hasMedia = true
        }
        if parent.kind == .folder {
            parent.dateCreated = parent.childIds.compactMap { items[$0]?.dateCreated }.max() ?? parent.dateCreated
        }
        return hasMedia
    }
}
