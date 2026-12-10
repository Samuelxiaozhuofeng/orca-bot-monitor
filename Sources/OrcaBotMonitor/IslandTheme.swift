import SwiftUI
import AppKit

/// 刘海动态岛的主题（齿轮「刘海主题」，记住选择）。只换观感：配色、字形、圆角、小虎鲸画法；
/// 尺寸、文案、行为一概不动，也不加任何常驻动画。
enum IslandTheme: String, CaseIterable, Identifiable, Sendable {
    /// 暖色俏皮：和下拉面板一家的暖米色岛体、深青墨字、圆润字形（默认）。
    case warm
    /// 像素终端：黑底绿字、等宽字、直角、像素小虎鲸。
    case pixel
    /// 经典纯黑：和硬件刘海连成一体。
    case classic

    static let key = "islandTheme"
    /// 当前主题。只在主线程读写（界面取色时读，齿轮切换 / 启动 / 调试时写）。
    nonisolated(unsafe) static var current: IslandTheme = .warm

    var id: String { rawValue }

    var label: String {
        switch self {
        case .warm: return "暖色俏皮"
        case .pixel: return "像素终端"
        case .classic: return "经典纯黑"
        }
    }

    static func load(_ defaults: UserDefaults) -> IslandTheme {
        defaults.string(forKey: key).flatMap(IslandTheme.init(rawValue:)) ?? .warm
    }

    var fontDesign: Font.Design? {
        switch self {
        case .warm: return .rounded
        case .pixel: return .monospaced
        case .classic: return nil
        }
    }

    /// 像素终端整张岛固定深色（黑底绿字不分深浅）；其余跟随系统。
    var windowAppearance: NSAppearance? { self == .pixel ? NSAppearance(named: .darkAqua) : nil }

    /// 岛体外形的圆角（收起 / 展开）。
    func shellRadius(expanded: Bool) -> CGFloat {
        switch self {
        case .warm: return expanded ? 22 : 16
        case .pixel: return 0
        case .classic: return expanded ? 18 : 14
        }
    }
}

extension Theme {
    private static let phosphor: UInt32 = 0x6BFF95
    private static let termRed: UInt32 = 0xFF6B5E

    private static func pick(_ classic: @autoclosure () -> Color, warm: @autoclosure () -> Color,
                             pixel: @autoclosure () -> Color) -> Color {
        switch IslandTheme.current {
        case .classic: return classic()
        case .warm: return warm()
        case .pixel: return pixel()
        }
    }

    /// 只有像素终端换色，其余两个主题沿用原色。
    private static func px(_ base: @autoclosure () -> Color, _ pixel: @autoclosure () -> Color) -> Color {
        IslandTheme.current == .pixel ? pixel() : base()
    }

    private static func fixed(_ hex: UInt32, _ a: CGFloat = 1) -> Color { .dyn(hex, hex, la: a, da: a) }

    // MARK: - 岛体（贴刘海的那一层）

