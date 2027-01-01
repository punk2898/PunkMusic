import SwiftUI

/// 主内容区：hero 推荐 + 分类胶囊 + 封面墙（按侧栏选择分组）
struct WallView: View {
    @ObservedObject var library: LibraryStore
    @ObservedObject var player: PlayerController
    var selection: SidebarSection
    var onPlay: (Track, [Track]) -> Void

    @ObservedObject private var tagStore = TagStore.categories
    @ObservedObject private var playlistStore = TagStore.playlists

    @State private var filter = ""
    @State private var selectedCategory: String?
    @State private var newTagName = ""
    @State private var newTagTarget: Track?
    @State private var newTagIsPlaylist = false
    @State private var showNewTag = false

    // MARK: 数据切片

    private var shown: [Track] {
        let f = filter.trimmingCharacters(in: .whitespaces).lowercased()
        guard !f.isEmpty else { return library.tracks }
        return library.tracks.filter {
            "\($0.title) \($0.artist) \($0.album)".lowercased().contains(f)
        }
    }

    private var sections: [(title: String, tracks: [Track])] {
        switch selection {
        case .home, .discover, .settings:   // discover/settings 由各自页面接管，这里不会被渲染
            var tracks = shown
            if let cat = selectedCategory {
                tracks = tracks.filter { labels(of: $0).contains(cat) }
            }
            return [("", tracks)]
        case .artists:
            let groups = Dictionary(grouping: shown) {
                $0.displayArtist.isEmpty ? "未知歌手" : $0.displayArtist
            }
            return groups.keys.sorted().map { ($0, groups[$0]!) }
        case .categories:
            var groups: [String: [Track]] = [:]
            for t in shown {
                for l in labels(of: t) {
                    groups[l, default: []].append(t)
                }
            }
            return groups.keys.sorted().map { ($0, groups[$0]!) }
        case .playlists:
            var groups: [String: [Track]] = [:]
            for p in TagStore.presetPlaylists { groups[p.name] = [] }
            for t in shown {
                let lists = playlistStore.tags(for: t)
                for l in lists.isEmpty ? ["未入歌单"] : lists {
                    groups[l, default: []].append(t)
                }
            }
            // 预设在前（按定义序），AI 自建居中，未入歌单最后
            let presetOrder = Dictionary(
                uniqueKeysWithValues: TagStore.presetPlaylists.enumerated().map { ($1.name, $0) }
            )
            func rank(_ k: String) -> (Int, String) {
                k == "未入歌单" ? (Int.max, k) : (presetOrder[k] ?? 1000, k)
            }
            return groups.keys.sorted { rank($0) < rank($1) }.map { ($0, groups[$0]!) }
        case .playlist(let name):
            let tracks = shown.filter { playlistStore.tags(for: $0).contains(name) }
            return [(name, tracks)]
        }
    }

    /// 一首歌的分类标签（没打标签时退回曲风）
    private func labels(of t: Track) -> [String] {
        let tags = tagStore.tags(for: t)
        if !tags.isEmpty { return tags }
        return [t.genre.isEmpty ? "未分类" : t.genre.simplifiedCN]
    }

    private var allCategoryLabels: [String] {
        Array(Set(library.tracks.flatMap { labels(of: $0) })).sorted()
    }

    private var pageTitle: String {
        switch selection {
        case .home, .discover, .settings: return "私藏"
        case .artists: return "歌手"
        case .categories: return "分类"
        case .playlists: return "歌单"
        case .playlist(let name): return name
        }
    }

    private var showSectionHeaders: Bool {
        switch selection {
        case .artists, .categories, .playlists: return true
        default: return false
        }
    }

    private var allShownTracks: [Track] {
        sections.flatMap(\.tracks)
    }

    // MARK: 视图

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if selection == .home {
                    HeroCarousel(
                        library: library,
                        player: player,
                        onPlay: onPlay
                    )
                    .padding(.top, 6)
                }

                titleRow
                    .padding(.top, selection == .home ? 26 : 14)
                    .padding(.bottom, 14)

                if selection == .home, !allCategoryLabels.isEmpty {
                    CategoryChips(
                        labels: allCategoryLabels,
                        selected: $selectedCategory
                    )
                    .padding(.bottom, 18)
                }

