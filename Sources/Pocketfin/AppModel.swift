import Foundation
import PocketfinCore
import SwiftUI
import UIKit

@MainActor
final class AppModel: ObservableObject {
    @AppStorage("isFirstDefFolderCreation") private static var isFirstDefFolderCreation : Bool = true
    
    let server: PocketServer
    private let keepAlive = KeepAlive()
    private var timer: Timer?

    @Published var running = false
    @Published var lastError: String?
    @Published var addresses: [String] = []
    @Published var libraries: [(name: String, type: String, count: Int)] = []
    @Published var scanning = false
    @Published var lastScan: Date?
    @Published var sessions: [SessionInfoSnapshot] = []
    @Published var devices: [(id: String, name: String, client: String)] = []
    @Published var tvPending = 0
    @Published var log: [(Date, String)] = []
    @Published var config: ServerConfig

    @Published var keepScreenOn = UserDefaults.standard.bool(forKey: "keepScreenOn") {
        didSet { UserDefaults.standard.set(keepScreenOn, forKey: "keepScreenOn"); applyIdleTimer() }
    }
    @Published var runInBackground = UserDefaults.standard.object(forKey: "runInBackground") as? Bool ?? true {
        didSet { UserDefaults.standard.set(runInBackground, forKey: "runInBackground"); applyBackground() }
    }
    @Published var autoStart = UserDefaults.standard.object(forKey: "autoStart") as? Bool ?? true {
        didSet { UserDefaults.standard.set(autoStart, forKey: "autoStart") }
    }

