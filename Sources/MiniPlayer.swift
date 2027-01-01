import SwiftUI
import AppKit

/// 菜单栏常驻控件（QQ 音乐式）：平时显示歌词/歌名随进度走，悬停变成控制按钮
@MainActor
final class StatusBarController {
    static let shared = StatusBarController()
    private var item: NSStatusItem?

    static let idleWidth: CGFloat = 26
    static let activeWidth: CGFloat = 210

    func install() {
        guard item == nil else { return }
        let it = NSStatusBar.system.statusItem(withLength: Self.idleWidth)
        if let btn = it.button {
            let host = NSHostingView(rootView: StatusBarWidget())
            host.translatesAutoresizingMaskIntoConstraints = false
            btn.addSubview(host)
            NSLayoutConstraint.activate([
                host.leadingAnchor.constraint(equalTo: btn.leadingAnchor),
                host.trailingAnchor.constraint(equalTo: btn.trailingAnchor),
                host.topAnchor.constraint(equalTo: btn.topAnchor),
                host.bottomAnchor.constraint(equalTo: btn.bottomAnchor),
            ])
        }
        item = it
    }

    func setActive(_ active: Bool) {
        item?.length = active ? Self.activeWidth : Self.idleWidth
    }
}

/// 状态栏内容：无歌 → 音符；播放中 → 歌词/歌名；悬停 → 上一曲/播放/下一曲/主窗
struct StatusBarWidget: View {
    @ObservedObject var player = PlayerController.shared
    @ObservedObject private var clock = PlayerController.shared.clock
    @State private var hovering = false
    @State private var lines: [LyricLine] = []

