import SwiftUI

/// Sinal ao lado de cada música: onde está em relação ao relógio.
struct StateIcon: View {
    let state: SendState

    var body: some View {
        switch state {
        case .none:
            EmptyView()
        case .waiting:
            Image(systemName: "clock").foregroundColor(Theme.soft).accessibilityLabel("Na fila")
        case .preparing:
            ProgressView().controlSize(.small).accessibilityLabel("A preparar")
        case .sending(let p):
            HStack(spacing: 5) {
                Text("\(Int(p * 100))%").font(.caption2.monospacedDigit().bold())
                ZStack {
                    Circle().stroke(Color.white.opacity(0.18), lineWidth: 3)
                    Circle().trim(from: 0, to: p).stroke(Theme.accent, style: StrokeStyle(lineWidth: 3, lineCap: .round)).rotationEffect(.degrees(-90))
                }
                .frame(width: 18, height: 18)
            }
            .foregroundColor(Theme.accent)
        case .failed:
            Image(systemName: "exclamationmark.circle.fill").foregroundColor(Theme.bad).accessibilityLabel("Falhou")
        case .onWatch:
            Image(systemName: "checkmark.applewatch").foregroundColor(Theme.good).accessibilityLabel("No relógio")
        }
    }
}

struct SongRow: View {
    let song: Song
    var playlist: String?
    var selected: Bool?
    let tap: () -> Void

    @ObservedObject private var sync = Sync.shared
    @ObservedObject private var player = Player.shared
    @ObservedObject private var lib = Library.shared
    @State private var naming = false
    @State private var deleting = false
    @State private var name = ""

    var body: some View {
        let state = sync.state(song.id)
        HStack(spacing: 12) {
            Button(action: tap) {
                HStack(spacing: 12) {
                    if let selected {
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle").font(.title3)
                            .foregroundColor(selected ? Theme.accent : Theme.soft)
                    }
                    Cover(id: song.id, size: 48)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(song.title).lineLimit(1).foregroundColor(player.current?.id == song.id ? Theme.accent : .white)
                        if case .failed(let why) = state {
                            Text(why).font(.caption).foregroundColor(Theme.bad).lineLimit(1)
                        } else {
                            Text(song.artist).font(.caption).foregroundColor(Theme.soft).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 4)
                    StateIcon(state: state)
                }
                .contentShape(Rectangle())
            }
            if selected == nil { menu(state) }
        }
        .buttonStyle(.plain)
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .alert("Nova playlist", isPresented: $naming) {
            TextField("Nome", text: $name)
            Button("Cancelar", role: .cancel) {}
            Button("Criar") { lib.createPlaylist(name, with: [song.id]) }
        }
        .confirmationDialog("Apagar “\(song.title)” do iPhone?", isPresented: $deleting, titleVisibility: .visible) {
            Button("Apagar", role: .destructive) { lib.delete([song.id]) }
        }
    }

