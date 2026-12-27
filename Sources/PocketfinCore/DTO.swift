import Foundation

/// Builds Jellyfin-shaped JSON (BaseItemDto, MediaSourceInfo, UserDto, ...).
/// Field sets follow what the official SDKs (incl. the strict Kotlin one) expect to be present.
extension PocketServer {


    func userItemData(_ it: Item, _ snap: LibrarySnapshot) -> JSONObject {
        var d: JSONObject = [
            "Key": it.id, "ItemId": it.id,
            "PlaybackPositionTicks": 0, "PlayCount": 0, "IsFavorite": false, "Played": false,
        ]
        let u = userData.get(it.id)
        d["IsFavorite"] = u.isFavorite
        if it.isFolder {
            let playable = (it.kind == .series || it.kind == .season || it.kind == .musicAlbum || it.kind == .folder)
                ? snap.descendants(of: it.id).filter { $0.kind.isPlayable } : []
            if !playable.isEmpty {
                let unplayed = playable.filter { !userData.get($0.id).played }.count
                d["UnplayedItemCount"] = unplayed
                d["Played"] = unplayed == 0
                d["PlayedPercentage"] = Double(playable.count - unplayed) / Double(playable.count) * 100
            }
        } else {
            d["PlaybackPositionTicks"] = u.positionTicks
            d["PlayCount"] = u.playCount
            d["Played"] = u.played
            if let rt = it.runTimeTicks, rt > 0, u.positionTicks > 0 {
                d["PlayedPercentage"] = Double(u.positionTicks) / Double(rt) * 100
            }
        }
        if let lp = u.lastPlayed { d["LastPlayedDate"] = DateFormat.string(lp) }
        return d
    }

    func aspectRatio(_ kind: ItemKind) -> Double {
        switch kind {
        case .movie, .series, .season, .collectionFolder, .folder: return 2.0 / 3.0
        case .episode, .video: return 16.0 / 9.0
        default: return 1
        }
    }

