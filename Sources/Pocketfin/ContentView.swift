import PocketfinCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ContentView: View {
    @EnvironmentObject var model: AppModel
    @State private var showHelp = false
    @State private var copied: String?
    @State private var pickingDirectory = false

    var body: some View {
        NavigationStack {
            List {
                statusSection
                librarySection
                if !model.devices.isEmpty { devicesSection }
                accountSection
                optionsSection
                logSection
            }
            .navigationTitle(model.config.serverName)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showHelp = true } label: { Image(systemName: "questionmark.circle") }
                }
            }
            .sheet(isPresented: $showHelp) { HelpView() }
            .refreshable { model.rescan(autoScan: true) }
        }
    }

    // MARK: Status

    private var statusSection: some View {
        Section {
            HStack(spacing: 12) {
                Circle().fill(model.running ? Color.green : Color.secondary).frame(width: 12, height: 12)
                VStack(alignment: .leading) {
                    Text(model.running ? "Running" : "Stopped").font(.headline)
                    if let err = model.lastError { Text(err).font(.caption).foregroundStyle(.red) }
                }
                Spacer()
                Toggle("", isOn: Binding(get: { model.running }, set: { $0 ? model.start() : model.stop() })).labelsHidden()
            }
            if model.running {
                if model.addresses.isEmpty {
                    Label("Not connected to Wi-Fi. Other devices can't reach the server.", systemImage: "wifi.slash")
                        .font(.callout).foregroundStyle(.orange)
                }
                ForEach(model.addresses, id: \.self) { addr in
                    Button {
                        UIPasteboard.general.string = addr
                        copied = addr
                    } label: {
                        HStack {
                            Text(addr).font(.system(.body, design: .monospaced))
                            Spacer()
                            Image(systemName: copied == addr ? "checkmark" : "doc.on.doc").foregroundStyle(.secondary)
                        }
                    }
                }
            }
        } header: {
            Text("Server")
        } footer: {
            if model.running {
                Text("In a Jellyfin app (Swiftfin, Findroid, Infuse, Jellyfin for Android TV…), add a server with this address. Both devices must be on the same Wi-Fi.")
            }
        }
    }
    
  
    
    

    // MARK: Library
    private func icon(for lib: SavedLibrary) -> String {
        switch lib.type {
        case LibraryType.movies.rawValue: return "film"
        case LibraryType.tvshows.rawValue: return "tv"
        case LibraryType.music.rawValue: return "music.note"
        case LibraryType.homevideos.rawValue: return "folder"
        default: return "folder"
        }
    }

    private var librarySection: some View {
        Section {
            if model.libraries.isEmpty && !model.scanning {
                Text("No media yet. Open the Files app → On My iPhone → Pocketfin and copy videos into the Movies, Shows, Music or Videos folders.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            
            ForEach(model.savedLibraries, id: \.id) { lib in
                NavigationLink { EditLibraryView(library: lib) } label: {
                    HStack {
                        Image(systemName: icon(for: lib))
                            .frame(width: 24)
                            .foregroundStyle(.tint)
                        Text(lib.name)
                        Spacer()
                        Text("\(lib.folders.count) folder\(lib.folders.count == 1 ? "" : "s")").foregroundStyle(.secondary)
                    }
                }
            }
            NavigationLink { EditLibraryView(library: nil) } label: {
                Label("Add library…", systemImage: "plus")
            }
            Button {
                model.rescan()
            } label: {
                HStack {
                    Label("Rescan all libraries", systemImage: "arrow.clockwise")
                    Spacer()
                    if model.scanning { ProgressView() }
                }
            }
            .disabled(model.scanning)
            if let url = URL(string: "shareddocuments://" + AppModel.documents.path) {
                Link(destination: url) { Label("Open app folder in Files", systemImage: "folder") }
            }
        } header: {
            Text("Library")
        } footer: {
            if let t = model.lastScan { Text("Scanned \(t.formatted(date: .omitted, time: .shortened)). New files are picked up automatically.") }
        }
    }

    private func icon(_ type: String) -> String {
        switch type {
        case "movies": return "film"
        case "tvshows": return "tv"
        case "music": return "music.note"
        default: return "video"
        }
    }

    // MARK: Devices

    private var devicesSection: some View {
        Section {
            ForEach(model.devices, id: \.id) { dev in
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(dev.name) · \(dev.client)").font(.subheadline)
                    if let s = model.sessions.first(where: { $0.id == dev.id }) {
                        if let now = s.nowPlayingName {
                            Label(now, systemImage: s.isPaused ? "pause.fill" : "play.fill").font(.caption).foregroundStyle(.tint)
                        } else {
                            Text("Active \(s.lastActivity.formatted(.relative(presentation: .named)))").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Toggle(isOn: Binding(get: { model.config.tvVersionDevices.contains(dev.id) },
                                         set: { model.setTVVersion(dev.id, $0) })) {
                        Text("Fit vertical videos").font(.caption)
                    }
                }
            }
        } header: {
            Text("Devices")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text("Turn on \"Fit vertical videos\" for TVs that stretch portrait videos (e.g. Samsung). Those devices get a 16:9 copy with black bars, made once on this iPhone. Keep the app open while copies are made.")
                if model.tvPending > 0 {
                    Label("Making \(model.tvPending) TV version\(model.tvPending == 1 ? "" : "s")…", systemImage: "hourglass")
                }
            }
        }
    }

    // MARK: Account

    @State private var editName = ""
    @State private var editPassword = ""
    @State private var showPassword = false

    private var accountSection: some View {
        Section {
            HStack {
                Text("Username")
                Spacer()
                TextField("admin", text: $editName)
                    .multilineTextAlignment(.trailing)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onSubmit { model.save { $0.userName = editName.trimmingCharacters(in: .whitespaces).isEmpty ? "admin" : editName } }
            }
            HStack {
                Text("Password")
                Spacer()
                Group {
                    if showPassword { TextField("none", text: $editPassword) } else { SecureField("none", text: $editPassword) }
                }
                .multilineTextAlignment(.trailing)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .onSubmit { model.save { $0.password = editPassword } }
                Button { showPassword.toggle() } label: { Image(systemName: showPassword ? "eye.slash" : "eye") }
                    .buttonStyle(.borderless)
            }
            if editName != model.config.userName || editPassword != model.config.password {
                Button("Save sign-in") {
                    model.save {
                        $0.userName = editName.trimmingCharacters(in: .whitespaces).isEmpty ? "admin" : editName
                        $0.password = editPassword
                    }
                    editName = model.config.userName
                }
            }
            Button("Sign out all devices (\(model.config.tokens.count))", role: .destructive) { model.signOutAll() }
                .disabled(model.config.tokens.isEmpty)
        } header: {
            Text("Sign-in")
        } footer: {
            if model.config.password.isEmpty {
                Text("No password is set: anyone on your Wi-Fi can sign in. Set one if you use shared networks.")
            }
        }
        .onAppear {
            editName = model.config.userName
            editPassword = model.config.password
        }
    }

    // MARK: Options

    @State private var editServerName = ""
    @State private var editPort = ""

    private var optionsSection: some View {
        Section {
            Toggle("Keep running in background", isOn: $model.runInBackground)
            Toggle("Keep screen on", isOn: $model.keepScreenOn)
            Toggle("Start server when app opens", isOn: $model.autoStart)
            Toggle("Auto-discovery", isOn: Binding(get: { model.config.enableDiscovery },
                                                   set: { v in model.save { $0.enableDiscovery = v }; model.restart() }))
            HStack {
                Text("Server name")
                TextField("Pocketfin", text: $editServerName)
                    .multilineTextAlignment(.trailing)
                    .onSubmit { model.save { $0.serverName = editServerName.isEmpty ? "Pocketfin" : editServerName } }
            }
            HStack {
                Text("Port")
                TextField("8096", text: $editPort)
                    .multilineTextAlignment(.trailing)
                    .keyboardType(.numberPad)
                if let p = UInt16(editPort), p != model.config.port, p >= 1024 {
                    Button("Apply") {
                        model.save { $0.port = p }
                        model.restart()
                    }
                    .buttonStyle(.borderless)
                }
            }
        } header: {
            Text("Options")
        } footer: {
            Text("Background mode plays silent audio so iOS doesn't suspend the server. It uses more battery; plug in for long sessions.")
        }
        .onAppear {
            editServerName = model.config.serverName
            editPort = String(model.config.port)
        }
    }

    // MARK: Log

    private var logSection: some View {
        Section("Activity") {
            if model.log.isEmpty { Text("Nothing yet").foregroundStyle(.secondary) }
            ForEach(Array(model.log.prefix(30).enumerated()), id: \.offset) { _, entry in
                HStack(alignment: .firstTextBaseline) {
                    Text(entry.0.formatted(date: .omitted, time: .standard)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    Text(entry.1).font(.caption)
                }
            }
        }
    }
}

struct HelpView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Group {
                        Text("Adding media").font(.headline)
                        Text("Open the Files app → On My iPhone → Pocketfin. Each top-level folder becomes a library; its name sets the type:")
                        Text("""
                        • Movies (or Films): one file per movie, optionally in its own folder — "Movies/Alien (1979)/Alien.mkv".
                        • Shows (or TV, Series, Anime): one folder per show — "Shows/Show Name/Season 1/S01E01.mkv".
                        • Music: Artist/Album/tracks. Tags and embedded art are read.
                        • Anything else: browsed by folder.
                        """).font(.callout)
                        Text("Posters: poster.jpg or folder.jpg in a movie or show folder, fanart.jpg for backdrops, \"<video name>.jpg\" next to a file. Kodi/Jellyfin .nfo files are read. Subtitles: \"<video name>.en.srt\" next to the video.")
                            .font(.callout)
                    }
                    Group {
                        Text("Playback").font(.headline)
                        Text("Files are sent as-is (direct play). There is no transcoding, so the player app has to support the format. Infuse, Swiftfin, Findroid and VLC-based players handle almost everything, including MKV, HEVC, AC3 and DTS. Embedded subtitles are shown by the player; only external .srt/.vtt/.ass files are served separately.")
                            .font(.callout)
                    }
                    Group {
                        Text("Staying online").font(.headline)
                        Text("iOS suspends apps in the background. With \"Keep running in background\" on, Pocketfin plays silent audio to stay awake. For long sessions, keep the phone plugged in. Auto-discovery may not work on all networks; enter the address by hand if the app doesn't find the server.")
                            .font(.callout)
                    }
                }
                .padding()
            }
            .navigationTitle("Help")
            .toolbar { Button("Done") { dismiss() } }
        }
    }
}