    private func menu(_ state: SendState) -> some View {
        Menu {
            switch state {
            case .none, .failed:
                Button { sync.send([song]) } label: { Label("Enviar para o relógio", systemImage: "applewatch.radiowaves.left.and.right") }
            case .onWatch:
                Button { sync.remove([song.id]) } label: { Label("Tirar do relógio", systemImage: "applewatch.slash") }
            default: EmptyView()
            }
            Button { lib.toggleFavourite(song.id) } label: {
                Label(lib.isFavourite(song.id) ? "Tirar das favoritas" : "Pôr nas favoritas", systemImage: lib.isFavourite(song.id) ? "heart.slash" : "heart")
            }
            Menu("Adicionar a playlist") {
                Button { name = ""; naming = true } label: { Label("Nova playlist…", systemImage: "plus") }
                ForEach(lib.playlists) { list in Button(list.name) { lib.add([song.id], to: list.id) } }
            }
            if let playlist {
                Button { lib.remove([song.id], from: playlist) } label: { Label("Tirar desta playlist", systemImage: "minus.circle") }
            }
            Button(role: .destructive) { deleting = true } label: { Label("Apagar do iPhone", systemImage: "trash") }
        } label: {
            Image(systemName: "ellipsis").foregroundColor(Theme.soft).frame(width: 32, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel("Mais opções")
    }
}

struct SongsView: View {
    let source: Source
    @ObservedObject private var lib = Library.shared
    @ObservedObject private var sync = Sync.shared
    @ObservedObject private var player = Player.shared
    @Environment(\.dismiss) private var dismiss
    @State private var selecting = false
    @State private var chosen: Set<String> = []
    @State private var naming = false
    @State private var creating = false
    @State private var adding = false
    @State private var deleting = false
    @State private var name = ""

    private var playlist: String? { if case .playlist(let id) = source { return id } else { return nil } }

    var body: some View {
        let songs = lib.songs(in: source)
        List {
            header(songs)
            ForEach(Array(songs.enumerated()), id: \.element.id) { i, song in
                SongRow(song: song, playlist: playlist, selected: selecting ? chosen.contains(song.id) : nil) {
                    if !selecting { player.play(songs, at: i) }
                    else if chosen.remove(song.id) == nil { chosen.insert(song.id) }
                }
            }
            .onMove(perform: playlist == nil || selecting ? nil : { from, to in lib.move(in: playlist!, from: from, to: to) })
            if songs.isEmpty { hint }
        }
        .plain()
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar(songs) }
        .safeAreaInset(edge: .bottom) { if selecting { selectionBar(songs) } }
        .sheet(isPresented: $adding) { if let playlist { PickSongs(playlist: playlist) } }
        .alert("Mudar o nome", isPresented: $naming) {
            TextField("Nome", text: $name)
            Button("Cancelar", role: .cancel) {}
            Button("Guardar") { if let playlist { lib.rename(playlist, to: name) } }
        }
        .alert("Nova playlist", isPresented: $creating) {
            TextField("Nome", text: $name)
            Button("Cancelar", role: .cancel) {}
            Button("Criar") { lib.createPlaylist(name, with: ordered(songs)); endSelection() }
        }
        .confirmationDialog("Apagar \(Format.songs(chosen.count)) do iPhone?", isPresented: $deleting, titleVisibility: .visible) {
            Button("Apagar", role: .destructive) { lib.delete(chosen); endSelection() }
        }
    }

    private func ordered(_ songs: [Song]) -> [String] { songs.map(\.id).filter(chosen.contains) }
    private func endSelection() { selecting = false; chosen = [] }

    private var hint: some View {
        Text(playlist != nil ? "Carrega em “Adicionar músicas” para encher esta playlist." : source == .favourites ? "Toca no coração de uma música para a veres aqui." : "Sem músicas.")
            .foregroundColor(Theme.soft).frame(maxWidth: .infinity).multilineTextAlignment(.center).padding(.vertical, 24)
            .listRowBackground(Color.clear).listRowSeparator(.hidden)
    }

    private func header(_ songs: [Song]) -> some View {
        let cover = lib.cover(source)
        let missing = songs.filter { [.none, .failed("")].contains(kind(sync.state($0.id))) }
        let there = songs.filter { sync.onWatch.contains($0.id) }.count
        return VStack(spacing: 16) {
            Cover(id: cover, symbol: source == .favourites ? "heart.fill" : "music.note", size: 190, radius: 12)
                .shadow(color: .black.opacity(0.5), radius: 20, y: 10)
            VStack(alignment: .leading, spacing: 5) {
                Text(lib.title(source)).font(.title.bold()).lineLimit(2)
                Text("\(Format.songs(songs.count)) • \(Format.left(songs.reduce(0) { $0 + $1.duration }))").font(.subheadline).foregroundColor(Theme.soft)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 18) {
                sendButton(songs, missing: missing, there: there)
                Spacer()
                Button { player.play(songs, shuffled: true) } label: { Image(systemName: "shuffle").font(.title2).foregroundColor(.white).frame(width: 44, height: 44) }
                    .accessibilityLabel("Aleatório")
                Button { player.play(songs, shuffled: false) } label: {
                    Image(systemName: "play.fill").font(.title2).foregroundColor(.black).frame(width: 56, height: 56).background(Circle().fill(Theme.accent))
                }
                .accessibilityLabel("Tocar")
            }
            .disabled(songs.isEmpty)
            if playlist != nil {
                Button { adding = true } label: {
                    Label("Adicionar músicas", systemImage: "plus").font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity).padding(.vertical, 11)
                        .background(Theme.card).clipShape(Capsule())
                }
            }
        }
        .buttonStyle(.plain)
        .padding(.vertical, 8)
        .listRowBackground(LinearGradient(colors: [Color(hue: Theme.hue(cover), saturation: 0.6, brightness: 0.45), Theme.bg], startPoint: .top, endPoint: .bottom))
        .listRowSeparator(.hidden)
    }

    /// Ignora percentagens e textos, para comparar só o tipo de estado.
    private func kind(_ state: SendState) -> SendState {
        switch state {
        case .failed: return .failed("")
        case .sending: return .sending(0)
        default: return state
        }
    }

