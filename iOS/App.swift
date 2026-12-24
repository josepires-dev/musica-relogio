import SwiftUI
import UniformTypeIdentifiers
import WatchConnectivity

@main
struct MusicaApp: App {
    @StateObject private var link = Link()
    var body: some Scene {
        WindowGroup { ContentView().environmentObject(link) }
    }
}

final class Link: NSObject, ObservableObject, WCSessionDelegate {
    @Published var status = ""

    override init() {
        super.init()
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    func send(_ url: URL) {
        let s = WCSession.default
        guard s.activationState == .activated, s.isWatchAppInstalled else {
            status = "App do relógio não encontrada"
            return
        }
        s.transferFile(url, metadata: ["name": url.lastPathComponent])
        status = "A enviar \(url.lastPathComponent)…"
    }

    func session(_ session: WCSession, didFinish transfer: WCSessionFileTransfer, error: Error?) {
        DispatchQueue.main.async {
            self.status = error?.localizedDescription ?? "Enviada para o relógio"
        }
    }
    func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {}
    func sessionDidBecomeInactive(_ session: WCSession) {}
    func sessionDidDeactivate(_ session: WCSession) { session.activate() }
}

struct ContentView: View {
    @ObservedObject private var player = Player.shared
    @EnvironmentObject private var link: Link
    @State private var importing = false

    var body: some View {
        NavigationStack {
            List {
                ForEach(player.tracks, id: \.self) { url in
                    HStack {
                        Button(url.deletingPathExtension().lastPathComponent) { player.play(url) }
                            .foregroundColor(url == player.current ? .accentColor : .primary)
                        Spacer()
                        Button { link.send(url) } label: { Image(systemName: "applewatch") }
                    }
                    .buttonStyle(.borderless)
                }
                .onDelete { player.delete(at: $0) }
            }
            .navigationTitle("Música")
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                player.reload()
            }
            .toolbar {
                Button { importing = true } label: { Image(systemName: "plus") }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 8) {
                    Text(player.error ?? link.status).font(.footnote)
                    HStack(spacing: 48) {
                        Button { player.skip(-1) } label: { Image(systemName: "backward.fill") }
                        Button { player.toggle() } label: { Image(systemName: player.playing ? "pause.fill" : "play.fill") }
                        Button { player.skip(1) } label: { Image(systemName: "forward.fill") }
                    }
                    .font(.title)
                }
                .frame(maxWidth: .infinity)
                .padding()
                .background(.bar)
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.audio], allowsMultipleSelection: true) { result in
                guard case .success(let urls) = result else { return }
                for url in urls {
                    let access = url.startAccessingSecurityScopedResource()
                    let dest = Player.folder.appendingPathComponent(url.lastPathComponent)
                    try? FileManager.default.copyItem(at: url, to: dest)
                    if access { url.stopAccessingSecurityScopedResource() }
                }
                player.reload()
            }
        }
    }
}