                if library.tracks.isEmpty {
                    emptyWall
                } else {
                    sectionList
                }
            }
            .padding(.horizontal, 36)
            .padding(.bottom, 34)
        }
        .alert(newTagIsPlaylist ? "新建歌单" : "新建分类", isPresented: $showNewTag) {
            TextField(newTagIsPlaylist ? "歌单名" : "分类名", text: $newTagName)
            Button("添加") {
                let name = newTagName.trimmingCharacters(in: .whitespaces)
                if !name.isEmpty, let t = newTagTarget {
                    (newTagIsPlaylist ? playlistStore : tagStore).toggle(name, for: t)
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("把《\(newTagTarget?.displayTitle ?? "")》收进去")
        }
    }

    private var titleRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(pageTitle)
                .font(.system(size: 24, weight: .bold))
                .foregroundColor(.punkText)
            if !allShownTracks.isEmpty {
                Button {
                    if let first = allShownTracks.first {
                        onPlay(first, allShownTracks)
                    }
                } label: {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 19))
                        .foregroundColor(.white.opacity(0.85))
                }
                .buttonStyle(.plain)
                .help("连播")
                Text("\(allShownTracks.count) 首")
                    .font(.system(size: 12))
                    .foregroundColor(.punkText.opacity(0.4))
            }
            Spacer()
            if !library.tracks.isEmpty {
                TidyButton()
                TextField("过滤…", text: $filter)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .foregroundColor(.punkText)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .frame(width: 150)
                    .background(
                        RoundedRectangle(cornerRadius: 9)
                            .fill(Color.white.opacity(0.06))
                            .overlay(
                                RoundedRectangle(cornerRadius: 9)
                                    .stroke(Color.white.opacity(0.09), lineWidth: 1)
                            )
                    )
            }
        }
    }

    private var emptyWall: some View {
        VStack(spacing: 12) {
            Text("墙上还空着")
                .font(.system(size: 23, weight: .bold))
                .foregroundColor(.punkText.opacity(0.8))
            Text("按 ⌘K 搜一首歌 → 下载，它就挂上来了")
                .font(.system(size: 13.5))
                .foregroundColor(.punkText.opacity(0.42))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 90)
    }

    private var sectionList: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(sections, id: \.title) { section in
                if showSectionHeaders {
                    HStack(spacing: 10) {
                        Text(section.title)
                            .font(.system(size: 14, weight: .bold))
                            .foregroundColor(.punkText.opacity(0.55))
                        if !section.tracks.isEmpty {
                            Button {
                                if let first = section.tracks.first {
                                    onPlay(first, section.tracks)
                                }
                            } label: {
                                Image(systemName: "play.circle.fill")
                                    .font(.system(size: 15))
                                    .foregroundColor(.white.opacity(0.7))
                            }
                            .buttonStyle(.plain)
                            .help("连播这一组")
                            Text("\(section.tracks.count) 首")
                                .font(.system(size: 11))
                                .foregroundColor(.punkText.opacity(0.3))
                        }
                    }
                    .padding(.top, 10)
                }
                if section.tracks.isEmpty {
                    EmptyPlaylistRow(name: section.title)
                }
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 148, maximum: 200), spacing: 20)],
                    spacing: 24
                ) {
                    ForEach(section.tracks) { track in
                        WallCell(
                            track: track,
                            artwork: library.artworks[track.id],
                            isCurrent: player.current == track,
                            isPlaying: player.current == track && player.isPlaying
                        )
                        .onTapGesture { onPlay(track, section.tracks) }
                        .contextMenu { tagMenu(for: track) }
                    }
                }
            }
        }
    }

    /// 右键：找相似 / 加入歌单 / 添加分类
    @ViewBuilder
    private func tagMenu(for track: Track) -> some View {
        Button {
            NotificationCenter.default.post(name: .punkFindSimilar, object: track)
        } label: {
            Label("找相似的歌", systemImage: "wand.and.rays")
        }
        Divider()
        Menu("加入歌单") { menuItems(for: track, store: playlistStore, isPlaylist: true) }
        Menu("添加分类") { menuItems(for: track, store: tagStore, isPlaylist: false) }
    }

    @ViewBuilder
    private func menuItems(for track: Track, store: TagStore, isPlaylist: Bool) -> some View {
        let current = store.tags(for: track)
        ForEach(store.allTags, id: \.self) { tag in
            Button {
                store.toggle(tag, for: track)
            } label: {
                if current.contains(tag) {
                    Label(tag, systemImage: "checkmark")
                } else {
                    Text(tag)
                }
            }
        }
        if !store.allTags.isEmpty { Divider() }
        Button(isPlaylist ? "新建歌单…" : "新建分类…") {
            newTagTarget = track
            newTagName = ""
            newTagIsPlaylist = isPlaylist
            showNewTag = true
        }
    }
}

// MARK: - Hero 推荐轮播（本地曲库：按最近听的挑相似）

struct HeroCarousel: View {
    @ObservedObject var library: LibraryStore
    @ObservedObject var player: PlayerController
    var onPlay: (Track, [Track]) -> Void

