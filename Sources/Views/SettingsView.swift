import SwiftUI
import AppKit

/// 曲库位置管理：本机默认 / iCloud 云盘 / 自定义文件夹，切换时搬迁现有文件后重启
@MainActor
final class LibraryLocation: ObservableObject {
    static let shared = LibraryLocation()

    @Published var moving = false
    @Published var movedCount = 0
    @Published var totalCount = 0
    @Published var errorText: String?

    enum Choice { case local, icloud, custom }

    /// iCloud Drive 是否可用（用户开了 iCloud 云盘）
    static var iCloudAvailable: Bool {
        FileManager.default.fileExists(
            atPath: LibraryStore.iCloudDir.deletingLastPathComponent().path
        )
    }

    static var current: Choice {
        let cur = LibraryStore.musicDir.path
        if cur == LibraryStore.iCloudDir.resolvingSymlinksInPath().path { return .icloud }
        if cur == LibraryStore.localDefaultDir.resolvingSymlinksInPath().path { return .local }
        return .custom
    }

    /// 切到新位置：搬走全部文件（含 .lyrics / 历史 / 歌单等隐藏数据），存设置，重启
    func switchTo(_ target: URL) {
        let fm = FileManager.default
        let newDir = target.resolvingSymlinksInPath()
        let oldDir = LibraryStore.musicDir
        errorText = nil

        // 同一个位置（比如 ~/Music/Punk Music 本来就是指向 iCloud 的符号链接）：
        // 不用搬文件，记下设置即可
        if newDir.path == oldDir.path {
            UserDefaults.standard.set(target.path, forKey: LibraryStore.libraryPathKey)
            return
        }
        guard !newDir.path.hasPrefix(oldDir.path + "/") else {
            errorText = "新位置不能在当前曲库文件夹里面"
            return
        }

        moving = true
        Task.detached(priority: .userInitiated) {
            do {
                try fm.createDirectory(at: newDir, withIntermediateDirectories: true)
                // 包含隐藏文件：.lyrics 缓存、播放历史、歌单标签都要跟着走
                let items = (try? fm.contentsOfDirectory(
                    at: oldDir, includingPropertiesForKeys: nil, options: []
                )) ?? []
                await MainActor.run {
                    self.totalCount = items.count
                    self.movedCount = 0
                }
                for item in items {
                    let dest = newDir.appendingPathComponent(item.lastPathComponent)
                    if fm.fileExists(atPath: dest.path) { continue }   // 重名的跳过，不覆盖
                    try fm.moveItem(at: item, to: dest)
                    await MainActor.run { self.movedCount += 1 }
                }
                await MainActor.run {
                    UserDefaults.standard.set(target.path, forKey: LibraryStore.libraryPathKey)
                    Self.relaunch()
                }
            } catch {
                await MainActor.run {
                    self.moving = false
                    self.errorText = "搬迁失败：\(error.localizedDescription)"
                }
            }
        }
    }

    func pickCustomFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "选这个文件夹"
        panel.message = "歌曲和歌词缓存都会搬到这里"
        if panel.runModal() == .OK, let url = panel.url {
            switchTo(url)
        }
    }

    /// 换曲库位置后整个应用重启（所有路径都在启动时定死，重启最干净）
    static func relaunch() {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "sleep 0.6; /usr/bin/open -n \"\(Bundle.main.bundlePath)\""]
        try? task.run()
        NSApp.terminate(nil)
    }
}

// MARK: - 设置页

struct SettingsView: View {
    @ObservedObject private var location = LibraryLocation.shared
    @ObservedObject private var library = LibraryStore.shared

    private var choice: LibraryLocation.Choice { LibraryLocation.current }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 22) {
                Text("设置")
                    .font(.system(size: 26, weight: .bold))
                    .foregroundColor(.punkText)

                VStack(alignment: .leading, spacing: 12) {
                    Text("曲库位置")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(.punkText.opacity(0.9))
                    Text("现在共 \(library.tracks.count) 首 · \(LibraryStore.musicDir.path)")
                        .font(.system(size: 11))
                        .foregroundColor(.punkText.opacity(0.45))
                        .textSelection(.enabled)

                    optionCard(
                        active: choice == .icloud,
                        icon: "icloud.fill",
                        title: "iCloud 云盘（推荐）",
                        detail: LibraryLocation.iCloudAvailable
                            ? "多设备同步：换 Mac、iPhone 文件 app 里都能看到"
                            : "这台 Mac 没开 iCloud 云盘，先去系统设置里打开",
                        disabled: !LibraryLocation.iCloudAvailable
                    ) {
                        location.switchTo(LibraryStore.iCloudDir)
                    }

                    optionCard(
                        active: choice == .local,
                        icon: "internaldrive.fill",
                        title: "本机音乐文件夹",
                        detail: "~/Music/Punk Music · 只存这台 Mac，不占 iCloud 空间"
                    ) {
                        location.switchTo(LibraryStore.localDefaultDir)
                    }

                    optionCard(
                        active: choice == .custom,
                        icon: "folder.fill",
                        title: "自定义文件夹…",
                        detail: choice == .custom
                            ? LibraryStore.musicDir.path
                            : "自己选位置：移动硬盘、NAS 都可以"
                    ) {
                        location.pickCustomFolder()
                    }

                    if location.moving {
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.small)
                            Text("正在搬迁 \(location.movedCount)/\(location.totalCount)，搬完自动重启…")
                                .font(.system(size: 12))
                                .foregroundColor(.punkTeal)
                        }
                        .padding(.top, 4)
                    } else if let err = location.errorText {
                        Text(err)
                            .font(.system(size: 12))
                            .foregroundColor(.orange)
                    } else {
                        Text("切换位置会把整个曲库（歌曲、歌词、歌单、播放历史）搬过去，然后应用自动重启。")
                            .font(.system(size: 11))
                            .foregroundColor(.punkText.opacity(0.35))
                    }
                }
                .padding(20)
                .background(
                    RoundedRectangle(cornerRadius: 16)
                        .fill(Color.punkSurface)
                        .overlay(
                            RoundedRectangle(cornerRadius: 16)
                                .stroke(Color.white.opacity(0.05), lineWidth: 1)
                        )
                )

                Spacer(minLength: 40)
            }
            .padding(.horizontal, 28)
            .padding(.top, 8)
            .frame(maxWidth: 640, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func optionCard(
        active: Bool, icon: String, title: String, detail: String,
        disabled: Bool = false, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 13) {
                Image(systemName: icon)
                    .font(.system(size: 16))
                    .foregroundColor(active ? .punkTeal : .punkText.opacity(0.55))
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.system(size: 13, weight: active ? .semibold : .regular))
                        .foregroundColor(.punkText)
                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundColor(.punkText.opacity(0.45))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                if active {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 15))
                        .foregroundColor(.punkTeal)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .fill(active ? Color.punkTeal.opacity(0.12) : Color.punkElevated.opacity(0.6))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12)
                            .stroke(active ? Color.punkTeal.opacity(0.5) : Color.white.opacity(0.06), lineWidth: 1)
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled || location.moving)
        .opacity(disabled ? 0.45 : 1)
    }
}
