import AppKit

/// 看过的视频存一份 720p 在本机，重看不用联网。
/// 放系统缓存目录：不进 iCloud，磁盘告急时系统也可以自行清掉。
@MainActor
final class VideoCache {
    static let shared = VideoCache()

    private nonisolated static let capacity: Int64 = 5_000_000_000
    private nonisolated static let maxSeconds = 15 * 60
    /// 硬盘快满时不再存新的
    private nonisolated static let minFree: Int64 = 10_000_000_000

    nonisolated static let dir: URL = FileManager.default
        .urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent(Bundle.main.bundleIdentifier ?? "com.punkmusic.mac", isDirectory: true)
        .appendingPathComponent("Videos", isDirectory: true)
    private nonisolated static let partDir = dir.appendingPathComponent(".part", isDirectory: true)

    private var queue: [String] = []
    private var busy = false
    /// 本次运行里试过的（太长、下载失败）不反复重试
    private var tried: Set<String> = []
    private var running: Process?

    private init() {
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.running?.terminate() }
        }
    }

    private nonisolated static func url(_ id: String) -> URL {
        dir.appendingPathComponent(id + ".mp4")
    }

    /// 本机有就返回文件，并记为刚看过（按修改时间淘汰最久没看的）
    func file(for id: String) -> URL? {
        guard YouTubeLink.validID(id) != nil else { return nil }
        let f = Self.url(id)
        guard FileManager.default.fileExists(atPath: f.path) else { return nil }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: f.path)
        return f
    }

    func remove(_ id: String) {
        guard YouTubeLink.validID(id) != nil else { return }
        try? FileManager.default.removeItem(at: Self.url(id))
    }

    func store(_ id: String) {
        guard let id = YouTubeLink.validID(id), !tried.contains(id),
              !FileManager.default.fileExists(atPath: Self.url(id).path) else { return }
        tried.insert(id)
        queue.append(id)
        next()
    }

    private func next() {
        guard !busy, !queue.isEmpty else { return }
        let id = queue.removeFirst()
        busy = true
        Task {
            await download(id)
            busy = false
            next()
        }
    }

    private func download(_ id: String) async {
        let fm = FileManager.default
        try? fm.removeItem(at: Self.partDir)
        try? fm.createDirectory(at: Self.partDir, withIntermediateDirectories: true)
        let free = (try? Self.dir.resourceValues(forKeys: [.volumeAvailableCapacityKey]))?
            .volumeAvailableCapacity ?? 0
        guard Int64(free) > Self.minFree else { return }

        let part = Self.partDir.appendingPathComponent(id + ".mp4")
        guard let p = AcquireService.makeProcess([
            "--ignore-config", "--no-playlist", "--no-warnings", "--quiet",
            "--match-filter", "!is_live & duration<=\(Self.maxSeconds)",
            // 只要 H.264 + AAC，系统自带的播放器一定能放
            "-f", "bv[height<=720][vcodec^=avc1]+ba[ext=m4a]/b[height<=720][ext=mp4]",
            "--merge-output-format", "mp4",
            "-o", part.path,
            "https://www.youtube.com/watch?v=\(id)",
        ]) else { return }
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        p.qualityOfService = .utility
        let ok: Bool = await withCheckedContinuation { c in
            p.terminationHandler = { c.resume(returning: $0.terminationStatus == 0) }
            do {
                try p.run()
                running = p
            } catch {
                p.terminationHandler = nil
                c.resume(returning: false)
            }
        }
        running = nil
        // 太长被过滤掉时也是正常退出，只是没有文件
        if ok, fm.fileExists(atPath: part.path) {
            try? fm.moveItem(at: part, to: Self.url(id))
            await Task.detached(priority: .utility) { Self.prune(dir: Self.dir, capacity: Self.capacity) }.value
        }
        try? fm.removeItem(at: Self.partDir)
    }

    nonisolated static func prune(dir: URL, capacity: Int64) {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        let files = ((try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: Array(keys))) ?? [])
            .filter { $0.pathExtension == "mp4" }
            .compactMap { f -> (url: URL, size: Int64, seen: Date)? in
                guard let v = try? f.resourceValues(forKeys: keys) else { return nil }
                return (f, Int64(v.fileSize ?? 0), v.contentModificationDate ?? .distantPast)
            }
            .sorted { $0.seen > $1.seen }
        var used: Int64 = 0
        for f in files {
            used += f.size
            if used > capacity { try? FileManager.default.removeItem(at: f.url) }
        }
    }
}