    @State private var picks: [Track] = []
    @State private var current = 0
    private let timer = Timer.publish(every: 5, on: .main, in: .common).autoconnect()

    private var seedName: String {
        guard let last = player.history.last,
              let t = library.tracks.first(where: { $0.id.lastPathComponent == last })
        else { return "" }
        return t.displayTitle
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("接着听")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundColor(.punkText)
                Text(seedName.isEmpty
                     ? "从你的私藏里挑的"
                     : "按你最近听的《\(seedName)》挑的")
                    .font(.system(size: 11.5))
                    .foregroundColor(.punkText.opacity(0.42))
                    .lineLimit(1)
                Spacer()
                Button {
                    reroll()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.clockwise").font(.system(size: 9.5))
                        Text("换一批").font(.system(size: 11.5))
                    }
                    .foregroundColor(.punkTeal)
                }
                .buttonStyle(.plain)
            }

            if picks.isEmpty {
                placeholderDeck
            } else {
                deck
            }
        }
        .onAppear { if picks.isEmpty { reroll() } }
        .onChange(of: library.tracks.count) { _ in if picks.isEmpty { reroll() } }
        .onReceive(timer) { _ in
            let n = picks.count
            guard n > 1 else { return }
            withAnimation(.spring(response: 0.55, dampingFraction: 0.82)) {
                current = (current + 1) % n
            }
        }
    }

    /// 本地相似度推荐：按最近听的歌的 歌手/歌单/分类/曲风 给全库打分
    private func reroll() {
        let tracks = library.tracks
        guard !tracks.isEmpty else { picks = []; return }
        let recentNames = Array(player.history.suffix(8))
        let recent = tracks.filter { recentNames.contains($0.id.lastPathComponent) }

        guard !recent.isEmpty else {
            picks = Array(tracks.shuffled().prefix(8))
            current = 0
            return
        }

        let cats = TagStore.categories
        let lists = TagStore.playlists
        let seedArtists = Set(recent.map(\.displayArtist))
        let seedGenres = Set(recent.map { $0.genre.simplifiedCN })
        let seedCats = Set(recent.flatMap { cats.tags(for: $0) })
        let seedLists = Set(recent.flatMap { lists.tags(for: $0) })
        let lastPlayed = Set(recentNames.suffix(3))   // 刚听过的不再推

        var scored: [(Track, Double)] = []
        for t in tracks where !lastPlayed.contains(t.id.lastPathComponent) {
            var s = Double.random(in: 0...1.5)
            if seedArtists.contains(t.displayArtist) { s += 3 }
            if !t.genre.isEmpty, seedGenres.contains(t.genre.simplifiedCN) { s += 1.5 }
            s += Double(Set(cats.tags(for: t)).intersection(seedCats).count) * 2
            s += Double(Set(lists.tags(for: t)).intersection(seedLists).count) * 2
            scored.append((t, s))
        }
        picks = scored.sorted { $0.1 > $1.1 }.prefix(8).map(\.0)
        current = 0
    }

    /// 层叠轮播：中间聚焦，两侧叠在后面
    private var deck: some View {
        ZStack {
            ForEach(Array(picks.enumerated()), id: \.element.id) { i, t in
                // 环形距离：永远中间 1 张大、两侧各 2 张渐小，共 5 张可见
                let d = wrapped(i - current)
                if abs(d) <= 2 {
                    HeroCard(
                        track: t,
                        artwork: library.artworks[t.id],
                        isFocused: d == 0,
                        isPlaying: player.current == t && player.isPlaying,
                        play: { onPlay(t, picks) }
                    )
                    .scaleEffect(d == 0 ? 1 : (abs(d) == 1 ? 0.8 : 0.63))
                    .offset(x: CGFloat(d.signum()) * (abs(d) == 1 ? 195 : 330))
                    .zIndex(10 - Double(abs(d)))
                    .onTapGesture {
                        if d != 0 {
                            withAnimation(.spring(response: 0.5, dampingFraction: 0.8)) { current = i }
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 290)
        .clipped()   // 不溢出到侧栏区域
    }

    /// i-current 映射到环形距离 [-n/2, n/2]
    private func wrapped(_ raw: Int) -> Int {
        let n = picks.count
        guard n > 0 else { return raw }
        var d = raw % n
        if d > n / 2 { d -= n }
        if d < -n / 2 { d += n }
        return d
    }

    private var placeholderDeck: some View {
        ZStack {
            ForEach([-2, 2, -1, 1, 0], id: \.self) { d in
                RoundedRectangle(cornerRadius: 18)
                    .fill(Color.punkElevated.opacity(d == 0 ? 0.75 : 0.45))
                    .overlay(
                        RoundedRectangle(cornerRadius: 18)
                            .stroke(Color.white.opacity(0.06), lineWidth: 1)
                    )
                    .frame(width: 280, height: 280)
                    .scaleEffect(d == 0 ? 1 : (abs(d) == 1 ? 0.8 : 0.63))
                    .offset(x: CGFloat(d.signum()) * (abs(d) == 1 ? 195 : 330))
            }
            Text("先收一首歌，这里就会帮你挑着听")
                .font(.system(size: 12.5))
                .foregroundColor(.punkText.opacity(0.45))
                .zIndex(20)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 290)
        .clipped()
    }
}

/// 本地歌的大图卡：封面全出血，聚焦时叠歌名和半透明播放键
struct HeroCard: View {
    let track: Track
    let artwork: NSImage?
    var isFocused: Bool = true
    let isPlaying: Bool
    var play: () -> Void

    @State private var hovering = false

    private let side: CGFloat = 280   // 正方形卡，圆角与侧栏面板一致

    var body: some View {
        ZStack {
            // 封面全出血
            Group {
                if let img = artwork {
                    Image(nsImage: img)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    ZStack {
                        fallbackGradient(for: track.id.path)
                        Text(String(track.displayTitle.prefix(2)))
                            .font(.system(size: 44, weight: .bold))
                            .foregroundColor(.white.opacity(0.9))
                    }
                }
            }
            .frame(width: side, height: side)
            .clipped()

            if isFocused {
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0.5),
                        .init(color: .black.opacity(0.85), location: 1),
                    ],
                    startPoint: .top, endPoint: .bottom
                )

                VStack {
                    Spacer()
                    HStack(alignment: .bottom, spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(track.displayTitle)
                                .font(.system(size: 18, weight: .bold))
                                .foregroundColor(.white)
                                .lineLimit(2)
                            Text(track.displayArtist)
                                .font(.system(size: 12.5))
                                .foregroundColor(.white.opacity(0.62))
                                .lineLimit(1)
                        }
                        Spacer()
                        Button(action: play) {
                            ZStack {
                                Circle()
                                    .fill(Color.white.opacity(isPlaying || hovering ? 0.24 : 0.16))
                                    .overlay(Circle().stroke(Color.white.opacity(0.35), lineWidth: 1))
                                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundColor(.white)
                                    .offset(x: isPlaying ? 0 : 1.5)
                            }
                            .frame(width: 48, height: 48)
                        }
                        .buttonStyle(.plain)
                        .help(isPlaying ? "暂停" : "播放")
                    }
                }
                .padding(16)
            } else {
                Color.black.opacity(0.28)   // 侧卡压暗
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: 18))
        .overlay(
            RoundedRectangle(cornerRadius: 18)
                .stroke(Color.white.opacity(isFocused ? 0.1 : 0.05), lineWidth: 1)
        )
        .shadow(color: .black.opacity(isFocused ? 0.5 : 0.3), radius: isFocused ? 20 : 10, y: 10)
        .animation(.easeOut(duration: 0.18), value: hovering)
        .onHover { hovering = $0 }
    }
}


