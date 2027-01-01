import Foundation
import AVFoundation
import AppKit

extension String {
    /// 繁体 → 简体（界面统一显示简体）
    var simplifiedCN: String {
        applyingTransform(StringTransform("Hant-Hans"), reverse: false) ?? self
    }
}

/// 一首私藏的歌（本地文件）
struct Track: Identifiable, Equatable {
    let id: URL          // 文件路径即身份
    var title: String
    var artist: String
    var album: String
    var genre: String = ""
    var addedAt: Date

    static func == (lhs: Track, rhs: Track) -> Bool { lhs.id == rhs.id }

    /// 试听的临时文件（不进历史、不落歌词缓存）
    var isPreview: Bool { id.path.contains("/punk-preview/") }

    /// 清理 yt-dlp 式标题噪音（『』【】、Official MV 等）
    var displayTitle: String {
        var t = title
        // CJK 书名号 / 方括号块在 YouTube 歌名里基本全是噪音，整块剥掉
        for pattern in ["『[^』]*』", "「[^」]*」", "【[^】]*】"] {
            t = t.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        for pattern in ["\\s*[\\(（\\[][^\\)）\\]]*(Official|MV|Music Video|官方|歌词|歌詞|Lyric|Audio|HD|4K|无损|無損)[^\\)）\\]]*[\\)）\\]]",
                        "\\s*-\\s*Official.*$"] {
            t = t.replacingOccurrences(of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
        }
        // 残留的尾部分隔符（"藍蓮花 - 許巍 - " → "藍蓮花 - 許巍"）
        return t.replacingOccurrences(of: "[\\s\\-·|/]+$", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
            .simplifiedCN
    }

    var displayArtist: String {
        artist.replacingOccurrences(of: "\\s*(Jay Chou|- Topic)$", with: "", options: [.regularExpression, .caseInsensitive])
            .trimmingCharacters(in: .whitespaces)
            .simplifiedCN
    }
}

/// 曲库：~/Music/Punk Music 文件夹的扫描与监听
@MainActor
final class LibraryStore: ObservableObject {
    static let shared = LibraryStore()

    @Published var tracks: [Track] = []
    @Published var artworks: [URL: NSImage] = [:]

    static let libraryPathKey = "libraryPath"

    /// 本机默认位置 ~/Music/Punk Music
    static let localDefaultDir: URL = FileManager.default
        .urls(for: .musicDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Punk Music", isDirectory: true)

    /// iCloud 云盘位置（文件 app / 多设备可见）
    static let iCloudDir: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs/Punk Music",
                                isDirectory: true)

    static let musicDir: URL = {
        // 设置里选过位置就用设置的；否则用 ~/Music/Punk Music。
        // 路径可能是指向 iCloud Drive 的符号链接；新版 Foundation 枚举目录
        // 不跟随符号链接，必须先解析成真实路径
        let base: URL
        if let saved = UserDefaults.standard.string(forKey: libraryPathKey), !saved.isEmpty {
            base = URL(fileURLWithPath: saved, isDirectory: true)
        } else {
            base = localDefaultDir
        }
        let dir = base.resolvingSymlinksInPath()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private static let audioExts: Set<String> = ["m4a", "mp3", "flac", "wav", "aiff", "aac", "ogg", "opus"]
    private var dirMonitor: DispatchSourceFileSystemObject?

    init() {
        Task { await scan() }
        watchFolder()
    }

    /// 扫描文件夹 → 读取内嵌元数据与封面
    func scan() async {
        // 目录枚举和读标签全部在后台跑：iCloud 目录上的文件 I/O 可能被
        // FileProvider 阻塞（等授权/下载），绝不能挂在主线程上
        let known = Set(artworks.keys)
        let result = await Task.detached(priority: .userInitiated) {
            await Self.loadLibrary(knownArt: known)
        }.value
        guard let result else { return }
        for (url, img) in result.art { artworks[url] = img }
        tracks = result.tracks
        AutoPlaylistService.shared.scheduleAuto()
    }

    private nonisolated static func loadLibrary(
        knownArt: Set<URL>
    ) async -> (tracks: [Track], art: [URL: NSImage])? {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: musicDir,
            includingPropertiesForKeys: [.creationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }

        var found: [Track] = []
        var art: [URL: NSImage] = [:]
        for url in files where audioExts.contains(url.pathExtension.lowercased()) {
            let created = (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            var track = Track(
                id: url,
                title: url.deletingPathExtension().lastPathComponent,
                artist: "",
                album: "",
                genre: "",
                addedAt: created
            )
            let asset = AVURLAsset(url: url)
            if let meta = try? await asset.load(.commonMetadata) {
                for item in meta {
                    guard let key = item.commonKey else { continue }
                    switch key {
                    case .commonKeyTitle:
                        if let v = try? await item.load(.stringValue) { track.title = v }
                    case .commonKeyArtist:
                        if let v = try? await item.load(.stringValue) { track.artist = v }
                    case .commonKeyAlbumName:
                        if let v = try? await item.load(.stringValue) { track.album = v }
                    case .commonKeyArtwork:
                        if !knownArt.contains(url),
                           let data = try? await item.load(.dataValue),
                           let img = NSImage(data: data) {
                            art[url] = img
                        }
                    default: break
                    }
                }
            }
            // 曲风（整理时写入的 iTunes genre 标签）
            if let meta = try? await asset.load(.metadata) {
                for item in meta where item.identifier == .iTunesMetadataUserGenre {
                    if let v = try? await item.load(.stringValue) { track.genre = v }
                }
            }
            // 「歌手 - 歌名.m4a」兜底拆分
            if track.artist.isEmpty, track.title.contains(" - ") {
                let parts = track.title.components(separatedBy: " - ")
                track.artist = parts[0]
                track.title = parts.dropFirst().joined(separator: " - ")
            }
            found.append(track)
        }
        return (found.sorted { $0.addedAt > $1.addedAt }, art)
    }

    /// 文件夹变动自动刷新（下载完成即上墙）。
    /// open() 在 iCloud 目录上可能被 FileProvider 阻塞（等授权），必须在后台线程做。
    private func watchFolder() {
        let path = Self.musicDir.path
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let fd = open(path, O_EVTONLY)
            guard fd >= 0 else { return }
            Task { @MainActor [weak self] in
                guard let self else { close(fd); return }
                let src = DispatchSource.makeFileSystemObjectSource(
                    fileDescriptor: fd, eventMask: [.write], queue: .main
                )
                src.setEventHandler { [weak self] in
                    Task { await self?.scan() }
                }
                src.setCancelHandler { close(fd) }
                src.resume()
                self.dirMonitor = src
            }
        }
    }
}
