import SwiftUI

@main
struct PunkMusicIOSApp: App {
    var body: some Scene {
        WindowGroup {
            IOSRootView()
                .preferredColorScheme(.dark)
        }
    }
}

extension String {
    /// 繁体 → 简体（与 Mac 版一致）
    var simplifiedCN: String {
        applyingTransform(StringTransform("Hant-Hans"), reverse: false) ?? self
    }
}

extension Color {
    static let punkYellow = Color(red: 0.953, green: 0.545, blue: 0.188)   // 品牌橙
    static let punkTeal = Color(red: 0.204, green: 0.541, blue: 0.498)
    static let punkBase = Color(red: 0.043, green: 0.055, blue: 0.086)
    static let punkSurface = Color(red: 0.094, green: 0.106, blue: 0.129)
    static let punkElevated = Color(red: 0.137, green: 0.149, blue: 0.180)
    static let punkText = Color(red: 0.925, green: 0.930, blue: 0.950)
}

/// 首字渐变封面占位（与 Mac 版同一套色板）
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
    return LinearGradient(colors: [pair.0, pair.1],
                          startPoint: .topLeading, endPoint: .bottomTrailing)
}
