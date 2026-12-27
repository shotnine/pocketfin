import Foundation

/// Persistent server settings, stored as JSON in the app's support folder.
public struct ServerConfig: Codable, Sendable, Equatable {
    public var serverId: String = IDs.random()
    public var serverName: String = "JelliFin"
    public var port: UInt16 = 8096
    public var userId: String = IDs.random()
    public var userName: String = "admin"
    public var password: String = ""
    /// Access tokens handed out at login, so clients stay signed in across restarts.
    public var tokens: [String: TokenInfo] = [:]
    public var enableDiscovery: Bool = true
    /// The Jellyfin version reported to clients (some refuse servers older than they support).
    public var reportedVersion: String = "12.4.0"
    /// Devices that get 16:9 "TV versions" of portrait videos (their players stretch them).
    public var tvVersionDevices: [String] = []

    public struct TokenInfo: Codable, Sendable, Equatable {
        public var deviceId: String
        public var deviceName: String
        public var client: String
        public var created: Date
    }

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ServerConfig()
        serverId = try c.decodeIfPresent(String.self, forKey: .serverId) ?? d.serverId
        serverName = try c.decodeIfPresent(String.self, forKey: .serverName) ?? d.serverName
        if serverName == "Pocketfin" { serverName = d.serverName } // the app's old name, never changed by the user
        port = try c.decodeIfPresent(UInt16.self, forKey: .port) ?? d.port
        userId = try c.decodeIfPresent(String.self, forKey: .userId) ?? d.userId
        userName = try c.decodeIfPresent(String.self, forKey: .userName) ?? d.userName
        password = try c.decodeIfPresent(String.self, forKey: .password) ?? d.password
        tokens = try c.decodeIfPresent([String: TokenInfo].self, forKey: .tokens) ?? [:]
        enableDiscovery = try c.decodeIfPresent(Bool.self, forKey: .enableDiscovery) ?? true
        reportedVersion = try c.decodeIfPresent(String.self, forKey: .reportedVersion) ?? d.reportedVersion
        tvVersionDevices = try c.decodeIfPresent([String].self, forKey: .tvVersionDevices) ?? []
    }
}

/// Loads and saves the config file.
final class ConfigStore: @unchecked Sendable {
    let url: URL
    private let state: Locked<ServerConfig>

    init(url: URL) {
        self.url = url
        var cfg = ServerConfig()
        if let data = try? Data(contentsOf: url), let c = try? JSONDecoder().decode(ServerConfig.self, from: data) {
            cfg = c
        }
        state = Locked(cfg)
        save()
    }

    var config: ServerConfig { state.get() }

    func update(_ f: (inout ServerConfig) -> Void) {
        state.mutate(f)
        save()
    }

    private func save() {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(state.get()) {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }
}
