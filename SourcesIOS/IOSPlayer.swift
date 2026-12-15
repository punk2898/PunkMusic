import Foundation
import AVFoundation
import MediaPlayer
import UIKit

/// 播放器：AVPlayer + 锁屏/控制中心「正在播放」+ 后台播放
@MainActor
final class IOSPlayer: ObservableObject {
    static let shared = IOSPlayer()

    @Published var current: IOSTrack?
    @Published var isPlaying = false
    @Published var progress: Double = 0
    @Published var duration: Double = 0

    private let player = AVPlayer()
    private var queue: [IOSTrack] = []
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var artwork: UIImage?

    init() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default)
        try? session.setActive(true)
        setupRemoteCommands()

        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main
        ) { [weak self] time in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.progress = time.seconds
                if let d = self.player.currentItem?.duration.seconds, d.isFinite {
                    self.duration = d
                }
                self.pushElapsed()
            }
        }
    }

    func play(_ track: IOSTrack, queue list: [IOSTrack], artwork image: UIImage?) {
        guard !track.downloading else { return }
        queue = list.filter { !$0.downloading }
        artwork = image
        current = track
        progress = 0
        duration = 0

        if let end = endObserver { NotificationCenter.default.removeObserver(end) }
        let item = AVPlayerItem(url: track.id)
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.skip(1) }
        }
        player.replaceCurrentItem(with: item)
        player.play()
        isPlaying = true
        pushNowPlaying()
    }

    func toggle() {
        guard current != nil else { return }
        if isPlaying { player.pause() } else { player.play() }
        isPlaying.toggle()
        pushElapsed(force: true)
    }

    func skip(_ delta: Int) {
        guard let cur = current,
              let idx = queue.firstIndex(of: cur) else { return }
        let next = ((idx + delta) % queue.count + queue.count) % queue.count
        guard queue.indices.contains(next) else { return }
        let track = queue[next]
        play(track, queue: queue, artwork: IOSLibrary.shared.artworks[track.id])
    }

    func seek(to seconds: Double) {
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600))
        progress = seconds
        pushElapsed(force: true)
    }

    // MARK: 正在播放（锁屏 / 控制中心）

    private var lastPushedSecond = -1

    private func pushNowPlaying() {
        guard let track = current else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.displayTitle,
            MPMediaItemPropertyArtist: track.displayArtist,
            MPMediaItemPropertyAlbumTitle: track.album.simplifiedCN,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: progress,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        if duration.isFinite, duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        }
        if let img = artwork {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: img.size) { _ in img }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        lastPushedSecond = -1
    }

    private func pushElapsed(force: Bool = false) {
        let second = Int(progress)
        guard force || second != lastPushedSecond else { return }
        lastPushedSecond = second
        var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = progress
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? 1.0 : 0.0
        if duration.isFinite, duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func setupRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                if self?.isPlaying == false { self?.toggle() }
            }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                if self?.isPlaying == true { self?.toggle() }
            }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.toggle() }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.skip(1) }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.skip(-1) }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let e = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            Task { @MainActor [weak self] in self?.seek(to: e.positionTime) }
            return .success
        }
    }
}

// MARK: - 歌词（读 Mac 版同款缓存，没有就在线拉 LRCLIB）

struct IOSLyricLine: Identifiable, Equatable {
    let id = UUID()
    let time: Double
    let text: String
    static func == (l: IOSLyricLine, r: IOSLyricLine) -> Bool { l.id == r.id }
}

enum IOSLyrics {
    static func lyrics(for track: IOSTrack) async -> [IOSLyricLine] {
        let library = await MainActor.run { IOSLibrary.shared.libraryURL }
        // 1) Mac 版写下的缓存：曲库/.lyrics/<文件名>.lrc
        if let lib = library {
            let cache = lib.appendingPathComponent(".lyrics", isDirectory: true)
                .appendingPathComponent(track.id.deletingPathExtension().lastPathComponent + ".lrc")
            if let raw = try? String(contentsOf: cache, encoding: .utf8) {
                return parse(raw)
            }
            // 缓存可能还在云上没下载
            let placeholder = lib.appendingPathComponent(".lyrics", isDirectory: true)
                .appendingPathComponent("." + track.id.deletingPathExtension().lastPathComponent + ".lrc.icloud")
            if FileManager.default.fileExists(atPath: placeholder.path) {
                try? FileManager.default.startDownloadingUbiquitousItem(at: placeholder)
            }
        }
        // 2) 在线拉（LRCLIB 免费无 key）
        guard let raw = await fetch(track: track) else { return [] }
        if let lib = library {
            let dir = lib.appendingPathComponent(".lyrics", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? raw.write(
                to: dir.appendingPathComponent(track.id.deletingPathExtension().lastPathComponent + ".lrc"),
                atomically: true, encoding: .utf8
            )
        }
        return parse(raw)
    }

    private static func fetch(track: IOSTrack) async -> String? {
        var comps = URLComponents(string: "https://lrclib.net/api/get")!
        comps.queryItems = [
            URLQueryItem(name: "track_name", value: track.displayTitle),
            URLQueryItem(name: "artist_name", value: track.displayArtist),
        ]
        if let synced = await request(comps), !synced.isEmpty { return synced }
        var search = URLComponents(string: "https://lrclib.net/api/search")!
        search.queryItems = [URLQueryItem(
            name: "q", value: "\(track.displayTitle) \(track.displayArtist)"
        )]
        return await request(search)
    }

    private static func request(_ comps: URLComponents) async -> String? {
        guard let url = comps.url else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 10)
        req.setValue("PunkMusic iOS", forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let synced = obj["syncedLyrics"] as? String { return synced }
        if let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            for item in list {
                if let synced = item["syncedLyrics"] as? String, !synced.isEmpty { return synced }
            }
        }
        return nil
    }

    static func parse(_ raw: String) -> [IOSLyricLine] {
        var out: [IOSLyricLine] = []
        let regex = try! NSRegularExpression(pattern: "\\[(\\d+):(\\d+)(?:\\.(\\d+))?\\]")
        for line in raw.components(separatedBy: .newlines) {
            let ns = line as NSString
            let matches = regex.matches(in: line, range: NSRange(location: 0, length: ns.length))
            guard !matches.isEmpty else { continue }
            let text = ns.substring(from: matches.last!.range.location + matches.last!.range.length)
                .trimmingCharacters(in: .whitespaces)
            for m in matches {
                let min = Double(ns.substring(with: m.range(at: 1))) ?? 0
                let sec = Double(ns.substring(with: m.range(at: 2))) ?? 0
                var frac = 0.0
                if m.range(at: 3).location != NSNotFound {
                    let s = ns.substring(with: m.range(at: 3))
                    frac = (Double(s) ?? 0) / pow(10, Double(s.count))
                }
                out.append(IOSLyricLine(time: min * 60 + sec + frac, text: text))
            }
        }
        return out.sorted { $0.time < $1.time }
    }
}
