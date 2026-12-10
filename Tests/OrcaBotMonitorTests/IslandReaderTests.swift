import Foundation
import AppKit
import Testing
import OrcaMonitorCore
@testable import OrcaBotMonitor

/// 刘海里读长消息：卡片高度预算随屏幕变高（有上下限），「放大看」阅读窗只读、换内容不新开窗。
@Suite("刘海长消息阅读")
@MainActor
struct IslandReaderTests {
    @Test("高度预算：小屏不低于原来的 244，16 寸刘海约到屏幕六成，大屏封顶 640")
    func readingBudget() {
        let small = IslandGeometry.Screen.external(CGRect(x: 0, y: 0, width: 1280, height: 600))
        let notch16 = IslandGeometry.Screen.notch(CGRect(x: 771.5, y: 1085, width: 185, height: 32), leftSpace: 771.5)
        let huge = IslandGeometry.Screen.external(CGRect(x: 0, y: 0, width: 3840, height: 2160))
        #expect(IslandUIState.readingBudget(small) == 244)
        #expect(IslandUIState.readingBudget(notch16) == 550)
        #expect(IslandUIState.readingBudget(huge) == 640)
    }

    @Test("放大看：显示标题和全文；再点另一条换内容，仍是同一个窗")
    func readerWindow() {
        let r = IslandReaderWindow.shared
        r.show(title: "甲 · 主对话", markdown: "# 标题\n很长的正文", offscreen: true)
        #expect(r.currentTitle == "甲 · 主对话")
        #expect(r.currentMarkdown.hasPrefix("# 标题"))
        let first = r.snapshot()
        #expect(first != nil)
        r.show(title: "乙 · 新对话", markdown: "第二条", offscreen: true)
        #expect(r.currentTitle == "乙 · 新对话" && r.currentMarkdown == "第二条")
        r.close()
    }
}
