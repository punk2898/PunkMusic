import Foundation
import AVFoundation
import Combine

/// 搜索结果（来自 yt-dlp 的元数据查询，不下载）
struct SearchResult: Identifiable, Sendable {
    let id: String        // video id
    let title: String
    let channel: String
    let durationString: String
    let viewCount: Int
    let thumbnailURL: URL?
}

enum DownloadState { case idle, downloading, done, failed }

/// 获取层：调用 yt-dlp（搜索 → 下载到曲库文件夹，嵌标签与封面）
@MainActor
final class AcquireService: ObservableObject {
    @Published var results: [SearchResult] = []
    @Published var searching = false
    /// 外部（预设歌单的「搜一批」）注入的搜索词，⌘K 打开时取用
    @Published var pendingQuery: String?
    @Published var states: [String: DownloadState] = [:]
    @Published var errorMessage: String?

    private var searchTask: Process?

    /// app 自带的二进制目录（Resources/bin：yt-dlp + ffmpeg，用户零依赖）
    private nonisolated static var bundledBin: String? {
        guard let bin = Bundle.main.resourcePath.map({ $0 + "/bin" }),
              FileManager.default.isExecutableFile(atPath: bin + "/yt-dlp") else { return nil }
        return bin
    }

    private nonisolated static let brewPaths = ["/opt/homebrew/bin/yt-dlp", "/usr/local/bin/yt-dlp"]
    nonisolated static var ytdlp: String? {
        if let bin = bundledBin { return bin + "/yt-dlp" }
        return brewPaths.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private nonisolated static func makeProcess(_ args: [String]) -> Process? {
        guard let tool = ytdlp else { return nil }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        // 自带 ffmpeg 时显式指路（-x / 嵌元数据 / 转封面都靠它）
        if let bin = bundledBin, FileManager.default.isExecutableFile(atPath: bin + "/ffmpeg") {
            p.arguments = ["--ffmpeg-location", bin] + args
        } else {
            p.arguments = args
        }
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:" + (env["PATH"] ?? "")
        p.environment = env
        return p
    }

    func search(_ query: String) {
        searchTask?.terminate()
        let q = query.trimmingCharacters(in: .whitespaces)
        guard q.count >= 2 else {
            results = []
            return
        }
        searching = true
        guard let p = Self.makeProcess([
            "-j", "--flat-playlist", "--no-warnings", "ytsearch8:\(q)",
        ]) else {
            searching = false
            errorMessage = "找不到 yt-dlp（brew install yt-dlp）"
            return
        }
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = Pipe()
        searchTask = p
        p.terminationHandler = { [weak self] proc in
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            Task { @MainActor in
                guard let self, self.searchTask === proc else { return }
                self.searching = false
                var parsed: [SearchResult] = []
                for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
                    guard let d = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                          let r = Self.parseResult(d) else { continue }
                    parsed.append(r)
                }
                self.results = parsed
            }
        }
        try? p.run()
    }

    private nonisolated static func parseResult(_ d: [String: Any]) -> SearchResult? {
        guard let vid = d["id"] as? String,
              let title = d["title"] as? String else { return nil }
        let dur = (d["duration"] as? Double) ?? 0
        return SearchResult(
            id: vid,
            title: title,
            channel: (d["channel"] as? String)
                ?? (d["uploader"] as? String) ?? "",
            durationString: dur > 0
                ? String(format: "%d:%02d", Int(dur) / 60, Int(dur) % 60)
                : "",
            viewCount: (d["view_count"] as? Int) ?? 0,
            thumbnailURL: (d["thumbnails"] as? [[String: Any]])?
                .last.flatMap { $0["url"] as? String }
                .flatMap(URL.init(string:))
        )
    }

    // MARK: 推荐 —— 从私藏里随机挑一首，拉它的 YouTube Mix 电台（相似歌）

    @Published var recommendations: [SearchResult] = []
    @Published var recommending = false
    @Published var seedTitle = ""

    func recommend(seed chosen: Track? = nil) {
        guard !recommending else { return }
        let tracks = LibraryStore.shared.tracks
        guard !tracks.isEmpty else { return }
        // 指定种子优先；否则随机（换一批时尽量换个种子）
        var pool = tracks
        if tracks.count > 1 {
            pool.removeAll { $0.displayTitle == seedTitle }
        }
        guard let seed = chosen ?? pool.randomElement() ?? tracks.randomElement() else { return }
        seedTitle = seed.displayTitle
        recommending = true
        let query = "\(seed.displayTitle) \(seed.displayArtist)"
        let localTitles = tracks.map { $0.displayTitle.lowercased() }
        Task.detached {
            var recs: [SearchResult] = []
            if let first = Self.jsonLines([
                "-j", "--flat-playlist", "--no-warnings", "ytsearch1:\(query)",
            ]).first, let vid = first["id"] as? String {
                let mix = Self.jsonLines([
                    "-j", "--flat-playlist", "--no-warnings", "--playlist-end", "26",
                    "https://www.youtube.com/watch?v=\(vid)&list=RD\(vid)",
                ])
                for d in mix {
                    guard let r = Self.parseResult(d), r.id != vid else { continue }
                    let low = r.title.lowercased()
                    // 已经在私藏里的不再推
                    if localTitles.contains(where: { low.contains($0) || $0.contains(low) }) {
                        continue
                    }
                    recs.append(r)
                }
            }
            let picked = Array(recs.shuffled().prefix(10))
            await MainActor.run { [weak self] in
                self?.recommendations = picked
                self?.recommending = false
            }
        }
    }

