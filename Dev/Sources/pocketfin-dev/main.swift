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
let server = PocketServer(mediaDir: media, dataDir: data.appendingPathComponent("data"), cacheDir: data.appendingPathComponent("cache"))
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