// MARK: - 分类胶囊

struct CategoryChips: View {
    let labels: [String]
    @Binding var selected: String?

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip("全部", active: selected == nil) { selected = nil }
                ForEach(labels, id: \.self) { l in
                    chip(l, active: selected == l) {
                        selected = (selected == l) ? nil : l
                    }
                }
            }
        }
    }

    private func chip(_ label: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 11.5, weight: active ? .semibold : .regular))
                .foregroundColor(active ? .white : .punkText.opacity(0.6))
                .padding(.horizontal, 13).padding(.vertical, 6)
                .background(
                    Capsule().fill(active ? Color.punkTeal : Color.white.opacity(0.06))
                        .overlay(Capsule().stroke(
                            active ? Color.punkTeal : Color.white.opacity(0.08), lineWidth: 1))
                )
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 封面格子

struct WallCell: View {
    let track: Track
    let artwork: NSImage?
    let isCurrent: Bool
    let isPlaying: Bool

    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .bottomTrailing) {
                CoverView(track: track, artwork: artwork, radius: 16, initialSize: 25)
                    .overlay(
                        ZStack {
                            if hovering {
                                Color.black.opacity(0.4)
                                Image(systemName: "play.fill")
                                    .font(.system(size: 26))
                                    .foregroundColor(.white)
                                    .shadow(color: .black.opacity(0.6), radius: 8)
                            }
                        }
                        .cornerRadius(16)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 16)
                            .stroke(isCurrent ? Color.punkTeal.opacity(0.9) : .clear, lineWidth: 2)
                    )
                if isPlaying {
                    EqualizerBars()
                        .padding(10)
                }
            }
            .shadow(color: .black.opacity(hovering ? 0.6 : 0.45), radius: hovering ? 18 : 12, y: hovering ? 14 : 8)
            .offset(y: hovering ? -4 : 0)
            .animation(.easeOut(duration: 0.18), value: hovering)
            .onHover { hovering = $0 }

            Text(track.displayTitle)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundColor(isCurrent ? .punkTeal : .punkText)
                .lineLimit(1)
                .padding(.top, 9)
            Text(track.displayArtist)
                .font(.system(size: 11))
                .foregroundColor(.punkText.opacity(0.45))
                .lineLimit(1)
                .padding(.top, 1)
        }
        .contentShape(Rectangle())
    }
}