    /// 同步跑 yt-dlp，返回输出行（只在后台线程调用）
    private nonisolated static func rawLines(_ args: [String]) -> [String] {
        guard let p = makeProcess(args) else { return [] }
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = Pipe()
        do { try p.run() } catch { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
            .split(separator: "\n")
            .map(String.init)
    }

    /// 同步跑 yt-dlp，按行解析 JSON（只在后台线程调用）
    private nonisolated static func jsonLines(_ args: [String]) -> [[String: Any]] {
        rawLines(args).compactMap {
            try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
        }
    }

    // MARK: 试听 —— 拿流媒体直链，直接交给底部主播放器（有进度、可暂停）

    @Published var previewingID: String?
    @Published var previewLoadingID: String?
    /// 发现页正在试听的榜单行（"歌名|歌手"）
    @Published var chartPreviewKey: String?
    @Published var chartPreviewLoading: String?
    private var previewTrackURL: URL?
    private var currentWatcher: AnyCancellable?

    /// 发现页一键试听：自动搜音源（优先 6 分半以内的，避开加长版 MV）再走试听
    func previewChart(name: String, artist: String) {
        let key = "\(name)|\(artist)"
        // 正在播这行 → 暂停/继续
        if chartPreviewKey == key, previewingID != nil {
            PlayerController.shared.toggle()
            return
        }
        // 正在加载这行 → 取消
        if chartPreviewLoading == key {
            chartPreviewLoading = nil
            return
        }
        chartPreviewLoading = key
        Task.detached {
            let dicts = Self.jsonLines([
                "-j", "--flat-playlist", "--no-warnings", "ytsearch3:\(name) \(artist)",
            ])
            var pick: SearchResult?
            for d in dicts {
                guard let r = Self.parseResult(d) else { continue }
                if pick == nil { pick = r }
                let dur = (d["duration"] as? Double) ?? 0
                if dur > 0, dur <= 390 { pick = r; break }
            }
            let found = pick
            await MainActor.run { [weak self] in
                guard let self, self.chartPreviewLoading == key else { return }
                self.chartPreviewLoading = nil
                guard let found else {
                    self.errorMessage = "没搜到这首歌的音源"
                    return
                }
                self.togglePreview(found, chartKey: key)
            }
        }
    }

    func togglePreview(_ item: SearchResult, chartKey: String? = nil) {
        chartPreviewKey = chartKey
        // 正在试听这首 → 暂停 / 继续
        if previewingID == item.id {
            PlayerController.shared.toggle()
            return
        }
        // 正在加载这首 → 取消
        if previewLoadingID == item.id {
            previewLoadingID = nil
            return
        }
        previewLoadingID = item.id
        let id = item.id
        let title = item.title
        let channel = item.channel
        Task.detached {
            // YouTube 直链对裸 AVPlayer 返回 403，只能先拉到本地临时缓存再播
            let dir = FileManager.default.temporaryDirectory
                .appendingPathComponent("punk-preview", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let file = dir.appendingPathComponent("\(id).m4a")
            if !FileManager.default.fileExists(atPath: file.path) {
                _ = Self.rawLines([
                    "-f", "140/bestaudio[ext=m4a]",   // AAC，AVPlayer 直接可播，不转码
                    "--no-warnings", "-o", file.path,
                    "https://www.youtube.com/watch?v=\(id)",
                ])
            }
            await MainActor.run { [weak self] in
                guard let self, self.previewLoadingID == id else { return }
                self.previewLoadingID = nil
                guard FileManager.default.fileExists(atPath: file.path) else {
                    self.errorMessage = "试听源获取失败，可能需要 brew upgrade yt-dlp"
                    return
                }
                // 走主播放器：底部播放条出现，进度 / 暂停 / 音量都能用
                let t = Track(id: file, title: title, artist: channel,
                              album: "试听", genre: "", addedAt: Date())
                PlayerController.shared.play(t, queue: [t], artwork: nil)
                self.previewingID = id
                self.previewTrackURL = file
                self.watchCurrent()
            }
        }
    }

    /// 主播放器切到别的歌时，清掉试听状态
    private func watchCurrent() {
        guard currentWatcher == nil else { return }
        currentWatcher = PlayerController.shared.$current.sink { [weak self] t in
            guard let self, let u = self.previewTrackURL else { return }
            if t?.id != u {
                self.previewingID = nil
                self.previewTrackURL = nil
                self.chartPreviewKey = nil
            }
        }
    }

    /// 关闭搜索浮层时只清加载状态；试听继续在底部播放条里走
    func stopPreview() {
        previewLoadingID = nil
    }

    func download(_ item: SearchResult) {
        states[item.id] = .downloading
        guard let p = Self.makeProcess([
            "-x", "--audio-format", "m4a",
            "--embed-metadata", "--embed-thumbnail", "--no-warnings",
            "-o", LibraryStore.musicDir.path + "/%(artist,channel|Unknown)s - %(title)s.%(ext)s",
            "https://www.youtube.com/watch?v=\(item.id)",
        ]) else {
            states[item.id] = .failed
            return
        }
        p.standardOutput = Pipe()
        let errPipe = Pipe()
        p.standardError = errPipe
        p.terminationHandler = { [weak self] proc in
            Task { @MainActor in
                if proc.terminationStatus == 0 {
                    self?.states[item.id] = .done
                } else {
                    self?.states[item.id] = .failed
                    let err = String(
                        decoding: errPipe.fileHandleForReading.readDataToEndOfFile(),
                        as: UTF8.self
                    )
                    self?.errorMessage = err.split(separator: "\n").last.map(String.init) ?? "下载失败"
                }
            }
        }
        try? p.run()
    }
}
