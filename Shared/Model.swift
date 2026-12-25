import SwiftUI
import UIKit

struct Song: Codable, Identifiable, Hashable {
    var id: String
    /// Caminho relativo à pasta Documentos.
    var file: String
    var title: String
    var artist: String
    var album: String
    var duration: Double
    var bytes: Int64
    var added: Date

    var url: URL { Paths.docs.appendingPathComponent(file) }
}

struct Playlist: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var songs: [String]
}

enum Paths {
    static let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]

    static let support = folder("dados")
    static let art = folder("capas")
    /// Cópias comprimidas à espera de seguir para o relógio.
    static let outbox = folder("envio")

    static func artwork(_ id: String) -> URL { art.appendingPathComponent(id + ".jpg") }

    private static func folder(_ name: String) -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let url = base.appendingPathComponent(name)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

enum Disk {
    static func load<T: Decodable>(_ type: T.Type, _ name: String) -> T? {
        guard let data = try? Data(contentsOf: Paths.support.appendingPathComponent(name + ".json")) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    static func save<T: Encodable>(_ value: T, _ name: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        try? data.write(to: Paths.support.appendingPathComponent(name + ".json"), options: .atomic)
    }
}

enum Theme {
    static let bg = Color(red: 0.055, green: 0.045, blue: 0.075)
    static let card = Color(red: 0.13, green: 0.11, blue: 0.17)
    static let accent = Color(red: 1.0, green: 0.48, blue: 0.24)
    static let accent2 = Color(red: 0.55, green: 0.25, blue: 0.95)
    static let soft = Color.white.opacity(0.62)
    static let good = Color(red: 0.35, green: 0.85, blue: 0.65)
    static let bad = Color(red: 1.0, green: 0.38, blue: 0.42)

    /// Cor estável para capas sem imagem.
    static func hue(_ key: String) -> Double {
        var h: UInt32 = 5381
        for b in key.utf8 { h = h &* 33 &+ UInt32(b) }
        return Double(h % 360) / 360
    }

    static func gradient(_ key: String) -> LinearGradient {
        let h = hue(key)
        return LinearGradient(
            colors: [Color(hue: h, saturation: 0.62, brightness: 0.82),
                     Color(hue: (h + 0.12).truncatingRemainder(dividingBy: 1), saturation: 0.75, brightness: 0.38)],
            startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

enum Format {
    static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let s = Int(seconds)
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }

    static func left(_ seconds: Double) -> String {
        let s = Int(seconds)
        if s < 60 { return "menos de 1 min" }
        if s < 3600 { return "\(s / 60) min" }
        return "\(s / 3600) h \(s / 60 % 60) min"
    }

    static func size(_ bytes: Double) -> String {
        bytes >= 1_000_000_000 ? String(format: "%.1f GB", bytes / 1_000_000_000) : String(format: "%.1f MB", bytes / 1_000_000)
    }

    static func songs(_ n: Int) -> String { n == 1 ? "1 música" : "\(n) músicas" }
}

enum ArtCache {
    private static let cache = NSCache<NSString, UIImage>()

    static func image(_ id: String) -> UIImage? {
        if let hit = cache.object(forKey: id as NSString) { return hit }
        guard let image = UIImage(contentsOfFile: Paths.artwork(id).path) else { return nil }
        cache.setObject(image, forKey: id as NSString)
        return image
    }

    static func forget(_ id: String) { cache.removeObject(forKey: id as NSString) }
}

struct Cover: View {
    let id: String
    var symbol = "music.note"
    var size: CGFloat
    var radius: CGFloat = 6

    var body: some View {
        ZStack {
            if let image = ArtCache.image(id) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Theme.gradient(id)
                Image(systemName: symbol)
                    .font(.system(size: size * 0.38, weight: .semibold))
                    .foregroundColor(.white.opacity(0.9))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: radius))
        .accessibilityHidden(true)
    }
}
