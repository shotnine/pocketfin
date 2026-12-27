# JelliFin

Formerly Pocketfin; the repository, bundle ID and file names keep the old name.

A small **Jellyfin-compatible media server that runs on an iPhone**. Copy videos and music into the app
with the Files app, and watch them from any Jellyfin client on the same Wi-Fi (Swiftfin, Findroid,
Infuse, Jellyfin for Android TV, …).

It's not a port of the Jellyfin server: it's a native Swift app that implements the parts of the Jellyfin
HTTP API that clients use for browsing, playback, resume points and watched state.

## What works
- Libraries from top-level folders in the app's Documents: `Movies`, `Shows`, `Music`, anything else (folder view)
- Movie/show name parsing (`Name (Year)`, `S01E02`, `1x02`, `Season N` folders), `.nfo` metadata, local posters/fanart
- MP4/MOV and MKV/WebM probing (duration, video/audio/subtitle tracks), audio tags + embedded art (AVFoundation)
- Generated video thumbnails for MP4/MOV
- Direct play / download with HTTP range requests (seeking)
- External subtitles (`movie.en.srt`, `.vtt`, `.ass`), SRT→VTT conversion
- Resume points, watched/unwatched, favourites, Continue Watching, Next Up, Latest, search
- Built-in [Litefin plugin](https://github.com/MoazSalem/litefin-plugin) features for the Litefin TV app: settings backups, merged Continue Watching / Next Up, hero banner, faster home rows, library pictures (no Seerr or anime markers)
- Login with username/password, persistent tokens, UDP auto-discovery (port 7359), WebSocket keep-alive
- Background mode (silent audio) so iOS doesn't suspend the server

## What doesn't
- No transcoding — the client must play the file's format natively (Infuse/Swiftfin/VLC-based players handle almost anything)
- Embedded subtitles aren't extracted (players that direct-play MKV show them themselves)
- No metadata downloads from the internet, no trickplay, no Live TV, no web UI, single user

## Build
```
./build.sh            # bumps version, writes xtool/Pocketfin-<ver>.ipa
./build.sh --same     # rebuild without bumping
```
Test the server on Linux/macOS without an iPhone:
```
cd Dev && swift build && PF_PASSWORD=secret .build/debug/pocketfin-dev /path/to/media 8097
```

## Install
- **AltStore / SideStore:** add the source
  `https://raw.githubusercontent.com/shotnine/altstore/main/source.json` (the shotnine source, with all of shotnine's apps), or for JelliFin on its own
  `https://raw.githubusercontent.com/shotnine/pocketfin/main/altstore/source.json`
- Or download the IPA from [Releases](https://github.com/shotnine/pocketfin/releases) and sideload it.

## Releasing
`./build.sh`, commit, then `./release.sh notes.md` (GitHub release with the IPA + AltStore source update).

## License
GPL-3.0. JelliFin is unofficial and not affiliated with the Jellyfin project. It uses
[FlyingFox](https://github.com/swhitty/FlyingFox) (MIT).