/// 封面（有图用图，无图用渐变+首字）
struct CoverView: View {
    let track: Track
    let artwork: NSImage?
    let radius: CGFloat
    let initialSize: CGFloat

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .bottomLeading) {
                if let img = artwork {
                    Image(nsImage: img)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: geo.size.width, height: geo.size.width)
                } else {
                    fallbackGradient(for: track.id.path)
                    Text(String(track.displayTitle.prefix(2)))
                        .font(.system(size: initialSize, weight: .bold))
                        .foregroundColor(.white.opacity(0.92))
                        .shadow(color: .black.opacity(0.4), radius: 6)
                        .padding(10)
                }
                LinearGradient(
                    colors: [.white.opacity(0.14), .clear],
                    startPoint: .topLeading, endPoint: .center
                )
            }
            .frame(width: geo.size.width, height: geo.size.width)
            .clipShape(RoundedRectangle(cornerRadius: radius))
        }
        .aspectRatio(1, contentMode: .fit)
    }
}

struct EqualizerBars: View {
    @State private var animating = false

    var body: some View {
        HStack(alignment: .bottom, spacing: 2.5) {
            bar(height: 7, delay: 0)
            bar(height: 13, delay: 0.2)
            bar(height: 9, delay: 0.45)
        }
        .frame(height: 13, alignment: .bottom)
        .onAppear { animating = true }
    }

    private func bar(height: CGFloat, delay: Double) -> some View {
        RoundedRectangle(cornerRadius: 1.5)
            .fill(Color.punkTeal)
            .frame(width: 3, height: height)
            .scaleEffect(y: animating ? 1 : 0.45, anchor: .bottom)
            .animation(
                .easeInOut(duration: 0.45).repeatForever(autoreverses: true).delay(delay),
                value: animating
            )
    }
}

/// 空的预设歌单：一键去搜这类歌
struct EmptyPlaylistRow: View {
    let name: String

    var body: some View {
        if let preset = TagStore.presetPlaylists.first(where: { $0.name == name }) {
            Button {
                NotificationCenter.default.post(name: .punkSearch, object: preset.query)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "plus.magnifyingglass").font(.system(size: 11))
                    Text("还空着 · 搜一批这类歌")
                }
                .font(.system(size: 12))
                .foregroundColor(.punkTeal.opacity(0.85))
                .padding(.vertical, 6)
            }
            .buttonStyle(.plain)
        } else {
            Text("还空着 · 右键歌曲「加入歌单」收进来")
                .font(.system(size: 12))
                .foregroundColor(.punkText.opacity(0.35))
                .padding(.vertical, 6)
        }
    }
}

/// 「整理」：iTunes 元数据刮削入口 + 进度/结果
struct TidyButton: View {
    @ObservedObject private var meta = MetadataService.shared

    var body: some View {
        Button {
            meta.refreshAll()
        } label: {
            HStack(spacing: 5) {
                if meta.filing {
                    Text("AI 归类中…")
                } else if meta.running {
                    Text("整理中 \(meta.done)/\(meta.total)")
                } else {
                    Image(systemName: "wand.and.stars").font(.system(size: 10.5))
                    Text(meta.summary ?? "整理")
                }
            }
            .font(.system(size: 11.5))
            .foregroundColor(meta.running ? .punkTeal : .punkText.opacity(0.6))
            .padding(.horizontal, 11).padding(.vertical, 6)
            .background(
                Capsule().fill(Color.white.opacity(0.06))
                    .overlay(Capsule().stroke(Color.white.opacity(0.08), lineWidth: 1))
            )
        }
        .buttonStyle(.plain)
        .disabled(meta.running)
        .help("刷新歌曲信息和封面，再让 AI 把漏掉的歌归进歌单")
    }
}
