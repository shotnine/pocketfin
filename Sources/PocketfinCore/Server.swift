import FlyingFox
import FlyingSocks
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

public enum ServerEvent: Sendable {
    case started(port: UInt16)
    case stopped
    case failed(String)
    case scanStarted
    case scanned
    case sessionsChanged
    case tvVersionsChanged
    case log(String)
}

/// A small Jellyfin-compatible media server.
public final class PocketServer: @unchecked Sendable {
    public let dataDir: URL
    public let cacheDir: URL
    let platform: MediaPlatform
    let configStore: ConfigStore
    let userData: UserDataStore
    let sessions = SessionStore()
    let probeCache: ProbeCache
    var router = Router()

    private let snapshot = Locked<LibrarySnapshot>(.empty)
    private let state = Locked<(http: HTTPServer?, task: Task<Void, Never>?, scanning: Bool, rescanQueued: Bool)>((nil, nil, false, false))
    private let scanQueue = DispatchQueue(label: "pocketfin.scan", qos: .utility)
    private var discovery: Discovery?
    private let displayPrefs = Locked<[String: JSONObject]>([:])
    private let eventHandler = Locked<(@Sendable (ServerEvent) -> Void)?>(nil)
    private let lastFingerprint = Locked<String>("")
    let tvState = Locked(TVState())
    let tvQueue = DispatchQueue(label: "pocketfin.tv", qos: .utility)

    
    private let libraryDefs = Locked<[LibraryDefinition]>([])
    private let librariesSet = Locked<Bool>(false)

    public func setLibraries(_ libraries: [LibraryDefinition], rescanIfRunning: Bool = false) {
        libraryDefs.set(libraries)
        librariesSet.set(true)
        if rescanIfRunning && isRunning { rescan() }
    }
    public init(dataDir: URL, cacheDir: URL, platform: MediaPlatform = NoMediaPlatform()) {
        self.dataDir = dataDir
        self.cacheDir = cacheDir
        self.platform = platform

        configStore = ConfigStore(url: dataDir.appendingPathComponent("config.json"))
        userData = UserDataStore(url: dataDir.appendingPathComponent("userdata.json"))
        // Bump the name when probes learn something new, so files are re-read.
        probeCache = ProbeCache(url: cacheDir.appendingPathComponent("probe-cache-v2.json"))
        sessions.onChange = { [weak self] in self?.emit(.sessionsChanged) }
        registerRoutes()
        try? FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        if let saved = LibrarySnapshot.load(from: dataDir.appendingPathComponent("library.json")) {
            snapshot.set(saved)
        }
    }

    public func setEventHandler(_ h: (@Sendable (ServerEvent) -> Void)?) { eventHandler.set(h) }
    func emit(_ e: ServerEvent) { eventHandler.get()?(e) }

    public var config: ServerConfig { configStore.config }
    public func updateConfig(_ f: (inout ServerConfig) -> Void) { configStore.update(f) }

    public var library: LibrarySnapshot { snapshot.get() }
    public var activeSessions: [SessionInfoSnapshot] { sessions.list() }
    public var isRunning: Bool { state.get().http != nil }
    public var isScanning: Bool { state.get().scanning }

    /// Devices with a sign-in token (deviceId, name, client), newest first.
    public var signedInDevices: [(id: String, name: String, client: String)] {
        var seen = Set<String>()
        return config.tokens.values.sorted { $0.created > $1.created }.compactMap { t in
            guard !t.deviceId.isEmpty, seen.insert(t.deviceId).inserted else { return nil }
            return (t.deviceId, t.deviceName, t.client)
        }
    }

    /// Signs out every client.
    public func revokeAllTokens() { updateConfig { $0.tokens = [:] } }

    // MARK: Lifecycle

    public func start() async throws {
        await stop()
        let port = config.port
        let address = sockaddr_in6.inet6(port: port)
        let http = HTTPServer(config: .init(address: address, timeout: 120, logger: HTTPServer.disabledLogger),
                              handler: ClosureHTTPHandler { [weak self] req in
                                  guard let self else { return HTTPResponse(statusCode: .serviceUnavailable) }
                                  return await self.handle(req)
                              })
        let task = Task {
            do { try await http.run() } catch {
                self.emit(.failed("Server stopped: \(error.localizedDescription)"))
            }
        }
        state.mutate { $0.http = http; $0.task = task }
        do {
            try await http.waitUntilListening(timeout: 5)
        } catch {
            await stop()
            throw error
        }
        if config.enableDiscovery {
            discovery = Discovery(server: self)
            discovery?.start()
        }
        emit(.started(port: port))
        if library.libraries.isEmpty { rescan(autoScan: true) }
    }

    public func stop() async {
        let (http, task) = state.mutate { s -> (HTTPServer?, Task<Void, Never>?) in
            let r = (s.http, s.task); s.http = nil; s.task = nil; return r
        }
        discovery?.stop()
        discovery = nil
        if let http {
            await http.stop(timeout: 1)
            task?.cancel()
            userData.save()
            emit(.stopped)
        }
    }

