import SwiftUI
import UIKit
import UniformTypeIdentifiers

@main
struct MusicaApp: App {
    init() {
        let bar = UITabBarAppearance()
        bar.configureWithOpaqueBackground()
        bar.backgroundColor = UIColor(Theme.bg)
        UITabBar.appearance().standardAppearance = bar
        UITabBar.appearance().scrollEdgeAppearance = bar
        _ = Sync.shared
        Player.shared.onPlay = { Library.shared.played($0) }
    }

    var body: some Scene {
        WindowGroup { RootView().preferredColorScheme(.dark).tint(Theme.accent) }
    }
}

struct RootView: View {
    @ObservedObject private var sync = Sync.shared
    @State private var tab = UserDefaults.standard.integer(forKey: "tab")
    @Environment(\.scenePhase) private var phase
    #if DEBUG
    @State private var demoScreen = ""
    #endif

    var body: some View {
        TabView(selection: $tab) {
            Screen { HomeView(tab: $tab) }.tabItem { Label("Início", systemImage: "house.fill") }.tag(0)
            Screen { SearchView() }.tabItem { Label("Pesquisar", systemImage: "magnifyingglass") }.tag(1)
            Screen { LibraryView() }.tabItem { Label("Biblioteca", systemImage: "books.vertical.fill") }.tag(2)
            Screen { WatchView() }.tabItem { Label("Relógio", systemImage: "applewatch") }.tag(3)
                .badge(sync.busy ? sync.queue.count : 0)
        }
        .onChange(of: phase) { now in
            if now == .active { Library.shared.scan(); Sync.shared.refresh() }
        }
        #if DEBUG
        .overlay {
            if demoScreen == "leitor" { PlayerView() }
            if demoScreen == "playlist", let list = Library.shared.playlists.first {
                Screen { SongsView(source: .playlist(list.id)) }
            }
        }
        #endif
        .task {
            Library.shared.scan()
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-demo") { await demo() }
            #endif
        }
    }

    #if DEBUG
    private func demo() async {
        try? await Task.sleep(nanoseconds: 5_000_000_000)
        let lib = Library.shared
        if lib.playlists.isEmpty {
            lib.createPlaylist("Corrida", with: lib.songs.prefix(8).map(\.id))
            lib.createPlaylist("Viagem de carro", with: lib.songs.suffix(6).map(\.id))
            lib.songs.prefix(3).forEach { lib.toggleFavourite($0.id) }
        }
        Sync.shared.startDemo()
        if let first = lib.songs.first {
            let out = Paths.docs.appendingPathComponent("teste.m4a")
            try? FileManager.default.removeItem(at: out)
            var text = "falhou"
            do {
                try await Converter.convert(first.url, to: out, bitrate: 128_000)
                let size = (try FileManager.default.attributesOfItem(atPath: out.path))[.size] as? Int ?? 0
                text = "ok \(first.bytes) -> \(size)"
            } catch { text = "erro \(error)" }
            try? FileManager.default.removeItem(at: out)
            try? text.write(to: Paths.docs.appendingPathComponent("teste.txt"), atomically: true, encoding: .utf8)
            Player.shared.play(lib.songs)
        }
        demoScreen = UserDefaults.standard.string(forKey: "abrir") ?? ""
    }
    #endif
}

/// Cada separador: navegação própria com o leitor pequeno em baixo.
struct Screen<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        NavigationStack {
            content()
                .background(Theme.bg.ignoresSafeArea())
                .navigationDestination(for: Source.self) { SongsView(source: $0) }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { MiniPlayer() }
    }
}

// MARK: Início

struct HomeView: View {
    @Binding var tab: Int
    @ObservedObject private var lib = Library.shared
    @ObservedObject private var sync = Sync.shared

