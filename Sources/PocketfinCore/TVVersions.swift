import Foundation

/// "TV versions": 16:9 copies of portrait/square videos with black bars at the sides.
///
/// Some TV players (notably Samsung Tizen) stretch any video that isn't wider than it is tall
/// to fill the screen, whatever the metadata says. Those devices get a pillarboxed copy made
/// once on the phone (hardware encoder) and kept in the cache.
extension PocketServer {

    /// The device making the current request (set by `handle` for each request).
    @TaskLocal static var requestDevice: String?

    func deviceId(forToken token: String?) -> String? {
        token.flatMap { config.tokens[$0]?.deviceId }.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Whether the current request's device asked for TV versions.
    var requestWantsTVVersion: Bool {
        guard let d = Self.requestDevice else { return false }
        return config.tvVersionDevices.contains(d)
    }

    /// Portrait or square videos (as displayed).
    func needsTVVersion(_ it: Item) -> Bool {
        guard it.kind.mediaType == "Video", it.url != nil,
              let (w, h) = it.streams.first(where: { $0.kind == .video })?.displaySize, w > 0, h > 0 else { return false }
        return w <= h
    }

    func tvVersionURL(_ it: Item) -> URL {
        let tag = IDs.stable("\(it.size ?? 0)|\(it.duration ?? 0)|\(it.url?.path ?? "")")
        return cacheDir.appendingPathComponent("tv/\(it.id)-\(tag.prefix(8)).mp4")
    }

    /// The finished TV version, if there is one.
    func readyTVVersion(_ it: Item) -> URL? {
        let u = tvVersionURL(it)
        return FileManager.default.fileExists(atPath: u.path) ? u : nil
    }

    /// The file to serve for this request: the TV version when the device wants one and it's ready.
    func playbackFile(_ it: Item) -> URL? {
        if requestWantsTVVersion, needsTVVersion(it) {
            if let tv = readyTVVersion(it) { return tv }
            prepareTVVersions([it])
        }
        return it.url
    }

    /// Queues TV versions for the given items (default: every portrait video), if any device wants them.
    public func prepareTVVersions() { prepareTVVersions(nil) }

    func prepareTVVersions(_ only: [Item]?) {
        guard !config.tvVersionDevices.isEmpty else { return }
        let items = (only ?? Array(library.items.values)).filter { needsTVVersion($0) && readyTVVersion($0) == nil }
        let fresh = tvState.mutate { s -> [Item] in
            let new = items.filter { !s.queued.contains($0.id) }
            new.forEach { s.queued.insert($0.id) }
            return new
        }
        guard !fresh.isEmpty else { return }
        emit(.tvVersionsChanged)
        for it in fresh.sorted(by: { $0.dateCreated > $1.dateCreated }) {
            tvQueue.async { [self] in
                defer {
                    tvState.mutate { $0.queued.remove(it.id) }
                    emit(.tvVersionsChanged)
                }
                guard let src = it.url, readyTVVersion(it) == nil else { return }
                let dest = tvVersionURL(it)
                try? FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                // Drop older TV versions of the same item.
                let dir = dest.deletingLastPathComponent()
                for f in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] where f.hasPrefix(it.id + "-") {
                    try? FileManager.default.removeItem(at: dir.appendingPathComponent(f))
                }
                let tmp = dir.appendingPathComponent(".\(it.id).tmp.mp4")
                try? FileManager.default.removeItem(at: tmp)
                emit(.log("Making TV version of \(it.name)…"))
                if platform.makeTVVersion(video: src, to: tmp), FileManager.default.fileExists(atPath: tmp.path) {
                    try? FileManager.default.moveItem(at: tmp, to: dest)
                    emit(.log("TV version ready: \(it.name)"))
                } else {
                    try? FileManager.default.removeItem(at: tmp)
                    emit(.log("Couldn't make TV version of \(it.name) (will retry when the app is open)"))
                }
            }
        }
    }

    public var tvVersionsPending: Int { tvState.get().queued.count }

    public func setTVVersion(device: String, enabled: Bool) {
        updateConfig { c in
            c.tvVersionDevices.removeAll { $0 == device }
            if enabled { c.tvVersionDevices.append(device) }
        }
        if enabled { prepareTVVersions() }
    }

    /// Media source for a TV version: one 16:9 H.264/AAC MP4.
    func tvMediaSource(_ it: Item, file: URL) -> JSONObject {
        var src = mediaSource(it)
        let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value ?? 0
        src["Container"] = "mp4"
        src["Path"] = file.path
        src["Size"] = size
        if let dur = it.duration, dur > 0 { src["Bitrate"] = Int(Double(size) * 8 / dur) }
        if var streams = src["MediaStreams"] as? [JSONObject] {
            for i in streams.indices where streams[i]["Type"] as? String == "Video" {
                streams[i]["Codec"] = "h264"
                streams[i]["Width"] = 1920
                streams[i]["Height"] = 1080
                streams[i]["AspectRatio"] = "16:9"
                streams[i]["DisplayTitle"] = "1080p H264 SDR"
            }
            for i in streams.indices where streams[i]["Type"] as? String == "Audio" {
                streams[i]["Codec"] = "aac"
            }
            src["MediaStreams"] = streams
        }
        return src
    }
}

/// Bookkeeping for TV-version jobs.
struct TVState {
    var queued = Set<String>()
}
