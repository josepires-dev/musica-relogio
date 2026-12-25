import SwiftUI

/// O id de uma música é o nome do ficheiro sem extensão: é igual no iPhone e no relógio.
struct Track: Identifiable, Hashable {
    let id: String
    let url: URL
    var title: String
    var artist: String

    init(url: URL, info: TrackInfo? = nil) {
        self.url = url
        id = url.deletingPathExtension().lastPathComponent
        let parts = id.components(separatedBy: " - ")
        if let info, !info.title.isEmpty {
            title = info.title
            artist = info.artist
        } else if parts.count >= 2 {
            title = parts.dropFirst().joined(separator: " - ")
            artist = parts[0]
        } else {
            title = id
            artist = ""
        }
    }
}

struct TrackInfo: Codable, Equatable {
    var title: String
    var artist: String
    var duration: Double
}

struct Playlist: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var songs: [String] = []
}

/// iPhone -> relógio
struct PhoneState: Codable {
    var playlists: [Playlist]
    var info: [String: TrackInfo]
}

/// Relógio -> iPhone
struct WatchState: Codable {
    var date: Date
    var songs: [String]
    var free: Int64
    var error: String?
}

enum Pack {
    static func pack<T: Encodable>(_ value: T) -> Data? {
        guard let json = try? JSONEncoder().encode(value) else { return nil }
        return try? (json as NSData).compressed(using: .zlib) as Data
    }

    static func unpack<T: Decodable>(_ type: T.Type, _ data: Any?) -> T? {
        guard let data = data as? Data,
              let json = try? (data as NSData).decompressed(using: .zlib) as Data else { return nil }
        return try? JSONDecoder().decode(type, from: json)
    }
}

enum Files {
    static let music = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]

    static let support: URL = {
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    static func songs() -> [URL] {
        let types: Set<String> = ["mp3", "m4a", "aac", "wav", "aif", "aiff", "flac", "caf"]
        let all = FileManager.default.enumerator(at: music, includingPropertiesForKeys: nil,
                                                 options: [.skipsHiddenFiles])
        var seen = Set<String>()
        var found: [URL] = []
        while let url = all?.nextObject() as? URL {
            guard types.contains(url.pathExtension.lowercased()) else { continue }
            if seen.insert(url.deletingPathExtension().lastPathComponent).inserted { found.append(url) }
        }
        return found
    }

    static func size(_ url: URL) -> Int64 {
        Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
    }

    static func save<T: Encodable>(_ value: T, _ name: String) {
        try? JSONEncoder().encode(value).write(to: support.appendingPathComponent(name), options: .atomic)
    }

    static func load<T: Decodable>(_ type: T.Type, _ name: String) -> T? {
        guard let data = try? Data(contentsOf: support.appendingPathComponent(name)) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}

enum Theme {
    static let accent = Color(red: 1.0, green: 0.48, blue: 0.24)
    static let background = Color(red: 0.07, green: 0.07, blue: 0.08)
    static let card = Color(red: 0.14, green: 0.14, blue: 0.16)
    static let done = Color(red: 0.30, green: 0.82, blue: 0.52)

    /// Cor estável para capas sem imagem.
    static func gradient(_ text: String) -> LinearGradient {
        let sum = text.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        let hue = Double(sum % 360) / 360
        return LinearGradient(colors: [Color(hue: hue, saturation: 0.65, brightness: 0.75),
                                       Color(hue: (hue + 0.12).truncatingRemainder(dividingBy: 1), saturation: 0.75, brightness: 0.35)],
                              startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

func clock(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds >= 0 else { return "0:00" }
    return String(format: "%d:%02d", Int(seconds) / 60, Int(seconds) % 60)
}
