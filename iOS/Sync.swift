import AVFoundation
import SwiftUI
import UIKit
import WatchConnectivity

enum SendState: Equatable {
    case none, waiting, preparing, sending(Double), failed(String), onWatch
}

enum Quality: Int, CaseIterable, Identifiable {
    case fastest = 96, fast = 128, high = 192, original = 0
    var id: Int { rawValue }
    var name: String {
        switch self {
        case .fastest: return "Mais rápido (96 kbps)"
        case .fast: return "Rápido (128 kbps)"
        case .high: return "Alta qualidade (192 kbps)"
        case .original: return "Original (mais lento)"
        }
    }
}

/// Fila de envio para o relógio: prepara, envia, mede, repete em caso de erro.
final class Sync: NSObject, ObservableObject, WCSessionDelegate {
    static let shared = Sync()

    @Published private(set) var onWatch: Set<String>
    @Published private(set) var waiting: [String]
    @Published private(set) var preparing: String?
    @Published private(set) var progress: [String: Double] = [:]
    @Published private(set) var failed: [String: String] = [:]
    @Published private(set) var total: Int
    @Published private(set) var done: Int
    @Published private(set) var speed: Double = 0
    @Published private(set) var watchFree: Double?
    @Published private(set) var problem: String?
    @Published var quality: Quality {
        didSet { UserDefaults.standard.set(quality.rawValue, forKey: "qualidade") }
    }

    private var transfers: [String: WCSessionFileTransfer] = [:]
    private var order: [String] = []
    private var sizes: [String: Double] = [:]
    private var attempts: [String: Int] = [:]
    private var cancelled: Set<String> = []
    private var sentAt: [String: Date] = [:]
    private var doneBytes: Double = 0
    private var samples: [(at: Date, bytes: Double)] = []
    private var timer: Timer?
    private var background = UIBackgroundTaskIdentifier.invalid

    private struct Saved: Codable { var onWatch: [String]; var waiting: [String]; var total: Int; var done: Int }