    // MARK: Scanning

    /// Rescans in the background (coalescing overlapping requests).
    public func rescan(autoScan : Bool = false, libraryIds : [String] = [], completion: (@Sendable () -> Void)? = nil) {
        let start = state.mutate { s -> Bool in
            if s.scanning { s.rescanQueued = true; return false }
            s.scanning = true
            return true
        }
        guard start else { return }
        emit(.scanStarted)
        scanQueue.async { [self] in
            repeat {
                state.mutate { $0.rescanQueued = false }
                lastFingerprint.set(fingerprint())
                let scanner = Scanner(libraries: libraryDefs.get(), cacheDir: cacheDir, platform: platform, probeCache: probeCache)
                scanner.onLog = { [weak self] msg in self?.emit(.log(msg)) }
                let result = scanner.scan(autoScan: autoScan, previous: snapshot.get())
                snapshot.set(result)
                result.save(to: dataDir.appendingPathComponent("library.json"))
            } while state.mutate({ s -> Bool in
                if s.rescanQueued { return true }
                s.scanning = false
                return false
            })
            emit(.scanned)
            prepareTVVersions()
            completion?()
        }
    }

    /// Rescans only if files were added, removed or changed since the last scan.
    public func rescanIfChanged() {
        scanQueue.async { [self] in
            if fingerprint() != lastFingerprint.get() { rescan(autoScan: true) }
        }
    }

    /// Cheap summary of the media folder: paths, sizes and dates.
    func fingerprint() -> String {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
        let dirs = libraryDefs.get().filter(\.autoScan).flatMap { $0.folders.map(\.url) }

        var total = 0
        func mix(_ url: URL, _ v: URLResourceValues?) {
            var h = Hasher()
            h.combine(url.path)
            h.combine(v?.fileSize)
            h.combine(v?.contentModificationDate)
            total &+= h.finalize()
        }

        for dir in dirs {
            mix(dir, nil)
            guard let en = FileManager.default.enumerator(
                at: dir,
                includingPropertiesForKeys: Array(keys),
                options: [.skipsHiddenFiles]
            ) else { continue }
            for case let u as URL in en {
                let v = try? u.resourceValues(forKeys: keys)
                if v?.isDirectory == true, Scanner.ignoredFolders.contains(u.lastPathComponent.lowercased()) {
                    en.skipDescendants()
                    continue
                }
                mix(u, v)
            }
        }
        return String(total)
    }
    // MARK: Request handling

    func handle(_ req: HTTPRequest) async -> HTTPResponse {
        var path = req.path
        // Clients configured with a base URL like /jellyfin still work.
        if path.lowercased().hasPrefix("/jellyfin/") { path = String(path.dropFirst(9)) }
        let method = req.method.rawValue.uppercased()
        if method == "OPTIONS" { return cors(HTTPResponse(statusCode: .noContent)) }

        guard let (route, params) = router.match(method: method, path: path) else {
            emit(.log("\(method) \(path) → 404"))
            return cors(Resp.notFound)
        }
        let auth = AuthInfo(req)
        let addr: String
        switch req.remoteAddress {
        case let .ip4(ip, _), let .ip6(ip, _): addr = ip
        default: addr = "?"
        }
        if route.requiresAuth {
            guard let t = auth.token, config.tokens[t] != nil else { return cors(Resp.unauthorized) }
        }
        if auth.deviceId != nil, auth.token != nil { sessions.touch(auth, address: addr) }
        let body = (try? await req.bodyData) ?? Data()
        let ctx = Ctx(req: req, params: params, auth: auth, body: body, server: self, snap: snapshot.get())
        do {
            let device = deviceId(forToken: auth.token) ?? auth.deviceId ?? ctx.q("deviceId")
            return cors(try await Self.$requestDevice.withValue(device) { try await route.handler(ctx) })
        } catch {
            emit(.log("\(method) \(path) failed: \(error)"))
            return cors(Resp.text("Server error", status: .internalServerError))
        }
    }

    private func cors(_ r: HTTPResponse) -> HTTPResponse {
        var r = r
        r.headers[HTTPHeader("Access-Control-Allow-Origin")] = "*"
        r.headers[HTTPHeader("Access-Control-Allow-Headers")] = "*"
        r.headers[HTTPHeader("Access-Control-Allow-Methods")] = "GET, POST, DELETE, PUT, HEAD, OPTIONS"
        return r
    }

    func issueToken(_ auth: AuthInfo) -> String {
        let token = IDs.random()
        updateConfig { c in
            // One token per device: signing in again replaces the old one.
            if let dev = auth.deviceId { c.tokens = c.tokens.filter { $0.value.deviceId != dev } }
            c.tokens[token] = .init(deviceId: auth.deviceId ?? "", deviceName: auth.device ?? "", client: auth.client ?? "", created: Date())
        }
        return token
    }

