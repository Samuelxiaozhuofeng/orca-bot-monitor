import Foundation
import AppKit
import Testing
import OrcaMonitorCore
@testable import OrcaBotMonitor

private func spin(_ s: TimeInterval) async {
    try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000))
}

/// 刘海空闲热区：位置、180ms 停留才呼出、一掠而过不呼出、stop 不留窗口不留任务、不算「窗口开着」、不用全局监听和定时器。
@MainActor
@Suite("刘海空闲热区：位置、停留、省电", .serialized)
struct NotchIslandHotZoneTests {
    /// 测试一律把热区摆在屏幕外很远的地方：真窗口也碰不到主人的鼠标。
    let farAway = IslandGeometry.Screen.external(CGRect(x: -40000, y: -40000, width: 1440, height: 900))

    private func makeZone() -> (NotchIslandHotZone, () -> Int) {
        _ = NSApplication.shared
        let z = NotchIslandHotZone()
        z.screenOverride = farAway
        var count = 0
        z.onSummon = { count += 1 }
        return (z, { count })
    }

    private func liveZonePanels() -> [NSWindow] {
        NSApp.windows.filter { $0 is NotchIslandHotZonePanel && $0.isVisible }
    }

    // MARK: 位置

    @Test("刘海屏：热区正好盖住物理刘海")
    func notchFrame() {
        let s = IslandGeometry.screen(frame: CGRect(x: 0, y: 0, width: 1512, height: 982), safeTop: 32,
                                      leftAreaWidth: 680, rightAreaWidth: 680)
        #expect(NotchIslandHotZone.frame(for: s) == CGRect(x: 680, y: 950, width: 152, height: 32))
        // 16 寸：刘海 185 宽
        let s16 = IslandGeometry.screen(frame: CGRect(x: 0, y: 0, width: 1728, height: 1117), safeTop: 32,
                                        leftAreaWidth: 771.5, rightAreaWidth: 771.5)
        let f = NotchIslandHotZone.frame(for: s16)
        #expect(f.minY == 1085 && f.height == 32)
        #expect(f.minX <= 771.5 && f.maxX >= 1728 - 771.5, "整数取整后仍完整盖住刘海")
    }

