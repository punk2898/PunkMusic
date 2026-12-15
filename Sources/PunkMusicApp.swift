import SwiftUI
import AppKit

@main
struct PunkMusicApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        WindowGroup {
            RootView()
                .frame(minWidth: 980, minHeight: 640)
                .preferredColorScheme(.dark)
        }
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .newItem) {}
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    /// 红灯 = 隐藏主窗继续播 + 弹出迷你窗；点 Dock 回来；Cmd+Q 退出
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        MiniPanelController.shared.hide()
        for w in sender.windows where !(w is NSPanel) {
            w.makeKeyAndOrderFront(nil)
        }
        return true
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        sender.orderOut(nil)
        MiniPanelController.shared.show()
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        StatusBarController.shared.install()
        for window in NSApplication.shared.windows where !(window is NSPanel) {
            window.isMovableByWindowBackground = false
            window.backgroundColor = NSColor(red: 0.043, green: 0.055, blue: 0.086, alpha: 1)
            window.delegate = self
            Self.layoutTrafficLights(window)
        }
    }

    // 红绿灯挪进左侧圆角面板内（面板从 14,14 开始）；系统会在缩放时重排，需反复归位
    static func layoutTrafficLights(_ window: NSWindow) {
        guard let close = window.standardWindowButton(.closeButton),
              let mini = window.standardWindowButton(.miniaturizeButton),
              let zoom = window.standardWindowButton(.zoomButton),
              let frameView = close.superview else { return }
        let y = frameView.frame.height - 26 - close.frame.height   // 顶部留 26
        for (i, b) in [close, mini, zoom].enumerated() {
            b.setFrameOrigin(NSPoint(x: 32 + CGFloat(i) * 20, y: y))
        }
    }

    func windowDidResize(_ notification: Notification) {
        if let w = notification.object as? NSWindow, !(w is NSPanel) {
            Self.layoutTrafficLights(w)
        }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        if let w = notification.object as? NSWindow, !(w is NSPanel) {
            Self.layoutTrafficLights(w)
        }
    }
}

/// 从封面取平均色（驱动整窗环境光）
enum AmbientColor {
    static func average(of image: NSImage) -> NSColor {
        guard let tiff = image.tiffRepresentation,
              let src = NSBitmapImageRep(data: tiff) else {
            return NSColor(red: 0.17, green: 0.23, blue: 0.40, alpha: 1)
        }
        let w = 8, h = 8
        guard let small = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else {
            return NSColor(red: 0.17, green: 0.23, blue: 0.40, alpha: 1)
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: small)
        src.draw(in: NSRect(x: 0, y: 0, width: w, height: h))
        NSGraphicsContext.restoreGraphicsState()

        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0
        var n: CGFloat = 0
        for x in 0..<w {
            for y in 0..<h {
                if let c = small.colorAt(x: x, y: y) {
                    r += c.redComponent
                    g += c.greenComponent
                    b += c.blueComponent
                    n += 1
                }
            }
        }
        guard n > 0 else {
            return NSColor(red: 0.17, green: 0.23, blue: 0.40, alpha: 1)
        }
        return NSColor(red: r / n, green: g / n, blue: b / n, alpha: 1)
    }
}

extension Color {
    /// v2 色板（照参考图）：punkYellow 现在是品牌橙，名字沿用避免全局替换
    static let punkYellow = Color(red: 0.953, green: 0.545, blue: 0.188)   // 品牌橙 #F38B30
    static let punkTeal = Color(red: 0.204, green: 0.541, blue: 0.498)     // 青绿选中态 #348A7F（参考图采样）
    static let punkInk = Color(red: 0.12, green: 0.06, blue: 0.01)
    static let punkBase = Color(red: 0.043, green: 0.055, blue: 0.086)     // 近黑微蓝底 #0B0E16（参考图采样）
    static let punkSurface = Color(red: 0.094, green: 0.106, blue: 0.129)  // 侧栏面板 #181B21（参考图采样）
    static let punkElevated = Color(red: 0.137, green: 0.149, blue: 0.180) // 搜索条/浮面 #23262E（参考图采样）
    static let punkText = Color(red: 0.925, green: 0.930, blue: 0.950)
}

/// 用首字渐变兜底的封面占位（与设计稿一致）
func fallbackGradient(for key: String) -> LinearGradient {
    let palette: [(Color, Color)] = [
        (Color(red: 0.17, green: 0.23, blue: 0.40), Color(red: 0.08, green: 0.10, blue: 0.18)),
        (Color(red: 0.11, green: 0.31, blue: 0.42), Color(red: 0.05, green: 0.12, blue: 0.18)),
        (Color(red: 0.55, green: 0.35, blue: 0.23), Color(red: 0.18, green: 0.11, blue: 0.07)),
        (Color(red: 0.25, green: 0.44, blue: 0.37), Color(red: 0.08, green: 0.14, blue: 0.12)),
        (Color(red: 0.63, green: 0.49, blue: 0.18), Color(red: 0.14, green: 0.10, blue: 0.03)),
        (Color(red: 0.48, green: 0.23, blue: 0.33), Color(red: 0.13, green: 0.06, blue: 0.10)),
        (Color(red: 0.42, green: 0.29, blue: 0.56), Color(red: 0.11, green: 0.07, blue: 0.16)),
        (Color(red: 0.15, green: 0.31, blue: 0.56), Color(red: 0.05, green: 0.09, blue: 0.19)),
    ]
    var hash = 0
    for u in key.unicodeScalars {
        hash = (hash &* 31 &+ Int(u.value)) & 0x7fffffff
    }
    let pair = palette[hash % palette.count]
    return LinearGradient(
        colors: [pair.0, pair.1],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
}
