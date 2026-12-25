import SwiftUI
import WatchConnectivity
import WatchKit

@main
struct MusicaWatchApp: App {
    @WKApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    init() { _ = WatchLibrary.shared }

    var body: some Scene {
        WindowGroup { HomeView().tint(Theme.accent) }
    }
}

final class AppDelegate: NSObject, WKApplicationDelegate {
    /// O sistema acorda a app quando chegam músicas com o ecrã apagado.
    func handle(_ tasks: Set<WKRefreshBackgroundTask>) {
        for task in tasks {
            let wait: Double = task is WKWatchConnectivityRefreshBackgroundTask ? 5 : 0
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { task.setTaskCompletedWithSnapshot(false) }
        }
    }
}

final class WatchLibrary: NSObject, ObservableObject, WCSessionDelegate {
    static let shared = WatchLibrary()

    @Published private(set) var songs: [Song] = []
    @Published private(set) var playlists: [Playlist] = []
    @Published private(set) var favourites: [String] = []

    private var reportPlanned = false

    override private init() {
        super.init()
        songs = (Disk.load([Song].self, "musicas") ?? []).filter { FileManager.default.fileExists(atPath: $0.url.path) }
        playlists = Disk.load([Playlist].self, "playlists") ?? []
        favourites = Disk.load([String].self, "favoritas") ?? []
        adoptOldFiles()
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-demo") { demo(); return }
        #endif
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    /// Músicas enviadas pela versão 1, que só tinham o nome do ficheiro.
    private func adoptOldFiles() {
        let known = Set(songs.map(\.file))
        let types: Set<String> = ["mp3", "m4a", "aac", "wav", "aiff", "flac"]
        for file in (try? FileManager.default.contentsOfDirectory(atPath: Paths.docs.path)) ?? [] {
            let name = file as NSString
            guard !known.contains(file), types.contains(name.pathExtension.lowercased()) else { continue }
            songs.append(Song(id: file, file: file, title: name.deletingPathExtension, artist: "", album: "", duration: 0, bytes: 0, added: Date()))
        }
        sort()
    }

    private func sort() { songs.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending } }

    func resolve(_ ids: [String]) -> [Song] {
        let all = Dictionary(songs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return ids.compactMap { all[$0] }
    }

    func delete(_ ids: Set<String>) {
        Player.shared.forget(ids)
        for song in songs where ids.contains(song.id) {
            try? FileManager.default.removeItem(at: song.url)
            try? FileManager.default.removeItem(at: Paths.artwork(song.id))
        }
        songs.removeAll { ids.contains($0.id) }
        changed()
    }

    private func changed() {
        Disk.save(songs, "musicas")
        guard !reportPlanned else { return }
        reportPlanned = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            self.reportPlanned = false
            self.report()
        }
    }

    private var inventory: [String: Any] {
        let disk = try? FileManager.default.attributesOfFileSystem(forPath: Paths.docs.path)
        return ["have": songs.map(\.id), "free": (disk?[.systemFreeSize] as? NSNumber)?.doubleValue ?? 0, "t": Date().timeIntervalSince1970]
    }

    private func report() {
        guard WCSession.default.activationState == .activated else { return }
        try? WCSession.default.updateApplicationContext(inventory)
    }

    private func apply(_ context: [String: Any]) {
        if let data = context["lists"] as? Data, let lists = try? JSONDecoder().decode([Playlist].self, from: data) {
            playlists = lists
            Disk.save(lists, "playlists")
        }
        if let ids = context["favourites"] as? [String] {
            favourites = ids
            Disk.save(ids, "favoritas")
        }
    }