    @Test("没刘海的屏：主屏顶部正中 140×22，贴顶边；屏幕原点不在 0 也对")
    func externalFrame() {
        #expect(NotchIslandHotZone.frame(for: .external(CGRect(x: 0, y: 0, width: 1440, height: 900)))
                == CGRect(x: 650, y: 878, width: 140, height: 22))
        #expect(NotchIslandHotZone.frame(for: .external(CGRect(x: 1440, y: -200, width: 1920, height: 1080)))
                == CGRect(x: 2330, y: 858, width: 140, height: 22))
        // 屏幕参数说没刘海（safeTop 0）时同样退成顶部正中
        let flat = IslandGeometry.screen(frame: CGRect(x: 0, y: 0, width: 1440, height: 900), safeTop: 0,
                                         leftAreaWidth: nil, rightAreaWidth: nil)
        #expect(NotchIslandHotZone.frame(for: flat) == CGRect(x: 650, y: 878, width: 140, height: 22))
    }

    @Test("屏幕参数变化时重新定位")
    func repositionsOnScreenChange() async {
        let (z, _) = makeZone()
        z.start()
        #expect(z.panel?.frame == NotchIslandHotZone.frame(for: farAway))
        let other = IslandGeometry.Screen.external(CGRect(x: -50000, y: -50000, width: 1920, height: 1080))
        z.screenOverride = other
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        await spin(0.05)
        #expect(z.panel?.frame == NotchIslandHotZone.frame(for: other))
        z.stop()
    }

    // MARK: 停留

    @Test("停够 180ms 才呼出一次；一直停着也不会再呼出")
    func dwellFiresOnce() async {
        let (z, count) = makeZone()
        let clk = ManualClock()
        z.sleep = clk.clock.sleep
        #expect(z.dwell == 0.18)
        z.start()
        z.pointerEntered()
        #expect(await eventually { clk.sleepers == 1 })
        clk.advance(by: 0.17)
        await settle()
        #expect(count() == 0, "不到 180ms 不呼出")
        clk.advance(by: 0.01)
        #expect(await eventually { count() == 1 })
        z.pointerEntered()   // 同一次停留里重复的进入事件
        await settle()
        #expect(clk.sleepers == 0, "同一次停留不再起新的停留等待")
        clk.advance(by: 5)
        await settle()
        #expect(count() == 1, "同一次停留只呼出一次")
        #expect(!z.hasPendingDwell)
        z.pointerExited(); z.pointerEntered()
        #expect(await eventually { clk.sleepers == 1 })
        clk.advance(by: 0.18)
        #expect(await eventually { count() == 2 }, "离开再进来算新的一次")
        z.stop()
    }

    @Test("一掠而过（180ms 内离开）不呼出，且不留挂着的任务")
    func swipeDoesNotFire() async {
        let (z, count) = makeZone()
        let clk = ManualClock()
        z.sleep = clk.clock.sleep
        z.start()
        z.pointerEntered()
        #expect(await eventually { clk.sleepers == 1 })
        clk.advance(by: 0.06)
        z.pointerExited()
        #expect(!z.hasPendingDwell)
        #expect(await eventually { clk.sleepers == 0 }, "离开后停留等待必须取消")
        clk.advance(by: 5)
        await settle()
        #expect(count() == 0)
        z.stop()
    }

    @Test("系统派发的鼠标进出事件走同一条路")
    func trackingEventsRoute() async throws {
        let (z, count) = makeZone()
        z.start()
        let view = try #require(z.panel?.contentView as? NotchIslandHotZoneView)
        view.updateTrackingAreas()
        #expect(view.trackingAreas.count == 1)
        let opts = try #require(view.trackingAreas.first?.options)
        #expect(opts.contains(.mouseEnteredAndExited) && opts.contains(.activeAlways))
        #expect(!opts.contains(.mouseMoved), "不要 mouseMoved：只收进出两种事件")
        let enter = try #require(NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0,
                                                        windowNumber: 0, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil))
        view.mouseEntered(with: enter)
        #expect(await eventually { count() == 1 })
        z.stop()
    }

    @Test("热区里点一下立即呼出（点击会被热区接住，不让这一下白点）")
    func clickSummonsImmediately() {
        let (z, count) = makeZone()
        z.start()
        z.pointerEntered()
        z.clicked()
        #expect(count() == 1)
        #expect(!z.hasPendingDwell)
        z.stop()
    }

    // MARK: stop 不留残留

    @Test("stop 后：不呼出、窗口收掉、没有挂着的任务和监听；stop 后再来的进入事件也不理")
    func stopLeavesNothing() async {
        let (z, count) = makeZone()
        z.start()
        #expect(liveZonePanels().count == 1)
        z.pointerEntered()
        #expect(z.hasPendingDwell)
        z.stop()
        #expect(z.panel == nil)
        #expect(!z.isRunning)
        #expect(!z.hasPendingDwell)
        #expect(!z.isObservingScreens)
        #expect(liveZonePanels().isEmpty, "stop 后屏上没有热区窗口")
        z.pointerEntered()
        z.clicked()
        #expect(!z.hasPendingDwell)
        await spin(0.4)
        #expect(count() == 0)
        // 反复开关不累积窗口
        for _ in 0..<5 { z.start(); z.start(); z.stop() }
        #expect(liveZonePanels().isEmpty)
    }

    // MARK: 窗口形态与省电

    @Test("窗口：不抢焦点、透明不画、层级与岛一致、跟随所有桌面、不上全屏应用")
    func panelShape() throws {
        let (z, _) = makeZone()
        z.start()
        let p = try #require(z.panel)
        #expect(!p.canBecomeKey && !p.canBecomeMain)
        #expect(p.styleMask.contains(.borderless) && p.styleMask.contains(.nonactivatingPanel))
        #expect(p.level == .statusBar)
        #expect(p.collectionBehavior.contains(.canJoinAllSpaces) && p.collectionBehavior.contains(.stationary))
        #expect(!p.collectionBehavior.contains(.fullScreenAuxiliary))
        #expect(!p.isOpaque && p.backgroundColor.alphaComponent == 0 && !p.hasShadow)
        #expect(!p.ignoresMouseEvents, "必须显式接收鼠标，透明窗口才收得到进出事件")
        #expect(p.frame == NotchIslandHotZone.frame(for: farAway))
        z.stop()
    }

    @Test("热区显示时不算「窗口开着」：调度的窗口判断与读取节奏不变")
    func notAnOpenWindow() async throws {
        _ = NSApplication.shared
        let store = MonitorStore(autoStart: false, defaults: UserDefaults(suiteName: "test.hotzone.\(UUID())")!)
        let conditions = store.planner.conditions
        let openBefore = PowerWatch.menuPanelOpen || store.quick.isShown
        let (z, _) = makeZone()
        z.start()
        await spin(0.05)
        #expect(try #require(z.panel).isVisible, "窗口确实在（屏幕外）显示着，判断才有意义")
        #expect(!PowerWatch.menuPanelOpen)
        #expect((PowerWatch.menuPanelOpen || store.quick.isShown) == openBefore)
        #expect(store.planner.conditions == conditions)
        z.pointerEntered()
        await spin(0.3)
        #expect(store.planner.conditions == conditions, "呼出回调本身也不碰调度")
        z.stop()
    }

    @Test("源码守卫：热区不装全局 / 本地鼠标监听，不用 Timer / 轮询")
    func noGlobalMonitorOrTimer() throws {
        let src = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/OrcaBotMonitor/NotchIslandHotZone.swift")
        let code = try String(contentsOf: src, encoding: .utf8)
            .split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("///") && !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
        for banned in ["addGlobalMonitorForEvents", "addLocalMonitorForEvents", "Timer", "mouseLocation", "DispatchSource", "asyncAfter", ".mouseMoved"] {
            #expect(!code.contains(banned), "热区里不该出现 \(banned)")
        }
    }
}
