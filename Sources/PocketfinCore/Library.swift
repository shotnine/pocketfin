import Foundation
import Foundation


public struct LibraryFolder: Sendable, Hashable {
    public let id: String
    public let url: URL
 
    public init(id: String, url: URL) {
        self.id = id
        self.url = url
    }
}
 
public struct LibraryDefinition: Sendable {
    public let id: String
    public let name: String
    public let type: LibraryType
    public let folders: [LibraryFolder]
    public let autoScan : Bool
 
    public init(id: String, name: String, type: LibraryType, folders: [LibraryFolder], autoScan : Bool) {
        self.id = id
        self.name = name
        self.type = type
        self.folders = folders
        self.autoScan = autoScan
    }
}

public enum ItemKind: String, Sendable, Codable {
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

public enum LibraryType: String, Sendable, CaseIterable, Codable {
    case movies, tvshows, music, homevideos

    static func guess(folderName: String) -> LibraryType {
        let n = folderName.lowercased()
        if n.contains("movie") || n.contains("film") { return .movies }
        if n.contains("show") || n == "tv" || n.contains("series") || n.hasPrefix("tv ") || n.contains("anime") { return .tvshows }
        if n.contains("music") || n.contains("audio") || n.contains("song") || n.contains("album") { return .music }
        return .homevideos
    }
}

struct ImageRef : Codable {
    let url: URL
    let tag: String
}

struct ExternalSubtitle : Codable {
    let url: URL
    let codec: String     // srt, vtt, ass, ssa
    let language: String?
    let forced: Bool
    let sdh: Bool
}

public final class Item : Codable {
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
    var onLog: (@Sendable (String) -> Void)?

    let cacheDir: URL
    let platform: MediaPlatform
    let probeCache: ProbeCache
    let libraries: [LibraryDefinition]

    private var items: [String: Item] = [:]
    private var dirListing: [String: [String: String]] = [:]     // folder path -> lowercase name -> actual name
    private var folderEntries: [String: [URLResourceCacheEntry]] = [:]
    private var usedCacheKeys = Set<String>()

    static let imageExts = ["jpg", "jpeg", "png", "webp"]
    static let subtitleExts: Set<String> = ["srt", "vtt", "ass", "ssa"]
    static let ignoredFolders: Set<String> = [
        "inbox", ".trash", "@eadir", ".pocketfin", "extras", "featurettes",
        "behind the scenes", "deleted scenes", "trailers", "samples", "sample"
    ]

    init(libraries: [LibraryDefinition] = [], cacheDir: URL, platform: MediaPlatform, probeCache: ProbeCache) {
        self.libraries = libraries
        self.cacheDir = cacheDir
        self.platform = platform
        self.probeCache = probeCache
    }

    func relPath(_ url: URL) -> String {
        url.standardizedFileURL.path
    }

    // MARK: Files

    private struct URLResourceCacheEntry {
        let url: URL
        let name: String
        let lowerName: String
        let isDirectory: Bool
        let size: Int64
        let mtime: Date
        let created: Date
    }

    struct FileEntry {
        let url: URL
        let name: String
        let base: String  // name without extension
        let ext: String
        let size: Int64
        let mtime: Date
        let created: Date
    }

    private func entries(in dir: URL) -> [URLResourceCacheEntry] {
        let stdDir = dir.standardizedFileURL
        let key = stdDir.path
        if let cached = folderEntries[key] { return cached }

        let resourceKeys: [URLResourceKey] = [
            .isDirectoryKey,
            .fileSizeKey,
            .contentModificationDateKey,
            .creationDateKey,
        ]
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: stdDir,
            includingPropertiesForKeys: resourceKeys,
            options: [.skipsHiddenFiles]
        ) else {
            folderEntries[key] = []
            return []
        }

