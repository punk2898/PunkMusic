import SwiftUI

// MARK: - 根视图

struct IOSRootView: View {
    @ObservedObject private var library = IOSLibrary.shared
    @ObservedObject private var player = IOSPlayer.shared
    @State private var showPicker = false
    @State private var showPlayer = false

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.punkBase.ignoresSafeArea()

            if library.needsFolder && library.tracks.isEmpty {
                Onboarding { showPicker = true }
            } else {
                WallScreen(
                    library: library, player: player,
                    pickFolder: { showPicker = true },
                    openPlayer: { showPlayer = true }
                )
            }

            if player.current != nil {
                MiniBar(player: player, library: library) { showPlayer = true }
            }
        }
        .sheet(isPresented: $showPicker) {
            FolderPicker { url in library.setFolder(url) }
                .ignoresSafeArea()
        }
        .fullScreenCover(isPresented: $showPlayer) {
            PlayerScreen(player: player, library: library)
        }
    }
}

// MARK: - 首次引导

struct Onboarding: View {
    var pick: () -> Void

    var body: some View {
        VStack(spacing: 18) {
            Spacer()
            Text("PUNK 2898")
                .font(.system(size: 34, weight: .heavy, design: .rounded))
                .foregroundColor(.punkText)
            Text("私藏音乐，装进口袋")
                .font(.system(size: 15))
                .foregroundColor(.punkText.opacity(0.55))
            Spacer()
            VStack(alignment: .leading, spacing: 14) {
                Label("打开过 Mac 版并开启 iCloud 曲库", systemImage: "1.circle.fill")
                Label("下面选中 iCloud 云盘里的「Punk Music」文件夹", systemImage: "2.circle.fill")
                Label("歌和歌词就都在这儿了", systemImage: "3.circle.fill")
            }
            .font(.system(size: 14))
            .foregroundColor(.punkText.opacity(0.75))
            .padding(22)
            .background(RoundedRectangle(cornerRadius: 18).fill(Color.punkSurface))
            .padding(.horizontal, 28)

            Button(action: pick) {
                HStack(spacing: 10) {
                    Image(systemName: "icloud.fill")
                    Text("选择曲库文件夹")
                }
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(Color(red: 0.1, green: 0.06, blue: 0.01))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
                .background(RoundedRectangle(cornerRadius: 16).fill(Color.punkYellow))
            }
            .padding(.horizontal, 28)
            .padding(.bottom, 40)
        }
    }
}

// MARK: - 封面墙

struct WallScreen: View {
    @ObservedObject var library: IOSLibrary
    @ObservedObject var player: IOSPlayer
    var pickFolder: () -> Void
    var openPlayer: () -> Void

    private let cols = [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)]

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text("私藏")
                        .font(.system(size: 30, weight: .bold))
                        .foregroundColor(.punkText)
                    Text("\(library.tracks.count) 首")
                        .font(.system(size: 13))
                        .foregroundColor(.punkText.opacity(0.4))
                    Spacer()
                    Button(action: pickFolder) {
                        Image(systemName: "folder.badge.gearshape")
                            .font(.system(size: 16))
                            .foregroundColor(.punkText.opacity(0.5))
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)

                if library.scanning && library.tracks.isEmpty {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("正在读曲库…")
                            .font(.system(size: 13))
                            .foregroundColor(.punkText.opacity(0.5))
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 30)
                }

                LazyVGrid(columns: cols, spacing: 18) {
                    ForEach(library.tracks) { track in
                        TrackCell(
                            track: track,
                            artwork: library.artworks[track.id],
                            playing: player.current == track
                        ) {
                            if player.current == track {
                                openPlayer()
                            } else {
                                player.play(track, queue: library.tracks,
                                            artwork: library.artworks[track.id])
                                openPlayer()
                            }
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 14)
                .padding(.bottom, 120)
            }
        }
        .refreshable { await library.scan() }
    }
}

struct TrackCell: View {
    let track: IOSTrack
    let artwork: UIImage?
    let playing: Bool
    var tap: () -> Void

