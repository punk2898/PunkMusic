import SwiftUI
import AppKit

enum ViewState { case wall, player }

/// 侧栏导航选择
enum SidebarSection: Hashable {
    case home, discover, artists, categories, playlists, settings
    case playlist(String)
}

struct RootView: View {
    @ObservedObject private var library = LibraryStore.shared
    @ObservedObject private var player = PlayerController.shared
    @StateObject private var acquire = AcquireService()

    @State private var viewState: ViewState = .wall
    @State private var searchOpen = false
    @State private var selection: SidebarSection = .home
    @State private var ambient = Color(red: 0.14, green: 0.17, blue: 0.30)
    @State private var keyMonitor: Any?

    var body: some View {
        ZStack {
            backgroundLayer

            VStack(spacing: 0) {
                if viewState == .player {
                    PlayerView(
                        player: player,
                        artwork: player.current.flatMap { library.artworks[$0.id] },
                        goWall: { withAnimation(.easeOut(duration: 0.22)) { viewState = .wall } }
                    )
                } else {
                    HStack(spacing: 0) {
                        Sidebar(selection: $selection)
                        VStack(spacing: 0) {
                            TopSearchBar(searchOpen: $searchOpen)
                            if selection == .discover {
                                DiscoverView(library: library, acquire: acquire)
                            } else if selection == .settings {
                                SettingsView()
                            } else {
                                WallView(
                                    library: library,
                                    player: player,
                                    acquire: acquire,
                                    selection: selection,
                                    onPlay: { track, queue in play(track, queue: queue) }
                                )
                            }
                        }
                    }
                }
                // 底部常驻播放条：首页和播放页共用；点封面展开/收起
                if player.current != nil {
                    PlayerBar(
                        player: player,
                        artwork: player.current.flatMap { library.artworks[$0.id] },
                        expand: {
                            withAnimation(.easeOut(duration: 0.25)) {
                                viewState = viewState == .player ? .wall : .player
                            }
                        }
                    )
                }
            }

            if searchOpen {
                PaletteView(acquire: acquire, isOpen: $searchOpen)
                    .transition(.opacity)
            }
        }
        .ignoresSafeArea()
        .onAppear(perform: installKeyMonitor)
        .onReceive(NotificationCenter.default.publisher(for: .punkPlayRequest)) { note in
            if let track = note.object as? Track {
                play(track, queue: nil)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .punkSearch)) { note in
            if let q = note.object as? String {
                acquire.pendingQuery = q
                withAnimation(.easeOut(duration: 0.18)) { searchOpen = true }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .punkFindSimilar)) { note in
            if let track = note.object as? Track {
                acquire.recommendations = []
                acquire.recommend(seed: track)
                withAnimation(.easeOut(duration: 0.18)) { searchOpen = true }
            }
        }
        .onChange(of: player.current) { _ in updateAmbient() }
        .onChange(of: library.artworks) { _ in updateAmbient() }
    }

    private var backgroundLayer: some View {
        ZStack {
            Color.punkBase
            RadialGradient(
                colors: [ambient.opacity(0.30), .clear],
                center: .init(x: 0.30, y: -0.1),
                startRadius: 0, endRadius: 900
            )
            RadialGradient(
                colors: [ambient.opacity(0.18), .clear],
                center: .init(x: 1.0, y: 1.15),
                startRadius: 0, endRadius: 760
            )
        }
        .animation(.easeInOut(duration: 1.2), value: ambient)
    }

    private func play(_ track: Track, queue: [Track]?) {
        player.play(track, queue: queue ?? library.tracks, artwork: library.artworks[track.id])
    }

    private func updateAmbient() {
        if let cur = player.current, let img = library.artworks[cur.id] {
            ambient = Color(nsColor: AmbientColor.average(of: img))
        }
    }

    /// Space 播放暂停 · ⌘K 搜索 · Esc 返回/关闭
    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let isTyping = NSApp.keyWindow?.firstResponder is NSTextView
            if event.keyCode == 53 { // esc
                if searchOpen {
                    searchOpen = false
                    return nil
                }
                if viewState == .player {
                    withAnimation(.easeOut(duration: 0.22)) { viewState = .wall }
                    return nil
                }
                return event
            }
            if event.modifierFlags.contains(.command),
               event.charactersIgnoringModifiers?.lowercased() == "k" {
                withAnimation(.easeOut(duration: 0.18)) { searchOpen = true }
                return nil
            }
            if event.keyCode == 49, !isTyping { // space
                player.toggle()
                return nil
            }
            return event
        }
    }
}

