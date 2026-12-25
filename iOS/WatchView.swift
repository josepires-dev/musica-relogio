import SwiftUI

struct ProgressLine: View {
    let value: Double
    var height: CGFloat = 8

    var body: some View {
        GeometryReader { box in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.14))
                Capsule().fill(LinearGradient(colors: [Theme.accent, Theme.accent2], startPoint: .leading, endPoint: .trailing))
                    .frame(width: max(height, box.size.width * min(1, max(0, value))))
            }
        }
        .frame(height: height)
        .animation(.linear(duration: 0.8), value: value)
        .accessibilityValue("\(Int(value * 100)) por cento")
    }
}

/// Resumo do envio: percentagem, quantas faltam, tempo e velocidade.
struct TransferSummary: View {
    @ObservedObject private var sync = Sync.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("A enviar para o relógio").font(.headline)
                Spacer()
                Text("\(Int(sync.fraction * 100))%").font(.title2.bold().monospacedDigit()).foregroundColor(Theme.accent)
            }
            ProgressLine(value: sync.fraction)
            HStack {
                Text("\(sync.done) de \(sync.total)")
                Spacer()
                Text(time)
            }
            .font(.subheadline.monospacedDigit()).foregroundColor(Theme.soft)
        }
        .padding(16)
        .background(Theme.card)
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    private var time: String {
        if let left = sync.secondsLeft { return "Faltam \(Format.left(left))" }
        return sync.problem == nil ? "A calcular o tempo…" : "Em pausa"
    }
}

struct WatchView: View {
    @ObservedObject private var sync = Sync.shared
    @ObservedObject private var lib = Library.shared
    @State private var cancelling = false
    @State private var emptying = false

    var body: some View {
        let queue = lib.resolve(sync.queue)
        let failed = lib.songs.filter { sync.failed[$0.id] != nil }
        let there = lib.songs.filter { sync.onWatch.contains($0.id) }
        let missing = lib.songs.filter { sync.state($0.id) == .none }
        List {
            Group {
                status(there.count)
                if let problem = sync.problem { warning(problem) }
                if sync.busy { sending }
                if !missing.isEmpty { sendAll(missing) }
                Picker("Qualidade no relógio", selection: $sync.quality) {
                    ForEach(Quality.allCases) { Text($0.name).tag($0) }
                }
                .padding(.vertical, 6)
            }
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)

            if !failed.isEmpty {
                Section {
                    ForEach(failed) { SongRow(song: $0) {} }
                } header: {
                    title("Falharam", failed.count) { Button("Tentar de novo") { sync.retryFailed() } }
                }
            }
            if !queue.isEmpty {
                Section {
                    ForEach(queue) { SongRow(song: $0) {} }
                } header: { title("Na fila", queue.count) { EmptyView() } }
            }
            if !there.isEmpty {
                Section {
                    ForEach(Array(there.enumerated()), id: \.element.id) { i, song in
                        SongRow(song: song) { Player.shared.play(there, at: i) }
                            .swipeActions { Button("Tirar", role: .destructive) { sync.remove([song.id]) } }
                    }
                } header: {
                    title("No relógio", there.count) { Button("Tirar todas") { emptying = true } }
                }
            }
        }
        .plain()
        .navigationTitle("Relógio")
        .refreshable { sync.refresh() }
        .confirmationDialog("Cancelar o envio das músicas que faltam?", isPresented: $cancelling, titleVisibility: .visible) {
            Button("Cancelar envio", role: .destructive) { sync.cancelAll() }
            Button("Continuar a enviar", role: .cancel) {}
        }
        .confirmationDialog("Tirar todas as músicas do relógio? Continuam no iPhone.", isPresented: $emptying, titleVisibility: .visible) {
            Button("Tirar todas", role: .destructive) { sync.remove(sync.onWatch) }
        }
    }

    private func status(_ count: Int) -> some View {
        HStack(spacing: 14) {
            Image(systemName: "applewatch").font(.system(size: 34)).foregroundColor(Theme.accent)
            VStack(alignment: .leading, spacing: 3) {
                Text("\(count) de \(lib.songs.count) no relógio").font(.headline)
                if let free = sync.watchFree, free > 0 {
                    Text("\(Format.size(free)) livres").font(.subheadline).foregroundColor(Theme.soft)
                }
            }
        }
    }

    private func warning(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill").font(.subheadline.weight(.semibold)).foregroundColor(Theme.bad)
    }

    private var sending: some View {
        VStack(alignment: .leading, spacing: 12) {
            TransferSummary()
            if let id = sync.sendingNow, let song = lib.song(id) {
                let p = sync.progress[id] ?? 0
                HStack(spacing: 12) {
                    Cover(id: id, size: 44)
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(song.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                            Spacer()
                            Text("\(Int(p * 100))%").font(.caption.monospacedDigit()).foregroundColor(Theme.soft)
                        }
                        ProgressLine(value: p, height: 4)
                    }
                }
            }
            HStack {
                if sync.speed > 0 { Text("\(Format.size(sync.leftBytes)) em falta • \(Int(sync.speed / 1000)) KB/s") }
                Spacer()
                Button("Cancelar") { cancelling = true }.foregroundColor(Theme.bad).buttonStyle(.plain)
            }
            .font(.caption).foregroundColor(Theme.soft)
            Text("Mais rápido com o relógio no carregador, ao lado do iPhone, e a app aberta.").font(.caption).foregroundColor(Theme.soft)
        }
        .padding(.vertical, 4)
    }

    private func sendAll(_ missing: [Song]) -> some View {
        Button { sync.send(missing) } label: {
            Label(missing.count == lib.songs.count ? "Enviar tudo (\(missing.count))" : "Enviar as \(missing.count) em falta", systemImage: "applewatch.radiowaves.left.and.right")
                .font(.headline).foregroundColor(.black).frame(maxWidth: .infinity).padding(.vertical, 14)
                .background(Capsule().fill(Theme.accent))
        }
        .buttonStyle(.plain)
    }

    private func title<Extra: View>(_ text: String, _ count: Int, @ViewBuilder extra: () -> Extra) -> some View {
        HStack {
            Text("\(text) • \(count)").font(.headline).foregroundColor(.white)
            Spacer()
            extra().font(.subheadline)
        }
        .textCase(nil)
    }
}
