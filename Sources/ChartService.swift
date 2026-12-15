import Foundation

/// 榜单歌曲
struct ChartSong: Identifiable, Sendable {
    let rank: Int
    let name: String
    let artist: String
    var artworkURL: URL?
    var id: String { "\(rank)-\(name)-\(artist)" }
}

/// 发现页榜单源：知名榜单（Billboard / Spotify / Deezer），全部免费无 key
enum ChartSource: String, CaseIterable, Identifiable {
    case billboard, spotify, deezer
    var id: String { rawValue }

    var title: String {
        switch self {
        case .billboard: return "Billboard Hot 100"
        case .spotify: return "Spotify 全球榜"
        case .deezer: return "Deezer 全球榜"
        }
    }

    var subtitle: String {
        switch self {
        case .billboard: return "美国权威百强单曲榜 · 每日更新"
        case .spotify: return "全球最大流媒体播放榜 Top 200 · 每日更新"
        case .deezer: return "Deezer 全球热播榜 · 每日更新"
        }
    }
}

@MainActor
final class ChartService: ObservableObject {
    static let shared = ChartService()

    @Published var songs: [String: [ChartSong]] = [:]   // source.rawValue → 榜单
    @Published var loading: Set<String> = []
    @Published var failed: Set<String> = []
    /// iTunes 搜索补到的封面（"歌名|歌手" → URL）
    @Published var artworks: [String: URL] = [:]
    private var artworkFetching: Set<String> = []

    func load(_ source: ChartSource, force: Bool = false) {
        if !force, songs[source.rawValue] != nil { return }
        if loading.contains(source.rawValue) { return }
        loading.insert(source.rawValue)
        failed.remove(source.rawValue)
        Task.detached(priority: .userInitiated) {
            var result: [ChartSong]?
            for attempt in 0..<3 {
                result = await Self.fetch(source)
                if result?.isEmpty == false { break }
                if attempt < 2 { try? await Task.sleep(nanoseconds: 800_000_000) }
            }
            let final = result
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.loading.remove(source.rawValue)
                if let final, !final.isEmpty {
                    self.songs[source.rawValue] = final
                } else {
                    self.failed.insert(source.rawValue)
                }
            }
        }
    }

    // MARK: - 封面补全（Billboard / Spotify 榜不带图，用 iTunes 搜索补）

    func artworkKey(_ song: ChartSong) -> String { "\(song.name)|\(song.artist)" }

    func fetchArtwork(for song: ChartSong) {
        guard song.artworkURL == nil else { return }
        let key = artworkKey(song)
        guard artworks[key] == nil, !artworkFetching.contains(key) else { return }
        artworkFetching.insert(key)
        Task.detached(priority: .utility) {
            let url = await Self.searchArtwork(name: song.name, artist: song.artist)
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.artworkFetching.remove(key)
                if let url { self.artworks[key] = url }
            }
        }
    }

    private nonisolated static func searchArtwork(name: String, artist: String) async -> URL? {
        var comps = URLComponents(string: "https://itunes.apple.com/search")!
        comps.queryItems = [
            URLQueryItem(name: "term", value: "\(name) \(artist)"),
            URLQueryItem(name: "entity", value: "song"),
            URLQueryItem(name: "limit", value: "1"),
        ]
        guard let url = comps.url else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 10
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = root["results"] as? [[String: Any]],
              let art = results.first?["artworkUrl100"] as? String else { return nil }
        return URL(string: art.replacingOccurrences(of: "100x100", with: "400x400"))
    }

    // MARK: - 拉取

    private nonisolated static func fetch(_ source: ChartSource) async -> [ChartSong]? {
        switch source {
        case .billboard: return await fetchBillboard()
        case .spotify: return await fetchSpotify()
        case .deezer: return await fetchDeezer()
        }
    }

    private nonisolated static func get(_ urlString: String) async -> Data? {
        guard let url = URL(string: urlString) else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 12
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return data
    }

    /// Billboard Hot 100：GitHub 每日镜像 {date, data: [{song, artist, this_week}]}
    private nonisolated static func fetchBillboard() async -> [ChartSong]? {
        guard let data = await get("https://raw.githubusercontent.com/mhollingshead/billboard-hot-100/main/recent.json"),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = root["data"] as? [[String: Any]] else { return nil }
        return entries.compactMap { e in
            guard let song = e["song"] as? String,
                  let artist = e["artist"] as? String,
                  let rank = e["this_week"] as? Int else { return nil }
            return ChartSong(rank: rank, name: song, artist: artist, artworkURL: nil)
        }
    }

    /// Spotify 全球日榜 Top 200：kworb 镜像（HTML，行格式 <a>Artist</a> - <a>Title</a>）
    private nonisolated static func fetchSpotify() async -> [ChartSong]? {
        guard let data = await get("https://kworb.net/spotify/country/global_daily.html") else { return nil }
        let html = String(decoding: data, as: UTF8.self)
        let pattern = #"<td class="text mp"><div><a href="[^"]*">([^<]+)</a> - <a href="[^"]*">([^<]+)</a>"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let matches = regex.matches(in: html, range: NSRange(html.startIndex..., in: html))
        return matches.prefix(100).enumerated().compactMap { i, m in
            guard let ar = Range(m.range(at: 1), in: html),
                  let tr = Range(m.range(at: 2), in: html) else { return nil }
            return ChartSong(rank: i + 1,
                             name: decodeEntities(String(html[tr])),
                             artist: decodeEntities(String(html[ar])),
                             artworkURL: nil)
        }
    }

    /// Deezer 官方公开 API，自带高清封面
    private nonisolated static func fetchDeezer() async -> [ChartSong]? {
        guard let data = await get("https://api.deezer.com/chart/0/tracks?limit=50"),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = root["data"] as? [[String: Any]] else { return nil }
        return entries.enumerated().compactMap { i, e in
            guard let title = e["title"] as? String,
                  let artist = (e["artist"] as? [String: Any])?["name"] as? String
            else { return nil }
            let art = ((e["album"] as? [String: Any])?["cover_big"] as? String)
                .flatMap(URL.init(string:))
            return ChartSong(rank: i + 1, name: title, artist: artist, artworkURL: art)
        }
    }

    private nonisolated static func decodeEntities(_ s: String) -> String {
        s.replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
    }
}
