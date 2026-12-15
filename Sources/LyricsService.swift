import Foundation

struct LyricLine: Identifiable, Equatable {
    let id = UUID()
    let time: Double
    let text: String

    static func == (l: LyricLine, r: LyricLine) -> Bool { l.id == r.id }
}

/// 歌词：LRCLIB（免费、无需 key）+ 本地 .lrc 缓存
enum LyricsService {
    private static var cacheDir: URL {
        let dir = LibraryStore.musicDir.appendingPathComponent(".lyrics", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func lyrics(for track: Track) async -> [LyricLine] {
        // 试听：在线搜歌词但不落缓存（文件名无意义）
        guard track.id.isFileURL, !track.isPreview else {
            return parseLRC(await fetch(track: track) ?? "")
        }
        let cacheFile = cacheDir.appendingPathComponent(
            track.id.deletingPathExtension().lastPathComponent + ".lrc"
        )
        if let cached = try? String(contentsOf: cacheFile, encoding: .utf8) {
            return parseLRC(cached)
        }
        guard let raw = await fetch(track: track) else { return [] }
        try? raw.write(to: cacheFile, atomically: true, encoding: .utf8)
        return parseLRC(raw)
    }

    private static func fetch(track: Track) async -> String? {
        // 候选 (歌名, 歌手) 组合：剥掉括号噪音后按 " - " 拆分逐个试
        for (t, a) in candidates(for: track) {
            if let s = await request(
                path: "/api/get",
                query: [
                    URLQueryItem(name: "track_name", value: t),
                    URLQueryItem(name: "artist_name", value: a),
                ]
            ), let synced = s.first?["syncedLyrics"] as? String, !synced.isEmpty {
                return synced
            }
        }
        // 兜底：模糊搜索
        let parts = cleanedParts(of: track)
        let q = simplified(parts.prefix(2).joined(separator: " "))
        if !q.isEmpty, let list = await request(
            path: "/api/search",
            query: [URLQueryItem(name: "q", value: q)]
        ) {
            for item in list {
                if let synced = item["syncedLyrics"] as? String, !synced.isEmpty {
                    return synced
                }
            }
        }
        return nil
    }

    /// 剥括号噪音 → 按 " - " 拆分出干净片段
    private static func cleanedParts(of track: Track) -> [String] {
        var s = track.title
        for pattern in ["『[^』]*』", "【[^】]*】", "\\([^\\)]*\\)", "（[^）]*）", "\\[[^\\]]*\\]"] {
            s = s.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        return s.components(separatedBy: " - ")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// 繁体 → 简体（LRCLIB 曲库以简体为主）
    private static func simplified(_ s: String) -> String {
        s.applyingTransform(StringTransform("Hant-Hans"), reverse: false) ?? s
    }

    private static func candidates(for track: Track) -> [(String, String)] {
        var out: [(String, String)] = []
        let parts = cleanedParts(of: track)
        if parts.count >= 2 {
            out.append((parts[0], parts[1]))
            out.append((parts[1], parts[0]))
        }
        if let first = parts.first {
            out.append((first, track.displayArtist))
        }
        out.append((track.displayTitle, track.displayArtist))
        // 每个候选补一份简体版本，再去重
        out += out.map { (simplified($0.0), simplified($0.1)) }
        var seen = Set<String>()
        return out.filter { seen.insert("\($0.0)|\($0.1)").inserted }
    }

    /// 统一请求：/api/get 返回单对象，/api/search 返回数组，都归一成数组
    private static func request(path: String, query: [URLQueryItem]) async -> [[String: Any]]? {
        var comp = URLComponents(string: "https://lrclib.net" + path)!
        comp.queryItems = query
        guard let url = comp.url else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 10)
        req.setValue("PunkMusic/1.0", forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        if let obj = try? JSONSerialization.jsonObject(with: data) {
            if let dict = obj as? [String: Any] { return [dict] }
            if let arr = obj as? [[String: Any]] { return arr }
        }
        return nil
    }

    /// 解析 LRC：[mm:ss.xx] 文本（支持一行多时间戳）
    static func parseLRC(_ raw: String) -> [LyricLine] {
        var lines: [LyricLine] = []
        let regex = try! NSRegularExpression(pattern: "\\[(\\d{1,2}):(\\d{2})(?:[.:](\\d{1,3}))?\\]")
        for rawLine in raw.components(separatedBy: .newlines) {
            let ns = rawLine as NSString
            let matches = regex.matches(in: rawLine, range: NSRange(location: 0, length: ns.length))
            guard !matches.isEmpty else { continue }
            let text = ns.substring(from: matches.last!.range.location + matches.last!.range.length)
                .trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { continue }
            for m in matches {
                let min = Double(ns.substring(with: m.range(at: 1))) ?? 0
                let sec = Double(ns.substring(with: m.range(at: 2))) ?? 0
                var frac = 0.0
                if m.range(at: 3).location != NSNotFound {
                    let f = ns.substring(with: m.range(at: 3))
                    frac = (Double(f) ?? 0) / pow(10, Double(f.count))
                }
                lines.append(LyricLine(time: min * 60 + sec + frac, text: text))
            }
        }
        return lines.sorted { $0.time < $1.time }
    }
}
