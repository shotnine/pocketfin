import FlyingFox
import Foundation

extension PocketServer {

    func registerRoutes() {
        var r = Router()
        registerSystem(&r)
        registerUsers(&r)
        registerItems(&r)
        registerPlayback(&r)
        registerMedia(&r)
        registerMisc(&r)
        registerLitefin(&r)
        router = r
    }

    // MARK: - System

    private func registerSystem(_ r: inout Router) {
        r.add("GET", "/System/Info/Public", auth: false) { c in Resp.json(c.server.publicSystemInfo(host: c.req.headers[.host])) }
        r.add("GET", "/System/Info") { c in Resp.json(c.server.systemInfo(host: c.req.headers[.host])) }
        r.add("GET,POST", "/System/Ping", auth: false) { _ in Resp.json("Jellyfin Server") }
        r.add("GET", "/System/Endpoint") { _ in Resp.json(["IsLocal": true, "IsInNetwork": true]) }
        r.add("GET", "/System/Configuration") { c in Resp.json(c.server.serverConfiguration()) }
        r.add("GET", "/System/Logs") { _ in Resp.json([JSONObject]()) }
        r.add("GET", "/Plugins") { _ in Resp.json([PocketServer.litefinPlugin]) }
        r.add("GET", "/Packages") { _ in Resp.json([JSONObject]()) }
        r.add("GET", "/ScheduledTasks") { _ in Resp.json([JSONObject]()) }
        r.add("GET", "/Branding/Configuration", auth: false) { _ in
            Resp.json(["LoginDisclaimer": "", "CustomCss": "", "SplashscreenEnabled": false])
        }
        r.add("GET", "/Branding/Css", auth: false) { _ in Resp.text("", type: "text/css") }
        r.add("GET", "/Branding/Css.css", auth: false) { _ in Resp.text("", type: "text/css") }
        r.add("GET", "/QuickConnect/Enabled", auth: false) { _ in Resp.json(false) }
        r.add("GET", "/Localization/Countries", auth: false) { _ in Resp.json([JSONObject]()) }
        r.add("GET", "/Localization/Cultures", auth: false) { _ in Resp.json([JSONObject]()) }
        r.add("GET", "/Localization/Options", auth: false) { _ in Resp.json([JSONObject]()) }
        r.add("GET", "/Localization/ParentalRatings", auth: false) { _ in Resp.json([JSONObject]()) }
        r.add("GET", "/Playback/BitrateTest") { c in
            let size = min(max(c.qInt("size") ?? 102_400, 1), 50_000_000)
            return HTTPResponse(statusCode: .ok, headers: [.contentType: "application/octet-stream"], body: Data(count: size))
        }
        let page = """
        <!doctype html><html><head><meta name="viewport" content="width=device-width"><title>JelliFin</title></head>
        <body style="font-family:-apple-system,sans-serif;max-width:32em;margin:3em auto;padding:0 1em">
        <h1>JelliFin</h1><p>This is a Jellyfin-compatible server running on an iPhone. Not affiliated with the Jellyfin project.</p>
        <p>Connect with a Jellyfin app (Swiftfin, Findroid, Infuse, Jellyfin for Android TV, ...) using this address.</p>
        </body></html>
        """
        r.add("GET", "/", auth: false) { _ in Resp.text(page, type: "text/html; charset=utf-8") }
        r.add("GET", "/web", auth: false) { _ in Resp.text(page, type: "text/html; charset=utf-8") }
        r.add("GET", "/web/index.html", auth: false) { _ in Resp.text(page, type: "text/html; charset=utf-8") }
        r.add("GET", "/health", auth: false) { _ in Resp.text("Healthy") }
    }

    // MARK: - Users & sessions

    private func registerUsers(_ r: inout Router) {
        r.add("GET", "/Users/Public", auth: false) { c in Resp.json([c.server.userDto()]) }
        r.add("POST", "/Users/AuthenticateByName", auth: false) { c in
            let b = c.json
            let s = c.server
            let name = b.ciString("Username") ?? ""
            let pw = b.ciString("Pw") ?? b.ciString("Password") ?? ""
            guard name.lowercased() == s.config.userName.lowercased(), pw == s.config.password else {
                s.emit(.log("Failed sign-in for \"\(name)\" from \(c.auth.client ?? "?") (\(c.remoteAddress))"))
                return Resp.text("Invalid username or password.", status: .unauthorized)
            }
            let token = s.issueToken(c.auth)
            s.sessions.touch(c.auth, address: c.remoteAddress)
            s.emit(.log("\(c.auth.client ?? "A client") on \(c.auth.device ?? "?") signed in"))
            s.emit(.sessionsChanged)
            let session = s.sessions.list().first { $0.id == c.auth.deviceId }
            return Resp.json([
                "User": s.userDto(),
                "SessionInfo": s.sessionDto(session, auth: c.auth, snap: c.snap),
                "AccessToken": token,
                "ServerId": s.config.serverId,
            ] as JSONObject)
        }
        r.add("POST", "/Users/AuthenticateWithQuickConnect", auth: false) { _ in Resp.unauthorized }
        r.add("POST", "/Sessions/Logout") { c in
            if let t = c.auth.token { c.server.updateConfig { $0.tokens[t] = nil } }
            return Resp.noContent
        }
        r.add("GET", "/Users") { c in Resp.json([c.server.userDto()]) }
        r.add("GET", "/Users/Me") { c in Resp.json(c.server.userDto()) }
        r.add("GET", "/Users/{userId}") { c in
            IDs.normalize(c.p("userId")) == c.server.config.userId ? Resp.json(c.server.userDto()) : Resp.notFound
        }
        r.add("POST", "/Users/Password,/Users/{userId}/Password") { c in
            let b = c.json
            guard (b.ciString("CurrentPw") ?? "") == c.server.config.password else { return Resp.text("Wrong password", status: .forbidden) }
            if b.ciBool("ResetPassword") == true { c.server.updateConfig { $0.password = "" } }
            else if let n = b.ciString("NewPw") { c.server.updateConfig { $0.password = n } }
            return Resp.noContent
        }
        r.add("POST", "/Users/{userId}/Configuration") { _ in Resp.noContent }
        r.add("POST", "/Users/Configuration") { _ in Resp.noContent }
        r.add("GET", "/Users/{userId}/Images/{type}", auth: false) { _ in Resp.notFound }

        r.add("GET", "/Sessions") { c in
            Resp.json(c.server.sessions.list().map { c.server.sessionDto($0, auth: nil, snap: c.snap) })
        }
        r.add("POST", "/Sessions/Capabilities") { _ in Resp.noContent }
        r.add("POST", "/Sessions/Viewing") { _ in Resp.noContent }
        r.add("POST", "/Sessions/Capabilities/Full") { _ in Resp.noContent }
        r.add("GET", "/DisplayPreferences/{id}") { c in
            Resp.json(c.server.displayPreferences(c.p("id"), client: c.q("client")))
        }
        r.add("POST", "/DisplayPreferences/{id}") { c in
            c.server.saveDisplayPreferences(c.p("id"), client: c.q("client"), c.json)
            return Resp.noContent
        }
        r.add("GET", "/Devices") { _ in Resp.emptyResult }
    }

