import Foundation
import AVFoundation
import MediaPlayer
import AppKit

/// 高频播放进度单独一个对象：只有进度条/歌词这类需要跳动的小视图观察它。
/// 若挂在 PlayerController 上，每 0.25s 的 tick 会重绘整面封面墙，
/// 正打开的右键菜单会被反复刷新（表现为菜单闪烁、无法选中）。
@MainActor
final class PlaybackClock: ObservableObject {
    @Published var progress: Double = 0
    @Published var duration: Double = 0
}

/// 播放控制：AVPlayer + 系统「正在播放」集成（控制中心 / 媒体键）
@MainActor
final class PlayerController: ObservableObject {
    static let shared = PlayerController()

    @Published var current: Track?
    @Published var isPlaying = false
    let clock = PlaybackClock()
    var progress: Double { clock.progress }
    var duration: Double { clock.duration }
    @Published var volume: Float = 1 {
        didSet { player.volume = volume }
    }

    private let player = AVPlayer()
    private var queue: [Track] = []
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    /// 详情页正在放视频：切歌时音乐只装载不出声，由视频接着播
    var videoOnStage = false

    init() {
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.25, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            Task { @MainActor in
                guard let self else { return }
                self.clock.progress = time.seconds
                if let d = self.player.currentItem?.duration.seconds, d.isFinite {
                    self.clock.duration = d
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
        saveHistory()
    }

    private func saveHistory() {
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
        clock.progress = 0
        clock.duration = 0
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
        pushNowPlayingInfo(track: track, artwork: artwork)
        if videoOnStage {
            player.pause()
            if isPlaying { isPlaying = false }
            MPNowPlayingInfoCenter.default().playbackState = .paused
        } else {
            player.play()
            isPlaying = true
        }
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
        guard let (next, list) = neighbor(dir) else { return }
        play(next, queue: list, artwork: LibraryStore.shared.artworks[next.id])
    }

    /// 队列里的上一首 / 下一首。只有一首的队列（试听、某歌手仅一首）接到整个曲库，免得原地循环
    func neighbor(_ dir: Int) -> (track: Track, queue: [Track])? {
        guard let cur = current else { return nil }
        let list = queue.count > 1 && queue.contains(cur) ? queue : LibraryStore.shared.tracks
        guard !list.isEmpty else { return nil }
        let n = list.count
        let start = list.firstIndex(of: cur) ?? (dir > 0 ? -1 : 0)
        for step in 1...n {
            let t = list[((start + dir * step) % n + n) % n]
            // 播放期间可能被删掉的文件直接跳过，不然会卡在一首放不出来的歌上
            if FileManager.default.fileExists(atPath: t.id.path) { return (t, list) }
        }
        return nil
    }

    /// 「整理」改了文件名：队列和最近播放跟着换成新文件
    func renamed(from old: URL, to new: URL) {
        queue = queue.map { t in
            guard t.id == old else { return t }
            return Track(id: new, title: t.title, artist: t.artist, album: t.album,
                         genre: t.genre, addedAt: t.addedAt)
        }
        if let i = history.firstIndex(of: old.lastPathComponent) {
            history[i] = new.lastPathComponent
            saveHistory()
        }
    }

    func seek(to ratio: Double) {
        guard duration.isFinite, duration > 0 else { return }
        player.seek(to: CMTime(seconds: ratio * duration, preferredTimescale: 600))
        lastPushedSecond = -1   // 让下一个 tick 立即同步系统进度
    }

    func seek(toSeconds s: Double) {
        player.seek(to: CMTime(seconds: max(0, s), preferredTimescale: 600))
        lastPushedSecond = -1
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
    /// 以某首歌为种子找相似（带 Track），RootView 打开 ⌘K 并定向推荐
    static let punkFindSimilar = Notification.Name("punkFindSimilar")
    /// 打开 ⌘K 并直接搜索（带 String 关键词）
    static let punkSearch = Notification.Name("punkSearch")
}