    func displayPreferences(_ id: String, client: String?) -> JSONObject {
        displayPrefs.get()[id + "|" + (client ?? "")] ?? [
            "Id": id, "SortBy": "SortName", "RememberIndexing": false, "PrimaryImageHeight": 250,
            "PrimaryImageWidth": 250, "CustomPrefs": JSONObject(), "ScrollDirection": "Horizontal",
            "ShowBackdrop": true, "RememberSorting": false, "SortOrder": "Ascending", "ShowSidebar": false,
            "Client": client ?? "emby",
        ]
    }

    func saveDisplayPreferences(_ id: String, client: String?, _ value: JSONObject) {
        displayPrefs.mutate { $0[id + "|" + (client ?? "")] = value }
    }

    // MARK: Addresses

    /// Non-loopback IPv4 addresses, Wi-Fi first.
    public static func localIPv4Addresses() -> [String] {
        var out: [(String, String)] = []
        var ifap: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifap) == 0, let first = ifap else { return [] }
        defer { freeifaddrs(ifap) }
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = p {
            defer { p = cur.pointee.ifa_next }
            guard let sa = cur.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) || Int32(sa.pointee.sa_family) == AF_INET else { continue }
            let flags = Int32(cur.pointee.ifa_flags)
            guard flags & Int32(IFF_UP) != 0, flags & Int32(IFF_LOOPBACK) == 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            #if canImport(Darwin)
            let len = socklen_t(sa.pointee.sa_len)
            #else
            let len = socklen_t(MemoryLayout<sockaddr_in>.size)
            #endif
            guard getnameinfo(sa, len, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let ip = String(cString: host)
            let name = String(cString: cur.pointee.ifa_name)
            if ip.hasPrefix("169.254.") { continue }
            out.append((name, ip))
        }
        func rank(_ n: String) -> Int {
            if n == "en0" { return 0 }           // iPhone Wi-Fi
            if n.hasPrefix("bridge") { return 1 } // Personal Hotspot
            if n.hasPrefix("en") || n.hasPrefix("wl") || n.hasPrefix("eth") { return 2 }
            if n.hasPrefix("pdp_ip") { return 9 } // cellular
            return 5
        }
        return out.sorted { rank($0.0) < rank($1.0) }.map(\.1)
    }

    func localAddress(preferringHost host: String?) -> String {
        if let h = host, !h.isEmpty { return "http://\(h)" }
        let ip = Self.localIPv4Addresses().first ?? "127.0.0.1"
        return "http://\(ip):\(config.port)"
    }

    public var addresses: [String] { Self.localIPv4Addresses().map { "http://\($0):\(config.port)" } }
}

/// Answers Jellyfin's UDP auto-discovery ("who is JellyfinServer?" on port 7359).
final class Discovery: @unchecked Sendable {
    private weak var server: PocketServer?
    private var fd: Int32 = -1
    private var thread: Thread?

    init(server: PocketServer) { self.server = server }

    func start() {
        #if canImport(Darwin)
        fd = socket(AF_INET, SOCK_DGRAM, Int32(IPPROTO_UDP))
        #else
        fd = socket(AF_INET, Int32(SOCK_DGRAM.rawValue), Int32(IPPROTO_UDP))
        #endif
        guard fd >= 0 else { return }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &yes, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(7359).bigEndian)
        addr.sin_addr = in_addr(s_addr: INADDR_ANY)
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard ok == 0 else {
            server?.emit(.log("Discovery: couldn't bind UDP 7359"))
            close(fd); fd = -1
            return
        }
        let sock = fd
        let t = Thread { [weak self] in self?.loop(sock) }
        t.name = "pocketfin.discovery"
        thread = t
        t.start()
    }

    func stop() {
        if fd >= 0 { shutdown(fd, Int32(SHUT_RDWR)); close(fd); fd = -1 }
    }

    private func loop(_ sock: Int32) {
        var buf = [UInt8](repeating: 0, count: 1024)
        while true {
            var from = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = withUnsafeMutablePointer(to: &from) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(sock, &buf, buf.count, 0, $0, &len) }
            }
            if n <= 0 { return }
            let msg = String(decoding: buf[0..<n], as: UTF8.self).lowercased()
            guard msg.contains("who is jellyfinserver") || msg.contains("who is embyserver"), let server else { continue }
            let reply: JSONObject = [
                "Address": server.localAddress(preferringHost: nil),
                "Id": server.config.serverId,
                "Name": server.config.serverName,
                "EndpointAddress": NSNull(),
            ]
            let data = JSON.data(reply)
            _ = data.withUnsafeBytes { raw in
                withUnsafePointer(to: &from) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(sock, raw.baseAddress, data.count, 0, $0, len) }
                }
            }
        }
    }
}

extension HTTPServer {
    static var disabledLogger: some Logging { .disabled }
}