    // MARK: - Browsing

    private func registerItems(_ r: inout Router) {
        // Library views
        let views: Router.Handler = { c in
            Resp.itemsResult(c.snap.libraries.map { c.server.dto($0, c.snap) })
        }
        r.add("GET", "/Users/{userId}/Views", views)
        r.add("GET", "/UserViews", views)
        r.add("GET", "/UserViews/GroupingOptions") { _ in Resp.json([JSONObject]()) }
        r.add("GET", "/Users/{userId}/GroupingOptions") { _ in Resp.json([JSONObject]()) }
        r.add("GET", "/Library/MediaFolders") { c in Resp.itemsResult(c.snap.libraries.map { c.server.dto($0, c.snap) }) }
        r.add("GET", "/Library/VirtualFolders") { c in
            Resp.json(c.snap.libraries.map { lib -> JSONObject in
                ["Name": lib.name, "Locations": [lib.url?.path ?? ""], "CollectionType": lib.collectionType?.rawValue ?? "",
                 "ItemId": lib.id, "RefreshStatus": "Idle"]
            })
        }
        r.add("POST", "/Library/Refresh") { c in c.server.rescan(); return Resp.noContent }
        r.add("GET", "/Users/{userId}/Items/Root") { c in Resp.json(c.server.rootFolderDto(c.snap)) }
        r.add("GET", "/Items/Root") { c in Resp.json(c.server.rootFolderDto(c.snap)) }

        // Latest / resume / next up (before /Items/{id})
        let latest: Router.Handler = { c in Resp.json(c.server.latest(c)) }
        r.add("GET", "/Users/{userId}/Items/Latest", latest)
        r.add("GET", "/Items/Latest", latest)
        let resume: Router.Handler = { c in c.server.resume(c) }
        r.add("GET", "/Users/{userId}/Items/Resume", resume)
        r.add("GET", "/UserItems/Resume", resume)
        r.add("GET", "/Shows/NextUp") { c in c.server.nextUp(c) }
        r.add("GET", "/Shows/Upcoming") { _ in Resp.emptyResult }
        r.add("GET", "/Shows/{id}/Seasons") { c in
            guard let s = c.snap.item(c.p("id")) else { return Resp.notFound }
            let fields = c.server.fields(c)
            return Resp.itemsResult(c.snap.children(of: s.id).filter { $0.kind == .season }.map { c.server.dto($0, c.snap, fields: fields) })
        }
        r.add("GET", "/Shows/{id}/Episodes") { c in c.server.episodes(c) }
        r.add("GET", "/Items/Counts") { c in Resp.json(c.server.counts(c.snap)) }
        r.add("GET", "/Items/Filters") { _ in
            Resp.json(["Genres": [String](), "Tags": [String](), "OfficialRatings": [String](), "Years": [Int]()] as JSONObject)
        }
        r.add("GET", "/Items/Filters2") { c in
            let genres = Set(c.snap.items.values.flatMap(\.genres)).sorted()
            return Resp.json(["Genres": genres.map { ["Name": $0, "Id": IDs.stable("genre:" + $0.lowercased())] }, "Tags": [JSONObject]()] as JSONObject)
        }
        r.add("GET", "/Items/Suggestions") { _ in Resp.emptyResult }
        r.add("GET", "/Movies/Recommendations") { _ in Resp.json([JSONObject]()) }
        r.add("GET", "/Search/Hints") { c in c.server.searchHints(c) }

        // Item queries
        let items: Router.Handler = { c in c.server.queryItems(c) }
        r.add("GET", "/Users/{userId}/Items", items)
        r.add("GET", "/Items", items)
        r.add("GET", "/Artists") { c in c.server.artists(c, albumArtistsOnly: false) }
        r.add("GET", "/Artists/AlbumArtists") { c in c.server.artists(c, albumArtistsOnly: true) }
        r.add("GET", "/Artists/{name}") { c in
            let key = c.p("name").lowercased()
            guard let a = c.snap.items[IDs.stable("artist:" + key)] else { return Resp.notFound }
            return Resp.json(c.server.dto(a, c.snap))
        }
        for path in ["/Genres", "/MusicGenres", "/Persons", "/Studios"] {
            r.add("GET", path) { _ in Resp.emptyResult }
        }

        // Single item
        let single: Router.Handler = { c in
            guard let it = c.snap.item(c.p("id")) else {
                if IDs.normalize(c.p("id")) == c.server.rootId { return Resp.json(c.server.rootFolderDto(c.snap)) }
                return Resp.notFound
            }
            return Resp.json(c.server.dto(it, c.snap))
        }
        r.add("GET", "/Users/{userId}/Items/{id}", single)
        r.add("GET", "/Items/{id}", single)
        r.add("GET", "/Items/{id}/Ancestors") { c in
            Resp.json(c.snap.ancestors(of: c.p("id")).map { c.server.dto($0, c.snap, fields: []) } + [c.server.rootFolderDto(c.snap)])
        }
        for sub in ["Similar", "Intros", "AdditionalParts", "InstantMix", "Collections"] {
            r.add("GET", "/Items/{id}/\(sub)") { _ in Resp.emptyResult }
            r.add("GET", "/Users/{userId}/Items/{id}/\(sub)") { _ in Resp.emptyResult }
            r.add("GET", "/Videos/{id}/\(sub)") { _ in Resp.emptyResult }
            r.add("GET", "/Shows/{id}/\(sub)") { _ in Resp.emptyResult }
            r.add("GET", "/Movies/{id}/\(sub)") { _ in Resp.emptyResult }
            r.add("GET", "/Albums/{id}/\(sub)") { _ in Resp.emptyResult }
            r.add("GET", "/Artists/{id}/\(sub)") { _ in Resp.emptyResult }
        }
        for sub in ["SpecialFeatures", "LocalTrailers"] {
            r.add("GET", "/Items/{id}/\(sub)") { _ in Resp.json([JSONObject]()) }
            r.add("GET", "/Users/{userId}/Items/{id}/\(sub)") { _ in Resp.json([JSONObject]()) }
        }
        r.add("GET", "/Items/{id}/ThemeMedia") { c in
            let empty: JSONObject = ["Items": [JSONObject](), "TotalRecordCount": 0, "StartIndex": 0, "OwnerId": c.p("id")]
            return Resp.json(["ThemeVideosResult": empty, "ThemeSongsResult": empty, "SoundtrackSongsResult": empty])
        }
        for sub in ["ThemeSongs", "ThemeVideos"] {
            r.add("GET", "/Items/{id}/\(sub)") { c in
                Resp.json(["Items": [JSONObject](), "TotalRecordCount": 0, "StartIndex": 0, "OwnerId": c.p("id")] as JSONObject)
            }
        }
        r.add("GET", "/Items/{id}/Lyrics") { _ in Resp.notFound }
        r.add("GET", "/Audio/{id}/Lyrics") { _ in Resp.notFound }
        r.add("GET", "/MediaSegments/{id}") { _ in Resp.emptyResult }
        r.add("GET", "/Episode/{id}/IntroTimestamps") { _ in Resp.notFound }
        r.add("GET", "/Episode/{id}/IntroSkipperSegments") { _ in Resp.notFound }
    }

