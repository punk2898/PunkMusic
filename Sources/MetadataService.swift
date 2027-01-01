import Foundation
import AVFoundation
import AppKit

/// 元数据整理：用 iTunes Search API 刷新 标题/歌手/专辑/曲风/年份/高清封面，
/// 写回 m4a 标签并把文件改名成「歌手 - 歌名.m4a」
@MainActor
final class MetadataService: ObservableObject {
    static let shared = MetadataService()

    @Published var running = false
    @Published var done = 0
    @Published var total = 0
    /// 标签刷完后的 AI 归类阶段
    @Published var filing = false
    @Published var summary: String?

    private static let taggedMark = "PUNK_TAGGED_V4"

    struct Match {
        let title: String
        let artist: String
        let album: String
        let genre: String
        let year: String
        let artworkURL: URL?
    }

    func refreshAll() {
        guard !running else { return }
        let tracks = LibraryStore.shared.tracks
        guard !tracks.isEmpty else { return }
        running = true
        done = 0
        total = tracks.count
        summary = nil
        Task {
            // 归类结果按文件名写回，改名前先等它结束
            while AutoPlaylistService.shared.running {
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
            var ok = 0, skipped = 0, missed = 0
            for track in tracks {
                // 正在播的不动（文件被占用，改名会出怪事）
                if track == PlayerController.shared.current {
                    skipped += 1
                } else if await Self.isTagged(track.id) {
                    skipped += 1
                } else if let m = await Self.search(for: track) {
                    do {
                        let newURL = try await Self.apply(m, to: track)
                        let old = track.id.lastPathComponent, new = newURL.lastPathComponent
                        TagStore.playlists.rename(from: old, to: new)
                        TagStore.categories.rename(from: old, to: new)
                        VideoStore.shared.migrate(from: old, to: new)
                        PlayerController.shared.renamed(from: track.id, to: newURL)
                        ok += 1
                    } catch {
                        missed += 1
                    }
                } else {
                    missed += 1
                }
                done += 1
            }
            await LibraryStore.shared.scan()
            filing = true
            let filed = await AutoPlaylistService.shared.fileMissing()
            filing = false
            var parts = ["✓ 刷新 \(ok)"]
            if skipped > 0 { parts.append("已整理 \(skipped)") }
            if missed > 0 { parts.append("没匹配上 \(missed)") }
            if let filed {
                if filed > 0 { parts.append("归类 \(filed)") }
            } else {
                parts.append("归类没成功")
            }
            summary = parts.joined(separator: " · ")
            running = false
        }
    }

    /// 已整理过的标记（写在 iTunes Grouping 标签里）
    private nonisolated static func isTagged(_ url: URL) async -> Bool {
        let asset = AVURLAsset(url: url)
        guard let meta = try? await asset.load(.metadata) else { return false }
        for item in meta where item.identifier == .iTunesMetadataGrouping {
            if let v = try? await item.load(.stringValue), v == taggedMark {
                return true
            }
        }
        return false
    }

    // MARK: 查询 iTunes

    private nonisolated static func simplified(_ s: String) -> String {
        s.applyingTransform(StringTransform("Hant-Hans"), reverse: false) ?? s
    }

    private nonisolated static func norm(_ s: String) -> String {
        simplified(s).lowercased().filter { !$0.isWhitespace }
    }

    /// 从脏标题里拆出查询词元（简体）：
    /// dash 分段 + 括号里的中文段（歌名经常藏在【】里）
    private nonisolated static func queryTokens(_ track: Track) -> [String] {
        var s = track.title
        // 先收括号内容再剥掉
        var brackets: [String] = []
        for pattern in ["《([^》]*)》", "『([^』]*)』", "「([^」]*)」", "【([^】]*)】",
                        "\\(([^\\)]*)\\)", "（([^）]*)）", "\\[([^\\]]*)\\]"] {
            if let re = try? NSRegularExpression(pattern: pattern) {
                let ns = s as NSString
                for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
                    brackets.append(ns.substring(with: m.range(at: 1)))
                }
            }
            s = s.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        let junk = "official|music video|lyrics|lyric|audio|mv|hd|4k|ktv|video"
        var tokens = s.components(separatedBy: " - ")
            .map {
                $0.replacingOccurrences(of: junk, with: "",
                                        options: [.regularExpression, .caseInsensitive])
                    .trimmingCharacters(in: .whitespaces)
            }
            .filter(isUsableToken)
        // 括号里的连续中文串（≥2 字且不是说明性噪音）当歌名候选
        let cnNoise = "歌词|歌詞|音质|音質|官方|完整|高清|无损|無損|动态|動態|伴奏|现场|現場|演出|纯享|純享|主题曲|主題曲|神曲|首发|首發"
        for b in brackets {
            guard let run = longestChineseRun(b), run.count >= 2,
                  run.range(of: cnNoise, options: .regularExpression) == nil else { continue }
            tokens.append(run)
        }
        // 歌手标签不是频道名的话，补进查询词
        let artist = track.displayArtist
        let channelNoise = "channel|official|music|topic|records|唱片|娛樂|娱乐|傳媒|传媒|頻道|频道"
        if tokens.count < 2, !artist.isEmpty,
           artist.range(of: channelNoise, options: [.regularExpression, .caseInsensitive]) == nil {
            tokens.append(artist)
        }
        var seen = Set<String>()
        return tokens.map(simplified)
            .filter { isUsableToken($0) && seen.insert($0).inserted }
    }

    /// 中文长串多半是宣传语；英文歌名歌手名本来就长，放宽
    private nonisolated static func isUsableToken(_ s: String) -> Bool {
        s.count >= 2 && s.count <= (longestChineseRun(s) == nil ? 45 : 14)
    }

    /// 只留文字和数字，用来比对两边写法不同的同一个名字
    private nonisolated static func bare(_ s: String) -> String {
        simplified(s).lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// 查到的歌必须歌名、全部歌手、时长都和原文件对得上。
    /// 写回会改标签、封面和文件名，配错就找不回原来的信息，所以宁可漏配。
    nonisolated static func matches(
        name: String, artist: String, seconds: Double?,
        original: String, originalSeconds: Double?
    ) -> Bool {
        let hay = bare(original)
        let core = bare(name.replacingOccurrences(
            of: "[\\(（\\[].*$|\\s(feat|ft)\\..*$", with: "",
            options: [.regularExpression, .caseInsensitive]))
        guard !core.isEmpty, hay.contains(core) else { return false }
        let people = artist
            .replacingOccurrences(of: "\\s*(&|,|、|，|/|\\bfeat\\.|\\bft\\.|\\bx\\b)\\s*", with: "\n",
                                  options: [.regularExpression, .caseInsensitive])
            .components(separatedBy: "\n").map(bare).filter { !$0.isEmpty }
        guard !people.isEmpty, people.allSatisfy({ p in
            if hay.contains(p) { return true }
            guard let cn = longestChineseRun(p), cn.count >= 2 else { return false }
            return hay.contains(cn)
        }) else { return false }
        // 合辑、串烧和一小时循环的标题里也会有歌名和歌手
        if let a = seconds, let b = originalSeconds, a > 0, b > 0 {
            guard b / a > 0.6, b / a < 1.6 else { return false }
        }
        return true
    }

    /// 最长连续中文串
    private nonisolated static func longestChineseRun(_ s: String) -> String? {
        var best = "", cur = ""
        for ch in s {
            if ch.unicodeScalars.contains(where: { (0x4E00...0x9FFF).contains($0.value) }) {
                cur.append(ch)
            } else {
                if cur.count > best.count { best = cur }
                cur = ""
            }
        }
        if cur.count > best.count { best = cur }
        return best.isEmpty ? nil : best
    }

    nonisolated static func search(for track: Track) async -> Match? {
        let tokens = queryTokens(track)
        guard !tokens.isEmpty else { return nil }
        // 查询词候选：全部词元合体 → 两两组合兜底
        var terms = [tokens.prefix(3).joined(separator: " ")]
        if tokens.count >= 3 {
            terms.append([tokens[0], tokens[2]].joined(separator: " "))
            terms.append([tokens[1], tokens[2]].joined(separator: " "))
        }
        // 兜底：每个词元单独再试（歌手标签脏的时候合体词会搜空）
        terms += tokens
        var seenTerm = Set<String>()
        terms = Array(terms.filter { seenTerm.insert($0).inserted }.prefix(6))
        let keys = tokens.map(norm)
        let original = [track.title, track.artist,
                        track.id.deletingPathExtension().lastPathComponent].joined(separator: " ")
        let originalSeconds = try? await AVURLAsset(url: track.id).load(.duration).seconds
        // CN 区商店是空的；TW 优先拿中文元数据
        for term in terms {
            for country in ["TW", "HK", "US"] {
                var comp = URLComponents(string: "https://itunes.apple.com/search")!
                comp.queryItems = [
                    URLQueryItem(name: "term", value: term),
                    URLQueryItem(name: "media", value: "music"),
                    URLQueryItem(name: "entity", value: "song"),
                    URLQueryItem(name: "limit", value: "8"),
                    URLQueryItem(name: "country", value: country),
                ]
                guard let url = comp.url,
                      let (data, resp) = try? await URLSession.shared.data(from: url),
                      (resp as? HTTPURLResponse)?.statusCode == 200,
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let results = obj["results"] as? [[String: Any]] else { continue }
                let valid = results.filter { r in
                    guard let name = r["trackName"] as? String,
                          let artist = r["artistName"] as? String else { return false }
                    return matches(
                        name: name, artist: artist,
                        seconds: (r["trackTimeMillis"] as? Double).map { $0 / 1000 },
                        original: original, originalSeconds: originalSeconds
                    )
                }
                // 打分选原版：Live/精选集降权，歌名全等加分，同分取发行最早（≈原版专辑）
                let liveNoise = "live|伴奏|instrumental|demo|remix|cover|翻唱|现场|現場"
                let compNoise = "精選|精选|新歌|全集|合輯|合辑|精華|精华|金曲|k歌|best|greatest|collection|hits|典藏|珍藏"
                func year(_ r: [String: Any]) -> Int {
                    Int(((r["releaseDate"] as? String) ?? "").prefix(4)) ?? 9999
                }
                func score(_ r: [String: Any]) -> Int {
                    let name = (r["trackName"] as? String) ?? ""
                    let album = (r["collectionName"] as? String) ?? ""
                    var sc = 0
                    if keys.contains(norm(name)) { sc += 100 }
                    if name.range(of: liveNoise, options: [.regularExpression, .caseInsensitive]) != nil { sc -= 1000 }
                    if album.range(of: compNoise, options: [.regularExpression, .caseInsensitive]) != nil { sc -= 50 }
                    return sc
                }
                let pick = valid.sorted {
                    let a = score($0), b = score($1)
                    return a != b ? a > b : year($0) < year($1)
                }.first
                guard let r = pick,
                      let name = r["trackName"] as? String,
                      let artist = r["artistName"] as? String else { continue }
                let artURL = (r["artworkUrl100"] as? String)
                    .map { $0.replacingOccurrences(of: "100x100bb", with: "1000x1000bb") }
                    .flatMap(URL.init(string:))
                let year = (r["releaseDate"] as? String).map { String($0.prefix(4)) } ?? ""
                return Match(
                    title: name,
                    artist: artist,
                    album: (r["collectionName"] as? String) ?? "",
                    genre: (r["primaryGenreName"] as? String) ?? "",
                    year: year,
                    artworkURL: artURL
                )
            }
        }
        return nil
    }

    // MARK: 写回标签 + 改名

    private nonisolated static func makeItem(
        _ id: AVMetadataIdentifier, _ value: NSCopying & NSObjectProtocol
    ) -> AVMetadataItem {
        let it = AVMutableMetadataItem()
        it.identifier = id
        it.value = value
        return it
    }

    nonisolated static func apply(_ m: Match, to track: Track) async throws -> URL {
        var artworkData: Data?
        if let u = m.artworkURL {
            artworkData = try? await URLSession.shared.data(from: u).0
        }

        let asset = AVURLAsset(url: track.id)
        guard let export = AVAssetExportSession(
            asset: asset, presetName: AVAssetExportPresetPassthrough
        ) else {
            throw NSError(domain: "punk.meta", code: 1)
        }
        var items: [AVMetadataItem] = [
            makeItem(.iTunesMetadataSongName, m.title as NSString),
            makeItem(.iTunesMetadataArtist, m.artist as NSString),
            makeItem(.iTunesMetadataAlbum, m.album as NSString),
            makeItem(.iTunesMetadataGrouping, taggedMark as NSString),
        ]
        if !m.genre.isEmpty { items.append(makeItem(.iTunesMetadataUserGenre, m.genre as NSString)) }
        if !m.year.isEmpty { items.append(makeItem(.iTunesMetadataReleaseDate, m.year as NSString)) }
        if let d = artworkData { items.append(makeItem(.iTunesMetadataCoverArt, d as NSData)) }
        // export.metadata 会整体替换原标签，来源视频地址要自己带过去（详情页放视频用）
        if let source = await sourceURL(of: asset) {
            items.append(makeItem(.iTunesMetadataUserComment, source as NSString))
        }
        export.metadata = items
        export.outputFileType = .m4a
        let tmp = track.id.deletingLastPathComponent()
            .appendingPathComponent(".tmp-\(UUID().uuidString).m4a")
        export.outputURL = tmp
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            export.exportAsynchronously { c.resume() }
        }
        guard export.status == .completed else {
            try? FileManager.default.removeItem(at: tmp)
            throw export.error ?? NSError(domain: "punk.meta", code: 2)
        }

        let fm = FileManager.default
        func safe(_ s: String) -> String {
            s.replacingOccurrences(of: "/", with: "·")
                .replacingOccurrences(of: ":", with: "·")
        }
        var newURL = track.id.deletingLastPathComponent()
            .appendingPathComponent("\(safe(m.artist)) - \(safe(m.title)).m4a")
        if newURL.path != track.id.path, fm.fileExists(atPath: newURL.path) {
            newURL = track.id   // 重名冲突就保留原文件名
        }
        try fm.removeItem(at: track.id)
        try fm.moveItem(at: tmp, to: newURL)

        // 旧文件名的歌词缓存作废（新标签查得更准）
        let lrc = LibraryStore.musicDir
            .appendingPathComponent(".lyrics", isDirectory: true)
            .appendingPathComponent(track.id.deletingPathExtension().lastPathComponent + ".lrc")
        try? fm.removeItem(at: lrc)
        return newURL
    }

    private nonisolated static func sourceURL(of asset: AVURLAsset) async -> String? {
        guard let meta = try? await asset.load(.metadata) else { return nil }
        // 只认注释字段：简介里的链接可能是别的视频
        for item in meta where item.identifier == .iTunesMetadataUserComment {
            guard let v = try? await item.load(.stringValue),
                  let r = v.range(
                    of: "https?://(www\\.youtube\\.com/watch\\?v=|youtu\\.be/)[A-Za-z0-9_-]{11}",
                    options: .regularExpression) else { continue }
            return String(v[r])
        }
        return nil
    }
}
