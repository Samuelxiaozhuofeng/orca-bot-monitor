import SwiftUI
import AppKit

/// 面板的配色与尺寸。暖米色到浅青的底、深青墨色文字；锈红只给「等你」，绿只给「正在干」。
/// 每个颜色都有浅色 / 深色两套，跟随系统外观。
enum Theme {
    static let ink = Color(nsColor: nsInk)
    static let ink2 = Color.dyn(0x66707B, 0xA6B0B8)
    static let ink3 = Color(nsColor: nsInk3)
    static let nsInk = NSColor.dyn(0x1E2B38, 0xEEF1F2)
    static let nsInk3 = NSColor.dyn(0x959DA6, 0x77838D)
    static let nsBrand = NSColor.dyn(0x204F5C, 0x2E7183)
    static let hairline = Color.dyn(0x1E2B38, 0xFFFFFF, la: 0.10, da: 0.10)
    static let hover = Color.dyn(0x1E2B38, 0xFFFFFF, la: 0.055, da: 0.07)
    static let pressed = Color.dyn(0x1E2B38, 0xFFFFFF, la: 0.10, da: 0.12)

    static let cardFill = Color.dyn(0xFFFFFF, 0xFFFFFF, la: 0.52, da: 0.055)
    static let cardStroke = Color.dyn(0x1E2B38, 0xFFFFFF, la: 0.09, da: 0.10)
    static let chipFill = Color.dyn(0xFFFFFF, 0xFFFFFF, la: 0.55, da: 0.08)
    /// 快速派活下拉列表选中行：沿用深青品牌色系，浅色和深色下都一眼能认出。
    static let rowSelectedFill = Color.dyn(0x204F5C, 0x5BA3B5, la: 0.13, da: 0.24)
    static let rowSelectedStroke = Color.dyn(0x204F5C, 0x6BBBD0, la: 0.34, da: 0.50)
    static let rowSelectedBar = Color.dyn(0x204F5C, 0x6BBBD0)

    static let brand = Color(nsColor: nsBrand)
    static let onBrand = Color.white

    static let rust = Color.dyn(0xA5402D, 0xF29A85)
    static let rustButton = Color.dyn(0xA5402D, 0xBE5039)
    static let rustCardTop = Color.dyn(0xFEEEE5, 0x4A2922)
    static let rustCardBottom = Color.dyn(0xF9DBD1, 0x3A211D)
    static let rustStroke = Color.dyn(0xEDBDAF, 0x70392E)

    static let green = Color.dyn(0x34805F, 0x74CDA3)
    /// 提醒类提示（连不上、没发出去、快捷键被占用）的小图标。
    static let warning = Color.dyn(0xB7791F, 0xE9B95C)

    static let footer = Color.dyn(0xBFD3D8, 0x000000, la: 0.38, da: 0.22)

    /// 浮卡 Markdown 排版（代码块、行内代码、引用、表格、链接）
    static let codeBlockFill = Color.dyn(0x1E2B38, 0x000000, la: 0.055, da: 0.28)
    static let inlineCodeFill = Color.dyn(0x1E2B38, 0xFFFFFF, la: 0.075, da: 0.12)
    static let inlineCodeInk = Color.dyn(0x8B2E1E, 0xF5B29E)
    static let quoteBar = Color.dyn(0x204F5C, 0x5BA3B5, la: 0.55, da: 0.65)
    static let quoteFill = Color.dyn(0x1E2B38, 0xFFFFFF, la: 0.03, da: 0.045)
    /// 快速派活「它刚才说」引用区：弱于主输入框、明显是引用，深浅色均清晰可读。
    static let replyQuoteFill = Color.dyn(0x1E2B38, 0xFFFFFF, la: 0.04, da: 0.05)
    static let replyQuoteInk = Color.dyn(0x3B4956, 0xC6D0D6)
    static let tableHeaderFill = Color.dyn(0x1E2B38, 0xFFFFFF, la: 0.06, da: 0.09)
    static let tableStripeFill = Color.dyn(0x1E2B38, 0xFFFFFF, la: 0.02, da: 0.035)
    static let markdownLink = Color.dyn(0x204F5C, 0x6BBBD0)

