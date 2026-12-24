import AVFoundation
import MediaPlayer

final class Player: NSObject, ObservableObject, AVAudioPlayerDelegate {
    static let shared = Player()

    @Published var tracks: [URL] = []
    @Published var current: URL?
    @Published var playing = false
    @Published var error: String?
    /// Só no relógio: true = altifalante, false = auscultadores Bluetooth.
    @Published var speaker = false {
        didSet { if oldValue != speaker { stop() } }
    }

    private var audio: AVAudioPlayer?
    static let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]

    override private init() {
        super.init()
        reload()
        let remote = MPRemoteCommandCenter.shared()
        remote.playCommand.addTarget { [weak self] _ in self?.resume(); return .success }
        remote.pauseCommand.addTarget { [weak self] _ in self?.pause(); return .success }
        remote.nextTrackCommand.addTarget { [weak self] _ in self?.skip(1); return .success }
        remote.previousTrackCommand.addTarget { [weak self] _ in self?.skip(-1); return .success }
    }

    func reload() {
        let types = ["mp3", "m4a", "aac", "wav", "aiff", "flac"]
        let files = (try? FileManager.default.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: nil)) ?? []
        tracks = files.filter { types.contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    func delete(at offsets: IndexSet) {
        for i in offsets {
            if tracks[i] == current { stop() }
            try? FileManager.default.removeItem(at: tracks[i])
        }
        reload()
    }

    func play(_ url: URL) {
        stop()
        current = url
        start { [weak self] in
            guard let self, self.current == url else { return }
            do {
                let p = try AVAudioPlayer(contentsOf: url)
                p.delegate = self
                self.audio = p
                self.resume()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func start(_ done: @escaping () -> Void) {
        let session = AVAudioSession.sharedInstance()
        error = nil
        do {
            #if os(watchOS)
            if !speaker {
                // Abre a escolha de auscultadores e permite tocar em segundo plano.
                try session.setCategory(.playback, mode: .default, policy: .longFormAudio)
                session.activate(options: []) { ok, err in
                    DispatchQueue.main.async {
                        if ok { done() } else { self.error = err?.localizedDescription ?? "Sem auscultadores" }
                    }
                }
                return
            }
            #endif
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)
            done()
        } catch {
            self.error = error.localizedDescription
        }
    }

    func toggle() { playing ? pause() : resume() }

    func resume() {
        guard let audio else { return }
        playing = audio.play()
        info()
    }

    func pause() {
        audio?.pause()
        playing = false
        info()
    }

    func stop() {
        audio?.stop()
        audio = nil
        current = nil
        playing = false
    }

    func skip(_ step: Int) {
        guard let current, let i = tracks.firstIndex(of: current) else { return }
        play(tracks[(i + step + tracks.count) % tracks.count])
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        DispatchQueue.main.async { self.skip(1) }
    }

    private func info() {
        guard let current, let audio else { return }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: current.deletingPathExtension().lastPathComponent,
            MPMediaItemPropertyPlaybackDuration: audio.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: audio.currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: playing ? 1.0 : 0.0
        ]
    }
}