    var rootId: String { IDs.stable("root") }

    func rootFolderDto(_ snap: LibrarySnapshot) -> JSONObject {
        ["Name": "Media Folders", "ServerId": config.serverId, "Id": rootId, "Type": "UserRootFolder", "IsFolder": true,
         "ChildCount": snap.libraries.count, "LocationType": "FileSystem", "MediaType": "Unknown",
         "ImageTags": JSONObject(), "BackdropImageTags": [String](), "UserData": ["Key": rootId, "ItemId": rootId,
         "PlaybackPositionTicks": 0, "PlayCount": 0, "IsFavorite": false, "Played": false] as JSONObject]
    }

    /// nil = all fields; otherwise the requested ones (lowercased).
    func fields(_ c: Ctx) -> Set<String> {
        Set(c.qList("fields").map { $0.lowercased() })
    }

    func counts(_ snap: LibrarySnapshot) -> JSONObject {
        let all = Array(snap.items.values)
        func n(_ k: ItemKind) -> Int { all.filter { $0.kind == k }.count }
        return ["MovieCount": n(.movie), "SeriesCount": n(.series), "EpisodeCount": n(.episode), "ArtistCount": n(.musicArtist),
                "ProgramCount": 0, "TrailerCount": 0, "SongCount": n(.audio), "AlbumCount": n(.musicAlbum),
                "MusicVideoCount": 0, "BoxSetCount": 0, "BookCount": 0, "ItemCount": all.filter { $0.kind.isPlayable }.count]
    }

    // MARK: Item queries

    func queryItems(_ c: Ctx) -> HTTPResponse {
        let snap = c.snap
        let recursive = c.qBool("recursive") ?? false
        let includeTypes = Set(c.qList("includeItemTypes").map { $0.lowercased() })
        let excludeTypes = Set(c.qList("excludeItemTypes").map { $0.lowercased() })
        var base: [Item]

        let ids = c.qList("ids").map(IDs.normalize)
        if !ids.isEmpty {
            base = ids.compactMap { snap.items[$0] }
        } else if let pid = c.q("parentId").map(IDs.normalize), pid != rootId {
            guard let parent = snap.items[pid] else { return Resp.emptyResult }
            if parent.kind == .musicArtist {
                let key = parent.name.lowercased()
                base = snap.items.values.filter { ($0.kind == .musicAlbum || (recursive && $0.kind == .audio)) &&
                    ($0.albumArtist?.lowercased() == key || $0.artists.contains { $0.lowercased() == key }) }
            } else if includeTypes.contains("musicartist") {
                base = snap.items.values.filter { $0.kind == .musicArtist && $0.libraryId == parent.libraryId }
            } else {
                base = recursive ? snap.descendants(of: pid) : snap.children(of: pid)
            }
        } else if recursive || !includeTypes.isEmpty || c.q("searchTerm") != nil {
            base = snap.items.values.filter { $0.kind != .collectionFolder }
        } else {
            base = snap.libraries
        }

        var items = filter(base, c, includeTypes: includeTypes, excludeTypes: excludeTypes)
        items = sort(items, c)
        let total = items.count
        let start = max(0, c.qInt("startIndex") ?? 0)
        if start > 0 { items = Array(items.dropFirst(start)) }
        if let lim = c.qInt("limit"), lim >= 0 { items = Array(items.prefix(lim)) }
        let f = fields(c)
        return Resp.itemsResult(items.map { dto($0, snap, fields: f) }, total: total, start: start)
    }