    var body: some View {
        Button(action: tap) {
            VStack(alignment: .leading, spacing: 8) {
                Color.clear
                    .aspectRatio(1, contentMode: .fit)
                    .overlay {
                        if let img = artwork {
                            Image(uiImage: img)
                                .resizable().aspectRatio(contentMode: .fill)
                        } else {
                            ZStack {
                                fallbackGradient(for: track.displayTitle)
                                Text(String(track.displayTitle.prefix(1)))
                                    .font(.system(size: 38, weight: .bold))
                                    .foregroundColor(.white.opacity(0.85))
                            }
                        }
                    }
                    .overlay {
                            if track.downloading {
                            ZStack {
                                Color.black.opacity(0.45)
                                VStack(spacing: 6) {
                                    Image(systemName: "icloud.and.arrow.down")
                                        .font(.system(size: 20))
                                    Text("iCloud 下载中")
                                        .font(.system(size: 11))
                                }
                                .foregroundColor(.white.opacity(0.9))
                            }
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        if playing {
                            Image(systemName: "waveform")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundColor(.white)
                                .padding(7)
                                .background(Circle().fill(Color.punkTeal))
                                .padding(8)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 16))

                Text(track.displayTitle)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundColor(.punkText)
                    .lineLimit(1)
                Text(track.displayArtist.isEmpty ? "未知歌手" : track.displayArtist)
                    .font(.system(size: 11.5))
                    .foregroundColor(.punkText.opacity(0.45))
                    .lineLimit(1)
            }
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 迷你播放条

struct MiniBar: View {
    @ObservedObject var player: IOSPlayer
    @ObservedObject var library: IOSLibrary
    var expand: () -> Void

    var body: some View {
        if let track = player.current {
            HStack(spacing: 12) {
                Group {
                    if let img = library.artworks[track.id] {
                        Image(uiImage: img).resizable().aspectRatio(contentMode: .fill)
                    } else {
                        fallbackGradient(for: track.displayTitle)
                    }
                }
                .frame(width: 42, height: 42)
                .clipShape(RoundedRectangle(cornerRadius: 10))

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
                Spacer()
                Button { player.toggle() } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundColor(.punkText)
                        .frame(width: 40, height: 40)
                }
                Button { player.skip(1) } label: {
                    Image(systemName: "forward.end.fill")
                        .font(.system(size: 15))
                        .foregroundColor(.punkText.opacity(0.75))
                        .frame(width: 36, height: 40)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 20)
                    .fill(Color.punkElevated)
                    .overlay(RoundedRectangle(cornerRadius: 20)
                        .stroke(Color.white.opacity(0.08), lineWidth: 1))
                    .shadow(color: .black.opacity(0.5), radius: 20, y: 8)
            )
            .padding(.horizontal, 14)
            .padding(.bottom, 8)
            .contentShape(Rectangle())
            .onTapGesture(perform: expand)
        }
    }
}

// MARK: - 播放页（封面 + 歌词）

struct PlayerScreen: View {
    @ObservedObject var player: IOSPlayer
    @ObservedObject var library: IOSLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var lines: [IOSLyricLine] = []

    private var currentLineID: UUID? {
        lines.last(where: { $0.time <= player.progress + 0.3 && !$0.text.isEmpty })?.id
    }

    var body: some View {
        ZStack {
            Color.punkBase.ignoresSafeArea()
            if let track = player.current {
                VStack(spacing: 18) {
                    // 顶栏
                    HStack {
                        Button { dismiss() } label: {
                            Image(systemName: "chevron.down")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundColor(.punkText.opacity(0.6))
                                .frame(width: 40, height: 40)
                        }
                        Spacer()
                        Text(track.album.simplifiedCN.isEmpty ? "正在播放" : track.album.simplifiedCN)
                            .font(.system(size: 12))
                            .foregroundColor(.punkText.opacity(0.4))
                            .lineLimit(1)
                        Spacer()
                        Color.clear.frame(width: 40, height: 40)
                    }
                    .padding(.horizontal, 16)

                    // 封面
                    Group {
                        if let img = library.artworks[track.id] {
                            Image(uiImage: img).resizable().aspectRatio(contentMode: .fill)
                        } else {
                            ZStack {
                                fallbackGradient(for: track.displayTitle)
                                Text(String(track.displayTitle.prefix(1)))
                                    .font(.system(size: 64, weight: .bold))
                                    .foregroundColor(.white.opacity(0.85))
                            }
                        }
                    }
                    .frame(width: 250, height: 250)
                    .clipShape(RoundedRectangle(cornerRadius: 22))
                    .shadow(color: .black.opacity(0.55), radius: 30, y: 14)

                    VStack(spacing: 4) {
                        Text(track.displayTitle)
                            .font(.system(size: 19, weight: .bold))
                            .foregroundColor(.punkText)
                            .lineLimit(1)
                        Text(track.displayArtist)
                            .font(.system(size: 14))
                            .foregroundColor(.punkText.opacity(0.5))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 24)

                    // 歌词
                    ScrollViewReader { proxy in
                        ScrollView(showsIndicators: false) {
                            VStack(spacing: 13) {
                                if lines.isEmpty {
                                    Text("这首还没歌词")
                                        .font(.system(size: 13))
                                        .foregroundColor(.punkText.opacity(0.3))
                                        .padding(.top, 36)
                                }
                                ForEach(lines) { line in
                                    Text(line.text.isEmpty ? "·" : line.text.simplifiedCN)
                                        .font(.system(size: line.id == currentLineID ? 17 : 14.5,
                                                      weight: line.id == currentLineID ? .bold : .regular))
                                        .foregroundColor(line.id == currentLineID
                                                         ? .punkTeal : .punkText.opacity(0.35))
                                        .multilineTextAlignment(.center)
                                        .id(line.id)
                                        .animation(.easeOut(duration: 0.2), value: currentLineID)
                                }
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 50)
                        }
                        .mask(
                            LinearGradient(
                                stops: [.init(color: .clear, location: 0),
                                        .init(color: .black, location: 0.12),
                                        .init(color: .black, location: 0.88),
                                        .init(color: .clear, location: 1)],
                                startPoint: .top, endPoint: .bottom
                            )
                        )
                        .onChange(of: currentLineID) { _, id in
                            if let id {
                                withAnimation(.easeOut(duration: 0.35)) {
                                    proxy.scrollTo(id, anchor: .center)
                                }
                            }
                        }
                    }

                    // 进度
                    VStack(spacing: 4) {
                        Slider(
                            value: Binding(
                                get: { min(player.progress, max(player.duration, 1)) },
                                set: { player.seek(to: $0) }
                            ),
                            in: 0...max(player.duration, 1)
                        )
                        .tint(.punkTeal)
                        HStack {
                            Text(fmt(player.progress))
                            Spacer()
                            Text(fmt(player.duration))
                        }
                        .font(.system(size: 11))
                        .foregroundColor(.punkText.opacity(0.4))
                    }
                    .padding(.horizontal, 28)

                    // 控制
                    HStack(spacing: 48) {
                        Button { player.skip(-1) } label: {
                            Image(systemName: "backward.end.fill")
                                .font(.system(size: 24))
                                .foregroundColor(.punkText.opacity(0.85))
                        }
                        Button { player.toggle() } label: {
                            Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 28, weight: .bold))
                                .foregroundColor(.punkBase)
                                .frame(width: 72, height: 72)
                                .background(Circle().fill(Color.punkText))
                        }
                        Button { player.skip(1) } label: {
                            Image(systemName: "forward.end.fill")
                                .font(.system(size: 24))
                                .foregroundColor(.punkText.opacity(0.85))
                        }
                    }
                    .padding(.bottom, 28)
                }
                .task(id: track.id) {
                    lines = []
                    lines = await IOSLyrics.lyrics(for: track)
                }
            }
        }
    }

    private func fmt(_ s: Double) -> String {
        guard s.isFinite, s > 0 else { return "0:00" }
        return String(format: "%d:%02d", Int(s) / 60, Int(s) % 60)
    }
}
