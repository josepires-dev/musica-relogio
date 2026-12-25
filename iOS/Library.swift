import AVFoundation
import SwiftUI
import UIKit

/// Conjunto de músicas que se pode abrir, tocar e enviar.
enum Source: Hashable {
    case all, favourites, playlist(String), artist(String)
}

final class Library: ObservableObject {
    static let shared = Library()

    @Published private(set) var songs: [Song] = []
    @Published private(set) var playlists: [Playlist] = []
    @Published private(set) var favourites: [String] = []
    @Published private(set) var recent: [String] = []
    @Published private(set) var scanning = false
    @Published private(set) var scanned = 0
    @Published private(set) var importing = 0

    private var byID: [String: Song] = [:]
    private var rescan = false

    private init() {
        songs = Disk.load([Song].self, "musicas") ?? []
        playlists = Disk.load([Playlist].self, "playlists") ?? []
        favourites = Disk.load([String].self, "favoritas") ?? []
        recent = Disk.load([String].self, "recentes") ?? []
        index()
    }

    private func index() { byID = Dictionary(songs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }) }

    func song(_ id: String) -> Song? { byID[id] }
    func resolve(_ ids: [String]) -> [Song] { ids.compactMap { byID[$0] } }

    // MARK: Coleções

    func songs(in source: Source) -> [Song] {
        switch source {
        case .all: return songs
        case .favourites: return resolve(favourites)
        case .playlist(let id): return resolve(playlists.first { $0.id == id }?.songs ?? [])
        case .artist(let name): return songs.filter { $0.artist == name }
        }
    }

    func title(_ source: Source) -> String {
        switch source {
        case .all: return "Todas as músicas"
        case .favourites: return "Favoritas"
        case .playlist(let id): return playlists.first { $0.id == id }?.name ?? "Playlist"
        case .artist(let name): return name
        }
    }

    /// Chave da capa: usa a primeira música com imagem, senão uma cor própria.
    func cover(_ source: Source) -> String {
        songs(in: source).prefix(12).first { ArtCache.image($0.id) != nil }?.id ?? title(source)
    }

    var artists: [(name: String, count: Int)] {
        Dictionary(grouping: songs, by: \.artist)
            .map { (name: $0.key, count: $0.value.count) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func search(_ text: String) -> [Song] {
        let words = text.split(separator: " ").map(String.init)
        guard !words.isEmpty else { return [] }
        return songs.filter { s in
            let all = "\(s.title) \(s.artist) \(s.album)"
            return words.allSatisfy { all.localizedStandardContains($0) }
        }
    }

    // MARK: Alterações

    func isFavourite(_ id: String) -> Bool { favourites.contains(id) }

    func toggleFavourite(_ id: String) {
        if let i = favourites.firstIndex(of: id) { favourites.remove(at: i) } else { favourites.insert(id, at: 0) }
        Disk.save(favourites, "favoritas")
        Sync.shared.pushLists()
    }

    @discardableResult
    func createPlaylist(_ name: String, with ids: [String] = []) -> String {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let list = Playlist(id: Self.newID(), name: clean.isEmpty ? "Nova playlist" : clean, songs: ids)
        playlists.insert(list, at: 0)
        savePlaylists()
        return list.id
    }

    func add(_ ids: [String], to playlist: String) {
        edit(playlist) { list in
            let have = Set(list.songs)
            list.songs.append(contentsOf: ids.filter { !have.contains($0) })
        }
    }

    func remove(_ ids: Set<String>, from playlist: String) {
        edit(playlist) { $0.songs.removeAll { ids.contains($0) } }
    }

    func move(in playlist: String, from: IndexSet, to: Int) {
        edit(playlist) { $0.songs.move(fromOffsets: from, toOffset: to) }
    }

    func rename(_ playlist: String, to name: String) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !clean.isEmpty { edit(playlist) { $0.name = clean } }
    }

    func deletePlaylist(_ id: String) {
        playlists.removeAll { $0.id == id }
        savePlaylists()
    }

    private func edit(_ id: String, _ change: (inout Playlist) -> Void) {
        guard let i = playlists.firstIndex(where: { $0.id == id }) else { return }
        change(&playlists[i])
        savePlaylists()
    }

    private func savePlaylists() {
        Disk.save(playlists, "playlists")
        Sync.shared.pushLists()
    }

    func played(_ song: Song) {
        recent.removeAll { $0 == song.id }
        recent.insert(song.id, at: 0)
        recent = Array(recent.prefix(20))
        Disk.save(recent, "recentes")
    }

    func delete(_ ids: Set<String>) {
        Player.shared.forget(ids)
        for id in ids {
            guard let song = byID[id] else { continue }
            try? FileManager.default.removeItem(at: song.url)
            try? FileManager.default.removeItem(at: Paths.artwork(id))
            ArtCache.forget(id)
        }
        songs.removeAll { ids.contains($0.id) }
        favourites.removeAll { ids.contains($0) }
        recent.removeAll { ids.contains($0) }
        for i in playlists.indices { playlists[i].songs.removeAll { ids.contains($0) } }
        index()
        Disk.save(songs, "musicas")
        Disk.save(favourites, "favoritas")
        Disk.save(recent, "recentes")
        savePlaylists()
    }

    // MARK: Entrada de ficheiros

    func importFiles(_ urls: [URL]) {
        importing += urls.count
        Task.detached(priority: .userInitiated) {
            for url in urls {
                let access = url.startAccessingSecurityScopedResource()
                let dest = Paths.docs.appendingPathComponent(url.lastPathComponent)
                if !FileManager.default.fileExists(atPath: dest.path) {
                    try? FileManager.default.copyItem(at: url, to: dest)
                }
                if access { url.stopAccessingSecurityScopedResource() }
                await MainActor.run { self.importing -= 1 }
            }
            await MainActor.run { self.scan() }
        }
    }

    /// Procura ficheiros novos na pasta da app (incluindo os copiados pelo PC).
    func scan() {
        if scanning { rescan = true; return }
        scanning = true
        scanned = 0
        let known = Dictionary(songs.map { ($0.file, $0) }, uniquingKeysWith: { a, _ in a })
        Task.detached(priority: .userInitiated) {
            var found: [Song] = []
            var fresh: [Song] = []
            for (file, bytes) in Library.listFiles() {
                if let old = known[file], old.bytes == bytes { found.append(old); continue }
                let song = await Library.read(file, bytes: bytes, id: known[file]?.id ?? Library.newID())
                found.append(song)
                if known[file] == nil { fresh.append(song) }
                let count = fresh.count
                await MainActor.run { self.scanned = count }
            }
            let all = found, new = fresh
            await MainActor.run { self.finish(all, new) }
        }
    }

    private func finish(_ all: [Song], _ fresh: [Song]) {
        scanning = false
        let sorted = all.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        if sorted != songs {
            songs = sorted
            index()
            Disk.save(songs, "musicas")
        }
        // Uma pasta copiada pelo PC transforma-se numa playlist com o mesmo nome.
        for (folder, items) in Dictionary(grouping: fresh.filter { $0.file.contains("/") }, by: { ($0.file as NSString).deletingLastPathComponent }) {
            let name = (folder as NSString).lastPathComponent
            let ids = items.sorted { $0.file.localizedStandardCompare($1.file) == .orderedAscending }.map(\.id)
            if let list = playlists.first(where: { $0.name == name }) { add(ids, to: list.id) } else { createPlaylist(name, with: ids) }
        }
        if rescan { rescan = false; scan() }
    }

    static func newID() -> String { String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12)).lowercased() }

    private static func listFiles() -> [(String, Int64)] {
        let types: Set<String> = ["mp3", "m4a", "aac", "wav", "aif", "aiff", "flac", "alac", "caf"]
        guard let walker = FileManager.default.enumerator(atPath: Paths.docs.path) else { return [] }
        var out: [(String, Int64)] = []
        while let file = walker.nextObject() as? String {
            guard types.contains((file as NSString).pathExtension.lowercased()),
                  !(file as NSString).lastPathComponent.hasPrefix(".") else { continue }
            let size = (walker.fileAttributes?[.size] as? NSNumber)?.int64Value ?? 0
            if size > 0 { out.append((file, size)) }
        }
        return out
    }

    private static func read(_ file: String, bytes: Int64, id: String) async -> Song {
        let asset = AVURLAsset(url: Paths.docs.appendingPathComponent(file))
        var title: String?, artist: String?, album: String?, art: Data?
        let length = (try? await asset.load(.duration))?.seconds ?? 0
        let items = (try? await asset.load(.commonMetadata)) ?? []
        for item in items {
            guard let key = item.commonKey else { continue }
            if key == .commonKeyTitle { title = try? await item.load(.stringValue) }
            if key == .commonKeyArtist { artist = try? await item.load(.stringValue) }
            if key == .commonKeyAlbumName { album = try? await item.load(.stringValue) }
            if key == .commonKeyArtwork, art == nil { art = try? await item.load(.dataValue) }
        }
        // Sem etiquetas: aproveita nomes do género "Artista - Título".
        let name = ((file as NSString).lastPathComponent as NSString).deletingPathExtension
        let parts = name.components(separatedBy: " - ")
        if (title ?? "").isEmpty { title = parts.count > 1 ? parts.dropFirst().joined(separator: " - ") : name }
        if (artist ?? "").isEmpty { artist = parts.count > 1 ? parts[0] : "Artista desconhecido" }
        if let art, let image = UIImage(data: art), let jpeg = shrink(image, to: 600).jpegData(compressionQuality: 0.8) {
            try? jpeg.write(to: Paths.artwork(id))
        }
        return Song(id: id, file: file, title: title ?? name, artist: artist ?? "", album: album ?? "",
                    duration: length.isFinite ? length : 0, bytes: bytes, added: Date())
    }

    static func shrink(_ image: UIImage, to side: CGFloat) -> UIImage {
        let scale = side / max(image.size.width, image.size.height, 1)
        if scale >= 1 { return image }
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
    }
}
