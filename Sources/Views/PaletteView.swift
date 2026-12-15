import SwiftUI

/// ⌘K 获取浮层：搜索 → 下载进曲库
struct PaletteView: View {
    @ObservedObject var acquire: AcquireService
    @Binding var isOpen: Bool

    @State private var query = ""
    @State private var debounce: Task<Void, Never>?
    @FocusState private var focused: Bool

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.62)
                .onTapGesture { isOpen = false }

            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 14))
                        .foregroundColor(.punkTeal)
                    TextField("歌名 / 歌手…", text: $query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 16))
                        .foregroundColor(.punkText)
                        .focused($focused)
                        .onSubmit { acquire.search(query) }
                    Text(acquire.searching ? "搜寻中…" : "回车搜索")
                        .font(.system(size: 10.5))
                        .foregroundColor(.punkText.opacity(0.35))
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 16)

                Divider().background(Color.white.opacity(0.07))

                ScrollView {
                    LazyVStack(spacing: 0) {
                        if query.trimmingCharacters(in: .whitespaces).isEmpty {
                            recommendSection
                        } else {
                            ForEach(acquire.results) { r in
                                ResultRow(
                                    result: r,
                                    state: acquire.states[r.id] ?? .idle,
                                    previewState: previewState(of: r),
                                    download: { acquire.download(r) },
                                    preview: { acquire.togglePreview(r) }
                                )
                                Divider().background(Color.white.opacity(0.045))
                            }
                            if !acquire.searching, acquire.results.isEmpty {
                                Text("没搜到，换个词试试")
                                    .font(.system(size: 12.5))
                                    .foregroundColor(.punkText.opacity(0.35))
                                    .padding(26)
                            }
                        }
                    }
                }
                .frame(maxHeight: 380)

                Text("esc 关闭 · 下载完成的歌会自动挂进私藏墙")
                    .font(.system(size: 11))
                    .foregroundColor(.punkText.opacity(0.32))
                    .padding(.vertical, 11)
            }
            .frame(width: 640)
            .background(
                RoundedRectangle(cornerRadius: 16)
                    .fill(Color.punkElevated.opacity(0.97))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16)
                            .stroke(Color.white.opacity(0.1), lineWidth: 1)
                    )
            )
            .shadow(color: .black.opacity(0.6), radius: 45, y: 24)
            .padding(.top, 110)
        }
        .ignoresSafeArea()
        .onAppear {
            focused = true
            if let q = acquire.pendingQuery {
                acquire.pendingQuery = nil
                query = q
                acquire.search(q)
            } else if acquire.recommendations.isEmpty {
                acquire.recommend()
            }
        }
        .onDisappear { acquire.stopPreview() }
        .onChange(of: query) { q in
            debounce?.cancel()
            debounce = Task {
                try? await Task.sleep(nanoseconds: 500_000_000)
                if !Task.isCancelled {
                    acquire.search(q)
                }
            }
        }
        .alert(
            "下载失败",
            isPresented: .init(
                get: { acquire.errorMessage != nil },
                set: { if !$0 { acquire.errorMessage = nil } }
            )
        ) {
            Button("好") { acquire.errorMessage = nil }
        } message: {
            Text(acquire.errorMessage ?? "")
        }
    }

    private func previewState(of r: SearchResult) -> PreviewState {
        if acquire.previewingID == r.id { return .playing }
        if acquire.previewLoadingID == r.id { return .loading }
        return .idle
    }

    /// 没输入时：按私藏口味推荐
    @ViewBuilder
    private var recommendSection: some View {
        HStack {
            Text(acquire.seedTitle.isEmpty
                 ? "不知道听什么？"
                 : "不知道听什么？从《\(acquire.seedTitle)》顺藤摸瓜")
                .font(.system(size: 11.5))
                .foregroundColor(.punkText.opacity(0.45))
                .lineLimit(1)
            Spacer()
            Button {
                acquire.recommendations = []
                acquire.recommend()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.clockwise").font(.system(size: 9.5))
                    Text("换一批").font(.system(size: 11.5))
                }
                .foregroundColor(.punkTeal.opacity(0.85))
            }
            .buttonStyle(.plain)
            .disabled(acquire.recommending)
        }
        .padding(.horizontal, 20)
        .padding(.top, 13)
        .padding(.bottom, 7)

        if acquire.recommending {
            Text("正在按你的私藏翻找相似的歌…")
                .font(.system(size: 12.5))
                .foregroundColor(.punkText.opacity(0.35))
                .padding(26)
        } else if acquire.recommendations.isEmpty {
            Text(LibraryStore.shared.tracks.isEmpty
                 ? "墙上先收一首歌，这里就能按口味推荐了"
                 : "没翻到合适的，点「换一批」再试")
                .font(.system(size: 12.5))
                .foregroundColor(.punkText.opacity(0.35))
                .padding(26)
        } else {
            ForEach(acquire.recommendations) { r in
                ResultRow(
                    result: r,
                    state: acquire.states[r.id] ?? .idle,
                    previewState: previewState(of: r),
                    download: { acquire.download(r) },
                    preview: { acquire.togglePreview(r) }
                )
                Divider().background(Color.white.opacity(0.045))
            }
        }
    }
}

