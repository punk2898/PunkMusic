import Foundation
import AVFoundation

/// 一首歌对应的 YouTube 视频
struct VideoLink: Codable, Equatable, Sendable {
    var videoID: String
    /// 这首歌就是从这个视频下载来的：两边时间轴一致，可以互相同步进度
    var isOrigin: Bool
    /// 换成别的视频后仍记得来源，才能换得回去
    var originID: String?
}

struct VideoCandidate: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let channel: String
    let durationString: String
    let seconds: Double
}

enum YouTubeLink {
    /// ID 来自文件标签 / 搜索结果，会被拼进网页脚本，必须先过这一关
    static func validID(_ s: String) -> String? {
        s.range(of: "\\A[A-Za-z0-9_-]{11}\\z", options: .regularExpression) != nil ? s : nil
    }

    static func videoID(in link: String) -> String? {
        guard let comp = URLComponents(string: link.trimmingCharacters(in: .whitespacesAndNewlines)),
              let host = comp.host?.lowercased() else { return nil }
        if host == "youtu.be" {
            return validID(String(comp.path.dropFirst()))
        }
        guard host == "youtube.com" || host.hasSuffix(".youtube.com"), comp.path == "/watch" else {
            return nil
        }
        return comp.queryItems?.first { $0.name == "v" }?.value.flatMap(validID)
    }

    static func watchURL(_ id: String) -> URL? {
        URL(string: "https://www.youtube.com/watch?v=\(id)")
    }

    static func searchURL(_ query: String) -> URL? {
        var comp = URLComponents(string: "https://www.youtube.com/results")
        comp?.queryItems = [URLQueryItem(name: "search_query", value: query)]
        return comp?.url
    }
}

/// 歌 → 视频的映射，存曲库目录的 .videos.json（文件名 → VideoLink）
@MainActor
final class VideoStore {
    static let shared = VideoStore()

    private typealias Change = (inout [String: VideoLink]) -> Void

    private var links: [String: VideoLink] = [:]
    /// 磁盘内容读进来之前发生的改动，读完再按顺序补上
    private var pending: [Change] = []
    private var loaded = false
    private var loading: Task<Void, Never>?
    private let fileURL = LibraryStore.musicDir.appendingPathComponent(".videos.json")
    // iCloud 目录上的读写可能阻塞，不能占主线程；串行保证后写的不被先写的盖掉
    private static let io = DispatchQueue(label: "punk.videos", qos: .utility)

    func link(for file: URL) async -> VideoLink? {
        await load()
        return links[file.lastPathComponent]
    }

    func set(_ link: VideoLink, for file: URL) {
        let key = file.lastPathComponent
        change { $0[key] = link }
    }

    /// 「整理」给文件改名时调用
    func migrate(from oldName: String, to newName: String) {
        guard oldName != newName else { return }
        change { links in
            if let link = links.removeValue(forKey: oldName) { links[newName] = link }
        }
    }

    private func change(_ c: @escaping Change) {
        let before = links
        c(&links)
        if loaded {
            if links != before { save() }
        } else {
            pending.append(c)
            Task { await load() }
        }
    }

    private func load() async {
        guard !loaded else { return }
        if loading == nil {
            loading = Task {
                let url = fileURL
                let disk = await withCheckedContinuation { done in
                    Self.io.async { done.resume(returning: Self.read(url)) }
                }
                loading = nil
                // 读失败时不置 loaded：否则下次保存会用残缺内容盖掉磁盘上的映射
                guard var merged = disk else { return }
                for c in pending { c(&merged) }
                pending = []
                links = merged
                loaded = true
                if merged != disk { save() }
            }
        }
        await loading?.value
    }

    /// 文件不存在 / 内容损坏 → 空表；存在但读不出来 → nil
    private nonisolated static func read(_ url: URL) -> [String: VideoLink]? {
        do {
            let data = try Data(contentsOf: url)
            let all = (try? JSONDecoder().decode([String: VideoLink].self, from: data)) ?? [:]
            return all.filter { YouTubeLink.validID($0.value.videoID) != nil }
        } catch CocoaError.fileReadNoSuchFile {
            return [:]
        } catch {
            return nil
        }
    }

    private func save() {
        let snapshot = links
        let url = fileURL
        Self.io.async {
            guard let d = try? JSONEncoder().encode(snapshot) else { return }
            try? d.write(to: url)
        }
    }
}

enum VideoFinder {
    /// yt-dlp --embed-metadata 把来源地址写在注释里；简介里也可能有链接，但那是别的视频，不能认
    static func embeddedID(in file: URL) async -> String? {
        await Task.detached(priority: .userInitiated) {
            guard let meta = try? await AVURLAsset(url: file).load(.metadata) else { return nil }
            for item in meta where isSourceField(item) {
                if let text = try? await item.load(.stringValue),
                   let id = YouTubeLink.videoID(in: text) { return id }
            }
            return nil
        }.value
    }

    private static func isSourceField(_ item: AVMetadataItem) -> Bool {
        switch item.identifier {
        case .iTunesMetadataUserComment, .quickTimeMetadataComment, .id3MetadataComments: return true
        default: return (item.key as? String)?.lowercased() == "purl"
        }
    }

    static func query(for track: Track) -> String {
        let title = track.displayTitle
        let artist = track.displayArtist
        return title.localizedCaseInsensitiveContains(artist) || artist.isEmpty
            ? title : "\(title) \(artist)"
    }

    static func search(_ track: Track) async -> [VideoCandidate] {
        let q = query(for: track)
        return await Task.detached(priority: .userInitiated) {
            AcquireService.jsonLines([
                "-j", "--flat-playlist", "--no-warnings",
                "--socket-timeout", "10", "--retries", "1", "--extractor-retries", "1",
                "--", "ytsearch5:\(q)",
            ]).compactMap { d in
                guard let r = AcquireService.parseResult(d),
                      YouTubeLink.validID(r.id) != nil else { return nil }
                return VideoCandidate(id: r.id, title: r.title, channel: r.channel,
                                      durationString: r.durationString,
                                      seconds: (d["duration"] as? Double) ?? 0)
            }
        }.value
    }

    /// 自动选片：歌名、歌手对得上的优先，翻唱 / 现场 / 伴奏靠后，同分取搜索排名靠前的
    static func pick(from list: [VideoCandidate], for track: Track) -> VideoCandidate? {
        let noise = "\\blive\\b|\\bcover|karaoke|instrumental|remix|reaction|tutorial|翻唱|现场|伴奏|教学|串烧|合集"
        func isNoisy(_ s: String) -> Bool {
            s.simplifiedCN.range(of: noise, options: [.regularExpression, .caseInsensitive]) != nil
        }
        func norm(_ s: String) -> String {
            s.simplifiedCN.lowercased().filter { $0.isLetter || $0.isNumber }
        }
        let titleParts = track.displayTitle.components(separatedBy: " - ").map(norm).filter { !$0.isEmpty }
        let artist = norm(track.displayArtist)
        let wantsNoise = isNoisy(track.title)

        func score(_ c: VideoCandidate) -> Int {
            let title = norm(c.title)
            var s = 0
            if !titleParts.isEmpty, titleParts.allSatisfy(title.contains) { s += 4 }
            if !artist.isEmpty, title.contains(artist) || norm(c.channel).contains(artist) { s += 2 }
            if !wantsNoise, isNoisy(c.title) { s -= 3 }
            return s
        }
        // 太短的是片段，太长的是合集，没有时长的是直播
        let usable = list.filter { (45...900).contains($0.seconds) }
        guard let best = usable.map(score).max() else { return nil }
        return usable.first { score($0) == best }
    }
}