    /// 刘海动态岛：贴边岛体永远纯黑（和硬件刘海连成一体），上面的字和点用固定的浅色；展开内卡跟随深浅色。
    static let islandBlack = Color.dyn(0x000000, 0x000000)
    static let islandUrgentTop = Color.dyn(0x090606, 0x090606)
    static let islandUrgentBottom = Color.dyn(0x1B0D0B, 0x1B0D0B)
    static let islandInk = Color.dyn(0xF4F6F7, 0xF4F6F7)
    static let islandInk2 = Color.dyn(0xF4F6F7, 0xF4F6F7, la: 0.68, da: 0.68)
    static let islandGreen = Color.dyn(0x74CDA3, 0x74CDA3)
    static let islandRust = Color.dyn(0xF29A85, 0xF29A85)
    static let islandBadgeFill = Color.dyn(0xBE5039, 0xBE5039, la: 0.28, da: 0.28)
    static let islandBadgeInk = Color.dyn(0xF7B3A2, 0xF7B3A2)
    static let islandBannerInk = Color.dyn(0xFBE9E4, 0xFBE9E4)
    static let islandBannerHint = Color.dyn(0xF7B3A2, 0xF7B3A2, la: 0.78, da: 0.78)
    static let islandBannerLine = Color.dyn(0xF29A85, 0xF29A85, la: 0.14, da: 0.14)
    static let islandEdge = Color.dyn(0xFFFFFF, 0xFFFFFF, la: 0.10, da: 0.10)
    static let islandCapsuleEdge = Color.dyn(0xFFFFFF, 0xFFFFFF, la: 0.14, da: 0.14)
    static let islandUrgentEdge = Color.dyn(0xF29A85, 0xF29A85, la: 0.42, da: 0.42)
    static let islandUnreadEdge = Color.dyn(0xF29A85, 0xF29A85, la: 0.26, da: 0.26)
    static let islandTagRust = Color.dyn(0xA5402D, 0xF29A85, la: 0.12, da: 0.16)
    static let islandTagGreen = Color.dyn(0x34805F, 0x74CDA3, la: 0.12, da: 0.16)
    static let islandButtonFill = Color.dyn(0xFFFFFF, 0xFFFFFF, la: 0.82, da: 0.08)
    static let islandButtonStroke = Color.dyn(0x1E2B38, 0xFFFFFF, la: 0.14, da: 0.14)
    static let islandInputFill = Color.dyn(0xFFFFFF, 0x000000, la: 0.90, da: 0.28)
    static let islandSentFill = Color.dyn(0x34805F, 0x74CDA3, la: 0.12, da: 0.14)
    static let islandRecTagFill = Color.dyn(0xFFFFFF, 0xFFFFFF, la: 0.22, da: 0.22)
    static let islandTabHover = Color.dyn(0x1E2B38, 0xFFFFFF, la: 0.06, da: 0.06)
    static let islandTabActive = Color.dyn(0xFFFFFF, 0xFFFFFF, la: 0.92, da: 0.14)
    static let islandErrorFill = Color.dyn(0xA5402D, 0xF29A85, la: 0.10, da: 0.12)
    static let islandDraftPillFill = Color.dyn(0x204F5C, 0x72C1D6, la: 0.10, da: 0.16)
    static let islandKbdPillFill = Color.dyn(0xFFFFFF, 0xFFFFFF, la: 0.12, da: 0.12)
    static let islandRowActiveFill = Color.dyn(0xFFFFFF, 0xFFFFFF, la: 0.92, da: 0.10)
    static let islandInputFocusRing = Color.dyn(0x204F5C, 0x72C1D6, la: 0.14, da: 0.22)
    /// 刘海拖放接收区与 VPS 无法收图琥珀提示色（深浅色均清晰可读）。
    static let islandDropFill = Color.dyn(0x204F5C, 0x204F5C, la: 0.24, da: 0.24)
    static let islandDropStroke = Color.dyn(0x72C1D6, 0x72C1D6, la: 0.72, da: 0.72)
    static let islandDropBadgeFill = Color.dyn(0x72C1D6, 0x72C1D6, la: 0.16, da: 0.16)
    static let islandDropAccent = Color.dyn(0x72C1D6, 0x72C1D6)
    static let islandThumbDeleteFill = Color.dyn(0x000000, 0x000000, la: 0.68, da: 0.68)
    static let islandAmberInk = Color.dyn(0x9E6716, 0xE8B154)
    static let islandAmberFill = Color.dyn(0xB87A24, 0xE8B154, la: 0.12, da: 0.14)
    static let islandAmberStroke = Color.dyn(0xB87A24, 0xE8B154, la: 0.30, da: 0.32)
    /// 就地验收按钮、静态加载块、缺失占位与多图蒙层（对齐定稿原型）。
    static let islandApproveText = Color.dyn(0x2B7A4B, 0x53C47C)
    static let islandApproveFill = Color.dyn(0x2B7A4B, 0x53C47C, la: 0.11, da: 0.14)
    static let islandApproveStroke = Color.dyn(0x2B7A4B, 0x53C47C, la: 0.25, da: 0.30)
    static let islandReworkActiveFill = Color.dyn(0x204F5C, 0x72C1D6, la: 0.10, da: 0.15)
    static let islandStaticLoadingFill = Color.dyn(0x1C1C1E, 0xFFFFFF, la: 0.06, da: 0.07)
    static let islandSurfaceFill = Color.dyn(0xFFFFFF, 0x272A30)
    static let islandMediaMoreOverlay = Color.black.opacity(0.46)
    /// 调试截图里垫在岛下面的假菜单栏和假刘海。
    static let nsIslandShotDesk = NSColor.dyn(0xEDE6DE, 0x17222A)
    static let nsIslandShotMenubar = NSColor.dyn(0xFCF5EE, 0x141E26, la: 0.92, da: 0.92)
    static let nsIslandShotNotch = NSColor.dyn(0x000000, 0x000000)

