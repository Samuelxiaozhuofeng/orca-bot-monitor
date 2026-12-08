import SwiftUI

/// 每个 bot 一个小图标和一种底色：按名字里的关键词挑；认不出的按名字稳定地分一个（同一个名字每次都一样）。
/// 守卫：`Tests/OrcaBotMonitorTests/BotGlyphTests.swift`。
struct BotGlyph: Equatable {
    enum Tint: Int, CaseIterable { case sand, lavender, sage, sky, butter, rose, periwinkle, mint }

    var symbol: String
    var tint: Tint

    private static let rules: [(keys: [String], symbol: String, tint: Tint)] = [
        (["听写", "视频", "音频", "字幕"], "waveform", .lavender),
        (["阅读", "读书", "笔记"], "book", .butter),
        (["教", "课", "teach"], "graduationcap", .butter),
        (["总管", "审查", "管家", "监督"], "checkmark.shield", .sage),
        (["电脑", "维护", "mac"], "display", .sky),
        (["服务器", "主机", "节点", "工头"], "server.rack", .rose),
        (["运维", "vps", "云"], "cloud", .periwinkle),
        (["杂务", "助手", "秘书"], "briefcase", .sand),
        (["coder", "代码", "开发", "工程"], "square.3.layers.3d", .mint),
    ]
    private static let spareSymbols = ["leaf", "bolt", "puzzlepiece", "lightbulb", "flag", "paperclip", "circle.hexagongrid"]
    private static let spareTints: [Tint] = [.sand, .lavender, .sage, .sky, .butter, .rose, .periwinkle]

    static func forBot(_ name: String) -> BotGlyph {
        let lower = name.lowercased()
        for rule in rules where rule.keys.contains(where: { lower.contains($0) }) {
            return BotGlyph(symbol: rule.symbol, tint: rule.tint)
        }
        // 不用系统自带的哈希（每次启动结果不同），自己按字符算一个稳定的数。
        let n = name.unicodeScalars.reduce(UInt32(7)) { ($0 &* 31) &+ $1.value }
        return BotGlyph(symbol: spareSymbols[Int(n % UInt32(spareSymbols.count))],
                        tint: spareTints[Int((n / 7) % UInt32(spareTints.count))])
    }
}

extension BotGlyph.Tint {
    /// (浅底, 深字)
    private var pair: (UInt32, UInt32) {
        switch self {
        case .sand: return (0xF1E2CF, 0x8B6A42)
        case .lavender: return (0xE8DFF4, 0x7B5FB0)
        case .sage: return (0xDDECDD, 0x4C7B55)
        case .sky: return (0xDBE8F1, 0x476C88)
        case .butter: return (0xF4E8C8, 0x8A6F2A)
        case .rose: return (0xF3DCDC, 0x9A5459)
        case .periwinkle: return (0xDDE5F4, 0x55699A)
        case .mint: return (0xD5EBE0, 0x2F7D5C)
        }
    }
    var fill: Color { .dyn(pair.0, pair.1, da: 0.34) }
    var ink: Color { .dyn(pair.1, pair.0) }
}

/// 圆角小方块里放一个图标。正在干活的统一用绿色底。
struct GlyphTile: View {
    static let size: CGFloat = 28
    let glyph: BotGlyph
    var working = false

    var body: some View {
        let tint = working ? BotGlyph.Tint.mint : glyph.tint
        RoundedRectangle(cornerRadius: 8, style: .continuous).fill(tint.fill)
            .frame(width: Self.size, height: Self.size)
            .overlay(Image(systemName: glyph.symbol).font(.system(size: 13, weight: .medium)).foregroundStyle(tint.ink))
            .accessibilityHidden(true)
    }
}