    func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        let context = session.receivedApplicationContext
        DispatchQueue.main.async { self.apply(context); self.report() }
    }

    func session(_ session: WCSession, didReceiveApplicationContext context: [String: Any]) {
        DispatchQueue.main.async { self.apply(context) }
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        DispatchQueue.main.async { replyHandler(self.inventory) }
    }

    func session(_ session: WCSession, didReceiveUserInfo info: [String: Any] = [:]) {
        guard let ids = info["remove"] as? [String] else { return }
        DispatchQueue.main.async { self.delete(Set(ids)) }
    }

    func session(_ session: WCSession, didReceive file: WCSessionFile) {
        // O ficheiro desaparece quando esta função acaba, por isso é movido já.
        guard let meta = file.metadata, let data = meta["song"] as? Data,
              let song = try? JSONDecoder().decode(Song.self, from: data) else { return }
        try? FileManager.default.removeItem(at: song.url)
        do { try FileManager.default.moveItem(at: file.fileURL, to: song.url) } catch { return }
        if let art = meta["art"] as? Data { try? art.write(to: Paths.artwork(song.id)) }
        let old = meta["old"] as? String
        DispatchQueue.main.async {
            ArtCache.forget(song.id)
            if let old, let copy = self.songs.first(where: { $0.id == old }) {
                try? FileManager.default.removeItem(at: copy.url)
                self.songs.removeAll { $0.id == old }
            }
            self.songs.removeAll { $0.id == song.id }
            self.songs.append(song)
            self.sort()
            self.changed()
        }
    }

    #if DEBUG
    private func demo() {
        let names = ["Maré Alta", "Noite em Lisboa", "Café Frio", "Linha do Norte", "Vento Sul", "Domingo Lento"]
        songs = names.enumerated().map { i, name in
            Song(id: "demo\(i)", file: "demo\(i).m4a", title: name, artist: i % 2 == 0 ? "Os Navegantes" : "Clara Mendes", album: "", duration: 214, bytes: 0, added: Date())
        }
        playlists = [Playlist(id: "p1", name: "Corrida", songs: ["demo0", "demo2", "demo4"]), Playlist(id: "p2", name: "Viagem", songs: ["demo1", "demo3"])]
        favourites = ["demo1", "demo5"]
    }
    #endif
}

struct HomeView: View {
    @ObservedObject private var lib = WatchLibrary.shared
    @ObservedObject private var player = Player.shared

    var body: some View {
        NavigationStack {
            List {
                if let song = player.current {
                    NavigationLink { PlayerView() } label: {
                        HStack(spacing: 8) {
                            Cover(id: song.id, size: 34)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(song.title).font(.headline).lineLimit(1)
                                Text(player.playing ? "A tocar" : "Em pausa").font(.caption2).foregroundColor(Theme.accent)
                            }
                        }
                    }
                }
                if lib.songs.isEmpty {
                    VStack(spacing: 6) {
                        Image(systemName: "iphone.and.arrow.forward").font(.title2).foregroundColor(Theme.accent)
                        Text("Ainda sem músicas").font(.headline)
                        Text("No iPhone, abre Musica > Relógio > Enviar tudo").font(.caption2).multilineTextAlignment(.center).foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                } else {
                    row("Todas as músicas", "music.note.list", lib.songs)
                    let favourites = lib.resolve(lib.favourites)
                    if !favourites.isEmpty { row("Favoritas", "heart.fill", favourites) }
                    ForEach(lib.playlists) { list in
                        let songs = lib.resolve(list.songs)
                        if !songs.isEmpty { row(list.name, "music.note", songs) }
                    }
                }
                Section("Ouvir em") {
                    Picker("Ouvir em", selection: $player.speaker) {
                        Label("Auscultadores", systemImage: "airpods").tag(false)
                        Label("Altifalante", systemImage: "speaker.wave.2.fill").tag(true)
                    }
                    .labelsHidden()
                    .pickerStyle(.inline)
                    if player.speaker {
                        Text("No altifalante, mantém a app aberta.").font(.caption2).foregroundColor(.secondary)
                    }
                }
            }
            .navigationTitle("Musica")
        }
    }

