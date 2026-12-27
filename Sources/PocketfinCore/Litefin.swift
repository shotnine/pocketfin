import FlyingFox
import Foundation

/// The parts of the Litefin server plugin that make sense for a phone, so the Litefin TV app finds them
/// built in. A Swift port of github.com/MoazSalem/litefin-plugin (GPL-3.0).
///
/// Left out: Seerr (reported as not configured) and anime filler markers (not found, so the app
/// falls back to its own rules).
extension PocketServer {
    /// What `GET /Plugins` lists; Litefin looks for this id.
    static let litefinPlugin: JSONObject = [
        "Name": "Litefin", "Id": "f5c68360ca474648b47c3da5f112aa8f", "Version": "1.12.0.15",
        "ConfigurationFileName": "Litefin.Plugin.xml", "Description": "Built into JelliFin",
        "CanUninstall": false, "HasImage": false, "Status": "Active",
    ]

    func registerLitefin(_ r: inout Router) {
        r.add("GET", "/Litefin/Hero") { c in c.server.litefinHero(c) }
        r.add("GET", "/Litefin/MergedRows/ContinueAndNextUp") { c in c.server.litefinMergedRow(c) }
        r.add("GET", "/Litefin/Items/Latest") { c in c.server.litefinLatest(c) }
        r.add("GET", "/Litefin/Items/Thumbnails") { c in c.server.litefinThumbnails(c) }
        r.add("GET", "/Litefin/Items/{id}/Collections") { c in
            c.snap.item(c.p("id")) == nil ? Resp.notFound : Resp.emptyResult
        }
        r.add("GET", "/Litefin/Persons/{id}/Items") { c in c.server.litefinPersonItems(c) }
        r.add("GET", "/Litefin/Seerr/Status") { _ in Resp.json(["configured": false, "available": false]) }

        r.add("GET", "/Litefin/Backup") { c in
            Resp.json(c.server.litefinBackups.all().map(\.json))
        }
        r.add("POST", "/Litefin/Backup") { c in
            let b = c.json
            guard let settings = b.ciString("Settings"), !settings.isEmpty else { return Resp.bad("Settings data is required.") }
            let config = c.server.config
            try c.server.litefinBackups.save(LitefinBackup(
                id: b.ciString("Id").flatMap { $0.isEmpty ? nil : $0 } ?? UUID().uuidString.lowercased(),
                userId: config.userId, username: config.userName,
                deviceId: b.ciString("DeviceId") ?? "", deviceName: b.ciString("DeviceName") ?? "",
                name: b.ciString("Name") ?? "", dateCreated: Date(), settings: settings,
                appVersion: b.ciString("AppVersion") ?? "", platform: b.ciString("Platform") ?? ""))
            return HTTPResponse(statusCode: .ok)
        }
        r.add("DELETE", "/Litefin/Backup/{id}") { c in
            try c.server.litefinBackups.delete(c.p("id")) ? HTTPResponse(statusCode: .ok) : Resp.notFound
        }
    }

    /// Random movies and shows that have a backdrop.
    private func litefinHero(_ c: Ctx) -> HTTPResponse {
        let hideWatched = c.qBool("ignoreWatched") ?? false
        let picks = c.snap.items.values.filter { it in
            (it.kind == .movie || it.kind == .series) && it.images["Backdrop"] != nil
                && !(hideWatched && userItemData(it, c.snap)["Played"] as? Bool == true)
        }
        return Resp.itemsResult(picks.shuffled().prefix(max(0, c.qInt("limit") ?? 5)).map { dto($0, c.snap, fields: []) })
    }

    /// Continue Watching and Next Up in one row, most recent activity first.
    private func litefinMergedRow(_ c: Ctx) -> HTTPResponse {
        let snap = c.snap
        let ud = userData.all()
        let limit = max(0, c.qInt("limit") ?? 12)
        let threshold = Double(c.qInt("watchedThreshold").flatMap { (1...100).contains($0) ? $0 : nil } ?? 90) / 100
        let cutoff = c.q("nextUpDateCutoff").flatMap(DateFormat.parse)
        let rewatching = c.qBool("enableRewatching") ?? false

        var row: [(item: Item, when: Date)] = []
        for (id, u) in ud where u.positionTicks > 0 && !u.played {
            guard let it = snap.items[id], [.movie, .episode, .video].contains(it.kind) else { continue }
            if let rt = it.runTimeTicks, rt > 0, Double(u.positionTicks) / Double(rt) >= threshold { continue }
            row.append((it, u.lastPlayed ?? it.dateCreated))
        }
        for series in snap.items.values where series.kind == .series {
            guard let next = nextEpisode(series, snap, ud, rewatching: rewatching),
                  (ud[next.episode.id]?.positionTicks ?? 0) <= 0 else { continue }
            let when = next.after.lastPlayed ?? next.episode.dateCreated
            if let cutoff, when < cutoff { continue }
            row.append((next.episode, when))
        }
        let requested = fields(c)
        return Resp.itemsResult(row.sorted { $0.when > $1.when }.prefix(limit).map { dto($0.item, snap, fields: requested) })
    }