    func dto(_ it: Item, _ snap: LibrarySnapshot, fields: Set<String>? = nil) -> JSONObject {
        let full = fields == nil
        func want(_ f: String) -> Bool { full || fields!.contains(f.lowercased()) }

        var d: JSONObject = [
            "Name": it.name,
            "ServerId": config.serverId,
            "Id": it.id,
            "Etag": IDs.stable(it.id + "\(it.dateCreated.timeIntervalSince1970)"),
            "Type": it.kind.rawValue,
            "IsFolder": it.isFolder,
            "SortName": it.sortName,
            "ForcedSortName": it.sortName,
            "LocationType": "FileSystem",
            "MediaType": it.kind.mediaType,
            "DateCreated": DateFormat.string(it.dateCreated),
            "CanDelete": false,
            "CanDownload": it.kind.isPlayable,
            "EnableMediaSourceDisplay": true,
            "ChannelId": NSNull(),
            "Genres": it.genres,
            "GenreItems": it.genres.map { ["Name": $0, "Id": IDs.stable("genre:" + $0.lowercased())] },
            "Studios": it.studios.map { ["Name": $0, "Id": IDs.stable("studio:" + $0.lowercased())] },
            "Tags": [String](),
            "People": [JSONObject](),
            "RemoteTrailers": [JSONObject](),
            "ProviderIds": JSONObject(),
            "ExternalUrls": [JSONObject](),
            "Taglines": it.tagline.map { [$0] } ?? [],
            "LockedFields": [String](),
            "LockData": false,
            "BackdropImageTags": [String](),
            "ImageBlurHashes": JSONObject(),
        ]
        if it.kind != .collectionFolder, let p = it.parentId { d["ParentId"] = p }
        if let ct = it.collectionType { d["CollectionType"] = ct.rawValue }
        if want("Path"), let u = it.url { d["Path"] = u.path }
        if let o = it.overview { d["Overview"] = o }
        if let y = it.year { d["ProductionYear"] = y }
        if let p = it.premiereDate { d["PremiereDate"] = DateFormat.string(p) }
        if let r = it.communityRating { d["CommunityRating"] = r }
        if let r = it.officialRating { d["OfficialRating"] = r }
        if let o = it.originalTitle { d["OriginalTitle"] = o }
        if let i = it.indexNumber { d["IndexNumber"] = i }
        if let i = it.indexNumberEnd { d["IndexNumberEnd"] = i }
        if let i = it.parentIndexNumber { d["ParentIndexNumber"] = i }
        if let rt = it.runTimeTicks { d["RunTimeTicks"] = rt; d["CumulativeRunTimeTicks"] = rt }

        // Images
        var tags: JSONObject = [:]
        for (type, ref) in it.images where type != "Backdrop" { tags[type] = ref.tag }
        d["ImageTags"] = tags
        if let b = it.images["Backdrop"] { d["BackdropImageTags"] = [b.tag] }
        if it.images["Primary"] != nil {
            var ratio = aspectRatio(it.kind)
            if it.kind == .video, let (w, h) = it.streams.first(where: { $0.kind == .video })?.displaySize, w > 0, h > 0 {
                ratio = Double(w) / Double(h)
            }
            d["PrimaryImageAspectRatio"] = ratio
        }

        if it.isFolder {
            d["ChildCount"] = it.childIds.count
            if it.kind == .series || it.kind == .season || it.kind == .musicAlbum {
                d["RecursiveItemCount"] = snap.descendants(of: it.id).filter { $0.kind.isPlayable }.count
            }
            d["DisplayPreferencesId"] = it.id
        }

        switch it.kind {
        case .series:
            d["Status"] = "Ended"
            d["AirDays"] = [String]()
            d["DisplayOrder"] = ""
        case .season, .episode:
            if let sid = it.seriesId, let s = snap.items[sid] {
                d["SeriesId"] = sid
                d["SeriesName"] = s.name
                if let t = s.images["Primary"] { d["SeriesPrimaryImageTag"] = t.tag }
                if let b = s.images["Backdrop"] { d["ParentBackdropItemId"] = sid; d["ParentBackdropImageTags"] = [b.tag] }
                if let l = s.images["Logo"] { d["ParentLogoItemId"] = sid; d["ParentLogoImageTag"] = l.tag }
                if let t = s.images["Thumb"] { d["ParentThumbItemId"] = sid; d["ParentThumbImageTag"] = t.tag }
            }
            if it.kind == .episode, let sid = it.seasonId {
                d["SeasonId"] = sid
                d["SeasonName"] = it.seasonName
                if it.images["Primary"] == nil, let s = snap.items[sid], let t = s.images["Primary"] {
                    d["ParentPrimaryImageItemId"] = sid; d["ParentPrimaryImageTag"] = t.tag
                }
            }
        case .musicAlbum, .audio:
            let albumArtist = it.albumArtist ?? it.artists.first ?? ""
            let aaId = IDs.stable("artist:" + albumArtist.lowercased())
            d["AlbumArtist"] = albumArtist
            d["AlbumArtists"] = [["Name": albumArtist, "Id": aaId]]
            d["Artists"] = it.artists
            d["ArtistItems"] = it.artists.map { ["Name": $0, "Id": IDs.stable("artist:" + $0.lowercased())] }
            if it.kind == .audio, let aid = it.albumId, let a = snap.items[aid] {
                d["Album"] = a.name
                d["AlbumId"] = aid
                if let t = a.images["Primary"] { d["AlbumPrimaryImageTag"] = t.tag }
            }
        case .video, .movie:
            break
        default:
            break
        }

        if it.kind.isPlayable {
            d["Container"] = it.container
            if it.kind != .audio {
                d["VideoType"] = "VideoFile"
                d["HasSubtitles"] = !it.externalSubs.isEmpty || it.streams.contains { $0.kind == .subtitle }
                if let v = it.streams.first(where: { $0.kind == .video }), let (w, h) = v.displaySize {
                    d["Width"] = w; d["Height"] = h
                    d["IsHD"] = h >= 720
                }
            }
            d["LocalTrailerCount"] = 0
            d["IsPlaceHolder"] = false
            d["PlayAccess"] = "Full"
            if want("MediaSources") { d["MediaSources"] = [requestMediaSource(it)] }
            if want("MediaStreams") { d["MediaStreams"] = mediaStreams(it) }
        }
        d["UserData"] = userItemData(it, snap)
        return d
    }

    // MARK: Media sources

