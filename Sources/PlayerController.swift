import Foundation
import AVFoundation
import MediaPlayer
import AppKit

/// 播放控制：AVPlayer + 系统「正在播放」集成（控制中心 / 媒体键）
@MainActor
final class PlayerController: ObservableObject {
    static let shared = PlayerController()

    @Published var current: Track?
    @Published var isPlaying = false
    @Published var progress: Double = 0
    @Published var duration: Double = 0
    @Published var volume: Float = 1 {
        didSet { player.volume = volume }
    }

    private let player = AVPlayer()
    private var queue: [Track] = []
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?

    init() {
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.25, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            Task { @MainActor in
                guard let self else { return }
                self.progress = time.seconds
                if let d = self.player.currentItem?.duration.seconds, d.isFinite {
                    self.duration = d
                }
                self.pushNowPlayingElapsed()
            }
        }
        setupRemoteCommands()
        loadHistory()
    }

    /// 最近播放（文件名，最新在后，供本地推荐用）
    @Published private(set) var history: [String] = []
    private static let historyURL = LibraryStore.musicDir.appendingPathComponent(".history.json")

    private func record(_ track: Track) {
        guard track.id.isFileURL, !track.isPreview else { return }   // 试听不进历史
        let name = track.id.lastPathComponent
        if history.last == name { return }
        history.removeAll { $0 == name }
        history.append(name)
        if history.count > 50 { history.removeFirst(history.count - 50) }
        if let d = try? JSONEncoder().encode(history) {
            try? d.write(to: Self.historyURL)
        }
    }

    func loadHistory() {
        // iCloud 目录上的读取可能阻塞等授权，不能在主线程做
        let url = Self.historyURL
        Task.detached(priority: .utility) { [weak self] in
            guard let d = try? Data(contentsOf: url),
                  let h = try? JSONDecoder().decode([String].self, from: d) else { return }
            await MainActor.run { self?.history = h }
        }
    }

    func play(_ track: Track, queue list: [Track], artwork: NSImage?) {
        queue = list
        current = track
        record(track)
        if let end = endObserver { NotificationCenter.default.removeObserver(end) }
        let item = AVPlayerItem(url: track.id)
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.skip(1) }
        }
        player.replaceCurrentItem(with: item)
        player.play()
        isPlaying = true
        pushNowPlayingInfo(track: track, artwork: artwork)
    }

    func toggle() {
        guard player.currentItem != nil else { return }
        if isPlaying { player.pause() } else { player.play() }
        isPlaying.toggle()
        // 同步系统「正在播放」状态（rate 字段缺失会导致控制中心不认）
        var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? 1.0 : 0.0
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = progress
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused
    }

    func skip(_ dir: Int) {
        guard let cur = current, !queue.isEmpty,
              let idx = queue.firstIndex(of: cur) else { return }
        let next = queue[(idx + dir + queue.count) % queue.count]
        NotificationCenter.default.post(name: .punkPlayRequest, object: next)
    }

    func seek(to ratio: Double) {
        guard duration.isFinite, duration > 0 else { return }
        player.seek(to: CMTime(seconds: ratio * duration, preferredTimescale: 600))
        lastPushedSecond = -1   // 让下一个 tick 立即同步系统进度
    }

    // MARK: 系统集成

    private func setupRemoteCommands() {
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in if self?.isPlaying == false { self?.toggle() } }
            return .success
        }
        c.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in if self?.isPlaying == true { self?.toggle() } }
            return .success
        }
        c.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.toggle() }
            return .success
        }
        c.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.skip(1) }
            return .success
        }
        c.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.skip(-1) }
            return .success
        }
        c.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let e = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            Task { @MainActor in
                guard let self, self.duration > 0 else { return }
                self.seek(to: e.positionTime / self.duration)
            }
            return .success
        }
    }

    private func pushNowPlayingInfo(track: Track, artwork: NSImage?) {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.displayTitle,
            MPMediaItemPropertyArtist: track.displayArtist,
            MPMediaItemPropertyAlbumTitle: track.album,
            MPNowPlayingInfoPropertyPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: 0.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        if duration.isFinite, duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        }
        if let img = artwork {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: img.size) { _ in img }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = .playing
    }

    private var lastPushedSecond = -1
    private func pushNowPlayingElapsed() {
        // 每秒推一次就够；高频整字典重写会让控制中心忽略/抖动
        let sec = Int(progress)
        guard sec != lastPushedSecond else { return }
        lastPushedSecond = sec
        guard var info = MPNowPlayingInfoCenter.default().nowPlayingInfo else { return }
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = progress
        info[MPMediaItemPropertyPlaybackDuration] = duration
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? 1.0 : 0.0
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}

extension Notification.Name {
    /// 播放请求（带 Track），由 RootView 统一处理以便携带封面与队列
    static let punkPlayRequest = Notification.Name("punkPlayRequest")
    /// 以某首歌为种子找相似（带 Track），RootView 打开 ⌘K 并定向推荐
    static let punkFindSimilar = Notification.Name("punkFindSimilar")
    /// 打开 ⌘K 并直接搜索（带 String 关键词）
    static let punkSearch = Notification.Name("punkSearch")
}