    override private init() {
        let saved = Disk.load(Saved.self, "envio") ?? Saved(onWatch: [], waiting: [], total: 0, done: 0)
        onWatch = Set(saved.onWatch)
        waiting = saved.waiting
        total = saved.total
        done = saved.done
        quality = Quality(rawValue: UserDefaults.standard.object(forKey: "qualidade") as? Int ?? 128) ?? .fast
        super.init()
        guard WCSession.isSupported() else { problem = "Este iPhone não suporta Apple Watch"; return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    private func save() {
        // O que está em preparação volta à fila se a app fechar a meio.
        let queue = (preparing.map { [$0] } ?? []) + waiting
        Disk.save(Saved(onWatch: Array(onWatch), waiting: queue, total: total, done: done), "envio")
    }

    // MARK: Estado

    func state(_ id: String) -> SendState {
        if let p = progress[id] { return p > 0 ? .sending(p) : .waiting }
        if preparing == id { return .preparing }
        if waiting.contains(id) { return .waiting }
        if let why = failed[id] { return .failed(why) }
        return onWatch.contains(id) ? .onWatch : .none
    }

    var busy: Bool { !waiting.isEmpty || preparing != nil || !progress.isEmpty }
    /// Ordem de envio: primeiro o que já saiu, depois o que falta.
    var queue: [String] { order.filter { progress[$0] != nil } + (preparing.map { [$0] } ?? []) + waiting }
    var sendingNow: String? { order.first { (progress[$0] ?? 0) > 0 } ?? order.first { progress[$0] != nil } }

    private var sentBytes: Double { doneBytes + progress.reduce(0) { $0 + $1.value * size($1.key) } }
    var leftBytes: Double {
        progress.reduce(0) { $0 + (1 - $1.value) * size($1.key) }
            + waiting.reduce(0) { $0 + size($1) } + (preparing.map(size) ?? 0)
    }
    var fraction: Double {
        guard total > 0 else { return 0 }
        return min(1, (Double(done) + progress.values.reduce(0, +)) / Double(total))
    }
    /// Segundos que faltam, pela velocidade medida nos últimos 2 minutos.
    var secondsLeft: Double? { speed > 500 ? leftBytes / speed : nil }

    private func size(_ id: String) -> Double {
        if let known = sizes[id] { return known }
        guard let song = Library.shared.song(id) else { return 0 }
        let original = Double(song.bytes)
        return quality == .original ? original : min(original, song.duration * Double(quality.rawValue) * 125)
    }

    // MARK: Enviar

    func send(_ songs: [Song]) {
        let queued = Set(queue)
        let new = songs.map(\.id).filter { !queued.contains($0) && !onWatch.contains($0) }
        guard !new.isEmpty else { return pushLists() }
        if !busy { startBatch() }
        for id in new { failed[id] = nil; attempts[id] = 0; cancelled.remove(id) }
        waiting += new
        total += new.count
        save()
        pushLists()
        pump()
    }

    func retryFailed() { send(Library.shared.resolve(Array(failed.keys))) }
    func clearFailed() { failed = [:] }

    func cancelAll() {
        waiting = []
        for (id, transfer) in transfers { cancelled.insert(id); transfer.cancel() }
        if let preparing { cancelled.insert(preparing) }
        transfers = [:]
        progress = [:]
        order = []
        total = done
        save()
        refreshTimer()
    }

    func remove(_ ids: Set<String>) {
        guard ready() else { return }
        WCSession.default.transferUserInfo(["remove": Array(ids)])
        onWatch.subtract(ids)
        for id in ids { sentAt[id] = nil }
        save()
    }

    private func startBatch() {
        total = 0
        done = 0
        doneBytes = 0
        samples = []
        speed = 0
    }

    @discardableResult
    private func ready() -> Bool {
        let s = WCSession.default
        #if DEBUG
        if demo { return false }
        #endif
        if s.activationState != .activated { problem = "A ligar ao relógio…"; return false }
        if !s.isPaired { problem = "Nenhum Apple Watch emparelhado"; return false }
        if !s.isWatchAppInstalled { problem = "A app Musica não está instalada no relógio"; return false }
        problem = nil
        return true
    }

    private func pump() {
        refreshTimer()
        guard preparing == nil, ready(), let id = waiting.first else { return }
        waiting.removeFirst()
        guard let song = Library.shared.song(id) else { total = max(done, total - 1); return pump() }
        preparing = id
        save()
        let quality = self.quality
        Task { @MainActor in
            let file = await Converter.prepare(song, quality: quality)
            self.preparing = nil
            if self.cancelled.remove(id) == nil { self.hand(song, file) } else { self.clean(id) }
            self.save()
            self.pump()
        }
    }

    private func hand(_ song: Song, _ file: URL) {
        var copy = song
        copy.file = song.id + "." + file.pathExtension
        copy.bytes = ((try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? NSNumber)?.int64Value ?? 0
        var meta: [String: Any] = ["id": song.id, "old": (song.file as NSString).lastPathComponent]
        if let data = try? JSONEncoder().encode(copy) { meta["song"] = data }
        if let art = ArtCache.image(song.id), let jpeg = Library.shrink(art, to: 200).jpegData(compressionQuality: 0.6), jpeg.count < 40_000 {
            meta["art"] = jpeg
        }
        sizes[song.id] = Double(copy.bytes)
        transfers[song.id] = WCSession.default.transferFile(file, metadata: meta)
        order.append(song.id)
        progress[song.id] = 0
        refreshTimer()
    }

    private func clean(_ id: String) {
        for ext in ["m4a"] { try? FileManager.default.removeItem(at: Paths.outbox.appendingPathComponent(id + "." + ext)) }
    }

    private func finished(_ id: String, _ error: Error?) {
        let mine = transfers.removeValue(forKey: id) != nil
        progress[id] = nil
        order.removeAll { $0 == id }
        if error == nil {
            done = min(total, done + 1)
            doneBytes += size(id)
            onWatch.insert(id)
            sentAt[id] = Date()
            failed[id] = nil
            clean(id)
        } else if cancelled.remove(id) != nil || !mine {
            clean(id)
        } else {
            let tries = (attempts[id] ?? 0) + 1
            attempts[id] = tries
            let (text, again) = Self.explain(error!)
            if again && tries < 4 {
                waiting.append(id)
            } else {
                failed[id] = text
                total = max(done, total - 1)
                clean(id)
            }
        }
        save()
        pump()
    }

    private static func explain(_ error: Error) -> (String, Bool) {
        guard let code = (error as? WCError)?.code else { return (error.localizedDescription, true) }
        switch code {
        case .insufficientSpace: return ("O relógio está sem espaço", false)
        case .watchAppNotInstalled: return ("A app não está instalada no relógio", false)
        case .deviceNotPaired: return ("Relógio não emparelhado", false)
        case .transferTimedOut: return ("O relógio demorou demasiado a responder", true)
        case .fileAccessDenied: return ("Não consegui ler o ficheiro", false)
        case .notReachable: return ("Relógio fora de alcance", true)
        default: return ("Falhou o envio (código \(code.rawValue))", true)
        }
    }

    // MARK: Medição

    private func refreshTimer() {
        if busy, timer == nil {
            background = UIApplication.shared.beginBackgroundTask { [weak self] in self?.endBackground() }
            timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.measure() }
        } else if !busy, timer != nil {
            timer?.invalidate()
            timer = nil
            speed = 0
            endBackground()
        }
    }

    private func endBackground() {
        guard background != .invalid else { return }
        UIApplication.shared.endBackgroundTask(background)
        background = .invalid
    }

    private func measure() {
        for (id, t) in transfers {
            let p = t.progress.fractionCompleted
            if p.isFinite, abs((progress[id] ?? 0) - p) > 0.001 { progress[id] = min(1, max(0, p)) }
        }
        let now = Date()
        samples.append((now, sentBytes))
        samples.removeAll { now.timeIntervalSince($0.at) > 120 }
        if let first = samples.first, now.timeIntervalSince(first.at) >= 8 {
            speed = max(0, (sentBytes - first.bytes) / now.timeIntervalSince(first.at))
        }
        if preparing == nil, !waiting.isEmpty { pump() }
    }

    // MARK: Listas para o relógio

    func pushLists() {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated, WCSession.default.isWatchAppInstalled else { return }
        guard let lists = try? JSONEncoder().encode(Library.shared.playlists) else { return }
        try? WCSession.default.updateApplicationContext([
            "lists": lists, "favourites": Library.shared.favourites, "t": Date().timeIntervalSince1970
        ])
    }

    private func inventory(_ info: [String: Any]) {
        guard let have = info["have"] as? [String] else { return }
        let at = Date(timeIntervalSince1970: info["t"] as? Double ?? 0)
        // O que foi entregue depois deste relatório ainda conta como enviado.
        onWatch = Set(have).union(sentAt.filter { $0.value > at }.keys)
        watchFree = info["free"] as? Double
        save()
    }

    func refresh() {
        ready()
        if WCSession.default.isReachable {
            WCSession.default.sendMessage(["report": true], replyHandler: { reply in
                DispatchQueue.main.async { self.inventory(reply) }
            }, errorHandler: nil)
        }
        pump()
    }

    // MARK: WCSessionDelegate

    func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        let outstanding = session.outstandingFileTransfers
        let context = session.receivedApplicationContext
        DispatchQueue.main.async {
            for t in outstanding {
                guard let id = t.file.metadata?["id"] as? String, self.transfers[id] == nil else { continue }
                self.transfers[id] = t
                self.order.append(id)
                self.progress[id] = t.progress.fractionCompleted
                self.waiting.removeAll { $0 == id }
            }
            if !self.busy { self.startBatch() }
            self.total = max(self.total, self.done + self.queue.count)
            self.inventory(context)
            self.pushLists()
            self.refresh()
        }
    }

    func session(_ session: WCSession, didFinish transfer: WCSessionFileTransfer, error: Error?) {
        guard let id = transfer.file.metadata?["id"] as? String else { return }
        DispatchQueue.main.async { self.finished(id, error) }
    }

    func session(_ session: WCSession, didReceiveApplicationContext context: [String: Any]) {
        DispatchQueue.main.async { self.inventory(context) }
    }

    func sessionWatchStateDidChange(_ session: WCSession) { DispatchQueue.main.async { self.pushLists(); self.refresh() } }
    func sessionReachabilityDidChange(_ session: WCSession) { DispatchQueue.main.async { self.refresh() } }
    func sessionDidBecomeInactive(_ session: WCSession) {}
    func sessionDidDeactivate(_ session: WCSession) { session.activate() }

    // MARK: Ensaio (só para tirar imagens dos ecrãs no simulador)

    #if DEBUG
    private var demo = false

    func startDemo() {
        demo = true
        let ids = Library.shared.songs.map(\.id)
        guard ids.count > 9 else { return }
        onWatch = Set(ids.prefix(4))
        order = [ids[4]]
        progress = [ids[4]: 0.62]
        waiting = Array(ids[6...])
        failed = [ids[5]: "Relógio fora de alcance"]
        total = ids.count - 1
        done = 4
        speed = 310_000
        for id in ids { sizes[id] = 3_600_000 }
        watchFree = 11_400_000_000
        problem = nil
    }
    #endif
}

/// Comprime as músicas para AAC, para seguirem mais depressa para o relógio.
enum Converter {
    static func prepare(_ song: Song, quality: Quality) async -> URL {
        let target = quality.rawValue * 1000
        guard quality != .original, song.duration > 1 else { return song.url }
        let current = Double(song.bytes) * 8 / song.duration
        if current < Double(target) * 1.2 { return song.url }
        let out = Paths.outbox.appendingPathComponent(song.id + ".m4a")
        try? FileManager.default.removeItem(at: out)
        do {
            try await convert(song.url, to: out, bitrate: target)
            return out
        } catch {
            try? FileManager.default.removeItem(at: out)
            return song.url
        }
    }

