import Foundation
import SwiftUI
import AVFoundation
import UniformTypeIdentifiers

/// 一首歌（iOS 端）
struct IOSTrack: Identifiable, Equatable {
    let id: URL
    var title: String
    var artist: String
    var album: String
    var addedAt: Date
    var downloading = false      // iCloud 占位文件，还在下载

    static func == (l: IOSTrack, r: IOSTrack) -> Bool { l.id == r.id }

    var displayTitle: String {
        var t = title
        for pattern in ["『[^』]*』", "「[^」]*」", "【[^】]*】"] {
            t = t.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        for pattern in ["\\s*[\\(（\\[][^\\)）\\]]*(Official|MV|Music Video|官方|歌词|歌詞|Lyric|Audio|HD|4K|无损|無損)[^\\)）\\]]*[\\)）\\]]",
                        "\\s*-\\s*Official.*$"] {
            t = t.replacingOccurrences(of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
        }
        return t.replacingOccurrences(of: "[\\s\\-·|/]+$", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
            .simplifiedCN
    }

    var displayArtist: String {
        artist.replacingOccurrences(of: "\\s*(- Topic)$", with: "", options: [.regularExpression, .caseInsensitive])
            .trimmingCharacters(in: .whitespaces)
            .simplifiedCN
    }
}

/// 曲库：用户在文件 app 里选中的 iCloud「Punk Music」文件夹（安全书签持久化），
/// 加上本 app 自己的 Documents（隔空投送/文件共享导入）
@MainActor
final class IOSLibrary: ObservableObject {
    static let shared = IOSLibrary()

    @Published var tracks: [IOSTrack] = []
    @Published var artworks: [URL: UIImage] = [:]
    @Published var folderName: String?
    @Published var scanning = false
    @Published var needsFolder = true

    private static let bookmarkKey = "libraryBookmark"
    private(set) var libraryURL: URL?

    private static let audioExts: Set<String> = ["m4a", "mp3", "flac", "wav", "aiff", "aac", "ogg", "opus"]

    init() {
        restoreBookmark()
        Task { await scan() }
    }

    // MARK: 文件夹授权

    private func restoreBookmark() {
        guard let data = UserDefaults.standard.data(forKey: Self.bookmarkKey) else { return }
        var stale = false
        if let url = try? URL(resolvingBookmarkData: data, bookmarkDataIsStale: &stale),
           url.startAccessingSecurityScopedResource() {
            libraryURL = url
            folderName = url.lastPathComponent
            needsFolder = false
            if stale, let fresh = try? url.bookmarkData() {
                UserDefaults.standard.set(fresh, forKey: Self.bookmarkKey)
            }
        }
    }

    func setFolder(_ url: URL) {
        guard url.startAccessingSecurityScopedResource() else { return }
        if let data = try? url.bookmarkData() {
            UserDefaults.standard.set(data, forKey: Self.bookmarkKey)
        }
        libraryURL = url
        folderName = url.lastPathComponent
        needsFolder = false
        Task { await scan() }
    }

    // MARK: 扫描

    func scan() async {
        guard !scanning else { return }
        scanning = true
        defer { scanning = false }

        var dirs: [URL] = []
        if let lib = libraryURL { dirs.append(lib) }
        if let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
            dirs.append(docs)
        }

        var found: [IOSTrack] = []
        var seen = Set<String>()
        for dir in dirs {
            let files = (try? FileManager.default.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.creationDateKey],
                options: []
            )) ?? []
            for url in files {
                let name = url.lastPathComponent
                // iCloud 没下载完的占位：「.歌名.m4a.icloud」→ 触发下载，先占位显示
                if name.hasSuffix(".icloud") {
                    let real = String(name.dropFirst().dropLast(".icloud".count))
                    guard Self.audioExts.contains((real as NSString).pathExtension.lowercased()),
                          !seen.contains(real) else { continue }
                    seen.insert(real)
                    try? FileManager.default.startDownloadingUbiquitousItem(at: url)
                    let base = (real as NSString).deletingPathExtension
                    found.append(placeholderTrack(dir: dir, real: real, base: base))
                    continue
                }
                guard Self.audioExts.contains(url.pathExtension.lowercased()),
                      !seen.contains(name) else { continue }
                seen.insert(name)
                let created = (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
                var track = IOSTrack(
                    id: url,
                    title: url.deletingPathExtension().lastPathComponent,
                    artist: "", album: "", addedAt: created
                )
                await loadMetadata(into: &track, from: url)
                found.append(track)
            }
        }
        tracks = found.sorted { $0.addedAt > $1.addedAt }
    }

    private func placeholderTrack(dir: URL, real: String, base: String) -> IOSTrack {
        var t = IOSTrack(
            id: dir.appendingPathComponent(real),
            title: base, artist: "", album: "", addedAt: .distantPast
        )
        if base.contains(" - ") {
            let parts = base.components(separatedBy: " - ")
            t.artist = parts[0]
            t.title = parts.dropFirst().joined(separator: " - ")
        }
        t.downloading = true
        return t
    }

    private func loadMetadata(into track: inout IOSTrack, from url: URL) async {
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
                    if artworks[url] == nil,
                       let data = try? await item.load(.dataValue),
                       let img = UIImage(data: data) {
                        artworks[url] = img
                    }
                default: break
                }
            }
        }
        if track.artist.isEmpty, track.title.contains(" - ") {
            let parts = track.title.components(separatedBy: " - ")
            track.artist = parts[0]
            track.title = parts.dropFirst().joined(separator: " - ")
        }
    }
}

// MARK: - 文件夹选择器

struct FolderPicker: UIViewControllerRepresentable {
    let onPick: (URL) -> Void

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ vc: UIDocumentPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: (URL) -> Void
        init(onPick: @escaping (URL) -> Void) { self.onPick = onPick }

        func documentPicker(_ controller: UIDocumentPickerViewController,
                            didPickDocumentsAt urls: [URL]) {
            if let url = urls.first { onPick(url) }
        }
    }
}