    static var documents: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }

    // MARK: Saved
    @Published public var savedLibraries: [SavedLibrary] = []
    private struct Saved: Codable { var path: String; var bookmark: Data }
    private var saved: [Saved] = []
    private static let savedKey = "libraries"

    static let librariesKey = "customLibraries"
    var openFolders: [String: URL] = [:]      // not private, so the extension can use it

     
    static func loadLibraries() -> [SavedLibrary] {
        guard let d = UserDefaults.standard.data(forKey: librariesKey) else { return [] }
        return (try? JSONDecoder().decode([SavedLibrary].self, from: d)) ?? []
    }
 
    /// Turns a folder returned by the picker into something we can save.
    func makeFolder(_ url: URL) -> SavedFolder? {
        let opened = url.startAccessingSecurityScopedResource()
        defer { if opened { url.stopAccessingSecurityScopedResource() } }
        guard let bookmark = try? url.bookmarkData() else { return nil }
        return SavedFolder(id: url.absoluteString, name: url.lastPathComponent, path: url.path, bookmark: bookmark)
    }
 
    /// Adds a library, or replaces the one with the same id.
    func saveLibrary(_ lib: SavedLibrary) {
        if let i = savedLibraries.firstIndex(where: { $0.id == lib.id }) {
            savedLibraries[i] = lib
        } else {
            savedLibraries.append(lib)
        }
        commitLibraries()
    }
 
    /// True if the folder is open right now. False for e.g. an unplugged drive.
    func isAvailable(_ folder: SavedFolder) -> Bool { openFolders[folder.id] != nil }
 
    func deleteLibrary(_ id: String) {
        savedLibraries.removeAll { $0.id == id }
        commitLibraries()
    }
 
    private func commitLibraries(scan : Bool = true) {
        UserDefaults.standard.set(try? JSONEncoder().encode(savedLibraries), forKey: Self.librariesKey)
        applyLibraries()
        // Let go of folders that no library uses any more.
        let live = Set(savedLibraries.flatMap { $0.folders.map(\.id) })
        for (id, url) in openFolders where !live.contains(id) {
            url.stopAccessingSecurityScopedResource()
            openFolders[id] = nil
        }
        if scan {
            server.rescan()
        }
    }
 
    /// Reopens every saved folder and gives the server the current list of libraries.
    /// Folders that can't be opened right now (an unplugged drive) are skipped, but stay saved.
    func applyLibraries() {
        var defs: [LibraryDefinition] = []
        for li in savedLibraries.indices {
            var folders: [LibraryFolder] = []
            for fi in savedLibraries[li].folders.indices {
                let saved = savedLibraries[li].folders[fi]
                var stale = false
                guard let url = try? URL(resolvingBookmarkData: saved.bookmark, bookmarkDataIsStale: &stale) else { continue }
                if openFolders[saved.id] == nil {
                    guard url.startAccessingSecurityScopedResource() else { continue }
                    openFolders[saved.id] = url
                }
                savedLibraries[li].folders[fi].path = url.path   // keep the shown path current
                if stale, let fresh = try? url.bookmarkData() {
                    savedLibraries[li].folders[fi].bookmark = fresh
                    UserDefaults.standard.set(try? JSONEncoder().encode(savedLibraries), forKey: Self.librariesKey)
                }
                folders.append(LibraryFolder(id: saved.id, url: url))
            }
            let l = savedLibraries[li]
            defs.append(LibraryDefinition(id: l.id, name: l.name,
                                          type: LibraryType(rawValue: l.type) ?? .homevideos,
                                          folders: folders, autoScan: l.autoScan))
        }
        server.setLibraries(defs)
    }

    
    // MARK: Init
    
    init() {
        let fm = FileManager.default
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Pocketfin")
        let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Pocketfin")
        self.savedLibraries = Self.loadLibraries()

        server = PocketServer(dataDir: support, cacheDir: caches, platform: IOSMediaPlatform())
        config = server.config
        devices = server.signedInDevices
        
        self.createStarterFolders()
        self.applyLibraries()
        server.setEventHandler { [weak self] e in
            Task { @MainActor in self?.handle(e) }
        }
        applyIdleTimer()
        if autoStart { start() }
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        
    }

    /// First launch: make the folders the scanner understands, so they show up in the Files app.
    func createStarterFolders(appModel : AppModel? = nil) {
        if !Self.isFirstDefFolderCreation { Self.isFirstDefFolderCreation = false; return }
        let fm = FileManager.default
        let existing = (try? fm.contentsOfDirectory(atPath: Self.documents.path))?.filter { !$0.hasPrefix(".") && $0 != "Inbox" } ?? []
        guard existing.isEmpty else { return }
        for name in ["Movies", "Shows", "Music", "Videos"] {
            let path = Self.documents.appendingPathComponent(name)
            try? fm.createDirectory(at: path, withIntermediateDirectories: true)

            // Create libraries

            var type : LibraryType = LibraryType.movies
            let savedFolder : SavedFolder? = self.makeFolder(path)
            let folders : [SavedFolder] = savedFolder == nil ? [] : [savedFolder!]
            switch name {
            case "Movies": type = .movies
            case "Shows": type = .tvshows
            case "Videos": type = .homevideos
            default: type = .music
            }
            self.saveLibrary(SavedLibrary(id: UUID().uuidString,
                                          name: name,
                                          type: type.rawValue,
                                              folders: folders,
                                          autoScan: true))
        }
    }

    func start() {
        lastError = nil
        Task {
            do {
                try await server.start()
            } catch {
                lastError = "Couldn't start on port \(server.config.port): \(error.localizedDescription)"
                running = false
            }
        }
    }

    func stop() {
        Task { await server.stop() }
    }

    func restart() {
        Task {
            await server.stop()
            start()
        }
    }

    func rescan(autoScan: Bool = false, libraryIds : [String] = []) { server.rescan(autoScan: autoScan, libraryIds: libraryIds) }

    func save(_ f: (inout ServerConfig) -> Void) {
        server.updateConfig(f)
        config = server.config
    }

    func signOutAll() {
        server.revokeAllTokens()
        config = server.config
        devices = []
        append("Signed out all devices")
    }

    private func tick() {
        addresses = server.addresses
        sessions = server.activeSessions
        devices = server.signedInDevices
        if running { server.rescanIfChanged() }
    }

    func setTVVersion(_ device: String, _ on: Bool) {
        server.setTVVersion(device: device, enabled: on)
        config = server.config
    }

    func didBecomeActive() {
        tick()
        if running {
            server.rescanIfChanged()
            server.prepareTVVersions() // retries ones that failed while in the background
        } else if autoStart, lastError == nil { start() }
    }

    private func handle(_ e: ServerEvent) {
        switch e {
        case .started(let port):
            running = true
            addresses = server.addresses
            append("Server started on port \(port)")
            applyBackground()
        case .stopped:
            running = false
            append("Server stopped")
            keepAlive.stop()
        case .failed(let msg):
            running = false
            lastError = msg
            append(msg)
        case .scanStarted:
            scanning = true
        case .scanned:
            scanning = false
            lastScan = Date()
            libraries = server.library.counts
        case .sessionsChanged:
            sessions = server.activeSessions
            devices = server.signedInDevices
        case .tvVersionsChanged:
            tvPending = server.tvVersionsPending
        case .log(let s):
            append(s)
        }
    }

    private func append(_ s: String) {
        log.insert((Date(), s), at: 0)
        if log.count > 100 { log.removeLast(log.count - 100) }
    }

    private func applyIdleTimer() {
        UIApplication.shared.isIdleTimerDisabled = keepScreenOn
    }

    private func applyBackground() {
        if runInBackground && running { keepAlive.start() } else { keepAlive.stop() }
    }
}