enum PreviewState { case idle, loading, playing }

struct ResultRow: View {
    let result: SearchResult
    let state: DownloadState
    var previewState: PreviewState = .idle
    var download: () -> Void
    var preview: () -> Void = {}

    var body: some View {
        HStack(spacing: 13) {
            AsyncImage(url: result.thumbnailURL) { phase in
                if let img = phase.image {
                    img.resizable().aspectRatio(contentMode: .fill)
                } else {
                    fallbackGradient(for: result.id)
                }
            }
            .frame(width: 40, height: 40)
            .clipShape(RoundedRectangle(cornerRadius: 7))

            VStack(alignment: .leading, spacing: 2) {
                Text(result.title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundColor(.punkText)
                    .lineLimit(1)
                Text(result.channel + (result.durationString.isEmpty ? "" : " · \(result.durationString)"))
                    .font(.system(size: 11))
                    .foregroundColor(.punkText.opacity(0.42))
                    .lineLimit(1)
            }
            Spacer()
            if result.viewCount > 0 {
                Text(viewLabel)
                    .font(.system(size: 10))
                    .foregroundColor(.punkText.opacity(0.35))
            }
            previewButton
            downloadButton
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
    }

    private var viewLabel: String {
        let v = result.viewCount
        if v >= 100_000_000 { return String(format: "%.1f亿", Double(v) / 100_000_000) }
        if v >= 10_000 { return String(format: "%.0f万", Double(v) / 10_000) }
        return "\(v)"
    }

    @ViewBuilder
    private var previewButton: some View {
        Button(action: preview) {
            HStack(spacing: 4) {
                switch previewState {
                case .idle:
                    Image(systemName: "play.circle").font(.system(size: 12))
                    Text("试听")
                case .loading:
                    Text("缓冲…")
                case .playing:
                    Image(systemName: "waveform").font(.system(size: 11))
                    Text("暂停")
                }
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundColor(previewState == .idle ? .punkText.opacity(0.65) : .punkTeal)
            .frame(width: 64, height: 28)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(previewState == .idle ? Color.white.opacity(0.06) : Color.punkTeal.opacity(0.14))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(previewState == .idle ? Color.white.opacity(0.1) : Color.punkTeal.opacity(0.4), lineWidth: 1)
                    )
            )
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var downloadButton: some View {
        switch state {
        case .idle:
            Button(action: download) {
                Text("下载")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: 76, height: 28)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.punkTeal))
            }
            .buttonStyle(.plain)
        case .downloading:
            Text("下载中…")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(.punkTeal)
                .frame(width: 76, height: 28)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.punkTeal.opacity(0.16)))
        case .done:
            Text("✓ 已入库")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(.punkTeal)
                .frame(width: 76, height: 28)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.punkTeal.opacity(0.13)))
        case .failed:
            Button(action: download) {
                Text("重试")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Color(red: 1, green: 0.42, blue: 0.36))
                    .frame(width: 76, height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: 8)
                            .fill(Color(red: 1, green: 0.36, blue: 0.3).opacity(0.16))
                    )
            }
            .buttonStyle(.plain)
        }
    }
}
