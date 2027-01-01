import SwiftUI

/// 播放态 · 黑胶舞台：左半黑胶唱片居中旋转（可切成视频），右半歌名+歌词，控制条沿用底部播放条
struct PlayerView: View {
    @ObservedObject var player: PlayerController
    let artwork: NSImage?
    var goWall: () -> Void

    @StateObject private var video = VideoSession()

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let track = player.current {
                HStack(spacing: 0) {
                    // 左半：黑胶唱片 / 视频，区域内居中
                    ZStack(alignment: .top) {
                        Group {
                            if video.isActive {
                                VideoStage(session: video)
                                    .padding(.horizontal, 40)
                            } else {
                                VinylDisc(track: track, artwork: artwork, spinning: player.isPlaying)
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                        StageSwitch(
                            video: video.isActive,
                            showDisc: { video.leave(resume: true) },
                            showVideo: { video.enter(track) }
                        )
                        .frame(height: 30)
                        .padding(.top, 14)
                    }

                    // 右半：歌名 + 歌手 + 歌词
                    VStack(alignment: .leading, spacing: 0) {
                        Text(track.displayTitle)
                            .font(.system(size: 22, weight: .bold))
                            .foregroundColor(.punkText)
                            .lineLimit(2)
                        Text(track.displayArtist + (track.album.isEmpty ? "" : " · \(track.album.simplifiedCN)"))
                            .font(.system(size: 13))
                            .foregroundColor(.punkText.opacity(0.55))
                            .lineLimit(1)
                            .padding(.top, 7)

                        // 放原始来源视频时歌词跟视频走
                        LyricStage(clock: video.inSync && !player.isPlaying ? video.clock : player.clock,
                                   track: track)
                            .padding(.top, 26)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(.top, 86)
                    .padding(.trailing, 64)
                    .padding(.bottom, 20)
                }
            }

            // 收起（回到首页）
            Button(action: goWall) {
                Image(systemName: "chevron.down")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.punkText.opacity(0.6))
                    .frame(width: 30, height: 30)
                    .background(
                        Circle().fill(Color.white.opacity(0.07))
                            .overlay(Circle().stroke(Color.white.opacity(0.1), lineWidth: 1))
                    )
            }
            .buttonStyle(.plain)
            .help("回到首页")
            .padding(.leading, 86)
            .padding(.top, 14)
        }
        .transition(.opacity.combined(with: .move(edge: .bottom)))
        .onDisappear { video.leave(resume: false) }
    }
}

/// 旋转的黑胶唱片：封面嵌在盘心，播放时匀速转动
struct VinylDisc: View {
    let track: Track
    let artwork: NSImage?
    let spinning: Bool

    @State private var angle: Double = 0
    @State private var lastTick: Date?

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !spinning)) { tl in
            disc
                .rotationEffect(.degrees(angle))
                .onChange(of: tl.date) { d in
                    if spinning, let last = lastTick {
                        // 20 秒一圈；暂停恢复后 delta 截断避免跳变
                        angle += min(d.timeIntervalSince(last), 0.1) * 18
                    }
                    lastTick = d
                }
        }
        .onChange(of: spinning) { _ in lastTick = nil }
    }

    private var disc: some View {
        ZStack {
            // 盘体
            Circle()
                .fill(
                    RadialGradient(
                        colors: [Color(white: 0.17), Color(white: 0.04)],
                        center: .center, startRadius: 30, endRadius: 210
                    )
                )
            // 高光
            Circle()
                .fill(
                    AngularGradient(
                        colors: [.clear, .white.opacity(0.08), .clear, .clear,
                                 .white.opacity(0.06), .clear],
                        center: .center
                    )
                )
            // 纹路
            ForEach(0..<6, id: \.self) { i in
                Circle()
                    .stroke(Color.white.opacity(0.045), lineWidth: 1)
                    .padding(CGFloat(22 + i * 13))
            }

            // 盘心封面
            Group {
                if let img = artwork {
                    Image(nsImage: img)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    ZStack {
                        fallbackGradient(for: track.id.path)
                        Text(String(track.displayTitle.prefix(2)))
                            .font(.system(size: 40, weight: .bold))
                            .foregroundColor(.white.opacity(0.9))
                    }
                }
            }
            .frame(width: 198, height: 198)
            .clipShape(Circle())
            .overlay(Circle().stroke(Color.black.opacity(0.65), lineWidth: 6))

            // 轴心
            Circle()
                .fill(Color(white: 0.82))
                .frame(width: 11, height: 11)
                .overlay(Circle().stroke(Color.black.opacity(0.5), lineWidth: 2))
        }
        .frame(width: 400, height: 400)
        .shadow(color: .black.opacity(0.55), radius: 36, y: 22)
    }
}

