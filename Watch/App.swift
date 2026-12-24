import SwiftUI
import WatchKit
import WatchConnectivity

@main
struct MusicaWatchApp: App {
    private let receiver = Receiver()
    var body: some Scene {
        WindowGroup { ContentView() }
    }
}

final class Receiver: NSObject, WCSessionDelegate {
    override init() {
        super.init()
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    func session(_ session: WCSession, didReceive file: WCSessionFile) {
        let name = file.metadata?["name"] as? String ?? file.fileURL.lastPathComponent
        let dest = Player.folder.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: dest)
        try? FileManager.default.moveItem(at: file.fileURL, to: dest)
        DispatchQueue.main.async { Player.shared.reload() }
    }

    func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {}
}

struct ContentView: View {
    @ObservedObject private var player = Player.shared

    var body: some View {
        NavigationStack {
            List {
                Toggle("Altifalante", isOn: $player.speaker)
                if let error = player.error {
                    Text(error).font(.footnote).foregroundColor(.red)
                }
                if player.current != nil {
                    Button(player.playing ? "Pausa" : "Tocar") { player.toggle() }
                    Button("Seguinte") { player.skip(1) }
                    NavigationLink("Volume") { NowPlayingView() }
                }
                ForEach(player.tracks, id: \.self) { url in
                    Button(url.deletingPathExtension().lastPathComponent) { player.play(url) }
                }
                .onDelete { player.delete(at: $0) }
                if player.tracks.isEmpty {
                    Text("Envia músicas pelo iPhone").font(.footnote)
                }
            }
            .navigationTitle("Música")
        }
    }
}
