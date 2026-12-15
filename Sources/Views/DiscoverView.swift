import SwiftUI

/// 发现页：知名榜单推荐，点一首 → 打开 ⌘K 搜这首（可试听/下载）
struct DiscoverView: View {
    @ObservedObject var library: LibraryStore
    @ObservedObject var acquire: AcquireService
    @ObservedObject private var charts = ChartService.shared

    @State private var source: ChartSource = .billboard

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text("发现")
                        .font(.system(size: 24, weight: .bold))
                        .foregroundColor(.punkText)
                    Text(source.subtitle + " · 点一首去搜来听")
                        .font(.system(size: 12))
                        .foregroundColor(.punkText.opacity(0.4))
                    Spacer()
                    Button {
                        charts.load(source, force: true)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.clockwise").font(.system(size: 9.5))
                            Text("刷新").font(.system(size: 11.5))
                        }
                        .foregroundColor(.punkTeal)
                    }
                    .buttonStyle(.plain)
                    .disabled(charts.loading.contains(source.rawValue))
                }
                .padding(.top, 14)
                .padding(.bottom, 14)

                // 榜单胶囊
                HStack(spacing: 8) {
                    ForEach(ChartSource.allCases) { s in
                        Button {
                            source = s
                            charts.load(s)
                        } label: {
                            Text(s.title)
                                .font(.system(size: 11.5, weight: source == s ? .semibold : .regular))
                                .foregroundColor(source == s ? .white : .punkText.opacity(0.6))
                                .padding(.horizontal, 13).padding(.vertical, 6)
                                .background(
                                    Capsule().fill(source == s ? Color.punkTeal : Color.white.opacity(0.06))
                                        .overlay(Capsule().stroke(
                                            source == s ? Color.punkTeal : Color.white.opacity(0.08),
                                            lineWidth: 1))
                                )
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer()
                }
                .padding(.bottom, 16)

                chartList
            }
            .padding(.horizontal, 36)
            .padding(.bottom, 34)
        }
        .onAppear { charts.load(source) }
    }

    @ViewBuilder
    private var chartList: some View {
        if let list = charts.songs[source.rawValue] {
            LazyVStack(spacing: 4) {
                ForEach(list) { song in
                    ChartRow(
                        song: song,
                        artworkURL: song.artworkURL ?? charts.artworks[charts.artworkKey(song)],
                        inLibrary: isInLibrary(song),
                        previewState: previewState(of: song),
                        preview: { acquire.previewChart(name: song.name, artist: song.artist) },
                        search: {
                            NotificationCenter.default.post(
                                name: .punkSearch,
                                object: "\(song.name) \(song.artist)"
                            )
                        }
                    )
                    .onAppear { charts.fetchArtwork(for: song) }
                }
            }
        } else if charts.failed.contains(source.rawValue) {
            VStack(spacing: 10) {
                Text("榜单没拉下来")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.punkText.opacity(0.7))
                Button("再试一次") { charts.load(source, force: true) }
                    .buttonStyle(.plain)
                    .font(.system(size: 12.5))
                    .foregroundColor(.punkTeal)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 80)
        } else {
            VStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("正在拉\(source.title)…")
                    .font(.system(size: 12.5))
                    .foregroundColor(.punkText.opacity(0.4))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 80)
        }
    }

    private func previewState(of song: ChartSong) -> PreviewState {
        let key = "\(song.name)|\(song.artist)"
        if acquire.chartPreviewKey == key, acquire.previewingID != nil { return .playing }
        if acquire.chartPreviewLoading == key { return .loading }
        return .idle
    }

    /// 榜单歌是否已在私藏（歌名互相包含即认为同一首）
    private func isInLibrary(_ song: ChartSong) -> Bool {
        let n = song.name.simplifiedCN.lowercased()
        return library.tracks.contains {
            let t = $0.displayTitle.lowercased()
            return t == n || t.contains(n) || n.contains(t)
        }
    }
}

/// 榜单行：排名 + 封面 + 歌名/歌手 + 搜索入口
struct ChartRow: View {
    let song: ChartSong
    let artworkURL: URL?
    let inLibrary: Bool
    let previewState: PreviewState
    var preview: () -> Void
    var search: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: search) {
            HStack(spacing: 14) {
                Text("\(song.rank)")
                    .font(.system(size: song.rank <= 3 ? 17 : 13, weight: .bold, design: .rounded))
                    .foregroundColor(song.rank <= 3 ? .punkTeal : .punkText.opacity(0.35))
                    .frame(width: 30, alignment: .center)

                AsyncImage(url: artworkURL) { phase in
                    if let img = phase.image {
                        img.resizable().aspectRatio(contentMode: .fill)
                    } else {
                        RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.05))
                            .overlay(
                                Image(systemName: "music.note")
                                    .font(.system(size: 13))
                                    .foregroundColor(.white.opacity(0.15))
                            )
                    }
                }
                .frame(width: 42, height: 42)
                .clipShape(RoundedRectangle(cornerRadius: 8))

                VStack(alignment: .leading, spacing: 2) {
                    Text(song.name.simplifiedCN)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.punkText)
                        .lineLimit(1)
                    Text(song.artist.simplifiedCN)
                        .font(.system(size: 11))
                        .foregroundColor(.punkText.opacity(0.45))
                        .lineLimit(1)
                }
                Spacer()

                // 试听按钮：hover 或正在加载/播放时显示
                if hovering || previewState != .idle {
                    Button(action: preview) {
                        HStack(spacing: 4) {
                            switch previewState {
                            case .idle:
                                Image(systemName: "play.fill").font(.system(size: 9))
                                Text("试听").font(.system(size: 10.5, weight: .semibold))
                            case .loading:
                                ProgressView().controlSize(.mini)
                                Text("缓冲…").font(.system(size: 10.5, weight: .semibold))
                            case .playing:
                                Image(systemName: "waveform").font(.system(size: 10))
                                Text("暂停").font(.system(size: 10.5, weight: .semibold))
                            }
                        }
                        .foregroundColor(previewState == .idle ? .punkText.opacity(0.85) : .punkTeal)
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .frame(height: 24)
                        .background(
                            Capsule().fill(previewState == .idle
                                           ? Color.white.opacity(0.1)
                                           : Color.punkTeal.opacity(0.14))
                        )
                    }
                    .buttonStyle(.plain)
                }

                if inLibrary {
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark").font(.system(size: 9, weight: .bold))
                        Text("已入库").font(.system(size: 10.5, weight: .semibold))
                    }
                    .foregroundColor(.punkTeal)
                    .padding(.horizontal, 9).padding(.vertical, 4)
                    .background(Capsule().fill(Color.punkTeal.opacity(0.14)))
                } else if hovering {
                    HStack(spacing: 4) {
                        Image(systemName: "magnifyingglass").font(.system(size: 9.5))
                        Text("下载").font(.system(size: 10.5, weight: .semibold))
                    }
                    .foregroundColor(.punkText.opacity(0.85))
                    .padding(.horizontal, 9).padding(.vertical, 4)
                    .background(Capsule().fill(Color.white.opacity(0.1)))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .fill(hovering ? Color.white.opacity(0.05) : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