// MARK: 左侧栏

struct Sidebar: View {
    @Binding var selection: SidebarSection
    @ObservedObject private var playlistStore = TagStore.playlists
    @ObservedObject private var auto = AutoPlaylistService.shared
    @State private var playlistsExpanded = true

    private var playlistNames: [String] {
        var out = TagStore.presetPlaylists.map(\.name)
        for t in playlistStore.allTags where !out.contains(t) {
            out.append(t)
        }
        return out
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Spacer().frame(height: 44)   // 红绿灯区（在面板内）

            navItem("首页", icon: "house", .home)
            navItem("发现", icon: "antenna.radiowaves.left.and.right", .discover)
            navItem("歌手", icon: "music.mic", .artists)
            navItem("分类", icon: "square.grid.2x2", .categories)

            HStack(spacing: 0) {
                navItem("歌单", icon: "music.note.list", .playlists)
                Button {
                    withAnimation(.easeOut(duration: 0.18)) { playlistsExpanded.toggle() }
                } label: {
                    Image(systemName: playlistsExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundColor(.punkText.opacity(0.4))
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(.plain)
                .padding(.trailing, 10)
            }

            if playlistsExpanded {
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 1) {
                        ForEach(playlistNames, id: \.self) { name in
                            playlistRow(name)
                        }
                    }
                }
                .frame(maxHeight: 300)
            }

            Spacer()

            navItem("设置", icon: "gearshape", .settings)

            Button {
                auto.assign()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles").font(.system(size: 10))
                    Text(auto.running ? "AI 分配中…" : (auto.summary ?? "AI 分歌单"))
                }
                .font(.system(size: 11))
                .foregroundColor(auto.running ? .punkTeal : .punkText.opacity(0.5))
                .padding(.horizontal, 22)
                .padding(.vertical, 10)
            }
            .buttonStyle(.plain)
            .disabled(auto.running)
            .padding(.bottom, 10)
        }
        .frame(width: 208)
        .frame(maxHeight: .infinity)
        // 参考图：整块圆角面板，而非分隔线隔开；圆角与选中项一致
        .background(
            RoundedRectangle(cornerRadius: 18)
                .fill(Color.punkSurface)
                .overlay(
                    RoundedRectangle(cornerRadius: 18)
                        .stroke(Color.white.opacity(0.05), lineWidth: 1)
                )
        )
        .padding(.leading, 14)
        .padding(.top, 14)      // 与右侧搜索条顶部对齐；红绿灯在面板内
        .padding(.bottom, 14)
    }

    private func navItem(_ label: String, icon: String, _ target: SidebarSection) -> some View {
        let active = selection == target
        return Button {
            withAnimation(.easeOut(duration: 0.15)) { selection = target }
        } label: {
            HStack(spacing: 11) {
                Image(systemName: icon)
                    .font(.system(size: 13))
                    .frame(width: 18)
                Text(label).font(.system(size: 13, weight: active ? .semibold : .regular))
                Spacer(minLength: 0)
            }
            .foregroundColor(active ? .punkText : .punkText.opacity(0.55))
            .padding(.horizontal, 13)
            .padding(.vertical, 9)
            .background(
                RoundedRectangle(cornerRadius: 18)
                    .fill(active ? Color.white.opacity(0.09) : .clear)
            )
            .padding(.horizontal, 9)
        }
        .buttonStyle(.plain)
    }

    private func playlistRow(_ name: String) -> some View {
        let active = selection == .playlist(name)
        return Button {
            withAnimation(.easeOut(duration: 0.15)) { selection = .playlist(name) }
        } label: {
            HStack(spacing: 9) {
                Circle()
                    .fill(active ? Color.punkTeal : Color.white.opacity(0.14))
                    .frame(width: 5, height: 5)
                Text(name)
                    .font(.system(size: 12))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .foregroundColor(active ? .punkText : .punkText.opacity(0.5))
            .padding(.vertical, 6)
            .padding(.leading, 34)
            .padding(.trailing, 12)
            .background(
                RoundedRectangle(cornerRadius: 14)
                    .fill(active ? Color.white.opacity(0.07) : .clear)
                    .padding(.horizontal, 9)
            )
        }
        .buttonStyle(.plain)
    }
}