    static func convert(_ source: URL, to out: URL, bitrate: Int) async throws {
        let asset = AVURLAsset(url: source)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw CocoaError(.fileReadCorruptFile) }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false
        ])
        let writer = try AVAssetWriter(outputURL: out, fileType: .m4a)
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: bitrate
        ])
        input.expectsMediaDataInRealTime = false
        guard reader.canAdd(output), writer.canAdd(input) else { throw CocoaError(.featureUnsupported) }
        reader.add(output)
        writer.add(input)
        guard reader.startReading(), writer.startWriting() else { throw reader.error ?? writer.error ?? CocoaError(.fileReadUnknown) }
        writer.startSession(atSourceTime: .zero)
        let queue = DispatchQueue(label: "converter")
        await withCheckedContinuation { (finished: CheckedContinuation<Void, Never>) in
            input.requestMediaDataWhenReady(on: queue) {
                while input.isReadyForMoreMediaData {
                    if let buffer = output.copyNextSampleBuffer(), input.append(buffer) { continue }
                    input.markAsFinished()
                    finished.resume()
                    return
                }
            }
        }
        await writer.finishWriting()
        guard reader.status == .completed, writer.status == .completed else {
            throw reader.error ?? writer.error ?? CocoaError(.fileWriteUnknown)
        }
    }
}