struct ControlButton: View {
    let system: String
    let size: CGFloat
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: system)
                .font(.system(size: size))
                .foregroundColor(.punkText.opacity(0.75))
                .padding(6)
        }
        .buttonStyle(.plain)
    }
}

struct ProgressBar: View {
    let player: PlayerController
    @ObservedObject private var clock = PlayerController.shared.clock

    var body: some View {
        GeometryReader { geo in
            let ratio = clock.duration > 0 ? clock.progress / clock.duration : 0
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.12)).frame(height: 3)
                Capsule().fill(Color.white.opacity(0.85))
                    .frame(width: max(0, geo.size.width * ratio), height: 3)
                Circle()
                    .fill(Color.white)
                    .frame(width: 11, height: 11)
                    .shadow(color: .black.opacity(0.4), radius: 4)
                    .offset(x: max(0, geo.size.width * ratio - 5.5))
            }
            .frame(height: 14)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0).onEnded { v in
                    player.seek(to: min(max(v.location.x / geo.size.width, 0), 1))
                }
            )
        }
        .frame(height: 14)
    }
}

/// 歌词舞台：当前句大号白字，前后句按距离渐隐
struct LyricStage: View {
    @ObservedObject var clock: PlaybackClock
    let track: Track

    @State private var lines: [LyricLine] = []
    @State private var loaded = false

    private var currentIndex: Int {
        var idx = -1
        for (i, l) in lines.enumerated() where l.time <= clock.progress + 0.3 {
            idx = i
        }
        return idx
    }

    var body: some View {
        // 必须始终渲染真实容器，空视图不触发 .task
        VStack(alignment: .leading, spacing: 17) {
            if lines.isEmpty {
                if loaded {
                    Text("没有找到这首歌的歌词")
                        .font(.system(size: 13))
                        .foregroundColor(.punkText.opacity(0.28))
                } else {
                    Color.clear.frame(width: 1, height: 1)
                }
            } else {
                let cur = currentIndex
                ForEach(visibleRange(cur), id: \.self) { i in
                    Text(lines[i].text.simplifiedCN)
                        .font(.system(size: i == cur ? 25 : 15,
                                      weight: i == cur ? .bold : .regular))
                        .foregroundColor(i == cur
                                         ? .white
                                         : .punkText.opacity(dimOpacity(i, cur)))
                        .shadow(color: i == cur ? Color.white.opacity(0.22) : .clear,
                                radius: 12)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
            }
        }
        .animation(.easeOut(duration: 0.28), value: currentIndex)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: track.id) {
            loaded = false
            lines = await LyricsService.lyrics(for: track)
            loaded = true
        }
    }

    private func visibleRange(_ cur: Int) -> [Int] {
        guard !lines.isEmpty else { return [] }
        let c = max(cur, 0)
        let start = max(0, c - 4)
        let end = min(lines.count - 1, c + 4)
        return start <= end ? Array(start...end) : []
    }

    private func dimOpacity(_ i: Int, _ cur: Int) -> Double {
        guard cur >= 0 else { return 0.3 }
        switch abs(i - cur) {
        case 1: return 0.5
        case 2: return 0.42
        case 3: return 0.34
        default: return 0.28
        }
    }
}