    private func row(_ name: String, _ symbol: String, _ songs: [Song]) -> some View {
        NavigationLink { SongsView(title: name, songs: songs) } label: {
            HStack(spacing: 8) {
                Cover(id: name, symbol: symbol, size: 34)
                VStack(alignment: .leading, spacing: 1) {
                    Text(name).lineLimit(1)
                    Text(Format.songs(songs.count)).font(.caption2).foregroundColor(.secondary)
                }
            }
        }
    }
}

struct SongsView: View {
    let title: String
    @State var songs: [Song]
    @ObservedObject private var player = Player.shared
    @State private var open = false

    init(title: String, songs: [Song]) {
        self.title = title
        _songs = State(initialValue: songs)
    }

    var body: some View {
        List {
            HStack(spacing: 8) {
                Button { player.play(songs, shuffled: false); open = true } label: { Image(systemName: "play.fill").frame(maxWidth: .infinity) }
                    .tint(Theme.accent)
                Button { player.play(songs, shuffled: true); open = true } label: { Image(systemName: "shuffle").frame(maxWidth: .infinity) }
            }
            .buttonStyle(.bordered)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
            ForEach(Array(songs.enumerated()), id: \.element.id) { i, song in
                Button { player.play(songs, at: i); open = true } label: {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(song.title).lineLimit(2).foregroundColor(song.id == player.current?.id ? Theme.accent : .white)
                        if !song.artist.isEmpty { Text(song.artist).font(.caption2).foregroundColor(.secondary).lineLimit(1) }
                    }
                }
            }
            .onDelete { rows in
                WatchLibrary.shared.delete(Set(rows.map { songs[$0].id }))
                songs.remove(atOffsets: rows)
            }
        }
        .navigationTitle(title)
        .navigationDestination(isPresented: $open) { PlayerView() }
    }
}

struct PlayerView: View {
    @ObservedObject private var player = Player.shared

    var body: some View {
        TabView {
            controls
            NowPlayingView()
        }
        .tabViewStyle(.page)
        // Mostra o erro inteiro, com scroll se for preciso.
        .alert("Sem som", isPresented: Binding(get: { player.error != nil }, set: { if !$0 { player.error = nil } })) {
            Button("OK") { player.error = nil }
        } message: {
            Text(player.error ?? "")
        }
    }

    private var controls: some View {
        VStack(spacing: 6) {
            Text(player.current?.title ?? "Nada a tocar").font(.headline).lineLimit(1)
            Text(player.error ?? player.current?.artist ?? "").font(.caption2).lineLimit(2).multilineTextAlignment(.center)
                .foregroundColor(player.error == nil ? .secondary : Theme.bad)
            HStack(spacing: 14) {
                Button { player.previous() } label: { Image(systemName: "backward.fill").font(.title3) }
                    .accessibilityLabel("Anterior")
                Button { player.toggle() } label: {
                    Image(systemName: player.playing ? "pause.fill" : "play.fill").font(.title2).foregroundColor(.black)
                        .frame(width: 52, height: 52).background(Circle().fill(Theme.accent))
                }
                .accessibilityLabel(player.playing ? "Pausa" : "Tocar")
                Button { player.next() } label: { Image(systemName: "forward.fill").font(.title3) }
                    .accessibilityLabel("Seguinte")
            }
            ProgressView(value: min(player.time, max(player.duration, 1)), total: max(player.duration, 1)).tint(Theme.accent)
            HStack {
                Button { player.toggleShuffle() } label: { Image(systemName: "shuffle").foregroundColor(player.shuffle ? Theme.accent : .secondary) }
                    .accessibilityLabel("Aleatório")
                Spacer()
                Text("\(Format.clock(player.time)) / \(Format.clock(player.duration))").font(.caption2.monospacedDigit()).foregroundColor(.secondary)
                Spacer()
                Button { player.cycleRepeat() } label: {
                    Image(systemName: player.repeatMode == .one ? "repeat.1" : "repeat").foregroundColor(player.repeatMode == .off ? .secondary : Theme.accent)
                }
                .accessibilityLabel("Repetir")
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 6)
    }
}