    private func sendButton(_ songs: [Song], missing: [Song], there: Int) -> some View {
        Button { sync.send(missing) } label: {
            HStack(spacing: 7) {
                Image(systemName: there == songs.count ? "checkmark.applewatch" : "applewatch.radiowaves.left.and.right")
                if there == songs.count { Text("No relógio") }
                else if missing.isEmpty { Text("A enviar • \(there)/\(songs.count)") }
                else { Text(there == 0 ? "Enviar tudo" : "Enviar \(missing.count) em falta") }
            }
            .font(.subheadline.weight(.semibold))
            .foregroundColor(there == songs.count && there > 0 ? Theme.good : .white)
            .padding(.horizontal, 15).padding(.vertical, 11)
            .overlay(Capsule().stroke(Color.white.opacity(0.35)))
        }
        .disabled(missing.isEmpty)
    }

    @ToolbarContentBuilder
    private func toolbar(_ songs: [Song]) -> some ToolbarContent {
        ToolbarItemGroup(placement: .navigationBarTrailing) {
            if selecting {
                Button(chosen.count == songs.count ? "Nenhuma" : "Todas") { chosen = chosen.count == songs.count ? [] : Set(songs.map(\.id)) }
                Button("OK") { endSelection() }
            } else {
                Button("Selecionar") { selecting = true }.disabled(songs.isEmpty)
                if let playlist {
                    Menu {
                        Button { name = lib.title(source); naming = true } label: { Label("Mudar o nome", systemImage: "pencil") }
                        Button(role: .destructive) { dismiss(); lib.deletePlaylist(playlist) } label: { Label("Apagar playlist", systemImage: "trash") }
                    } label: { Image(systemName: "ellipsis.circle") }
                }
            }
        }
    }

    private func selectionBar(_ songs: [Song]) -> some View {
        HStack {
            action("Enviar", "applewatch.radiowaves.left.and.right") { sync.send(lib.resolve(ordered(songs))); endSelection() }
            Menu {
                Button { name = ""; creating = true } label: { Label("Nova playlist…", systemImage: "plus") }
                ForEach(lib.playlists) { list in Button(list.name) { lib.add(ordered(songs), to: list.id); endSelection() } }
            } label: { label("Playlist", "text.badge.plus") }
            action("Tirar do relógio", "applewatch.slash") { sync.remove(chosen.intersection(sync.onWatch)); endSelection() }
            action("Apagar", "trash") { deleting = true }
        }
        .disabled(chosen.isEmpty)
        .padding(.vertical, 10)
        .background(Theme.card)
    }

    private func action(_ text: String, _ symbol: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) { label(text, symbol) }
    }

    private func label(_ text: String, _ symbol: String) -> some View {
        VStack(spacing: 4) { Image(systemName: symbol).font(.title3); Text(text).font(.caption2) }.frame(maxWidth: .infinity)
    }
}

struct PickSongs: View {
    let playlist: String
    @ObservedObject private var lib = Library.shared
    @Environment(\.dismiss) private var dismiss
    @State private var chosen: [String] = []
    @State private var text = ""

    var body: some View {
        let have = Set(lib.songs(in: .playlist(playlist)).map(\.id))
        let songs = (text.isEmpty ? lib.songs : lib.search(text)).filter { !have.contains($0.id) }
        NavigationStack {
            List(songs) { song in
                SongRow(song: song, selected: chosen.contains(song.id)) {
                    if let i = chosen.firstIndex(of: song.id) { chosen.remove(at: i) } else { chosen.append(song.id) }
                }
            }
            .plain()
            .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: "Procurar")
            .navigationTitle(chosen.isEmpty ? "Escolher músicas" : Format.songs(chosen.count))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Todas") { chosen = songs.map(\.id) }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Adicionar") { lib.add(chosen, to: playlist); dismiss() }.disabled(chosen.isEmpty)
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}

// MARK: Leitor

struct MiniPlayer: View {
    @ObservedObject private var player = Player.shared
    @State private var open = false

    var body: some View {
        if let song = player.current {
            VStack(spacing: 0) {
                HStack(spacing: 11) {
                    Cover(id: song.id, size: 42)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(song.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                        Text(player.error ?? song.artist).font(.caption).lineLimit(1).foregroundColor(player.error == nil ? Theme.soft : Theme.bad)
                    }
                    Spacer()
                    Button { player.toggle() } label: { Image(systemName: player.playing ? "pause.fill" : "play.fill").font(.title3).frame(width: 44, height: 44) }
                        .accessibilityLabel(player.playing ? "Pausa" : "Tocar")
                    Button { player.next() } label: { Image(systemName: "forward.fill").font(.title3).frame(width: 40, height: 44) }
                        .accessibilityLabel("Seguinte")
                }
                .padding(.horizontal, 8).padding(.vertical, 6)
                GeometryReader { box in
                    Rectangle().fill(Theme.accent).frame(width: box.size.width * min(1, player.time / max(player.duration, 1)))
                }
                .frame(height: 2)
            }
            .background(Theme.card)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .padding(.horizontal, 8).padding(.bottom, 6)
            .buttonStyle(.plain)
            .contentShape(Rectangle())
            .onTapGesture { open = true }
            .fullScreenCover(isPresented: $open) { PlayerView().preferredColorScheme(.dark) }
        }
    }
}

