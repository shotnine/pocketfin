import Foundation
import PocketfinCore
import SwiftUI
import UIKit

@MainActor
final class AppModel: ObservableObject {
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

    init() {
        let fm = FileManager.default
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Pocketfin")
        let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Pocketfin")
        Self.createStarterFolders()
        server = PocketServer(mediaDir: Self.documents, dataDir: support, cacheDir: caches, platform: IOSMediaPlatform())
        config = server.config
        devices = server.signedInDevices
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
    static func createStarterFolders() {
        let fm = FileManager.default
        let existing = (try? fm.contentsOfDirectory(atPath: documents.path))?.filter { !$0.hasPrefix(".") && $0 != "Inbox" } ?? []
        guard existing.isEmpty else { return }
        for name in ["Movies", "Shows", "Music", "Videos"] {
            try? fm.createDirectory(at: documents.appendingPathComponent(name), withIntermediateDirectories: true)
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

    func rescan() { server.rescan() }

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
