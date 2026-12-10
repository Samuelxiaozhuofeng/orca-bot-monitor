import Foundation
import AppKit
import Testing
@testable import OrcaBotMonitor

/// 刘海主题：默认暖色俏皮、选了记住、认不出的值回到默认；像素终端固定深色、直角。
@Suite("刘海主题")
@MainActor
struct IslandThemeTests {
    @Test("没选过是暖色俏皮；选了像素终端重启后还在；存坏了回到默认")
    func persistence() {
        // 主题是全局当前值：本测试全程同步、中途不让出主线程，结束前原样还回去，
        // 免得把「像素终端」留给同一进程里并行的高度 / 快照测量测试（等宽字会改变排版高度）。
        let before = IslandTheme.current
        defer { IslandTheme.current = before }
        let d = UserDefaults(suiteName: "test.island.theme.\(UUID())")!
        #expect(NotchIslandHub(defaults: d).theme == .warm)
        let hub = NotchIslandHub(defaults: d)
        hub.setTheme(.pixel)
        #expect(hub.theme == .pixel)
        #expect(NotchIslandHub(defaults: d).theme == .pixel)
        d.set("不存在的主题", forKey: IslandTheme.key)
        #expect(IslandTheme.load(d) == .warm)
    }

    @Test("像素终端：整张岛固定深色、岛体直角；暖色和经典跟随系统深浅色、保留圆角")
    func looks() {
        #expect(IslandTheme.pixel.windowAppearance?.name == .darkAqua)
        #expect(IslandTheme.pixel.shellRadius(expanded: true) == 0)
        #expect(IslandTheme.warm.windowAppearance == nil && IslandTheme.classic.windowAppearance == nil)
        #expect(IslandTheme.warm.shellRadius(expanded: false) > 0)
        #expect(IslandTheme.classic.shellRadius(expanded: false) == 14 && IslandTheme.classic.shellRadius(expanded: true) == 18)
    }
}
