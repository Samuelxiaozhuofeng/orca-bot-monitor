import Foundation
import AppKit
import SwiftUI
import Testing
import OrcaMonitorCore
@testable import OrcaBotMonitor

/// 回归守卫：点击「拍板」展开卡片 / 关闭悬停浮卡 / 快速派活展开收起，不触发 AppKit DisplayCycle 布局循环崩溃。
@MainActor
@Suite("悬停浮卡、快速派活与面板展开防崩溃", .serialized)
struct PanelExpandCrashTests {
    @Test("悬停浮卡禁用 NSHostingView 自动调窗，且 hideImmediately 不触发额外 resize 循环")
    func previewDisablesAutoWindowSizingAndHideDoesNotResize() {
        _ = NSApplication.shared
        let preview = AttentionPreviewController()
        preview.setPanelVisible(true)

        let item = NeedsYouItem(
            uid: "guard-1", questionKey: "q1", botName: "笔记助手", host: .local,
            title: "默认用哪种样式？", summary: "两种排版都做好了，等你拍板。",
            updatedAt: Date(), jump: .appOnly, chatId: "chat-1",
            fullText: "标准和简洁两种样式都已经实现。\n\n你想默认用哪种？"
        )
        let card = PanelModel.build(MonitorSnapshot(
            hosts: [HostSnapshot(host: .local, reachable: true, needsYou: [item])],
            takenAt: Date()
        )).attention[0]

        preview.showNow(card, cardRect: NSRect(x: 900, y: 600, width: 384, height: 110), window: nil, offscreen: true)
        #expect(preview.hostingSizingOptions == [])
        #expect(preview.isHostingDetachedFromWindowRoot)
        #expect(preview.previewFrame.width == PreviewPlacement.width)
        #expect(preview.previewFrame.height >= 120)

        var resizesAfterHide = 0
        let token = NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: nil, queue: .main) { note in
            if note.object is AttentionPreviewPanel { resizesAfterHide += 1 }
        }
        defer { NotificationCenter.default.removeObserver(token) }

        let frameBeforeHide = preview.previewFrame
        preview.hideImmediately()
        for _ in 0..<5 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        #expect(!preview.isShown)
        #expect(preview.model.attention == nil)
        #expect(resizesAfterHide == 0, "收起浮卡清空内容后不应再触发 AttentionPreviewPanel 尺寸震荡")
        #expect(preview.previewFrame == frameBeforeHide)
    }

    @Test("快速派活小窗禁用 NSHostingView 自动调窗，靠布局外 schedulePlace 定位")
    func quickDispatchDisablesAutoWindowSizing() {
        _ = NSApplication.shared
        let replies = ReplyCenter(sender: MessageSender(runner: DebugSendRunner()))
        let quick = QuickDispatchController(replies: replies)
        var bot = BotStatus(name: "笔记助手", host: .local, lastActivity: Date())
        bot.homeWorktreeId = "folder:q-test"

        quick.show(bots: [bot], offscreen: true)
        #expect(quick.hostingSizingOptions == [])
        #expect(quick.isHostingDetachedFromWindowRoot)
        quick.close(reason: "单测结束")
    }

    @Test("真实 SwiftUI.App 离屏自检：悬停浮卡 → 点拍板展开 → 收起 → 未读浮卡 → 快速派活展开收起，全程零崩溃且高度正确")
    nonisolated func realAppOffscreenExpandAndPreviewCycleDoesNotCrash() async throws {
        // 找到与测试包同目录编译出的真实 OrcaBotMonitor 可执行文件（运行真实的 SwiftUI.App + AppKit DisplayCycle）
        let bundleDir = Bundle(for: DummyBundleAnchor.self).bundleURL.deletingLastPathComponent()
        let binURL = bundleDir.appendingPathComponent("OrcaBotMonitor")
        try #require(FileManager.default.isExecutableFile(atPath: binURL.path), "应能找到同构建目录的 OrcaBotMonitor：\(binURL.path)")

        let proc = Process()
        proc.executableURL = binURL
        proc.arguments = ["--debug-state=demo-full", "--debug-verify-expand"]
        var env = ProcessInfo.processInfo.environment
        env["SWIFT_BACKTRACE"] = "enable=no"
        proc.environment = env

        let errPipe = Pipe()
        proc.standardError = errPipe
        proc.standardOutput = Pipe()

        try proc.run()
        let deadline = Date().addingTimeInterval(15)
        while proc.isRunning && Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        if proc.isRunning {
            proc.terminate()
            Issue.record("OrcaBotMonitor 离屏自检超时（15 秒未退出）")
            return
        }

        let errText = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        #expect(proc.terminationReason == .exit && proc.terminationStatus == 0,
                "离屏自检应正常退出 0（实际 reason=\(proc.terminationReason.rawValue), status=\(proc.terminationStatus)）\n\(errText)")
        #expect(errText.contains("VERIFY_EXPAND") && errText.contains("ok=true"),
                "离屏自检应确认面板展开/收起、浮卡加载、快速派活高度均正确：\n\(errText)")
    }
}

private final class DummyBundleAnchor {}