    private var greeting: String {
        switch Calendar.current.component(.hour, from: Date()) {
        case 6..<13: return "Bom dia"
        case 13..<20: return "Boa tarde"
        default: return "Boa noite"
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                HStack {
                    Text(greeting).font(.largeTitle.bold())
                    Spacer()
                    AddMenu()
                }
                if lib.songs.isEmpty {
                    EmptyLibrary()
                } else {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible())], spacing: 10) {
                        tile(.favourites, "heart.fill")
                        tile(.all, "music.note.list")
                        ForEach(lib.playlists.prefix(6)) { tile(.playlist($0.id), "music.note") }
                    }
                    if sync.busy {
                        Button { tab = 3 } label: { TransferSummary() }.buttonStyle(.plain)
                    }
                    shelf("Ouvidas recentemente", lib.resolve(lib.recent))
                    shelf("Adicionadas recentemente", Array(lib.songs.sorted { $0.added > $1.added }.prefix(20)))
                }
            }
            .padding(16)
        }
        .background(alignment: .top) {
            LinearGradient(colors: [Theme.accent2.opacity(0.45), .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: 300).ignoresSafeArea()
        }
        .toolbar(.hidden, for: .navigationBar)
    }

    private func tile(_ source: Source, _ symbol: String) -> some View {
        NavigationLink(value: source) {
            HStack(spacing: 10) {
                Cover(id: lib.cover(source), symbol: symbol, size: 56, radius: 0)
                Text(lib.title(source)).font(.subheadline.bold()).lineLimit(2).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .background(Theme.card)
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func shelf(_ title: String, _ songs: [Song]) -> some View {
        if !songs.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text(title).font(.title2.bold())
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(Array(songs.enumerated()), id: \.element.id) { i, song in
                            Button { Player.shared.play(songs, at: i) } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Cover(id: song.id, size: 136, radius: 10)
                                    Text(song.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                                    Text(song.artist).font(.caption).foregroundColor(Theme.soft).lineLimit(1)
                                }
                                .frame(width: 136, alignment: .leading)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }
}

struct EmptyLibrary: View {
    @ObservedObject private var lib = Library.shared

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "music.note.house.fill").font(.system(size: 52)).foregroundColor(Theme.accent)
            if lib.scanning || lib.importing > 0 {
                ProgressView()
                Text("A ler as tuas músicas… \(lib.scanned)").font(.headline)
            } else {
                Text("Ainda não tens músicas").font(.title3.bold())
                Text("Carrega em + para escolher várias de uma vez. No PC, abre Dispositivos Apple > iPhone > Ficheiros > Musica e arrasta a pasta toda.")
                    .font(.subheadline).foregroundColor(Theme.soft).multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(28)
        .background(Theme.card)
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }
}

struct AddMenu: View {
    @State private var importing = false
    @State private var naming = false
    @State private var name = ""

    var body: some View {
        Menu {
            Button { importing = true } label: { Label("Adicionar músicas", systemImage: "music.note") }
            Button { name = ""; naming = true } label: { Label("Nova playlist", systemImage: "text.badge.plus") }
        } label: {
            Image(systemName: "plus").font(.title3.bold()).foregroundColor(.white).frame(width: 44, height: 44)
        }
        .accessibilityLabel("Adicionar")
        .fileImporter(isPresented: $importing, allowedContentTypes: [.audio], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { Library.shared.importFiles(urls) }
        }
        .alert("Nova playlist", isPresented: $naming) {
            TextField("Nome", text: $name)
            Button("Cancelar", role: .cancel) {}
            Button("Criar") { Library.shared.createPlaylist(name) }
        }
    }
}

// MARK: Pesquisar e Biblioteca

struct SearchView: View {
    @ObservedObject private var lib = Library.shared
    @State private var text = ""

    var body: some View {
        let found = lib.search(text)
        List {
            if text.isEmpty {
                Section {
                    ForEach(lib.artists, id: \.name) { ArtistRow(name: $0.name, count: $0.count) }
                } header: { Text("Artistas").font(.headline).foregroundColor(.white) }
            } else if found.isEmpty {
                Text("Nada encontrado para “\(text)”").foregroundColor(Theme.soft).listRowBackground(Color.clear)
            } else {
                ForEach(Array(found.enumerated()), id: \.element.id) { i, song in
                    SongRow(song: song) { Player.shared.play(found, at: i) }
                }
            }
        }
        .plain()
        .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: "Músicas, artistas ou álbuns")
        .navigationTitle("Pesquisar")
    }
}

struct ArtistRow: View {
    let name: String
    let count: Int

    var body: some View {
        NavigationLink(value: Source.artist(name)) {
            HStack(spacing: 12) {
                Cover(id: name, symbol: "person.fill", size: 50, radius: 25)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).lineLimit(1)
                    Text(Format.songs(count)).font(.caption).foregroundColor(Theme.soft)
                }
            }
        }
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }
}

struct LibraryView: View {
    @ObservedObject private var lib = Library.shared
    @State private var section = 0

    var body: some View {
        List {
            HStack(spacing: 8) {
                chip("Playlists", 0)
                chip("Músicas", 1)
                chip("Artistas", 2)
            }
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            if lib.scanning && lib.scanned > 0 {
                HStack(spacing: 10) { ProgressView(); Text("A ler músicas novas… \(lib.scanned)").foregroundColor(Theme.soft) }
                    .listRowBackground(Color.clear)
            }
            switch section {
            case 0:
                collection(.favourites, "heart.fill")
                collection(.all, "music.note.list")
                ForEach(lib.playlists) { list in
                    collection(.playlist(list.id), "music.note")
                        .swipeActions { Button("Apagar", role: .destructive) { lib.deletePlaylist(list.id) } }
                }
            case 1:
                ForEach(Array(lib.songs.enumerated()), id: \.element.id) { i, song in
                    SongRow(song: song) { Player.shared.play(lib.songs, at: i) }
                }
            default:
                ForEach(lib.artists, id: \.name) { ArtistRow(name: $0.name, count: $0.count) }
            }
        }
        .plain()
        .navigationTitle("Biblioteca")
        .toolbar { AddMenu() }
    }

    private func chip(_ name: String, _ value: Int) -> some View {
        Button(name) { section = value }
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 16).padding(.vertical, 9)
            .foregroundColor(section == value ? .black : .white)
            .background(Capsule().fill(section == value ? Theme.accent : Theme.card))
            .buttonStyle(.plain)
    }

    private func collection(_ source: Source, _ symbol: String) -> some View {
        NavigationLink(value: source) {
            HStack(spacing: 12) {
                Cover(id: lib.cover(source), symbol: symbol, size: 60)
                VStack(alignment: .leading, spacing: 3) {
                    Text(lib.title(source)).font(.headline).lineLimit(1)
                    WatchCount(source: source)
                }
            }
        }
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }
}

struct WatchCount: View {
    let source: Source
    @ObservedObject private var sync = Sync.shared

    var body: some View {
        let songs = Library.shared.songs(in: source)
        let there = songs.filter { sync.onWatch.contains($0.id) }.count
        HStack(spacing: 5) {
            Text(Format.songs(songs.count))
            if !songs.isEmpty {
                Text("•")
                Image(systemName: "applewatch")
                Text(there == songs.count ? "todas" : "\(there)")
            }
        }
        .font(.caption)
        .foregroundColor(there == songs.count && there > 0 ? Theme.good : Theme.soft)
    }
}

extension View {
    func plain() -> some View {
        listStyle(.plain).scrollContentBackground(.hidden).background(Theme.bg)
    }
}