struct PlayerView: View {
    @ObservedObject private var player = Player.shared
    @ObservedObject private var lib = Library.shared
    @ObservedObject private var sync = Sync.shared
    @Environment(\.dismiss) private var dismiss
    @State private var dragging: Double?
    @State private var showQueue = false

    var body: some View {
        let song = player.current
        GeometryReader { box in
            VStack(spacing: 22) {
                HStack {
                    Button { dismiss() } label: { Image(systemName: "chevron.down").font(.title3.bold()).frame(width: 44, height: 44) }
                        .accessibilityLabel("Fechar")
                    Spacer()
                    Text("A tocar").font(.subheadline.bold())
                    Spacer()
                    Button { showQueue = true } label: { Image(systemName: "list.bullet").font(.title3).frame(width: 44, height: 44) }
                        .accessibilityLabel("A seguir")
                }
                Spacer(minLength: 0)
                Cover(id: song?.id ?? "", size: min(box.size.width - 48, box.size.height * 0.46), radius: 14)
                    .shadow(color: .black.opacity(0.5), radius: 24, y: 14)
                Spacer(minLength: 0)
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(song?.title ?? "Nada a tocar").font(.title2.bold()).lineLimit(1)
                        Text(player.error ?? song?.artist ?? "").foregroundColor(player.error == nil ? Theme.soft : Theme.bad).lineLimit(1)
                    }
                    Spacer()
                    if let song {
                        StateIcon(state: sync.state(song.id))
                        Button { lib.toggleFavourite(song.id) } label: {
                            Image(systemName: lib.isFavourite(song.id) ? "heart.fill" : "heart").font(.title2)
                                .foregroundColor(lib.isFavourite(song.id) ? Theme.accent : .white).frame(width: 44, height: 44)
                        }
                        .accessibilityLabel("Favorita")
                    }
                }
                VStack(spacing: 2) {
                    Slider(value: Binding(get: { dragging ?? min(player.time, max(player.duration, 1)) }, set: { dragging = $0 }), in: 0...max(player.duration, 1)) { editing in
                        if !editing, let to = dragging { player.seek(to); dragging = nil }
                    }
                    .tint(.white)
                    HStack {
                        Text(Format.clock(dragging ?? player.time))
                        Spacer()
                        Text("-" + Format.clock(max(0, player.duration - (dragging ?? player.time))))
                    }
                    .font(.caption.monospacedDigit()).foregroundColor(Theme.soft)
                }
                HStack {
                    Button { player.toggleShuffle() } label: { Image(systemName: "shuffle").font(.title3).foregroundColor(player.shuffle ? Theme.accent : .white).frame(width: 44, height: 44) }
                        .accessibilityLabel("Aleatório")
                    Spacer()
                    Button { player.previous() } label: { Image(systemName: "backward.end.fill").font(.title).frame(width: 50, height: 50) }
                        .accessibilityLabel("Anterior")
                    Spacer()
                    Button { player.toggle() } label: {
                        Image(systemName: player.playing ? "pause.fill" : "play.fill").font(.title).foregroundColor(.black).frame(width: 70, height: 70).background(Circle().fill(.white))
                    }
                    .accessibilityLabel(player.playing ? "Pausa" : "Tocar")
                    Spacer()
                    Button { player.next() } label: { Image(systemName: "forward.end.fill").font(.title).frame(width: 50, height: 50) }
                        .accessibilityLabel("Seguinte")
                    Spacer()
                    Button { player.cycleRepeat() } label: {
                        Image(systemName: player.repeatMode == .one ? "repeat.1" : "repeat").font(.title3).foregroundColor(player.repeatMode == .off ? .white : Theme.accent).frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Repetir")
                }
                .padding(.bottom, 16)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 24)
        }
        .background(
            LinearGradient(colors: [Color(hue: Theme.hue(song?.id ?? ""), saturation: 0.6, brightness: 0.5), Theme.bg], startPoint: .top, endPoint: .bottom).ignoresSafeArea()
        )
        .gesture(DragGesture(minimumDistance: 40).onEnded { if $0.translation.height > 120 { dismiss() } })
        .sheet(isPresented: $showQueue) { QueueView() }
    }
}

struct QueueView: View {
    @ObservedObject private var player = Player.shared

    var body: some View {
        NavigationStack {
            List(Array(player.queue.enumerated().dropFirst(player.index)), id: \.element.id) { i, song in
                SongRow(song: song, selected: nil) { player.jump(to: i) }
            }
            .plain()
            .navigationTitle("A seguir")
            .navigationBarTitleDisplayMode(.inline)
        }
        .preferredColorScheme(.dark)
    }
}
