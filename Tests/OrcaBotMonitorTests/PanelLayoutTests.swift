import AppKit
import SwiftUI
import Testing
@testable import OrcaBotMonitor

/// 菜单栏下拉窗口不给外部尺寸，可能按面板的最小高度开（修前列表区就是这样被压成 0 的）。
/// 这里分别用「什么都不给」和「给无限大」两种方式量面板，两者都必须是「标题 + 列表 + 底部」的真实高度。
@MainActor
@Suite("面板高度（菜单栏下拉时）")
struct PanelLayoutTests {
    /// 返回 (最小提议下的高度, 无限提议下的高度)
    func heights(listContent: CGFloat, cap: CGFloat = 500) -> (CGFloat, CGFloat) {
        let view = PanelLayout(maxListHeight: cap) {
            Color.red.frame(height: 30)
        } content: {
            Color.blue.frame(height: listContent)
        } footer: {
            Color.green.frame(height: 100)
        }
        let c = NSHostingController(rootView: view)
        // 让「量内容高度 → 回填」跑完
        for _ in 0..<5 {
            c.view.setFrameSize(c.view.fittingSize)
            c.view.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        return (c.sizeThatFits(in: .zero).height,
                c.sizeThatFits(in: CGSize(width: 10_000, height: 10_000)).height)
    }

    @Test("内容少：列表区按内容撑开，不被压成 0、也不留大片空白")
    func shortContentShows() {
        let (minH, maxH) = heights(listContent: 200)
        // 标题 30 + 列表 200 + 底部 100 + 两条分隔线
        #expect((330...336).contains(minH), "不给尺寸时面板高 \(minH)")
        #expect((330...336).contains(maxH), "给足尺寸时面板高 \(maxH)")
    }

    @Test("内容多：列表区到上限为止，面板内滚动")
    func tallContentIsCapped() {
        let (minH, maxH) = heights(listContent: 3000, cap: 500)
        #expect((630...636).contains(minH), "不给尺寸时面板高 \(minH)")
        #expect((630...636).contains(maxH), "给足尺寸时面板高 \(maxH)")
    }

    @Test("列表上限不超过屏幕约 85%，且至少能看到几条")
    func screenCap() {
        let cap = PanelSize.screenListCap
        let screen = NSScreen.main?.visibleFrame.height ?? 900
        #expect(cap >= 200)
        #expect(cap + PanelSize.chromeHeight <= max(screen * PanelSize.screenShare, 200 + PanelSize.chromeHeight) + 1)
    }
}
