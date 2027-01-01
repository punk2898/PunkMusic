import Foundation

/// 标签集：歌 ↔ 标签多对多，存 JSON（文件名 → 标签列表）。
/// 两个实例：分类（曲风式标签）和歌单（听歌集合）
@MainActor
final class TagStore: ObservableObject {
    static let categories = TagStore(file: ".tags.json")
    static let playlists = TagStore(file: ".playlists.json")

    /// 常驻的经典歌单类型：没歌也显示，空的可以一键去搜这类歌
    static let presetPlaylists: [(name: String, query: String)] = [
        ("工作专注", "lofi jazz 工作 学习 纯音乐"),
        ("爵士 Jazz", "classic jazz standards 经典爵士"),
        ("灵魂乐 Soul", "classic soul motown r&b"),
        ("深夜抒情", "深夜 抒情 华语 慢歌"),
        ("华语经典", "华语 经典 老歌"),
        ("KTV 金曲", "华语 KTV 金曲 合唱"),
    ]

    @Published private(set) var tags: [String: [String]] = [:]

    private let fileURL: URL

    init(file: String) {
        fileURL = LibraryStore.musicDir.appendingPathComponent(file)
        // iCloud 目录上的读取可能阻塞等授权，不能在主线程做
        let url = fileURL
        Task.detached(priority: .utility) { [weak self] in
            var disk: [String: [String]] = [:]
            if FileManager.default.fileExists(atPath: url.path) {
                guard let d = try? Data(contentsOf: url),
                      let t = try? JSONDecoder().decode([String: [String]].self, from: d) else { return }
                disk = t
            }
            await self?.finishLoading(disk)
        }
    }

    /// 磁盘内容已并入内存。读取失败时保持 false，自动归类据此避免盖掉原有歌单
    private(set) var loaded = false

    private func finishLoading(_ disk: [String: [String]]) {
        // 一次性迁移：标签名统一转简体（界面全简体）
        let migrated = disk.mapValues { list -> [String] in
            var seen = Set<String>()
            return list.map(\.simplifiedCN).filter { seen.insert($0).inserted }
        }
        // 读取是异步的，期间可能已有手动改动：两边取并集
        let merged = migrated.merging(tags) { old, new in
            old + new.filter { !old.contains($0) }
        }
        tags = merged
        loaded = true
        if merged != disk { save() }
    }

    private func save() {
        if let d = try? JSONEncoder().encode(tags) {
            try? d.write(to: fileURL)
        }
    }

    var allTags: [String] {
        Array(Set(tags.values.flatMap { $0 })).sorted()
    }

    func tags(for track: Track) -> [String] {
        tags[track.id.lastPathComponent] ?? []
    }

    /// 只给还没有标签的歌补上（AI 归类用）；期间用户手动归过的不覆盖
    func fill(_ list: [String], forFile key: String) {
        guard !list.isEmpty, (tags[key] ?? []).isEmpty else { return }
        tags[key] = list
        save()
    }

    /// 标签按文件名记录，「整理」改名后要跟着搬，否则歌会掉出歌单
    func rename(from old: String, to new: String) {
        guard old != new, let list = tags.removeValue(forKey: old) else { return }
        let existing = tags[new] ?? []
        tags[new] = existing + list.filter { !existing.contains($0) }
        save()
    }

    func toggle(_ tag: String, for track: Track) {
        let key = track.id.lastPathComponent
        var t = tags[key] ?? []
        if let i = t.firstIndex(of: tag) {
            t.remove(at: i)
        } else {
            t.append(tag)
        }
        if t.isEmpty { tags.removeValue(forKey: key) } else { tags[key] = t }
        save()
    }
}