    func mediaStreams(_ it: Item) -> [JSONObject] {
        var out: [JSONObject] = []
        var index = 0
        let hasDefaultAudio = it.streams.contains { $0.kind == .audio && $0.isDefault }
        var firstAudio = true
        for s in it.streams {
            var m = baseStream(index: index, kind: s.kind)
            m["Codec"] = s.codec
            if let l = s.language { m["Language"] = l }
            if let t = s.title { m["Title"] = t }
            var isDefault = s.isDefault
            if s.kind == .audio { if !hasDefaultAudio && firstAudio { isDefault = true }; firstAudio = false }
            m["IsDefault"] = isDefault
            m["IsForced"] = s.isForced
            switch s.kind {
            case .video:
                // Reported as displayed (rotation already applied), without a Rotation field,
                // so clients that ignore rotation don't stretch portrait phone videos.
                if let (w, h) = s.displaySize, w > 0, h > 0 {
                    m["Width"] = w; m["Height"] = h
                    m["AspectRatio"] = aspect(w, h)
                }
                m["VideoRange"] = "SDR"; m["VideoRangeType"] = "SDR"
                m["IsAVC"] = s.codec == "h264"
                m["DisplayTitle"] = [s.displaySize.map { resolutionLabel(min($0.width, $0.height)) }, s.codec.uppercased(), "SDR"].compactMap { $0 }.joined(separator: " ")
                m["PixelFormat"] = "yuv420p"
                m["Level"] = 0
                m["RefFrames"] = 1
            case .audio:
                m["Channels"] = s.channels
                m["SampleRate"] = s.sampleRate
                m["ChannelLayout"] = s.channels.map(channelLayout)
                m["DisplayTitle"] = [Languages.displayName(s.language), s.codec.uppercased(), s.channels.map(channelLayout).map { $0.capitalized },
                                     isDefault ? "Default" : nil].compactMap { $0 }.joined(separator: " - ")
            case .subtitle:
                let text = ["subrip", "ass", "ssa", "webvtt", "mov_text", "srt"].contains(s.codec)
                m["IsTextSubtitleStream"] = text
                m["SupportsExternalStream"] = false
                m["DeliveryMethod"] = "Embed"
                m["DisplayTitle"] = [Languages.displayName(s.language) ?? "Undefined", s.codec.uppercased(),
                                     s.isForced ? "Forced" : nil, isDefault ? "Default" : nil].compactMap { $0 }.joined(separator: " - ")
            }
            out.append(m)
            index += 1
        }
        for sub in it.externalSubs {
            var m = baseStream(index: index, kind: .subtitle)
            let ext = sub.codec == "subrip" ? "srt" : sub.codec
            m["Codec"] = sub.codec
            if let l = sub.language { m["Language"] = l }
            m["IsDefault"] = false
            m["IsForced"] = sub.forced
            m["IsHearingImpaired"] = sub.sdh
            m["IsExternal"] = true
            m["IsTextSubtitleStream"] = true
            m["SupportsExternalStream"] = true
            m["Path"] = sub.url.path
            m["DeliveryMethod"] = "External"
            m["DeliveryUrl"] = "/Videos/\(it.id)/\(it.id)/Subtitles/\(index)/0/Stream.\(ext)"
            m["IsExternalUrl"] = false
            m["DisplayTitle"] = [Languages.displayName(sub.language) ?? "Undefined", ext.uppercased(), sub.forced ? "Forced" : nil, "External"]
                .compactMap { $0 }.joined(separator: " - ")
            out.append(m)
            index += 1
        }
        return out
    }

    private func baseStream(index: Int, kind: StreamInfo.Kind) -> JSONObject {
        [
            "Index": index, "Type": kind.rawValue,
            "IsInterlaced": false, "IsDefault": false, "IsForced": false, "IsHearingImpaired": false,
            "IsExternal": false, "IsTextSubtitleStream": false, "SupportsExternalStream": false,
            "VideoRange": "Unknown", "VideoRangeType": "Unknown", "AudioSpatialFormat": "None",
            "IsAnamorphic": false, "IsOriginal": true, "TimeBase": "1/1000",
            "LocalizedDefault": "Default", "LocalizedExternal": "External", "LocalizedForced": "Forced",
            "LocalizedUndefined": "Undefined", "LocalizedHearingImpaired": "Hearing Impaired",
        ]
    }

