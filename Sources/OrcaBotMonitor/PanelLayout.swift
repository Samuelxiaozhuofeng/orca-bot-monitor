import SwiftUI
import AppKit

/// 面板骨架：抬头 / 可滚动的列表区 / 底部栏。
///
/// 菜单栏下拉窗口不给外部尺寸，会按面板能接受的最小高度开；只写「最大高度」的滚动区最小是 0，
/// 列表就被压没了。所以先量出列表内容实际多高，再给滚动区一个明确高度 = min(内容, 上限)。
/// 守卫：`Tests/OrcaBotMonitorTests/PanelLayoutTests.swift`。
struct PanelLayout<Header: View, Content: View, Footer: View>: View {
    var maxListHeight: CGFloat
    @ViewBuilder var header: () -> Header
    @ViewBuilder var content: () -> Content
    @ViewBuilder var footer: () -> Footer
    @State private var contentHeight: CGFloat?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header()
            ScrollView {
                content()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { next in
                        if contentHeight == nil || abs((contentHeight ?? 0) - next) >= 0.5 {
                            contentHeight = next
                        }
                    }
            }
            // 不画滚动条：常显滚动条会挤占一条宽度，让卡片左右留白不对称；内容被底栏截住本身就说明还能往下滚。
            .scrollIndicators(.never)
            .frame(height: min(contentHeight ?? maxListHeight, maxListHeight))
            Rectangle().fill(Theme.hairline).frame(height: 1)
            footer()
        }
        .frame(width: PanelSize.width)
    }
}

enum PanelSize {
    static let width: CGFloat = 420
    /// 抬头 + 底部栏大约占的高度。
    static let chromeHeight: CGFloat = 136
    /// 整个面板最多占屏幕可用高度的多少（平常的条目一屏放得下，不用滚）。
    static let screenShare: CGFloat = 0.85
    /// 列表区上限：整个面板不超过屏幕可用高度的约 85%（减去抬头和底部栏的高度）。
    static var screenListCap: CGFloat {
        let screen = NSScreen.main?.visibleFrame.height ?? 900
        return max(200, screen * screenShare - chromeHeight)
    }
}