    /// 岛体底色：经典纯黑；暖色是米色（深色模式下是可可色）；像素是近黑。
    static func islandBody(urgent: Bool) -> AnyShapeStyle {
        let colors: [Color]
        switch (IslandTheme.current, urgent) {
        case (.classic, false): return AnyShapeStyle(fixed(0x000000))
        case (.classic, true): colors = [fixed(0x090606), fixed(0x1B0D0B)]
        case (.warm, false): colors = [.dyn(0xFBF2E3, 0x2D2622), .dyn(0xF2E2C9, 0x221C19)]
        case (.warm, true): colors = [.dyn(0xFCE6DB, 0x40231D), .dyn(0xF6CFC0, 0x2E1915)]
        case (.pixel, false): return AnyShapeStyle(fixed(0x050805))
        case (.pixel, true): colors = [fixed(0x120505), fixed(0x200908)]
        }
        return AnyShapeStyle(LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom))
    }

    /// 暖色主题岛体底部那道「厚度」；其余主题没有。
    static var islandLip: Color? {
        IslandTheme.current == .warm ? .dyn(0xCDB08B, 0x14100E) : nil
    }

    /// 收起贴刘海时也要描边（浅色岛体需要轮廓；纯黑不需要）。
    static var islandAlwaysEdged: Bool { IslandTheme.current != .classic }

    static var islandInk: Color { pick(fixed(0xF4F6F7), warm: .dyn(0x1E3A44, 0xF6EBDD), pixel: fixed(phosphor)) }
    static var islandInk2: Color {
        pick(fixed(0xF4F6F7, 0.68), warm: .dyn(0x1E3A44, 0xF6EBDD, la: 0.66, da: 0.68), pixel: fixed(phosphor, 0.62))
    }
    static var islandGreen: Color { pick(fixed(0x74CDA3), warm: .dyn(0x2F7D5B, 0x74CDA3), pixel: fixed(phosphor)) }
    static var islandRust: Color { pick(fixed(0xF29A85), warm: .dyn(0xA5402D, 0xF29A85), pixel: fixed(termRed)) }
    static var islandBadgeFill: Color {
        pick(fixed(0xBE5039, 0.28), warm: .dyn(0xA5402D, 0xBE5039, la: 0.14, da: 0.28), pixel: fixed(termRed, 0.22))
    }
    static var islandBadgeInk: Color { pick(fixed(0xF7B3A2), warm: .dyn(0x8E3423, 0xF7B3A2), pixel: fixed(0xFF9A8F)) }
    static var islandBannerInk: Color { pick(fixed(0xFBE9E4), warm: .dyn(0x5A2015, 0xFBE9E4), pixel: fixed(0xFFD9D4)) }
    static var islandBannerHint: Color {
        pick(fixed(0xF7B3A2, 0.78), warm: .dyn(0xA5402D, 0xF7B3A2, la: 0.82, da: 0.78), pixel: fixed(0xFF9A8F, 0.8))
    }
    static var islandBannerLine: Color {
        pick(fixed(0xF29A85, 0.14), warm: .dyn(0xA5402D, 0xF29A85, la: 0.16, da: 0.14), pixel: fixed(termRed, 0.22))
    }
    static var islandCapsuleEdge: Color {
        pick(fixed(0xFFFFFF, 0.14), warm: .dyn(0x7A5A33, 0xFFFFFF, la: 0.22, da: 0.12), pixel: fixed(phosphor, 0.36))
    }
    static var islandUrgentEdge: Color {
        pick(fixed(0xF29A85, 0.42), warm: .dyn(0xA5402D, 0xF29A85, la: 0.45, da: 0.42), pixel: fixed(termRed, 0.62))
    }
    static var islandUnreadEdge: Color {
        pick(fixed(0xF29A85, 0.26), warm: .dyn(0xA5402D, 0xF29A85, la: 0.30, da: 0.26), pixel: fixed(termRed, 0.38))
    }
    static var islandKbdPillFill: Color {
        pick(fixed(0xFFFFFF, 0.12), warm: .dyn(0x1E3A44, 0xFFFFFF, la: 0.08, da: 0.12), pixel: fixed(phosphor, 0.12))
    }
    /// 刘海拖放接收区（画在岛体上）。
    static var islandDropFill: Color {
        pick(fixed(0x204F5C, 0.24), warm: .dyn(0x204F5C, 0x204F5C, la: 0.10, da: 0.24), pixel: fixed(phosphor, 0.08))
    }
    static var islandDropStroke: Color {
        pick(fixed(0x72C1D6, 0.72), warm: .dyn(0x204F5C, 0x72C1D6, la: 0.62, da: 0.72), pixel: fixed(phosphor, 0.7))
    }
    static var islandDropBadgeFill: Color {
        pick(fixed(0x72C1D6, 0.16), warm: .dyn(0x204F5C, 0x72C1D6, la: 0.10, da: 0.16), pixel: fixed(phosphor, 0.14))
    }
    static var islandDropAccent: Color { pick(fixed(0x72C1D6), warm: .dyn(0x204F5C, 0x72C1D6), pixel: fixed(phosphor)) }

    // MARK: - 展开内卡（岛里的卡片；面板共用的 Theme.ink 等不受影响）

    static var islandCardBackground: AnyShapeStyle {
        IslandTheme.current == .pixel ? AnyShapeStyle(fixed(0x070B08)) : AnyShapeStyle(background)
    }
    static var cInk: Color { px(ink, fixed(0xD6FBE0)) }
    static var cInk2: Color { px(ink2, fixed(phosphor, 0.74)) }
    static var cInk3: Color { px(ink3, fixed(phosphor, 0.46)) }
    static var cCardStroke: Color { px(cardStroke, fixed(phosphor, 0.24)) }
    static var cCardFill: Color { px(cardFill, fixed(phosphor, 0.05)) }
    static var cBrand: Color { px(brand, fixed(phosphor)) }
    static var cOnBrand: Color { px(onBrand, fixed(0x04140A)) }
    static var cGreen: Color { px(green, fixed(phosphor)) }
    static var cRust: Color { px(rust, fixed(termRed)) }
    static var cRustButton: Color { px(rustButton, fixed(termRed)) }
    static var cRustStroke: Color { px(rustStroke, fixed(termRed, 0.5)) }
    static var cRustCardTop: Color { px(rustCardTop, fixed(0x1C0A08)) }
    static var cRustCardBottom: Color { px(rustCardBottom, fixed(0x140706)) }
    static var cMarkdownLink: Color { px(markdownLink, fixed(phosphor)) }
    static var cHover: Color { px(hover, fixed(phosphor, 0.10)) }
    static var nsCInk: NSColor { IslandTheme.current == .pixel ? NSColor(srgbRed: 0.84, green: 0.98, blue: 0.88, alpha: 1) : nsInk }
    static var nsCInk3: NSColor { IslandTheme.current == .pixel ? NSColor(srgbRed: 0.42, green: 1, blue: 0.58, alpha: 0.46) : nsInk3 }
    static var nsCBrand: NSColor { IslandTheme.current == .pixel ? NSColor(srgbRed: 0.42, green: 1, blue: 0.58, alpha: 1) : nsBrand }

    /// 内卡里各种小圆角：暖色更圆润，像素一律直角。
    static func r(_ n: CGFloat) -> CGFloat {
        switch IslandTheme.current {
        case .classic: return n
        case .warm: return (n * 1.25).rounded()
        case .pixel: return 0
        }
    }
}