    func filter(_ items: [Item], _ c: Ctx, includeTypes: Set<String>, excludeTypes: Set<String>) -> [Item] {
        var out = items
        if !includeTypes.isEmpty { out = out.filter { includeTypes.contains($0.kind.rawValue.lowercased()) } }
        if !excludeTypes.isEmpty { out = out.filter { !excludeTypes.contains($0.kind.rawValue.lowercased()) } }
        let mediaTypes = Set(c.qList("mediaTypes").map { $0.lowercased() })
        if !mediaTypes.isEmpty { out = out.filter { mediaTypes.contains($0.kind.mediaType.lowercased()) } }
        if let term = c.q("searchTerm")?.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) {
            out = out.filter { $0.name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).contains(term) }
            if includeTypes.isEmpty { out = out.filter { $0.kind != .season && $0.kind != .folder } }
        }
        var filters = Set(c.qList("filters").map { $0.lowercased() })
        if let f = c.qBool("isFavorite") { filters.insert(f ? "isfavorite" : "isnotfavorite") }
        if let p = c.qBool("isPlayed") { filters.insert(p ? "isplayed" : "isunplayed") }
        if c.qBool("isFolder") == true { filters.insert("isfolder") }
        if c.qBool("isFolder") == false { filters.insert("isnotfolder") }
        if !filters.isEmpty {
            out = out.filter { it in
                let u = userData.get(it.id)
                let played = it.isFolder ? (userItemData(it, c.snap)["Played"] as? Bool ?? false) : u.played
                for f in filters {
                    switch f {
                    case "isfavorite": if !u.isFavorite { return false }
                    case "isnotfavorite": if u.isFavorite { return false }
                    case "isplayed": if !played { return false }
                    case "isunplayed": if played { return false }
                    case "isresumable": if u.positionTicks <= 0 { return false }
                    case "isfolder": if !it.isFolder { return false }
                    case "isnotfolder": if it.isFolder { return false }
                    case "isfavoriteorlikes": if !u.isFavorite { return false }
                    default: break
                    }
                }
                return true
            }
        }
        let artistIds = Set((c.qList("artistIds") + c.qList("albumArtistIds") + c.qList("contributingArtistIds")).map(IDs.normalize))
        if !artistIds.isEmpty {
            out = out.filter { it in
                let names = it.artists + [it.albumArtist].compactMap { $0 }
                return names.contains { artistIds.contains(IDs.stable("artist:" + $0.lowercased())) }
            }
        }
        let albumIds = Set(c.qList("albumIds").map(IDs.normalize))
        if !albumIds.isEmpty { out = out.filter { $0.albumId.map(albumIds.contains) ?? false } }
        let years = Set(c.qList("years").compactMap { Int($0) })
        if !years.isEmpty { out = out.filter { $0.year.map(years.contains) ?? false } }
        let genres = Set(c.qList("genres").map { $0.lowercased() } + c.qList("genres", separator: "|").map { $0.lowercased() })
        if !genres.isEmpty { out = out.filter { $0.genres.contains { genres.contains($0.lowercased()) } } }
        let genreIds = Set(c.qList("genreIds").map(IDs.normalize))
        if !genreIds.isEmpty { out = out.filter { $0.genres.contains { genreIds.contains(IDs.stable("genre:" + $0.lowercased())) } } }
        if let s = c.q("nameStartsWith")?.lowercased() { out = out.filter { $0.sortName.hasPrefix(s) } }
        if let s = c.q("nameStartsWithOrGreater")?.lowercased() { out = out.filter { $0.sortName >= s } }
        if let s = c.q("nameLessThan")?.lowercased() { out = out.filter { $0.sortName < s } }
        if let sid = c.q("seriesId").map(IDs.normalize) { out = out.filter { $0.seriesId == sid } }
        if let n = c.qInt("parentIndexNumber") { out = out.filter { $0.parentIndexNumber == n } }
        if let n = c.qInt("indexNumber") { out = out.filter { $0.indexNumber == n } }
        let exclude = Set(c.qList("excludeItemIds").map(IDs.normalize))
        if !exclude.isEmpty { out = out.filter { !exclude.contains($0.id) } }
        if c.qBool("hasSubtitles") == true { out = out.filter { !$0.externalSubs.isEmpty || $0.streams.contains { $0.kind == .subtitle } } }
        return out
    }

    func sort(_ items: [Item], _ c: Ctx) -> [Item] {
        let keys = c.qList("sortBy").map { $0.lowercased() }
        let orders = c.qList("sortOrder").map { $0.lowercased() == "descending" }
        guard !keys.isEmpty else {
            // Natural order for children; name order otherwise.
            return c.q("parentId") != nil && c.qBool("recursive") != true ? items : items.sorted { $0.sortName < $1.sortName }
        }
        if keys.contains("random") { return items.shuffled() }
        let ud = userData.all()
        func cmp(_ a: Item, _ b: Item, _ key: String) -> ComparisonResult {
            func c<T: Comparable>(_ x: T, _ y: T) -> ComparisonResult { x < y ? .orderedAscending : (x > y ? .orderedDescending : .orderedSame) }
            switch key {
            case "sortname", "name": return c(a.sortName, b.sortName)
            case "datecreated": return c(a.dateCreated, b.dateCreated)
            case "premieredate": return c(a.premiereDate ?? .distantPast, b.premiereDate ?? .distantPast)
            case "productionyear": return c(a.year ?? 0, b.year ?? 0)
            case "dateplayed", "datelastcontentadded":
                if key == "datelastcontentadded" { return c(a.dateCreated, b.dateCreated) }
                return c(ud[a.id]?.lastPlayed ?? .distantPast, ud[b.id]?.lastPlayed ?? .distantPast)
            case "playcount": return c(ud[a.id]?.playCount ?? 0, ud[b.id]?.playCount ?? 0)
            case "communityrating", "criticrating": return c(a.communityRating ?? 0, b.communityRating ?? 0)
            case "runtime": return c(a.duration ?? 0, b.duration ?? 0)
            case "indexnumber": return c(a.indexNumber ?? Int.max, b.indexNumber ?? Int.max)
            case "parentindexnumber": return c(a.parentIndexNumber ?? Int.max, b.parentIndexNumber ?? Int.max)
            case "album": return c(a.album ?? "", b.album ?? "")
            case "albumartist", "artist": return c((a.albumArtist ?? a.artists.first ?? "").lowercased(), (b.albumArtist ?? b.artists.first ?? "").lowercased())
            case "seriessortname": return c(a.seriesName ?? "", b.seriesName ?? "")
            case "isfolder": return c(a.isFolder ? 0 : 1, b.isFolder ? 0 : 1)
            case "isunplayed", "isplayed": return c(ud[a.id]?.played == true ? 1 : 0, ud[b.id]?.played == true ? 1 : 0)
            default: return .orderedSame
            }
        }
        return items.sorted { a, b in
            for (i, k) in keys.enumerated() {
                let desc = i < orders.count ? orders[i] : (orders.last ?? false)
                let r = cmp(a, b, k)
                if r != .orderedSame { return desc ? r == .orderedDescending : r == .orderedAscending }
            }
            return a.sortName < b.sortName
        }
    }

    func latest(_ c: Ctx) -> [JSONObject] {
        let snap = c.snap
        let limit = c.qInt("limit") ?? 16
        let includeTypes = Set(c.qList("includeItemTypes").map { $0.lowercased() })
        let libs: [Item] = c.q("parentId").flatMap { snap.item($0) }.map { [$0] } ?? snap.libraries
        var out = latestItems(in: libs, snap)
        if !includeTypes.isEmpty {
            out = out.filter { includeTypes.contains($0.kind.rawValue.lowercased()) || ($0.kind == .series && includeTypes.contains("episode")) }
        }
        let f = fields(c)
        return out.prefix(limit).map { dto($0, snap, fields: f) }
    }

    /// Unwatched additions to these libraries, newest first.
    func latestItems(in libs: [Item], _ snap: LibrarySnapshot) -> [Item] {
        var out: [Item] = []
        for lib in libs {
            switch lib.collectionType {
            case .tvshows:
                // Group new episodes by series, like Jellyfin's groupItems=true.
                out += snap.children(of: lib.id).filter { s in
                    snap.descendants(of: s.id).contains { $0.kind == .episode && !userData.get($0.id).played }
                }
            case .music:
                out += snap.children(of: lib.id).filter { $0.kind == .musicAlbum }
            case .movies:
                out += snap.children(of: lib.id).filter { !userData.get($0.id).played }
            default:
                out += snap.descendants(of: lib.id).filter { $0.kind.isPlayable && !userData.get($0.id).played }
            }
        }
        return out.sorted { $0.dateCreated > $1.dateCreated }
    }

    func resume(_ c: Ctx) -> HTTPResponse {
        let snap = c.snap
        let ud = userData.all()
        var items = ud.filter { $0.value.positionTicks > 0 && !$0.value.played }
            .sorted { ($0.value.lastPlayed ?? .distantPast) > ($1.value.lastPlayed ?? .distantPast) }
            .compactMap { snap.items[$0.key] }
        let mediaTypes = Set(c.qList("mediaTypes").map { $0.lowercased() })
        if !mediaTypes.isEmpty { items = items.filter { mediaTypes.contains($0.kind.mediaType.lowercased()) } }
        let types = Set(c.qList("includeItemTypes").map { $0.lowercased() })
        if !types.isEmpty { items = items.filter { types.contains($0.kind.rawValue.lowercased()) } }
        if let pid = c.q("parentId").map(IDs.normalize) { items = items.filter { $0.libraryId == pid || $0.parentId == pid } }
        let total = items.count
        let start = c.qInt("startIndex") ?? 0
        let limit = c.qInt("limit") ?? 50
        let f = fields(c)
        return Resp.itemsResult(items.dropFirst(start).prefix(limit).map { dto($0, snap, fields: f) }, total: total, start: start)
    }

    /// For each show you've started: the first unwatched episode after the last watched one.
    func nextUp(_ c: Ctx) -> HTTPResponse {
        let snap = c.snap
        let ud = userData.all()
        let onlySeries = c.q("seriesId").map(IDs.normalize)
        var picks: [(Item, Date)] = []
        for series in snap.items.values where series.kind == .series {
            if let only = onlySeries, series.id != only { continue }
            if let pid = c.q("parentId").map(IDs.normalize), series.libraryId != pid { continue }
            let eps = series.childIds.compactMap { snap.items[$0] }
                .filter { ($0.indexNumber ?? 1) > 0 }   // skip Specials (season 0)
                .flatMap { $0.childIds.compactMap { snap.items[$0] } }
            guard let lastIdx = eps.lastIndex(where: { ud[$0.id]?.played == true }) else {
                // Not started: only when asking about one series (e.g. the series page).
                if onlySeries != nil, let first = eps.first(where: { ud[$0.id]?.played != true }) { picks.append((first, .distantPast)) }
                continue
            }
            if let next = eps[(lastIdx + 1)...].first(where: { ud[$0.id]?.played != true }) {
                let when = eps.compactMap { ud[$0.id]?.lastPlayed }.max() ?? .distantPast
                picks.append((next, when))
            }
        }
        let items = picks.sorted { $0.1 > $1.1 }.map(\.0)
        let start = c.qInt("startIndex") ?? 0
        let f = fields(c)
        return Resp.itemsResult(items.dropFirst(start).prefix(c.qInt("limit") ?? 50).map { dto($0, snap, fields: f) }, total: items.count, start: start)
    }

    func episodes(_ c: Ctx) -> HTTPResponse {
        let snap = c.snap
        guard let series = snap.item(c.p("id")) else { return Resp.notFound }
        var seasons = snap.children(of: series.id)
        if let sid = c.q("seasonId").map(IDs.normalize) { seasons = seasons.filter { $0.id == sid } }
        if let n = c.qInt("season") { seasons = seasons.filter { $0.indexNumber == n } }
        var eps = seasons.flatMap { snap.children(of: $0.id) }
        if let startId = c.q("startItemId").map(IDs.normalize), let i = eps.firstIndex(where: { $0.id == startId }) {
            eps = Array(eps[i...])
        }
        if c.qBool("isMissing") == true { eps = [] }
        if let s = c.q("sortBy")?.lowercased(), s.contains("random") { eps.shuffle() }
        let total = eps.count
        let start = c.qInt("startIndex") ?? 0
        let f = fields(c)
        return Resp.itemsResult(eps.dropFirst(start).prefix(c.qInt("limit") ?? Int.max).map { dto($0, snap, fields: f) }, total: total, start: start)
    }

    func artists(_ c: Ctx, albumArtistsOnly: Bool) -> HTTPResponse {
        let snap = c.snap
        var artists = snap.items.values.filter { $0.kind == .musicArtist }
        if let pid = c.q("parentId").map(IDs.normalize) { artists = artists.filter { $0.libraryId == pid } }
        if albumArtistsOnly {
            let aa = Set(snap.items.values.filter { $0.kind == .musicAlbum }.compactMap { $0.albumArtist?.lowercased() })
            artists = artists.filter { aa.contains($0.name.lowercased()) }
        }
        var items = filter(artists, c, includeTypes: [], excludeTypes: [])
        items = sort(items, c)
        if c.q("sortBy") == nil { items.sort { $0.sortName < $1.sortName } }
        let total = items.count
        let start = c.qInt("startIndex") ?? 0
        let f = fields(c)
        return Resp.itemsResult(items.dropFirst(start).prefix(c.qInt("limit") ?? Int.max).map { dto($0, snap, fields: f) }, total: total, start: start)
    }

    func searchHints(_ c: Ctx) -> HTTPResponse {
        let snap = c.snap
        guard let term = c.q("searchTerm")?.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) else {
            return Resp.json(["SearchHints": [JSONObject](), "TotalRecordCount": 0] as JSONObject)
        }
        let types = Set(c.qList("includeItemTypes").map { $0.lowercased() })
        var hits = snap.items.values.filter {
            $0.kind != .collectionFolder && $0.kind != .season && $0.kind != .folder &&
                $0.name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).contains(term)
        }
        if !types.isEmpty { hits = hits.filter { types.contains($0.kind.rawValue.lowercased()) } }
        hits.sort { $0.sortName < $1.sortName }
        let total = hits.count
        let hints: [JSONObject] = hits.prefix(c.qInt("limit") ?? 50).map { it in
            var h: JSONObject = ["ItemId": it.id, "Id": it.id, "Name": it.name, "Type": it.kind.rawValue,
                                 "MediaType": it.kind.mediaType, "IsFolder": it.isFolder, "MatchedTerm": term]
            if let y = it.year { h["ProductionYear"] = y }
            if let rt = it.runTimeTicks { h["RunTimeTicks"] = rt }
            if let t = it.images["Primary"] { h["PrimaryImageTag"] = t.tag }
            if let b = it.images["Backdrop"] { h["BackdropImageTag"] = b.tag; h["BackdropImageItemId"] = it.id }
            if let s = it.seriesName { h["Series"] = s }
            if let a = it.album { h["Album"] = a }
            if let a = it.albumArtist { h["AlbumArtist"] = a }
            h["Artists"] = it.artists
            if let i = it.indexNumber { h["IndexNumber"] = i }
            if let i = it.parentIndexNumber { h["ParentIndexNumber"] = i }
            return h
        }
        return Resp.json(["SearchHints": hints, "TotalRecordCount": total] as JSONObject)
    }

    // MARK: - Playback state

    private func registerPlayback(_ r: inout Router) {
        let start: Router.Handler = { c in c.server.playbackReport(c, kind: .start); return Resp.noContent }
        let progress: Router.Handler = { c in c.server.playbackReport(c, kind: .progress); return Resp.noContent }
        let stopped: Router.Handler = { c in c.server.playbackReport(c, kind: .stop); return Resp.noContent }
        r.add("POST", "/Sessions/Playing", start)
        r.add("POST", "/Sessions/Playing/Progress", progress)
        r.add("POST", "/Sessions/Playing/Stopped", stopped)
        r.add("POST", "/Sessions/Playing/Ping") { _ in Resp.noContent }
        for prefix in ["/Users/{userId}/PlayingItems/{id}", "/PlayingItems/{id}"] {
            r.add("POST", prefix, start)
            r.add("POST", prefix + "/Progress", progress)
            r.add("DELETE", prefix, stopped)
        }

        let played: Router.Handler = { c in
            guard let it = c.snap.item(c.p("id")) else { return Resp.notFound }
            let value = c.req.method.rawValue.uppercased() == "POST"
            c.server.markPlayed(it, value, c.snap)
            return Resp.json(c.server.userItemData(it, c.snap))
        }
        r.add("POST,DELETE", "/Users/{userId}/PlayedItems/{id}", played)
        r.add("POST,DELETE", "/UserPlayedItems/{id}", played)

        let fav: Router.Handler = { c in
            guard let it = c.snap.item(c.p("id")) else { return Resp.notFound }
            let value = c.req.method.rawValue.uppercased() == "POST"
            c.server.userData.update(it.id) { $0.isFavorite = value }
            return Resp.json(c.server.userItemData(it, c.snap))
        }
        r.add("POST,DELETE", "/Users/{userId}/FavoriteItems/{id}", fav)
        r.add("POST,DELETE", "/UserFavoriteItems/{id}", fav)
        let rating: Router.Handler = { c in
            guard let it = c.snap.item(c.p("id")) else { return Resp.notFound }
            return Resp.json(c.server.userItemData(it, c.snap))
        }
        r.add("POST,DELETE", "/Users/{userId}/Items/{id}/Rating", rating)
        r.add("POST,DELETE", "/UserItems/{id}/Rating", rating)

        let getUD: Router.Handler = { c in
            guard let it = c.snap.item(c.p("id")) else { return Resp.notFound }
            return Resp.json(c.server.userItemData(it, c.snap))
        }
        let setUD: Router.Handler = { c in
            guard let it = c.snap.item(c.p("id")) else { return Resp.notFound }
            let b = c.json
            if let p = b.ciBool("Played") { c.server.markPlayed(it, p, c.snap) }
            c.server.userData.update(it.id) { d in
                if let f = b.ciBool("IsFavorite") { d.isFavorite = f }
                if let pos = b.ciInt64("PlaybackPositionTicks") { d.positionTicks = pos }
                if let n = b.ciInt64("PlayCount") { d.playCount = Int(n) }
                if let when = b.ciString("LastPlayedDate").flatMap(DateFormat.parse) { d.lastPlayed = when }
            }
            return Resp.json(c.server.userItemData(it, c.snap))
        }
        r.add("GET", "/Users/{userId}/Items/{id}/UserData", getUD)
        r.add("GET", "/UserItems/{id}/UserData", getUD)
        r.add("POST", "/Users/{userId}/Items/{id}/UserData", setUD)
        r.add("POST", "/UserItems/{id}/UserData", setUD)
    }

    enum ReportKind { case start, progress, stop }

    func playbackReport(_ c: Ctx, kind: ReportKind) {
        let b = c.json
        let id = IDs.normalize(b.ciString("ItemId") ?? c.params["id"] ?? "")
        let pos = b.ciInt64("PositionTicks") ?? c.qInt64("positionTicks") ?? 0
        let paused = b.ciBool("IsPaused") ?? (c.qBool("isPaused") ?? false)
        let item = c.snap.item(id)
        switch kind {
        case .start:
            if item != nil { userData.update(id) { $0.lastPlayed = Date() } }
            sessions.playing(c.auth.deviceId, itemId: id, name: item?.name, position: pos, paused: paused)
            emit(.log("\(c.auth.device ?? "A client") started \(item?.name ?? id)"))
        case .progress:
            if item != nil, pos > 0 { userData.recordProgress(id, position: pos) }
            sessions.playing(c.auth.deviceId, itemId: id, name: item?.name, position: pos, paused: paused)
        case .stop:
            if let it = item {
                userData.recordStop(id, position: pos, runtime: it.runTimeTicks)
                if userData.get(id).played { emit(.log("Marked \(it.name) as watched")) }
            }
            sessions.playing(c.auth.deviceId, itemId: nil, name: nil, position: 0, paused: false)
        }
    }

    func markPlayed(_ it: Item, _ played: Bool, _ snap: LibrarySnapshot) {
        let targets = it.isFolder ? snap.descendants(of: it.id).filter { $0.kind.isPlayable } : [it]
        for t in targets { userData.setPlayed(t.id, played) }
    }

    // MARK: - Streams, images, subtitles

    private func registerMedia(_ r: inout Router) {
        let playbackInfo: Router.Handler = { c in
            guard let it = c.snap.item(c.p("id")), it.kind.isPlayable else { return Resp.notFound }
            if c.server.requestWantsTVVersion, c.server.needsTVVersion(it), c.server.readyTVVersion(it) == nil {
                c.server.prepareTVVersions([it])
            }
            return Resp.json(["MediaSources": [c.server.requestMediaSource(it)], "PlaySessionId": IDs.random()] as JSONObject)
        }
        r.add("GET,POST", "/Items/{id}/PlaybackInfo", playbackInfo)

        let stream: Router.Handler = { c in
            guard let it = c.snap.item(c.p("id")), it.kind.isPlayable, let url = c.server.playbackFile(it) else { return Resp.notFound }
            if let ext = c.params["ext"]?.lowercased(), ["m3u8", "ts"].contains(ext) {
                return Resp.bad("Transcoding is not supported by this server.")
            }
            return Resp.file(url, req: c.req)
        }
        for kind in ["Videos", "Audio"] {
            r.add("GET", "/\(kind)/{id}/stream", orSignedInAddress: true, stream)
            r.add("GET", "/\(kind)/{id}/stream.{ext}", orSignedInAddress: true, stream)
            r.add("GET", "/\(kind)/{id}/{mediaSourceId}/stream", orSignedInAddress: true, stream)
            r.add("GET", "/\(kind)/{id}/{mediaSourceId}/stream.{ext}", orSignedInAddress: true, stream)
            r.add("GET", "/\(kind)/{id}/master.m3u8") { _ in Resp.bad("Transcoding is not supported by this server.") }
            r.add("GET", "/\(kind)/{id}/main.m3u8") { _ in Resp.bad("Transcoding is not supported by this server.") }
        }
        r.add("GET", "/Audio/{id}/universal", orSignedInAddress: true, stream)
        r.add("GET", "/Audio/{id}/universal.{ext}", orSignedInAddress: true, stream)
        r.add("GET", "/Items/{id}/Download", orSignedInAddress: true, stream)
        r.add("GET", "/Items/{id}/File", orSignedInAddress: true, stream)

        let image: Router.Handler = { c in c.server.serveImage(c) }
        for base in ["/Items/{id}/Images/{type}", "/Items/{id}/Images/{type}/{index}",
                     "/Items/{id}/Images/{type}/{index}/{tag}/{format}/{maxWidth}/{maxHeight}/{percentPlayed}/{unplayedCount}"] {
            r.add("GET", base, auth: false, image)
        }
        r.add("GET", "/Items/{id}/Images") { c in
            guard let it = c.snap.item(c.p("id")) else { return Resp.notFound }
            return Resp.json(it.images.map { type, ref -> JSONObject in
                ["ImageType": type, "ImageTag": ref.tag, "Path": ref.url.path, "ImageIndex": 0,
                 "Size": (try? ref.url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0]
            })
        }
        r.add("GET", "/Artists/{name}/Images/{type}", auth: false) { c in
            guard let a = c.snap.items[IDs.stable("artist:" + c.p("name").lowercased())], let img = a.images[c.p("type").capitalized] else { return Resp.notFound }
            return Resp.file(img.url, req: c.req)
        }

        let subtitle: Router.Handler = { c in c.server.serveSubtitle(c) }
        r.add("GET", "/Videos/{id}/{mediaSourceId}/Subtitles/{index}/Stream.{format}", auth: false, subtitle)
        r.add("GET", "/Videos/{id}/{mediaSourceId}/Subtitles/{index}/{startTicks}/Stream.{format}", auth: false, subtitle)
        r.add("GET", "/Videos/{id}/{mediaSourceId}/Subtitles/{index}/subtitles.m3u8") { _ in Resp.notFound }
    }

    func serveImage(_ c: Ctx) -> HTTPResponse {
        let type = c.p("type").lowercased()
        let key = ["primary": "Primary", "backdrop": "Backdrop", "thumb": "Thumb", "logo": "Logo", "banner": "Banner", "art": "Art"][type] ?? c.p("type")
        guard let it = c.snap.item(c.p("id")) else { return Resp.notFound }
        var ref = it.images[key]
        // Thumb falls back to the backdrop, as Jellyfin web does.
        if ref == nil, key == "Thumb" { ref = it.images["Backdrop"] }
        guard let img = ref else { return Resp.notFound }
        let maxW = c.qInt("maxWidth") ?? c.qInt("fillWidth") ?? c.qInt("width")
        let maxH = c.qInt("maxHeight") ?? c.qInt("fillHeight") ?? c.qInt("height")
        if maxW != nil || maxH != nil {
            // Round sizes up so the cache stays small.
            func bucket(_ v: Int?) -> Int? { v.map { min(4096, max(64, (($0 + 99) / 100) * 100)) } }
            let w = bucket(maxW), h = bucket(maxH)
            let cached = cacheDir.appendingPathComponent("resized/\(img.tag)_\(w ?? 0)x\(h ?? 0).jpg")
            if FileManager.default.fileExists(atPath: cached.path) { return imageResponse(cached, c) }
            if let data = platform.resizeImage(img.url, maxWidth: w, maxHeight: h, quality: c.qInt("quality")) {
                try? FileManager.default.createDirectory(at: cached.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? data.write(to: cached, options: .atomic)
                return imageResponse(cached, c)
            }
        }
        return imageResponse(img.url, c)
    }

    private func imageResponse(_ url: URL, _ c: Ctx) -> HTTPResponse {
        var r = Resp.file(url, req: c.req)
        r.headers[.cacheControl] = "public, max-age=31536000"
        return r
    }

    func serveSubtitle(_ c: Ctx) -> HTTPResponse {
        guard let it = c.snap.item(c.p("id")), let index = Int(c.p("index")) else { return Resp.notFound }
        let ext = index - it.streams.count
        guard ext >= 0, ext < it.externalSubs.count else {
            return Resp.text("Embedded subtitles can't be extracted by this server.", status: .notFound)
        }
        let sub = it.externalSubs[ext]
        let format = c.p("format").lowercased()
        guard let data = try? Data(contentsOf: sub.url) else { return Resp.notFound }
        var text = String(decoding: data, as: UTF8.self)
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        let source = sub.codec == "subrip" ? "srt" : sub.codec
        if format == "vtt", source == "srt" {
            return Resp.text(Subtitles.srtToVtt(text), type: "text/vtt; charset=utf-8")
        }
        if format == "srt", source == "vtt" {
            return Resp.text(Subtitles.vttToSrt(text), type: "application/x-subrip; charset=utf-8")
        }
        return Resp.text(text, type: MimeTypes.forExtension(source) + "; charset=utf-8")
    }

    // MARK: - WebSocket and leftovers

    private func registerMisc(_ r: inout Router) {
        let socket = WebSocketHTTPHandler(handler: MessageFrameWSHandler(handler: JellyfinSocket()))
        r.add("GET", "/socket", auth: true) { c in try await socket.handleRequest(c.req) }
        r.add("GET", "/Items/{id}/RemoteImages") { _ in Resp.json(["Images": [JSONObject](), "TotalRecordCount": 0, "Providers": [String]()] as JSONObject) }
        r.add("GET", "/LiveTv/Channels") { _ in Resp.emptyResult }
        r.add("GET", "/LiveTv/Programs/Recommended") { _ in Resp.emptyResult }
        r.add("GET", "/LiveTv/Info") { _ in Resp.json(["Services": [JSONObject](), "IsEnabled": false, "EnabledUsers": [String]()] as JSONObject) }
        r.add("GET", "/Collections") { _ in Resp.emptyResult }
        r.add("GET", "/Playlists") { _ in Resp.emptyResult }
        r.add("GET", "/Channels") { _ in Resp.emptyResult }
        r.add("GET", "/SyncPlay/List") { _ in Resp.json([JSONObject]()) }
    }
}

extension Ctx {
    func qList(_ name: String, separator: Character) -> [String] {
        (q(name) ?? "").split(separator: separator).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}

/// Keeps Jellyfin clients' WebSocket happy: answers KeepAlive and asks for one every 30 s.
struct JellyfinSocket: WSMessageHandler {
    /// Every message needs a MessageId: the Kotlin SDK (Android TV, Wholphin) crashes without one.
    static func message(_ type: String, data: Any? = nil) -> WSMessage {
        var m: JSONObject = ["MessageType": type, "MessageId": IDs.random()]
        if let data { m["Data"] = data }
        return .text(String(decoding: JSON.data(m), as: UTF8.self))
    }

    func makeMessages(for client: AsyncStream<WSMessage>) async throws -> AsyncStream<WSMessage> {
        AsyncStream { cont in
            cont.yield(Self.message("ForceKeepAlive", data: 30))
            let task = Task {
                for await msg in client {
                    if case let .text(t) = msg, t.contains("KeepAlive") {
                        cont.yield(Self.message("KeepAlive"))
                    }
                }
                cont.finish()
            }
            cont.onTermination = { _ in task.cancel() }
        }
    }
}

enum Subtitles {
    static func srtToVtt(_ srt: String) -> String {
        var out = "WEBVTT\n\n"
        let lines = srt.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        for line in lines {
            if line.contains("-->") {
                out += line.replacingOccurrences(of: ",", with: ".") + "\n"
            } else {
                out += line + "\n"
            }
        }
        return out
    }

    static func vttToSrt(_ vtt: String) -> String {
        var out = ""
        var n = 1
        var block: [String] = []
        func flush() {
            guard let ti = block.firstIndex(where: { $0.contains("-->") }) else { block = []; return }
            let time = block[ti].components(separatedBy: " ").filter { !$0.isEmpty }.prefix(3)
                .map { t -> String in
                    var s = t.replacingOccurrences(of: ".", with: ",")
                    if s.filter({ $0 == ":" }).count == 1 { s = "00:" + s }
                    return s
                }.joined(separator: " ")
            out += "\(n)\n\(time)\n" + block[(ti + 1)...].joined(separator: "\n") + "\n\n"
            n += 1
            block = []
        }
        for line in vtt.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            if line.trimmingCharacters(in: .whitespaces).isEmpty { flush() } else if !line.hasPrefix("WEBVTT") { block.append(line) }
        }
        flush()
        return out
    }
}