    /// The episode to watch next, and the state of the watched one it follows. Specials don't count.
    private func nextEpisode(_ series: Item, _ snap: LibrarySnapshot, _ ud: [String: UserItemData],
                             rewatching: Bool) -> (episode: Item, after: UserItemData)? {
        let eps = series.childIds.compactMap { snap.items[$0] }
            .filter { ($0.indexNumber ?? 1) > 0 }
            .flatMap { $0.childIds.compactMap { snap.items[$0] } }
        let watched = eps.indices.filter { ud[eps[$0].id]?.played == true }
        guard let furthest = watched.last else { return nil }
        if rewatching {
            // Follow on from whatever was watched most recently, seen before or not.
            func date(_ i: Int) -> Date { ud[eps[i].id]?.lastPlayed ?? .distantPast }
            let latest = watched.max { (date($0), $0) < (date($1), $1) } ?? furthest
            guard latest + 1 < eps.count else { return nil }
            return (eps[latest + 1], ud[eps[latest].id] ?? UserItemData())
        }
        guard let next = eps[(furthest + 1)...].first else { return nil }
        return (next, ud[eps[furthest].id] ?? UserItemData())
    }

    /// The Latest rows of several libraries in one response, by library id.
    private func litefinLatest(_ c: Ctx) -> HTTPResponse {
        let requested = fields(c)
        let limit = max(0, c.qInt("limit") ?? 12)
        var out: JSONObject = [:]
        for id in c.qList("parentIds").map(IDs.normalize) {
            let items = c.snap.items[id].map { latestItems(in: [$0], c.snap) } ?? []
            out[id] = items.prefix(limit).map { dto($0, c.snap, fields: requested) }
        }
        return Resp.json(out)
    }

    /// One random picture per library, for its card.
    private func litefinThumbnails(_ c: Ctx) -> HTTPResponse {
        var out: JSONObject = [:]
        let host = localAddress(preferringHost: c.req.headers[.host])
        for id in c.qList("parentIds").map(IDs.normalize) {
            out[id] = ["Item": NSNull(), "ResolvedUrl": NSNull()] as JSONObject
            guard let library = c.snap.items[id] else { continue }
            let kinds: Set<ItemKind>
            let types: [String]
            switch library.collectionType {
            case .movies: kinds = [.movie]; types = ["Backdrop", "Thumb", "Primary"]
            case .tvshows: kinds = [.series]; types = ["Backdrop", "Thumb", "Primary"]
            case .music: kinds = [.musicAlbum, .audio]; types = ["Primary", "Thumb", "Backdrop"]
            default: kinds = [.video, .movie, .folder]; types = ["Primary", "Thumb"]
            }
            let candidates = c.snap.descendants(of: id).filter { kinds.contains($0.kind) }.shuffled()
            for type in types {
                guard let it = candidates.first(where: { $0.images[type] != nil }), let image = it.images[type] else { continue }
                out[id] = ["Item": dto(it, c.snap, fields: []),
                           "ResolvedUrl": "\(host)/Items/\(it.id)/Images/\(type)?tag=\(image.tag)&maxWidth=512&quality=80"] as JSONObject
                break
            }
        }
        return Resp.json(out)
    }

    /// Pocketfin knows no actors, but artists are people too: their albums, then songs.
    private func litefinPersonItems(_ c: Ctx) -> HTTPResponse {
        let id = IDs.normalize(c.p("id"))
        let theirs = c.snap.items.values.filter { it in
            (it.kind == .musicAlbum || it.kind == .audio)
                && ([it.albumArtist].compactMap { $0 } + it.artists).contains { IDs.stable("artist:" + $0.lowercased()) == id }
        }
        let albums = theirs.filter { $0.kind == .musicAlbum }.sorted { ($1.year ?? 0, $0.sortName) < ($0.year ?? 0, $1.sortName) }
        let songs = theirs.filter { $0.kind == .audio }.sorted { $0.sortName < $1.sortName }
        return Resp.itemsResult((albums.prefix(12) + songs.prefix(12)).map { dto($0, c.snap, fields: []) })
    }
}

/// A snapshot of the Litefin app's settings.
struct LitefinBackup: Codable, Sendable {
    var id: String
    var userId: String
    var username: String
    var deviceId: String
    var deviceName: String
    var name: String
    var dateCreated: Date
    var settings: String
    var appVersion: String
    var platform: String

    var json: JSONObject {
        ["Id": id, "UserId": userId, "Username": username, "DeviceId": deviceId, "DeviceName": deviceName, "Name": name,
         "DateCreated": DateFormat.string(dateCreated), "Settings": settings, "AppVersion": appVersion, "Platform": platform]
    }
}

/// Litefin's settings backups, saved as JSON.
final class LitefinBackupStore: @unchecked Sendable {
    private let url: URL
    private let backups: Locked<[LitefinBackup]>

    init(url: URL) {
        self.url = url
        backups = Locked((try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([LitefinBackup].self, from: $0) } ?? [])
    }

    func all() -> [LitefinBackup] { backups.get() }

    /// Replaces the backup with the same id (keeping its name if none is given), or adds a new one.
    func save(_ backup: LitefinBackup) throws {
        try change { list in
            guard let i = list.firstIndex(where: { $0.id.lowercased() == backup.id.lowercased() }) else { return list.append(backup) }
            var new = backup
            new.id = list[i].id
            if new.name.isEmpty { new.name = list[i].name }
            list[i] = new
        }
    }

    /// False when there's no such backup.
    func delete(_ id: String) throws -> Bool {
        guard all().contains(where: { $0.id.lowercased() == id.lowercased() }) else { return false }
        try change { $0.removeAll { $0.id.lowercased() == id.lowercased() } }
        return true
    }

    /// Nothing changes unless it could be written, so the app never reports a backup that wasn't kept.
    private func change(_ f: (inout [LitefinBackup]) -> Void) throws {
        try backups.mutate { current -> Result<Void, Error> in
            Result {
                var list = current
                f(&list)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONEncoder().encode(list).write(to: url, options: .atomic)
                current = list
            }
        }.get()
    }
}