    var body: some View {
        Group {
            if player.current == nil {
                Image(systemName: "music.note").font(.system(size: 12.5))
            } else if hovering {
                HStack(spacing: 0) {
                    barButton("backward.fill") { player.skip(-1) }
                    barButton(player.isPlaying ? "pause.fill" : "play.fill") { player.toggle() }
                    barButton("forward.fill") { player.skip(1) }
                    barButton("macwindow") { openMainWindow() }
                }
            } else {
                HStack(spacing: 5) {
                    Image(systemName: player.isPlaying ? "waveform" : "music.note")
                        .font(.system(size: 11))
                    if let ls = lyricState {
                        karaokeText(ls.text, ratio: ls.ratio)
                    } else {
                        Text(fallbackTitle)
                            .font(.system(size: 12, weight: .medium))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                .padding(.horizontal, 6)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .task(id: player.current?.id) {
            lines = []
            guard let t = player.current else {
                StatusBarController.shared.setActive(false)
                return
            }
            StatusBarController.shared.setActive(true)
            lines = await LyricsService.lyrics(for: t)
        }
    }

    /// 当前歌词行 + 行内进度（0~1，驱动卡拉 OK 填色）
    private var lyricState: (text: String, ratio: Double)? {
        guard let i = lines.lastIndex(where: { $0.time <= clock.progress + 0.3 }),
              !lines[i].text.isEmpty else { return nil }
        let start = lines[i].time
        let end = i + 1 < lines.count
            ? lines[i + 1].time
            : max(clock.duration, start + 5)
        let ratio = end > start
            ? min(max((clock.progress + 0.3 - start) / (end - start), 0), 1)
            : 0
        return (lines[i].text.simplifiedCN, ratio)
    }

    /// 没有歌词时的兜底：歌名 · 歌手
    private var fallbackTitle: String {
        guard let t = player.current else { return "" }
        return t.displayArtist.isEmpty
            ? t.displayTitle
            : "\(t.displayTitle) · \(t.displayArtist)"
    }

    /// 卡拉 OK 填色：白色打底，主题青绿从左往右随进度覆盖
    private func karaokeText(_ text: String, ratio: Double) -> some View {
        ZStack(alignment: .leading) {
            Text(text).foregroundColor(.white.opacity(0.92))
            Text(text)
                .foregroundColor(.punkTeal)
                .mask(alignment: .leading) {
                    GeometryReader { g in
                        Rectangle().frame(width: g.size.width * ratio)
                    }
                }
        }
        .font(.system(size: 12, weight: .medium))
        .lineLimit(1)
        .truncationMode(.tail)
        .animation(.linear(duration: 0.3), value: ratio)
    }

    private func barButton(_ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11.5))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func openMainWindow() {
        MiniPanelController.shared.hide()
        NSApp.activate(ignoringOtherApps: true)
        for w in NSApp.windows where !(w is NSPanel) {
            w.makeKeyAndOrderFront(nil)
        }
    }
}

/// 迷你悬浮窗：关主窗自动出现，点封面回主窗
@MainActor
final class MiniPanelController {
    static let shared = MiniPanelController()
    private var panel: NSPanel?

    func show() {
        if panel == nil {
            let p = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 336, height: 76),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            p.level = .floating
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            p.isMovableByWindowBackground = true
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            p.contentView = NSHostingView(rootView: MiniPlayerView())
            // 右上角初始位置
            if let screen = NSScreen.main {
                let f = screen.visibleFrame
                p.setFrameOrigin(NSPoint(x: f.maxX - 356, y: f.maxY - 96))
            }
            panel = p
        }
        panel?.orderFront(nil)
    }

    func hide() {
        panel?.orderOut(nil)
    }
}

struct MiniPlayerView: View {
    @ObservedObject var player = PlayerController.shared
    @ObservedObject private var clock = PlayerController.shared.clock
    @ObservedObject var library = LibraryStore.shared
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            Button(action: restoreMain) {
                ZStack {
                    if let cur = player.current, let img = library.artworks[cur.id] {
                        Image(nsImage: img)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                    } else {
                        fallbackGradient(for: player.current?.id.path ?? "mini")
                    }
                }
                .frame(width: 56, height: 56)
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }
            .buttonStyle(.plain)
            .help("回到主窗口")

            VStack(alignment: .leading, spacing: 2) {
                Text(player.current?.displayTitle ?? "Punk Music")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(.punkText)
                    .lineLimit(1)
                Text(player.current?.displayArtist ?? "未在播放")
                    .font(.system(size: 10.5))
                    .foregroundColor(.punkText.opacity(0.5))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 10) {
                MiniButton(system: "backward.end.fill", size: 11) { player.skip(-1) }
                Button(action: { player.toggle() }) {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(.white)
                        .frame(width: 32, height: 32)
                        .background(
                            Circle().fill(Color.white.opacity(0.14))
                                .overlay(Circle().stroke(Color.white.opacity(0.18), lineWidth: 1))
                        )
                }
                .buttonStyle(.plain)
                MiniButton(system: "forward.end.fill", size: 11) { player.skip(1) }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(width: 336, height: 76)
        .background(
            ZStack(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 16)
                    .fill(Color.punkElevated.opacity(0.97))
                // 底部细进度线
                GeometryReader { geo in
                    let ratio = clock.duration > 0 ? clock.progress / clock.duration : 0
                    Capsule()
                        .fill(Color.punkTeal)
                        .frame(width: max(0, (geo.size.width - 24) * ratio), height: 2)
                        .offset(x: 12, y: geo.size.height - 5)
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: 16)
                    .stroke(Color.white.opacity(0.1), lineWidth: 1)
            )
        )
        .onHover { hovering = $0 }
    }

    private func restoreMain() {
        MiniPanelController.shared.hide()
        NSApp.activate(ignoringOtherApps: true)
        for w in NSApp.windows where !(w is NSPanel) {
            w.makeKeyAndOrderFront(nil)
        }
    }
}

struct MiniButton: View {
    let system: String
    let size: CGFloat
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: system)
                .font(.system(size: size))
                .foregroundColor(.punkText.opacity(0.7))
                .padding(3)
        }
        .buttonStyle(.plain)
    }
}