    static let background = LinearGradient(
        stops: [.init(color: .dyn(0xFCF3EA, 0x1C2831), location: 0),
                .init(color: .dyn(0xF7F1EA, 0x17222A), location: 0.55),
                .init(color: .dyn(0xE3ECEB, 0x111A20), location: 1)],
        startPoint: .top, endPoint: .bottom)

    /// 面板左右留白
    static let gutter: CGFloat = 18
    static let cardRadius: CGFloat = 14
    static let rowRadius: CGFloat = 9
}

extension NSColor {
    /// 浅色 / 深色各给一个十六进制色值（可带透明度），跟随当前外观。
    static func dyn(_ light: UInt32, _ dark: UInt32, la: CGFloat = 1, da: CGFloat = 1) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let hex = isDark ? dark : light
            return NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255, alpha: isDark ? da : la)
        }
    }
}

extension Color {
    /// 浅色 / 深色各给一个十六进制色值（可带透明度），跟随当前外观。
    static func dyn(_ light: UInt32, _ dark: UInt32, la: CGFloat = 1, da: CGFloat = 1) -> Color {
        Color(nsColor: NSColor.dyn(light, dark, la: la, da: da))
    }
}

/// 白色半透明圆角卡片。
struct PanelCard<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content() }
            .padding(5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).fill(Theme.cardFill))
            .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                .strokeBorder(Theme.cardStroke, lineWidth: 1))
    }
}

/// 卡片里两行之间的细线，从文字起始处画到右边。
struct RowDivider: View {
    var body: some View {
        Rectangle().fill(Theme.hairline).frame(height: 1)
            .padding(.leading, 9 + GlyphTile.size + 12).padding(.trailing, 9)
    }
}