/// 岛上的胶囊形（徽标、小按钮）：像素主题画成直角方块。
struct IslandPill: InsettableShape {
    var inset: CGFloat = 0
    func path(in rect: CGRect) -> Path {
        let r = rect.insetBy(dx: inset, dy: inset)
        return IslandTheme.current == .pixel ? Path(r) : Path(roundedRect: r, cornerRadius: min(r.width, r.height) / 2)
    }
    func inset(by amount: CGFloat) -> IslandPill { var s = self; s.inset += amount; return s }
}

/// 岛上的小圆点（状态点、头像底）：像素主题画成小方块。
struct IslandDot: InsettableShape {
    var inset: CGFloat = 0
    func path(in rect: CGRect) -> Path {
        let r = rect.insetBy(dx: inset, dy: inset)
        return IslandTheme.current == .pixel ? Path(r) : Path(ellipseIn: r)
    }
    func inset(by amount: CGFloat) -> IslandDot { var s = self; s.inset += amount; return s }
}

/// 像素终端主题盖在整张岛上的一层极淡扫描线（静态，只在岛重画时画一次）。
struct IslandScanlines: View {
    var body: some View {
        Canvas { ctx, size in
            var y: CGFloat = 0
            var lines = Path()
            while y < size.height { lines.addRect(CGRect(x: 0, y: y, width: size.width, height: 1)); y += 3 }
            ctx.fill(lines, with: .color(.black.opacity(0.14)))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
