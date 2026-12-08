import Foundation
import PocketfinCore

// Usage: pocketfin-dev <media folder> [port] [data folder]
let args = CommandLine.arguments
guard args.count >= 2 else {
    print("usage: pocketfin-dev <media folder> [port] [data folder]")
    exit(1)
}
let media = URL(fileURLWithPath: args[1])
let data = URL(fileURLWithPath: args.count > 3 ? args[3] : FileManager.default.temporaryDirectory.appendingPathComponent("pocketfin-dev").path)
/// Test platform: makes TV versions with the ffmpeg command-line tool.
struct FFmpegPlatform: MediaPlatform {
    func audioInfo(_ url: URL) -> ProbeResult? { nil }
    func videoInfo(_ url: URL) -> ProbeResult? { nil }
    func makeThumbnail(video: URL, to: URL) -> Bool { false }
    func extractArtwork(audio: URL, to: URL) -> Bool { false }
    func resizeImage(_ url: URL, maxWidth: Int?, maxHeight: Int?, quality: Int?) -> Data? { nil }
    func makeTVVersion(video: URL, to: URL) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ffmpeg")
        p.arguments = ["-loglevel", "error", "-y", "-i", video.path, "-vf",
                       "scale=1920:1080:force_original_aspect_ratio=decrease,pad=1920:1080:(ow-iw)/2:(oh-ih)/2,setsar=1",
                       "-c:v", "libx264", "-preset", "ultrafast", "-c:a", "aac", "-movflags", "+faststart", "-f", "mp4", to.path]
        try? p.run()
        p.waitUntilExit()
        return p.terminationStatus == 0
    }
}

let platform: MediaPlatform = ProcessInfo.processInfo.environment["TV_FFMPEG"] == "1" ? FFmpegPlatform() : NoMediaPlatform()
let server = PocketServer(mediaDir: media, dataDir: data.appendingPathComponent("data"), cacheDir: data.appendingPathComponent("cache"), platform: platform)
if let devs = ProcessInfo.processInfo.environment["PF_TV_DEVICES"] { server.updateConfig { $0.tvVersionDevices = devs.split(separator: ",").map(String.init) } }
if args.count > 2, let p = UInt16(args[2]) { server.updateConfig { $0.port = p } }
server.updateConfig { $0.enableDiscovery = ProcessInfo.processInfo.environment["DISCOVERY"] == "1" }
if let pw = ProcessInfo.processInfo.environment["PF_PASSWORD"] { server.updateConfig { $0.password = pw } }

server.setEventHandler { e in
    switch e {
    case .log(let s): print("log:", s)
    case .scanned:
        for c in server.library.counts { print("library \(c.name) [\(c.type)]: \(c.count)") }
    default: print("event:", e)
    }
    fflush(stdout)
}

Task {
    do {
        try await server.start()
        print("listening on", server.addresses, "user:", server.config.userName)
        fflush(stdout)
    } catch {
        print("failed:", error)
        exit(1)
    }
}
RunLoop.main.run()