    private func aspect(_ w: Int, _ h: Int) -> String {
        func gcd(_ a: Int, _ b: Int) -> Int { b == 0 ? a : gcd(b, a % b) }
        let r = Double(w) / Double(h)
        if abs(r - 16.0 / 9.0) < 0.02 { return "16:9" }
        if abs(r - 4.0 / 3.0) < 0.02 { return "4:3" }
        if abs(r - 9.0 / 16.0) < 0.02 { return "9:16" }
        if abs(r - 3.0 / 4.0) < 0.02 { return "3:4" }
        let g = gcd(w, h)
        return "\(w / g):\(h / g)"
    }

    private func resolutionLabel(_ h: Int) -> String {
        switch h {
        case 2000...: return "4K"
        case 1000...: return "1080p"
        case 700...: return "720p"
        case 560...: return "576p"
        default: return "\(h)p"
        }
    }

    private func channelLayout(_ c: Int) -> String {
        switch c {
        case 1: return "mono"
        case 2: return "stereo"
        case 6: return "5.1"
        case 8: return "7.1"
        default: return "\(c) ch"
        }
    }

    /// The media source this request's device will be served.
    func requestMediaSource(_ it: Item) -> JSONObject {
        if requestWantsTVVersion, needsTVVersion(it), let tv = readyTVVersion(it) { return tvMediaSource(it, file: tv) }
        return mediaSource(it)
    }

    func mediaSource(_ it: Item) -> JSONObject {
        let streams = mediaStreams(it)
        var src: JSONObject = [
            "Protocol": "File",
            "Id": it.id,
            "Type": "Default",
            "Container": it.container ?? "",
            "Name": it.url?.deletingPathExtension().lastPathComponent ?? it.name,
            "IsRemote": false,
            "ETag": IDs.stable(it.id + "\(it.size ?? 0)"),
            "ReadAtNativeFramerate": false,
            "IgnoreDts": false, "IgnoreIndex": false, "GenPtsInput": false,
            "SupportsTranscoding": false,
            "SupportsDirectStream": true,
            "SupportsDirectPlay": true,
            "IsInfiniteStream": false,
            "UseMostCompatibleTranscodingProfile": false,
            "RequiresOpening": false, "RequiresClosing": false, "RequiresLooping": false,
            "SupportsProbing": true,
            "MediaStreams": streams,
            "MediaAttachments": [JSONObject](),
            "Formats": [String](),
            "RequiredHttpHeaders": JSONObject(),
            "TranscodingSubProtocol": "http",
            "HasSegments": false,
        ]
        if let p = it.url?.path { src["Path"] = p }
        if let s = it.size { src["Size"] = s }
        if let rt = it.runTimeTicks { src["RunTimeTicks"] = rt }
        if it.kind != .audio { src["VideoType"] = "VideoFile" }
        if let s = it.size, let dur = it.duration, dur > 0 { src["Bitrate"] = Int(Double(s) * 8 / dur) }
        if let a = streams.first(where: { $0["Type"] as? String == "Audio" && $0["IsDefault"] as? Bool == true }) {
            src["DefaultAudioStreamIndex"] = a["Index"]
        }
        if let s = streams.first(where: { $0["Type"] as? String == "Subtitle" && $0["IsDefault"] as? Bool == true && $0["IsForced"] as? Bool == true }) {
            src["DefaultSubtitleStreamIndex"] = s["Index"]
        }
        return src
    }

    // MARK: Users & system