// MARK: 顶部搜索行

struct TopSearchBar: View {
    @Binding var searchOpen: Bool

    var body: some View {
        HStack(spacing: 14) {
            Button {
                withAnimation(.easeOut(duration: 0.18)) { searchOpen = true }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").font(.system(size: 12.5))
                    Text("找一首歌，收进私藏…").font(.system(size: 12.5))
                    Spacer(minLength: 16)
                    Text("⌘K")
                        .font(.system(size: 10.5))
                        .padding(.horizontal, 6).padding(.vertical, 1.5)
                        .overlay(
                            RoundedRectangle(cornerRadius: 4.5)
                                .stroke(Color.white.opacity(0.16), lineWidth: 1)
                        )
                }
                .foregroundColor(.punkText.opacity(0.55))
                .padding(.horizontal, 16).padding(.vertical, 10)
                .frame(width: 360)
                .background(
                    Capsule().fill(Color.punkElevated)
                        .overlay(Capsule().stroke(Color.white.opacity(0.08), lineWidth: 1))
                )
            }
            .buttonStyle(.plain)

            Spacer()

            TidyButton()
        }
        .padding(.leading, 28)
        .padding(.trailing, 24)
        .padding(.top, 18)      // 搜索条与左侧面板顶部齐平
        .padding(.bottom, 10)
        .contentShape(Rectangle())
        .background(WindowDragArea())
    }
}

// MARK: 底部播放条

struct PlayerBar: View {
    @ObservedObject var player: PlayerController
    let artwork: NSImage?
    var expand: () -> Void

    var body: some View {
        HStack(spacing: 16) {
            // 封面 + 歌名（点击展开全页歌词舞台）
            Button(action: expand) {
                HStack(spacing: 11) {
                    if let track = player.current {
                        CoverView(track: track, artwork: artwork, radius: 8, initialSize: 15)
                            .frame(width: 44, height: 44)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(track.displayTitle)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(.punkText)
                                .lineLimit(1)
                            Text(track.displayArtist)
                                .font(.system(size: 11))
                                .foregroundColor(.punkText.opacity(0.5))
                                .lineLimit(1)
                        }
                    }
                }
                .frame(width: 210, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("展开歌词")

            HStack(spacing: 20) {
                ControlButton(system: "backward.end.fill", size: 14) { player.skip(-1) }
                Button(action: { player.toggle() }) {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundColor(.white)
                        .frame(width: 38, height: 38)
                        .background(
                            Circle().fill(Color.white.opacity(0.14))
                                .overlay(Circle().stroke(Color.white.opacity(0.18), lineWidth: 1))
                        )
                }
                .buttonStyle(.plain)
                ControlButton(system: "forward.end.fill", size: 14) { player.skip(1) }
            }

            HStack(spacing: 10) {
                Text(fmt(player.progress))
                ProgressBar(player: player)
                Text(fmt(player.duration))
            }
            .font(.system(size: 10.5))
            .foregroundColor(.punkText.opacity(0.4))

            HStack(spacing: 7) {
                Image(systemName: "speaker.wave.2.fill")
                    .font(.system(size: 11))
                    .foregroundColor(.punkText.opacity(0.4))
                Slider(value: $player.volume, in: 0...1)
                    .controlSize(.mini)
                    .frame(width: 76)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(
            Color.punkSurface.opacity(0.97)
                .overlay(
                    Rectangle().fill(Color.white.opacity(0.06)).frame(height: 1),
                    alignment: .top
                )
        )
    }

    private func fmt(_ s: Double) -> String {
        guard s.isFinite, s > 0 else { return "0:00" }
        return String(format: "%d:%02d", Int(s) / 60, Int(s) % 60)
    }
}

/// 让顶栏可拖动窗口
struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ nsView: DragView, context: Context) {}

    final class DragView: NSView {
        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
        }
    }
}
