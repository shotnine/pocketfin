import PocketfinCore
import SwiftUI
import UniformTypeIdentifiers
struct SavedFolder: Codable, Hashable, Identifiable {
    var id : String
    var name: String
    var path: String?
    var bookmark: Data
}

struct SavedLibrary: Codable, Identifiable, Equatable {
    var id = UUID().uuidString
    var name: String
    var type: String
    var folders: [SavedFolder]
    var autoScan: Bool
}

/// Add a library (pass nil) or edit an existing one.
struct EditLibraryView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    private let existingID: String?
    @State private var name: String
    @State private var type: String
    @State private var folders: [SavedFolder]
    @State private var picking = false
    @State private var confirmDelete = false
    @State private var autoScan = true

    init(library: SavedLibrary?) {
        existingID = library?.id
        _name = State(initialValue: library?.name ?? "")
        _type = State(initialValue: library?.type ?? LibraryType.tvshows.rawValue)
        _folders = State(initialValue: library?.folders ?? [])
        _autoScan = State(initialValue: library?.autoScan ?? true)
    }

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty && !folders.isEmpty
    }

    var body: some View {
        Form {
            Section("Name") {
                TextField("e.g. Anime", text: $name)
            }

            Section {
                Toggle("Auto-scan", isOn: $autoScan)
                Picker("Type", selection: $type) {
                    ForEach(LibraryType.allCases, id: \.rawValue) { t in
                        Text(Self.title(t)).tag(t.rawValue)
                    }
                }
            } footer: {
                Text(Self.hint(type))
            }

            Section {
                ForEach(folders, id: \.id) { f in
                    VStack(alignment: .leading, spacing: 2) {
                        Label(f.name, systemImage: "folder")
                        Text(f.path ?? f.name)
                            .font(.caption).foregroundStyle(.secondary)
                            .lineLimit(2).truncationMode(.middle)
                        if isSaved(f), !model.isAvailable(f) {
                            Text("Not available right now. Reconnect it and reopen the app.")
                                .font(.caption).foregroundStyle(.orange)
                        }
                    }
                }
                .onDelete { folders.remove(atOffsets: $0) }
                Button { picking = true } label: {
                    Label("Add folder…", systemImage: "folder.badge.plus")
                }
            } header: {
                Text("Folders")
            } footer: {
                Text("Pick folders inside or outside of Pocketfin's own folder. Swipe a folder to remove it; the folder and files will not be deleted")
            }
            
            Section {
                Button("Rescan library") {
                    if let libraryID = existingID {
                        model.rescan(autoScan: false, libraryIds: [libraryID])
                    }
                }
            }

            if existingID != nil {
                Section {
                    Button("Delete library", role: .destructive) { confirmDelete = true }
                }
            }
        }
        .navigationTitle(existingID == nil ? "New Library" : "Edit Library")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { save() }.disabled(!canSave)
            }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            for url in urls {
                if let f = model.makeFolder(url) { folders.append(f) }
            }
        }
        .confirmationDialog("Delete this library?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                if let id = existingID { model.deleteLibrary(id) }
                dismiss()
            }
        } message: {
            Text("Folders and files will not be deleted.")
        }
    }

    /// Folders added in this session aren't saved yet, so they aren't "unavailable".
    private func isSaved(_ f: SavedFolder) -> Bool {
        $model.savedLibraries.contains { $0.folders.contains { $0.id == f.id } }
    }

    private func save() {
        model.saveLibrary(SavedLibrary(id: existingID ?? UUID().uuidString,
                                       name: name.trimmingCharacters(in: .whitespaces),
                                       type: type,
                                       folders: folders,
                                      autoScan: autoScan))
        dismiss()
    }

    static func title(_ t: LibraryType) -> String {
        switch t {
        case .movies: return "Movies"
        case .tvshows: return "TV Shows"
        case .music: return "Music"
        case .homevideos: return "Other videos (folder view)"
        }
    }

    static func hint(_ type: String) -> String {
        switch LibraryType(rawValue: type) {
        case .movies: return "One video per movie, optionally in its own folder: Alien (1979)/Alien.mkv"
        case .tvshows: return "Pick the folder that contains your show folders: Show Name/Season 1/S01E01.mkv"
        case .music: return "Artist/Album/tracks. Tags and embedded art are read."
        default: return "Browsed as folders, with no movie or show matching."
        }
    }
}