    func userDto() -> JSONObject {
        let c = config
        return [
            "Name": c.userName,
            "ServerId": c.serverId,
            "Id": c.userId,
            "HasPassword": !c.password.isEmpty,
            "HasConfiguredPassword": !c.password.isEmpty,
            "HasConfiguredEasyPassword": false,
            "EnableAutoLogin": false,
            "LastLoginDate": DateFormat.string(Date()),
            "LastActivityDate": DateFormat.string(Date()),
            "Configuration": [
                "PlayDefaultAudioTrack": true,
                "SubtitleLanguagePreference": "",
                "DisplayMissingEpisodes": false,
                "GroupedFolders": [String](),
                "SubtitleMode": "Default",
                "DisplayCollectionsView": false,
                "EnableLocalPassword": false,
                "OrderedViews": [String](),
                "LatestItemsExcludes": [String](),
                "MyMediaExcludes": [String](),
                "HidePlayedInLatest": true,
                "RememberAudioSelections": true,
                "RememberSubtitleSelections": true,
                "EnableNextEpisodeAutoPlay": true,
                "CastReceiverId": "F007D354",
            ] as JSONObject,
            "Policy": [
                "IsAdministrator": true, "IsHidden": false, "EnableCollectionManagement": false,
                "EnableSubtitleManagement": false, "EnableLyricManagement": false, "IsDisabled": false,
                "BlockedTags": [String](), "AllowedTags": [String](), "EnableUserPreferenceAccess": true,
                "AccessSchedules": [JSONObject](), "BlockUnratedItems": [String](),
                "EnableRemoteControlOfOtherUsers": false, "EnableSharedDeviceControl": false,
                "EnableRemoteAccess": true, "EnableLiveTvManagement": false, "EnableLiveTvAccess": false,
                "EnableMediaPlayback": true, "EnableAudioPlaybackTranscoding": false,
                "EnableVideoPlaybackTranscoding": false, "EnablePlaybackRemuxing": false,
                "ForceRemoteSourceTranscoding": false, "EnableContentDeletion": false,
                "EnableContentDeletionFromFolders": [String](), "EnableContentDownloading": true,
                "EnableSyncTranscoding": false, "EnableMediaConversion": false,
                "EnabledDevices": [String](), "EnableAllDevices": true,
                "EnabledChannels": [String](), "EnableAllChannels": true,
                "EnabledFolders": [String](), "EnableAllFolders": true,
                "InvalidLoginAttemptCount": 0, "LoginAttemptsBeforeLockout": -1, "MaxActiveSessions": 0,
                "EnablePublicSharing": false, "BlockedMediaFolders": [String](), "BlockedChannels": [String](),
                "RemoteClientBitrateLimit": 0,
                "AuthenticationProviderId": "Jellyfin.Server.Implementations.Users.DefaultAuthenticationProvider",
                "PasswordResetProviderId": "Jellyfin.Server.Implementations.Users.DefaultPasswordResetProvider",
                "SyncPlayAccess": "None",
            ] as JSONObject,
        ]
    }

    func publicSystemInfo(host: String?) -> JSONObject {
        [
            "LocalAddress": localAddress(preferringHost: host),
            "ServerName": config.serverName,
            "Version": config.reportedVersion,
            "ProductName": "Jellyfin Server",
            "OperatingSystem": "iOS",
            "Id": config.serverId,
            "StartupWizardCompleted": true,
        ]
    }

    func systemInfo(host: String?) -> JSONObject {
        var d = publicSystemInfo(host: host)
        let extra: JSONObject = [
            "OperatingSystemDisplayName": "iOS",
            "PackageName": "pocketfin",
            "HasPendingRestart": false, "IsShuttingDown": false, "SupportsLibraryMonitor": false,
            "WebSocketPortNumber": Int(config.port), "CompletedInstallations": [JSONObject](),
            "CanSelfRestart": false, "CanLaunchWebBrowser": false,
            "ProgramDataPath": dataDir.path, "WebPath": "", "ItemsByNamePath": dataDir.path,
            "CachePath": cacheDir.path, "LogPath": dataDir.path, "InternalMetadataPath": dataDir.path,
            "TranscodingTempPath": cacheDir.path, "CastReceiverApplications": [JSONObject](),
            "HasUpdateAvailable": false, "EncoderLocation": "NotFound", "SystemArchitecture": "Arm64",
        ]
        d.merge(extra) { a, _ in a }
        return d
    }

