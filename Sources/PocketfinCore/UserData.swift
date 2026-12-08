import Foundation

struct UserItemData: Codable {
    var positionTicks: Int64 = 0
    var playCount: Int = 0
    var played: Bool = false
    var isFavorite: Bool = false
    var lastPlayed: Date?
}

/// Watched state, resume positions and favourites, saved as JSON.
final class UserDataStore: @unchecked Sendable {
    private let url: URL
    private var data: [String: UserItemData] = [:]
    private let lock = NSLock()
    private var saveScheduled = false

    init(url: URL) {
        self.url = url
        if let d = try? Data(contentsOf: url) {
            let dec = JSONDecoder()
            dec.dateDecodingStrategy = .secondsSince1970
            data = (try? dec.decode([String: UserItemData].self, from: d)) ?? [:]
        }
    }

    func get(_ id: String) -> UserItemData {
        lock.lock(); defer { lock.unlock() }
        return data[id] ?? UserItemData()
    }

    func all() -> [String: UserItemData] {
        lock.lock(); defer { lock.unlock() }
        return data
    }

    func update(_ id: String, _ f: (inout UserItemData) -> Void) {
        lock.lock()
        var d = data[id] ?? UserItemData()
        f(&d)
        data[id] = d
        let schedule = !saveScheduled
        saveScheduled = true
        lock.unlock()
        if schedule {
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [weak self] in self?.save() }
        }
    }

    func save() {
        lock.lock()
        saveScheduled = false
        let snapshot = data
        lock.unlock()
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .secondsSince1970
        if let d = try? enc.encode(snapshot) {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? d.write(to: url, options: .atomic)
        }
    }

    /// Jellyfin's resume rules: under 5 % counts as not started, over 90 % as watched,
    /// and items shorter than 5 minutes don't keep a resume point.
    func recordStop(_ id: String, position: Int64, runtime: Int64?) {
        update(id) { d in
            d.lastPlayed = Date()
            guard let rt = runtime, rt > 0 else {
                d.positionTicks = position
                return
            }
            let pct = Double(position) / Double(rt)
            if pct >= 0.9 {
                d.played = true
                d.playCount += 1
                d.positionTicks = 0
            } else if pct < 0.05 || rt < Ticks.from(seconds: 300) {
                d.positionTicks = 0
            } else {
                d.positionTicks = position
            }
        }
    }

    func recordProgress(_ id: String, position: Int64) {
        update(id) { d in
            d.positionTicks = position
            d.lastPlayed = Date()
        }
    }

    func setPlayed(_ id: String, _ played: Bool) {
        update(id) { d in
            d.played = played
            d.positionTicks = 0
            if played { d.playCount = max(d.playCount, 1); d.lastPlayed = Date() } else { d.playCount = 0 }
        }
    }
}

/// A client that has talked to the server recently.
public struct SessionInfoSnapshot: Sendable, Identifiable {
    public var id: String          // device id
    public var client: String
    public var deviceName: String
    public var appVersion: String
    public var remoteAddress: String
    public var lastActivity: Date
    public var nowPlayingItemId: String?
    public var nowPlayingName: String?
    public var positionTicks: Int64 = 0
    public var isPaused: Bool = false
}

final class SessionStore: @unchecked Sendable {
    private let sessions = Locked<[String: SessionInfoSnapshot]>([:])
    var onChange: (@Sendable () -> Void)?

    func touch(_ auth: AuthInfo, address: String) {
        guard let dev = auth.deviceId else { return }
        sessions.mutate { s in
            var e = s[dev] ?? SessionInfoSnapshot(id: dev, client: auth.client ?? "Unknown", deviceName: auth.device ?? "Unknown",
                                                 appVersion: auth.version ?? "", remoteAddress: address, lastActivity: Date())
            e.lastActivity = Date()
            e.remoteAddress = address
            if let c = auth.client { e.client = c }
            if let d = auth.device { e.deviceName = d }
            s[dev] = e
        }
    }

    func playing(_ deviceId: String?, itemId: String?, name: String?, position: Int64, paused: Bool) {
        guard let dev = deviceId else { return }
        sessions.mutate { s in
            s[dev]?.nowPlayingItemId = itemId
            s[dev]?.nowPlayingName = name
            s[dev]?.positionTicks = position
            s[dev]?.isPaused = paused
        }
        onChange?()
    }

    func list() -> [SessionInfoSnapshot] {
        let cutoff = Date().addingTimeInterval(-600)
        return sessions.get().values.filter { $0.lastActivity > cutoff }.sorted { $0.lastActivity > $1.lastActivity }
    }
}
