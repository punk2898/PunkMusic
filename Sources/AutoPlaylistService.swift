import Foundation

/// AI 自动歌单：把全库喂给本机 Claude CLI，让它按主流听歌场景分配歌单
@MainActor
final class AutoPlaylistService: ObservableObject {
    static let shared = AutoPlaylistService()

    @Published var running = false
    @Published var summary: String?

    private static let toolPaths = [
        "/opt/homebrew/bin/claude",
        "/usr/local/bin/claude",
        NSHomeDirectory() + "/.claude/local/claude",
    ]

    func assign() {
        guard !running else { return }
        let tracks = LibraryStore.shared.tracks
        guard !tracks.isEmpty else { return }
        running = true
        summary = nil

        // 文件名做 key，附上能帮助判断的元数据
        let lines = tracks.map {
            "\($0.id.lastPathComponent) | \($0.displayTitle) | \($0.displayArtist) | \($0.genre)"
        }.joined(separator: "\n")
        let presetNames = TagStore.presetPlaylists.map(\.name).joined(separator: "、")
        let prompt = """
        你是音乐策展人。下面是我的本地曲库，每行格式：文件名 | 歌名 | 歌手 | 曲风。
        优先把歌分进这些固定歌单（名字原样使用）：\(presetNames)。
        固定歌单装不下的气质，可以补充 1-3 个你自己起名的歌单。
        每首歌至少进一个歌单，可以进多个；固定歌单没有合适的歌就不要出现在结果里。
        只输出 JSON，不要任何其他文字和 markdown 代码块，格式：{"歌单名":["文件名","文件名"],...}
        文件名必须原样照抄。

        \(lines)
        """

        Task.detached {
            let result = Self.runClaude(prompt)
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.running = false
                guard let json = result,
                      let data = Self.extractJSON(json),
                      let dict = try? JSONSerialization.jsonObject(with: data) as? [String: [String]],
                      !dict.isEmpty else {
                    self.summary = "AI 没回出有效结果，再试一次"
                    return
                }
                // 覆盖写入歌单（文件名需真实存在）
                let valid = Set(tracks.map { $0.id.lastPathComponent })
                var byFile: [String: [String]] = [:]
                for (list, files) in dict {
                    for f in files where valid.contains(f) {
                        byFile[f, default: []].append(list)
                    }
                }
                TagStore.playlists.replaceAll(byFile)
                self.summary = "✓ 分好 \(dict.count) 个歌单"
            }
        }
    }

    private nonisolated static func runClaude(_ prompt: String) -> String? {
        guard let tool = toolPaths.first(where: {
            FileManager.default.isExecutableFile(atPath: $0)
        }) else { return nil }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = ["-p", prompt]
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:" + (env["PATH"] ?? "")
        p.environment = env
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = Pipe()
        do { try p.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    /// 容错：剥掉可能出现的 ```json 围栏，取第一个 { 到最后一个 }
    private nonisolated static func extractJSON(_ s: String) -> Data? {
        guard let start = s.firstIndex(of: "{"),
              let end = s.lastIndex(of: "}") else { return nil }
        return Data(String(s[start...end]).utf8)
    }
}