        var result: [URLResourceCacheEntry] = []
        result.reserveCapacity(urls.count)
        for u in urls {
            let values = try? u.resourceValues(forKeys: Set(resourceKeys))
            let isDir = values?.isDirectory == true
            let name = u.lastPathComponent
            let mtime = values?.contentModificationDate ?? Date()
            let created = values?.creationDate ?? mtime
            let size = Int64(values?.fileSize ?? 0)
            result.append(URLResourceCacheEntry(
                url: u,
                name: name,
                lowerName: name.lowercased(),
                isDirectory: isDir,
                size: size,
                mtime: mtime,
                created: created
            ))
        }
        folderEntries[key] = result
        return result
    }

    func listing(_ dir: URL) -> [String: String] {
        let key = dir.standardizedFileURL.path
        if let l = dirListing[key] { return l }
        var l: [String: String] = [:]
        let rawEntries = entries(in: dir)
        l.reserveCapacity(rawEntries.count)
        for e in rawEntries { l[e.lowerName] = e.name }
        dirListing[key] = l
        return l
    }

    func subfolders(_ dir: URL) -> [URL] {
        entries(in: dir)
            .filter { $0.isDirectory && !Self.ignoredFolders.contains($0.lowerName) }
            .map(\.url)
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    func files(_ dir: URL, recursive: Bool) -> [FileEntry] {
        let resourceKeys: [URLResourceKey] = [
            .isDirectoryKey,
            .fileSizeKey,
            .contentModificationDateKey,
            .creationDateKey,
        ]
        var out: [FileEntry] = []

        func makeEntry(_ e: URLResourceCacheEntry) -> FileEntry {
            let ext = (e.name as NSString).pathExtension.lowercased()
            let base = (e.name as NSString).deletingPathExtension
            return FileEntry(url: e.url, name: e.name, base: base, ext: ext, size: e.size, mtime: e.mtime, created: e.created)
        }

        if recursive {
            let stdDir = dir.standardizedFileURL
            guard let en = FileManager.default.enumerator(
                at: stdDir,
                includingPropertiesForKeys: resourceKeys,
                options: [.skipsHiddenFiles]
            ) else { return [] }

            for case let u as URL in en {
                let name = u.lastPathComponent
                let lower = name.lowercased()
                let values = try? u.resourceValues(forKeys: Set(resourceKeys))
                if values?.isDirectory == true {
                    if Self.ignoredFolders.contains(lower) { en.skipDescendants() }
                    continue
                }
                let mtime = values?.contentModificationDate ?? Date()
                let created = values?.creationDate ?? mtime
                let size = Int64(values?.fileSize ?? 0)
                let ext = (name as NSString).pathExtension.lowercased()
                let base = (name as NSString).deletingPathExtension
                out.append(FileEntry(url: u, name: name, base: base, ext: ext, size: size, mtime: mtime, created: created))
            }
        } else {
            let raw = entries(in: dir)
            out.reserveCapacity(raw.count)
            for e in raw where !e.isDirectory {
                out.append(makeEntry(e))
            }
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
            let lowerBase = n.lowercased()
            for ext in Self.imageExts {
                if let actual = l["\(lowerBase).\(ext)"] {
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

    private func cacheKey(for url: URL, audio: Bool) -> String {
        (audio ? "a:" : "v:") + relPath(url)
    }

    func probe(_ f: FileEntry, audio: Bool) -> ProbeResult? {
        let key = cacheKey(for: f.url, audio: audio)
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
        let thumbKey = "thumb:" + cacheKey(for: f.url, audio: audio)
        usedCacheKeys.insert(thumbKey)
        let mtime = f.mtime.timeIntervalSince1970
        let dest = cacheDir.appendingPathComponent("images/\(id).jpg")
        var entry = probeCache.get(thumbKey, size: f.size, mtime: mtime)
            ?? ProbeCache.Entry(size: f.size, mtime: mtime, result: nil, thumb: nil)
        if entry.thumb == nil {
            try? FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            entry.thumb = audio ? platform.extractArtwork(audio: f.url, to: dest) : platform.makeThumbnail(video: f.url, to: dest)
            probeCache.set(thumbKey, entry)
        }
        guard entry.thumb == true, FileManager.default.fileExists(atPath: dest.path) else { return nil }
        return imageRef(dest)
    }

    func applyMedia(_ item: Item, _ f: FileEntry, audio: Bool, preloadedProbe: ProbeResult? = nil) {
        item.size = f.size
        item.container = f.ext
        item.dateCreated = f.created
        if let r = preloadedProbe ?? probe(f, audio: audio) {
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
            out.append(ExternalSubtitle(
                url: dir.appendingPathComponent(actual),
                codec: ext == "srt" ? "subrip" : ext,
                language: lang,
                forced: flags.contains("forced"),
                sdh: flags.contains("sdh") || flags.contains("cc") || flags.contains("hi")
            ))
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
        for n in names {
            if let a = l["\(n.lowercased()).nfo"] { return NFO(url: dir.appendingPathComponent(a)) }
        }
        return nil
    }

    func add(_ item: Item) { items[item.id] = item }
    func link(_ child: Item, to parent: Item) {
        child.parentId = parent.id
        if !parent.childIds.contains(child.id) { parent.childIds.append(child.id) }
    }

    // MARK: Parallel Probe Helpers

    private func probeBatch(_ entries: [FileEntry], audio: Bool, maxConcurrency: Int = 4) -> [ProbeResult?] {
        guard !entries.isEmpty else { return [] }
        var results = [ProbeResult?](repeating: nil, count: entries.count)
        let lock = NSLock()
        let queue = DispatchQueue(label: "pocketfin.scanner.probe", attributes: .concurrent)
        let group = DispatchGroup()
        let semaphore = DispatchSemaphore(value: max(1, maxConcurrency))

        for index in entries.indices {
            semaphore.wait()
            group.enter()
            queue.async {
                let entry = entries[index]
                let key = self.cacheKey(for: entry.url, audio: audio)
                let mtime = entry.mtime.timeIntervalSince1970
                if let cached = self.probeCache.get(key, size: entry.size, mtime: mtime) {
                    lock.lock()
                    self.usedCacheKeys.insert(key)
                    results[index] = cached.result
                    lock.unlock()
                    semaphore.signal()
                    group.leave()
                    return
                }

                var r: ProbeResult?
                if audio {
                    r = self.platform.audioInfo(entry.url)
                    if r == nil { r = Prober.probe(entry.url) }
                } else {
                    r = Prober.probe(entry.url)
                    if r == nil || r?.streams.isEmpty == true { r = self.platform.videoInfo(entry.url) ?? r }
                }

                self.probeCache.set(key, ProbeCache.Entry(size: entry.size, mtime: mtime, result: r, thumb: nil))
                lock.lock()
                self.usedCacheKeys.insert(key)
                results[index] = r
                lock.unlock()
                semaphore.signal()
                group.leave()
            }
        }
        group.wait()
        return results
    }

    // MARK: Scan

    func scan(libraryIds: [String] = [], autoScan: Bool = false, previous: LibrarySnapshot) -> LibrarySnapshot {
        items.removeAll(keepingCapacity: true)
        dirListing.removeAll(keepingCapacity: true)
        folderEntries.removeAll(keepingCapacity: true)
        usedCacheKeys.removeAll(keepingCapacity: true)

        var libs: [Item] = []
        libs.reserveCapacity(libraries.count)

        onLog?("Starting Scan...")
        for def in libraries {
            if !libraryIds.isEmpty && !libraryIds.contains(def.id) { continue }
            if autoScan && !def.autoScan {
                let id = IDs.stable("library:custom:" + def.id)
                if let old = previous.item(id) {
                    libs.append(old)
                    for item in previous.items.values where item.id == id || item.libraryId == id { add(item) }
                }
                continue
            }
            let lib = Item(
                id: IDs.stable("library:custom:" + def.id),
                kind: .collectionFolder,
                name: def.name,
                libraryId: "",
                parentId: nil,
                url: def.folders.first?.url,
                isFolder: true
            )
            lib.libraryId = lib.id
            lib.collectionType = def.type
            if let first = def.folders.first {
                lib.images["Primary"] = image(in: first.url, names: ["folder", "poster", "cover"])
            }
            add(lib)
            libs.append(lib)
            for f in def.folders { scanContent(def.type, lib, f.url) }
        }

        probeCache.save(keeping: usedCacheKeys)
        let snap = LibrarySnapshot(items: items, libraries: libs)
        for lib in libs {
            lib.dateCreated = snap.descendants(of: lib.id).map(\.dateCreated).max() ?? lib.dateCreated
        }
        onLog?("Scan Finished!")
        return snap
    }

    func scanContent(_ type: LibraryType, _ lib: Item, _ folder: URL) {
        onLog?("Scanning \(type) in \(folder.path)")
        switch type {
        case .movies: scanMovies(lib, folder)
        case .tvshows: scanShows(lib, folder)
        case .music: scanMusic(lib, folder)
        case .homevideos: scanFolder(lib, parent: lib, folder)
        }
    }

    func scanMovies(_ lib: Item, _ folder: URL) {
        let folderPath = folder.standardizedFileURL.path
        let all = files(folder, recursive: true)
        let videos = all.filter(Self.isVideo)
        guard !videos.isEmpty else { return }

        var videosByDir: [String: Int] = [:]
        videosByDir.reserveCapacity(videos.count)
        for f in videos {
            videosByDir[f.url.deletingLastPathComponent().path, default: 0] += 1
        }

        let probes = probeBatch(videos, audio: false)
        for (idx, f) in videos.enumerated() {
            let dir = f.url.deletingLastPathComponent()
            let dirPath = dir.standardizedFileURL.path
            let ownFolder = dirPath != folderPath && videosByDir[dir.path] == 1
            let parsed = NameParsing.cleanTitle(ownFolder ? dir.lastPathComponent : f.base)
            let m = Item(
                id: IDs.stable("movie:" + relPath(f.url)),
                kind: .movie,
                name: parsed.title,
                libraryId: lib.id,
                parentId: lib.id,
                url: f.url,
                isFolder: false
            )
            m.year = parsed.year
            applyMedia(m, f, audio: false, preloadedProbe: probes[idx])
            applyNFO(m, ownFolder ? (nfo(in: dir, names: ["movie", f.base])) : nfo(in: dir, names: [f.base]))
            let primary = ownFolder
                ? ["poster", "folder", "cover", "movie", f.base + "-poster", f.base]
                : [f.base + "-poster", f.base]
            let backdrop = ownFolder
                ? ["fanart", "backdrop", "background", f.base + "-fanart"]
                : [f.base + "-fanart", f.base + "-backdrop"]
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
        let folderPath = folder.standardizedFileURL.path
        for seriesDir in subfolders(folder) {
            onLog?("Scanning: \(seriesDir.lastPathComponent)")
            let parsed = NameParsing.cleanTitle(seriesDir.lastPathComponent)
            let series = Item(
                id: IDs.stable("series:" + relPath(seriesDir)),
                kind: .series,
                name: parsed.title,
                libraryId: lib.id,
                parentId: lib.id,
                url: seriesDir,
                isFolder: true
            )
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

            let probes = probeBatch(eps, audio: false)
            for (idx, f) in eps.enumerated() {
                addEpisode(f, series: series, seriesDir: seriesDir, lib: lib, preloadedProbe: probes[idx])
            }
            finishSeries(series)
        }

        // Loose episode files directly in the library folder.
        let looseVideos = files(folder, recursive: false).filter(Self.isVideo)
        guard !looseVideos.isEmpty else { return }
        let looseProbes = probeBatch(looseVideos, audio: false)
        var loose: [String: Item] = [:]
        for (idx, f) in looseVideos.enumerated() {
            let ep = NameParsing.episode(fromFilename: f.base)
            let seriesName = NameParsing.cleanTitle(ep?.seriesPart ?? f.base).title
            let key = seriesName.lowercased()
            let series = loose[key] ?? {
                let s = Item(
                    id: IDs.stable("series:loose:" + key),
                    kind: .series,
                    name: seriesName,
                    libraryId: lib.id,
                    parentId: lib.id,
                    url: nil,
                    isFolder: true
                )
                s.images["Primary"] = image(in: folder, names: [seriesName + "-poster", seriesName])
                add(s)
                link(s, to: lib)
                loose[key] = s
                return s
            }()
            addEpisode(f, series: series, seriesDir: nil, lib: lib, preloadedProbe: looseProbes[idx])
            _ = folderPath
        }
        loose.values.forEach(finishSeries)
    }

    func addEpisode(_ f: FileEntry, series: Item, seriesDir: URL?, lib: Item, preloadedProbe: ProbeResult? = nil) {
        let dir = f.url.deletingLastPathComponent()
        let match = NameParsing.episode(fromFilename: f.base)
        var seasonNum = match?.season
        var seasonDir: URL?
        if let sd = seriesDir {
            let sdPath = sd.standardizedFileURL.path
            var d = dir
            while d.standardizedFileURL.path.count > sdPath.count {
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
            let s = Item(
                id: seasonId,
                kind: .season,
                name: season == 0 ? "Specials" : "Season \(season)",
                libraryId: lib.id,
                parentId: series.id,
                url: seasonDir,
                isFolder: true
            )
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

        let ep = Item(
            id: IDs.stable("episode:" + relPath(f.url)),
            kind: .episode,
            name: f.base,
            libraryId: lib.id,
            parentId: seasonItem.id,
            url: f.url,
            isFolder: false
        )
        ep.indexNumber = match?.episode
        ep.indexNumberEnd = match?.endEpisode
        ep.parentIndexNumber = season
        ep.setName(
            match.flatMap { NameParsing.episodeTitle($0.titlePart) }
                ?? (match?.episode.map { "Episode \($0)" } ?? NameParsing.cleanTitle(f.base).title)
        )
        ep.sortName = String(format: "%04d%04d", season, ep.indexNumber ?? 9999) + ep.sortName
        ep.seriesId = series.id
        ep.seriesName = series.name
        ep.seasonId = seasonItem.id
        ep.seasonName = seasonItem.name
        applyMedia(ep, f, audio: false, preloadedProbe: preloadedProbe)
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
        let folderPath = folder.standardizedFileURL.path
        let audioFiles = files(folder, recursive: true).filter(Self.isAudio)
        guard !audioFiles.isEmpty else { return }

        var byDir: [String: [FileEntry]] = [:]
        for f in audioFiles {
            byDir[f.url.deletingLastPathComponent().path, default: []].append(f)
        }

        let probesAll = probeBatch(audioFiles, audio: true)
        var probeByURL: [String: ProbeResult?] = [:]
        probeByURL.reserveCapacity(audioFiles.count)
        for (f, p) in zip(audioFiles, probesAll) {
            probeByURL[f.url.path] = p
        }

        var artists: [String: Item] = [:]
        func artist(_ name: String, dir: URL?) -> Item {
            let key = name.lowercased()
            if let a = artists[key] { return a }
            let a = Item(
                id: IDs.stable("artist:" + key),
                kind: .musicArtist,
                name: name,
                libraryId: lib.id,
                parentId: lib.id,
                url: dir,
                isFolder: true
            )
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
            let dirStdPath = dir.standardizedFileURL.path
            let parentDir = dir.deletingLastPathComponent()
            let parentIsRoot = parentDir.standardizedFileURL.path == folderPath
            let probes = tracks.map { probeByURL[$0.url.path] ?? nil }
            let albumName = mostCommon(probes.map { $0?.album }) ?? (dirStdPath == folderPath ? "Unknown Album" : dir.lastPathComponent)
            let trackArtists = Set(probes.compactMap { $0?.artist?.lowercased() })
            let albumArtistName = mostCommon(probes.map { $0?.albumArtist })
                ?? (trackArtists.count == 1 ? mostCommon(probes.map { $0?.artist }) : nil)
                ?? (!parentIsRoot && dirStdPath != folderPath
                    ? parentDir.lastPathComponent
                    : (trackArtists.count > 1 ? "Various Artists" : "Unknown Artist"))
            let album = Item(
                id: IDs.stable("album:" + relPath(dir)),
                kind: .musicAlbum,
                name: NameParsing.cleanTitle(albumName).title,
                libraryId: lib.id,
                parentId: lib.id,
                url: dir,
                isFolder: true
            )
            if albumName != NameParsing.cleanTitle(albumName).title, probes.contains(where: { $0?.album != nil }) {
                album.setName(albumName)
            }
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
                let t = Item(
                    id: IDs.stable("track:" + relPath(f.url)),
                    kind: .audio,
                    name: p?.title ?? fromName.title,
                    libraryId: lib.id,
                    parentId: album.id,
                    url: f.url,
                    isFolder: false
                )
                applyMedia(t, f, audio: true, preloadedProbe: p)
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
    }

    // Home videos / anything else: mirror the folder tree.
    @discardableResult
    func scanFolder(_ lib: Item, parent: Item, _ dir: URL) -> Bool {
        var hasMedia = false
        for sub in subfolders(dir) {
            let f = Item(
                id: IDs.stable("folder:" + relPath(sub)),
                kind: .folder,
                name: sub.lastPathComponent,
                libraryId: lib.id,
                parentId: parent.id,
                url: sub,
                isFolder: true
            )
            f.images["Primary"] = image(in: sub, names: ["folder", "poster", "cover"])
            if scanFolder(lib, parent: f, sub) {
                add(f)
                link(f, to: parent)
                hasMedia = true
            }
        }
        let mediaFiles = files(dir, recursive: false).filter { Self.isVideo($0) || Self.isAudio($0) }
        guard !mediaFiles.isEmpty else {
            if parent.kind == .folder {
                parent.dateCreated = parent.childIds.compactMap { items[$0]?.dateCreated }.max() ?? parent.dateCreated
            }
            return hasMedia
        }

        let audioIndices = mediaFiles.indices.filter { !Self.isVideo(mediaFiles[$0]) }
        let videoIndices = mediaFiles.indices.filter { Self.isVideo(mediaFiles[$0]) }
        var probesByIndex = [ProbeResult?](repeating: nil, count: mediaFiles.count)
        if !videoIndices.isEmpty {
            let vProbes = probeBatch(videoIndices.map { mediaFiles[$0] }, audio: false)
            for (i, p) in zip(videoIndices, vProbes) { probesByIndex[i] = p }
        }
        if !audioIndices.isEmpty {
            let aProbes = probeBatch(audioIndices.map { mediaFiles[$0] }, audio: true)
            for (i, p) in zip(audioIndices, aProbes) { probesByIndex[i] = p }
        }

        for (idx, file) in mediaFiles.enumerated() {
            let video = Self.isVideo(file)
            let it = Item(
                id: IDs.stable("file:" + relPath(file.url)),
                kind: video ? .video : .audio,
                name: NameParsing.cleanTitle(file.base).title,
                libraryId: lib.id,
                parentId: parent.id,
                url: file.url,
                isFolder: false
            )
            it.year = NameParsing.cleanTitle(file.base).year
            let p = probesByIndex[idx]
            applyMedia(it, file, audio: !video, preloadedProbe: p)
            if !video, let probeData = p {
                if let t = probeData.title { it.setName(t) }
                if let a = probeData.artist { it.artists = [a] }
                it.album = probeData.album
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
private struct CachedLibrary: Codable {
    var items: [Item]
    var libraryIds: [String]
}

extension LibrarySnapshot {
    func save(to file: URL) {
        let cached = CachedLibrary(items: Array(items.values), libraryIds: libraries.map(\.id))
        try? JSONEncoder().encode(cached).write(to: file, options: .atomic)
    }

    static func load(from file: URL) -> LibrarySnapshot? {
        guard let d = try? Data(contentsOf: file),
              let cached = try? JSONDecoder().decode(CachedLibrary.self, from: d) else { return nil }
        let items = Dictionary(cached.items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return LibrarySnapshot(items: items, libraries: cached.libraryIds.compactMap { items[$0] })
    }
}
