import AVFoundation
import MediaPlayer
import UIKit

enum RepeatMode: Int { case off, all, one }

final class Player: NSObject, ObservableObject, AVAudioPlayerDelegate {
    static let shared = Player()

    @Published private(set) var queue: [Song] = []
    @Published private(set) var index = 0
    @Published private(set) var playing = false
    @Published private(set) var time: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var shuffle = false
    @Published var repeatMode = RepeatMode.off
    @Published var error: String?
    /// Só no relógio: true = altifalante, false = auscultadores Bluetooth.
    @Published var speaker = false {
        didSet { if oldValue != speaker { unload() } }
    }

    var onPlay: ((Song) -> Void)?
    var current: Song? { queue.indices.contains(index) ? queue[index] : nil }

    private var source: [Song] = []
    private var audio: AVAudioPlayer?
    private var timer: Timer?

    override private init() {
        super.init()
        let remote = MPRemoteCommandCenter.shared()
        func on(_ command: MPRemoteCommand, _ action: @escaping (Player) -> Void) {
            command.addTarget { [weak self] _ in
                DispatchQueue.main.async { if let self { action(self) } }
                return .success
            }
        }
        on(remote.playCommand) { $0.resume() }
        on(remote.pauseCommand) { $0.pause() }
        on(remote.togglePlayPauseCommand) { $0.toggle() }
        on(remote.nextTrackCommand) { $0.next() }
        on(remote.previousTrackCommand) { $0.previous() }
        remote.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            DispatchQueue.main.async { self?.seek(event.positionTime) }
            return .success
        }
        let center = NotificationCenter.default
        center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            if type == AVAudioSession.InterruptionType.began.rawValue { self?.pause() }
        }
        center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            let reason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            if reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue { self?.pause() }
        }
    }

    // MARK: Fila

    func play(_ songs: [Song], at start: Int = 0, shuffled: Bool? = nil) {
        guard songs.indices.contains(start) else { return }
        if let shuffled { shuffle = shuffled }
        source = songs
        if shuffle {
            let first = shuffled == true ? Int.random(in: songs.indices) : start
            var rest = songs
            let chosen = rest.remove(at: first)
            queue = [chosen] + rest.shuffled()
            index = 0
        } else {
            queue = songs
            index = start
        }
        load()
    }

    func toggleShuffle() {
        shuffle.toggle()
        guard let now = current else { return }
        if shuffle {
            queue = [now] + source.filter { $0.id != now.id }.shuffled()
            index = 0
        } else {
            queue = source
            index = source.firstIndex { $0.id == now.id } ?? 0
        }
    }

    func cycleRepeat() { repeatMode = RepeatMode(rawValue: (repeatMode.rawValue + 1) % 3) ?? .off }

    func jump(to i: Int) {
        guard queue.indices.contains(i) else { return }
        index = i
        load()
    }

    func next(automatic: Bool = false) {
        guard !queue.isEmpty else { return }
        if automatic && repeatMode == .one { return load() }
        if index + 1 < queue.count {
            index += 1
            load()
        } else if repeatMode == .all || !automatic {
            index = 0
            load()
        } else {
            seek(0)
            pause()
        }
    }

    func previous() {
        guard !queue.isEmpty else { return }
        if time > 4 { return seek(0) }
        index = index > 0 ? index - 1 : queue.count - 1
        load()
    }

    func forget(_ ids: Set<String>) {
        guard !queue.isEmpty else { return }
        source.removeAll { ids.contains($0.id) }
        if let now = current, ids.contains(now.id) {
            unload()
            queue = []
            index = 0
        } else {
            let now = current
            queue.removeAll { ids.contains($0.id) }
            index = queue.firstIndex { $0.id == now?.id } ?? 0
        }
    }

    // MARK: Som

    func toggle() { playing ? pause() : resume() }

    func resume() {
        guard let audio else {
            if current != nil { load() }
            return
        }
        playing = audio.play()
        tick(playing)
        info()
    }

    func pause() {
        audio?.pause()
        playing = false
        tick(false)
        info()
    }

    func seek(_ to: Double) {
        audio?.currentTime = max(0, min(to, duration))
        time = audio?.currentTime ?? 0
        info()
    }

    private func unload() {
        audio?.stop()
        audio = nil
        playing = false
        time = 0
        tick(false)
    }

    private func load() {
        unload()
        error = nil
        guard let song = current else { return }
        duration = song.duration
        activate { [weak self] in
            guard let self, self.current?.id == song.id else { return }
            do {
                let p = try AVAudioPlayer(contentsOf: song.url)
                p.delegate = self
                p.prepareToPlay()
                self.audio = p
                self.duration = p.duration
                self.resume()
                self.onPlay?(song)
            } catch {
                self.error = "Não consegui abrir “\(song.title)”"
            }
        }
    }

    #if os(watchOS)
    /// O altifalante não aceita a política "longFormAudio" dos auscultadores:
    /// fecha a sessão antiga e tenta as categorias que o relógio permite.
    private func startSpeaker(_ session: AVAudioSession, _ done: @escaping () -> Void) {
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
        var why: [String] = []
        for category in [AVAudioSession.Category.playback, .soloAmbient, .ambient] {
            do {
                try session.setCategory(category, mode: .default, policy: .default, options: [])
                try session.setActive(true)
                return done()
            } catch {
                why.append("\((error as NSError).code)")
            }
        }
        try? session.setCategory(.playback, mode: .default, policy: .default, options: [])
        session.activate(options: []) { ok, error in
            DispatchQueue.main.async {
                if ok { return done() }
                if let error { why.append("\((error as NSError).code)") }
                self.error = "O relógio não deixou usar o altifalante. Fecha outras apps com som e tenta de novo. (códigos \(why.joined(separator: ", ")))"
            }
        }
    }
    #endif

    private func activate(_ done: @escaping () -> Void) {
        let session = AVAudioSession.sharedInstance()
        do {
            #if os(watchOS)
            if !speaker {
                // Mostra a escolha de auscultadores e permite tocar em segundo plano.
                try session.setCategory(.playback, mode: .default, policy: .longFormAudio)
                session.activate(options: []) { ok, _ in
                    DispatchQueue.main.async {
                        if ok { done() } else { self.error = "Liga os auscultadores ou escolhe Altifalante" }
                    }
                }
                return
            }
            return startSpeaker(session, done)
            #endif
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)
            done()
        } catch {
            self.error = "O som não arrancou: \(error.localizedDescription)"
        }
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        DispatchQueue.main.async { self.next(automatic: true) }
    }

    private func tick(_ on: Bool) {
        timer?.invalidate()
        timer = nil
        guard on else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self, let audio = self.audio else { return }
            self.time = audio.currentTime
        }
    }

    private func info() {
        guard let song = current, let audio else { return }
        var now: [String: Any] = [
            MPMediaItemPropertyTitle: song.title,
            MPMediaItemPropertyArtist: song.artist,
            MPMediaItemPropertyAlbumTitle: song.album,
            MPMediaItemPropertyPlaybackDuration: audio.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: audio.currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: playing ? 1.0 : 0.0
        ]
        if let image = ArtCache.image(song.id) {
            now[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = now
    }
}