    /// Everything the Kotlin SDK marks as required; most of it means nothing here.
    func serverConfiguration() -> JSONObject {
        [
            "ServerName": config.serverName, "UICulture": "en-US", "IsStartupWizardCompleted": true,
            "PreferredMetadataLanguage": "en", "MetadataCountryCode": "US", "MetadataPath": "",
            "MinResumePct": 5, "MaxResumePct": 90, "MinResumeDurationSeconds": 300,
            "MinAudiobookResume": 5, "MaxAudiobookResume": 5, "InactiveSessionThreshold": 0,
            "LogFileRetentionDays": 3, "LibraryMonitorDelay": 60, "LibraryUpdateDuration": 30, "CacheSize": 0,
            "EnableMetrics": false, "EnableNormalizedItemByNameIds": true, "IsPortAuthorized": true,
            "QuickConnectAvailable": false, "EnableCaseSensitiveItemIds": true, "DisableLiveTvChannelUserDataName": true,
            "SkipDeserializationForBasicTypes": true, "SaveMetadataHidden": false, "RemoteClientBitrateLimit": 0,
            "EnableFolderView": false, "EnableGroupingIntoCollections": false,
            "EnableGroupingMoviesIntoCollections": false, "EnableGroupingShowsIntoCollections": false,
            "DisplaySpecialsWithinSeasons": true, "EnableExternalContentInSuggestions": false,
            "EnableSlowResponseWarning": false, "SlowResponseThresholdMs": 500, "ImageExtractionTimeoutMs": 0,
            "LibraryScanFanoutConcurrency": 0, "LibraryMetadataRefreshConcurrency": 0, "ParallelImageEncodingLimit": 0,
            "RemoveOldPlugins": false, "AllowClientLogUpload": false, "EnableLegacyAuthorization": true,
            "DummyChapterDuration": 0, "ChapterImageResolution": "MatchSource", "ImageSavingConvention": "Compatible",
            "SortReplaceCharacters": [String](), "SortRemoveCharacters": [String](), "SortRemoveWords": [String](),
            "MetadataOptions": [JSONObject](), "ContentTypes": [JSONObject](), "CodecsUsed": [String](),
            "PluginRepositories": [JSONObject](), "PathSubstitutions": [JSONObject](), "CorsHosts": ["*"],
            "CastReceiverApplications": [JSONObject](),
            "TrickplayOptions": [
                "EnableHwAcceleration": false, "EnableHwEncoding": false, "EnableKeyFrameOnlyExtraction": false,
                "ScanBehavior": "NonBlocking", "ProcessPriority": "BelowNormal", "Interval": 10000,
                "WidthResolutions": [320], "TileWidth": 10, "TileHeight": 10, "Qscale": 4, "JpegQuality": 90, "ProcessThreads": 1,
            ] as JSONObject,
        ]
    }

    func sessionDto(_ s: SessionInfoSnapshot?, auth: AuthInfo?, snap: LibrarySnapshot) -> JSONObject {
        var d: JSONObject = [
            "PlayState": ["CanSeek": false, "IsPaused": s?.isPaused ?? false, "IsMuted": false,
                          "RepeatMode": "RepeatNone", "PlaybackOrder": "Default",
                          "PositionTicks": s?.positionTicks ?? 0] as JSONObject,
            "AdditionalUsers": [JSONObject](),
            "Capabilities": ["PlayableMediaTypes": [String](), "SupportedCommands": [String](),
                             "SupportsMediaControl": false, "SupportsPersistentIdentifier": true] as JSONObject,
            "RemoteEndPoint": s?.remoteAddress ?? "",
            "PlayableMediaTypes": [String](),
            "Id": IDs.stable("session:" + (s?.id ?? auth?.deviceId ?? "")),
            "UserId": config.userId,
            "UserName": config.userName,
            "Client": s?.client ?? auth?.client ?? "",
            "LastActivityDate": DateFormat.string(s?.lastActivity ?? Date()),
            "LastPlaybackCheckIn": DateFormat.string(s?.lastActivity ?? Date()),
            "DeviceName": s?.deviceName ?? auth?.device ?? "",
            "DeviceId": s?.id ?? auth?.deviceId ?? "",
            "ApplicationVersion": s?.appVersion ?? auth?.version ?? "",
            "IsActive": true,
            "SupportsMediaControl": false,
            "SupportsRemoteControl": false,
            "NowPlayingQueue": [JSONObject](),
            "HasCustomDeviceName": false,
            "ServerId": config.serverId,
            "SupportedCommands": [String](),
        ]
        if let id = s?.nowPlayingItemId, let it = snap.item(id) { d["NowPlayingItem"] = dto(it, snap, fields: []) }
        return d
    }
}
