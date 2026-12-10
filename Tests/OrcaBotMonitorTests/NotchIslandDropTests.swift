import Foundation
import AppKit
import SwiftUI
import Testing
import OrcaMonitorCore
@testable import OrcaBotMonitor

private func pause(_ s: TimeInterval) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }

@MainActor
private func waitFor(_ timeout: TimeInterval = 10, _ cond: () -> Bool) async {
    let end = Date().addingTimeInterval(timeout)
    while !cond() && Date() < end { await pause(0.02) }
}

private struct FakeCapturer: ScreenCapturing {
    var mode: Mode
    enum Mode: Sendable {
        case writePNG(Data)
        case cancel
        case fail(String)
    }

    func capture(to destination: URL) async throws -> URL? {
        switch mode {
        case .writePNG(let data):
            try data.write(to: destination, options: .atomic)
            return destination
        case .cancel:
            return nil
        case .fail(let msg):
            throw ScreenCaptureError.captureFailed(msg)
        }
    }
}

/// 截图 / 拖放丢给虎鲸全链路测试：
/// 覆盖 3 个高危翻车点（附件防重发与清空、双全局热键按 ID 分发与录键隔离、拖放开合与热区不放大不残留）
/// 与两条必查项（倒数中/编辑中后台刷新与机器人消失不跑偏、Quick Look 扣住不收、VPS 无法收图提示态）。
/// 全部离屏、临时目录、假截屏器、假发送器，不碰真实 Orca 或真实附件目录。
@MainActor
@Suite("刘海动态岛：截图 / 拖放丢给虎鲸", .serialized)
struct NotchIslandDropTests {
    typealias Spy = QuickDispatchTests.Spy
    nonisolated static let notch = IslandGeometry.screen(frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                                                         safeTop: 32, leftAreaWidth: 680, rightAreaWidth: 680)
    nonisolated static let external = IslandGeometry.Screen.external(CGRect(x: 0, y: 0, width: 1920, height: 1080))

    @MainActor final class Rig {
        let store: MonitorStore
        let spy = Spy()
        let tempDir: URL
        var captureRegCalls: [HotKeyCombo] = []
        var captureUnregCalls = 0
        var captureRegResult = true
        init(store: MonitorStore, tempDir: URL) { self.store = store; self.tempDir = tempDir }
        var c: NotchIslandController { store.island.controller! }
        var m: QuickDispatchModel { store.quick.model }
        func cleanup() { try? FileManager.default.removeItem(at: tempDir) }
    }

    private func makeRig(screen: IslandGeometry.Screen = notch, undo: TimeInterval = 0.15,
                         enabled: Bool = true, captureRegOK: Bool = true) -> Rig {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("orca-drop-ui-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let d = UserDefaults(suiteName: "test.island.drop.\(UUID())")!
        d.set(enabled, forKey: NotchIslandHub.enabledKey)
        let attStore = DropAttachmentStore(directoryProvider: { dir })

        var regLog: [HotKeyCombo] = []
        var unregCount = 0
        let allowReg = captureRegOK
        let store = MonitorStore(
            autoStart: false,
            defaults: d,
            dropSupport: MonitorDropSupport(
                autoStart: false,
                attachmentStore: attStore,
                captureHotKeyRegistrar: { combo in regLog.append(combo); return allowReg },
                captureHotKeyUnregistrar: { unregCount += 1 }
            )
        )
        let rig = Rig(store: store, tempDir: dir)
        rig.captureRegCalls = regLog
        rig.captureUnregCalls = unregCount
        rig.captureRegResult = allowReg

        rig.m.chatLoader = { bot in
            ChatList(home: ChatSummary(id: "\(bot.name)-home", title: "主对话", lastActivity: Date(), lastAsked: "问", lastSaid: "答"),
                     recent: [ChatSummary(id: "\(bot.name)-1", title: "旧话题", lastActivity: Date(), lastAsked: "问", lastSaid: "答")])
        }
        let make = store.island.makeController
        store.island.makeController = { [weak rig] in
            let c = make!()
            c.screenOverride = screen
            c.replyDispatch = rig?.spy.send
            c.replyUndoDelay = undo
            c.replyLinger = 0.05
            c.hoverInDelay = 0.05
            c.hoverOutDelay = 0.08
            c.dropHandoffGrace = 0.04
            c.dropExitGrace = 0.04
            c.actions.homeChatLookup = { bot in "\(bot.name)-looked-up" }
            return c
        }
        store.island.start(offscreen: true)
        return rig
    }

    private func makePNG() -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8,
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        return rep.representation(using: .png, properties: [:])!
    }

    private func feed(_ r: Rig, local: [BotStatus], remote: [BotStatus] = []) {
        r.store.receive(HostSnapshot(host: .local, reachable: true, bots: local, elapsed: 0.1))
        if !remote.isEmpty {
            r.store.receive(HostSnapshot(host: .remote("demo-vps"), reachable: true, bots: remote, elapsed: 0.1))
        }
    }

    private func sampleFile(in dir: URL, name: String, content: String = "sample") -> URL {
        let u = dir.appendingPathComponent(name)
        try? Data(content.utf8).write(to: u)
        return u
    }

    // MARK: - 翻车点 1：带附件后的防重发与清空

    @Test("纯附件发送 → 3 秒倒数 → 发出正文仅含附件段 → 发完清空；撤销再发是同一条请求、路径不变不多发")
    func attachmentUndoResendAndClear() async throws {
        let r = makeRig(undo: 0.18)
        defer { r.cleanup() }
        feed(r, local: [QuickDispatchTests.localBot("甲")])
        let shot = try! r.store.attachmentStore.saveImageData(makePNG(), prefix: "screenshot")

        r.c.addAttachments([shot])
        r.c.summonDispatchAfterDropOrCapture(takeKeyboard: true)
        await waitFor { r.m.chats != nil }
        r.m.setDestination(0) // 主对话
        r.m.text = ""         // 纯附件不写字

        // 1. 第一次发送 → 倒数中撤销：不发出，附件仍保留，路径不变
        #expect(r.c.submitDispatch(forceNew: false))
        let firstReq = r.c.dispatchState.send?.request
        r.c.undoDispatch()
        await pause(0.25)
        #expect(r.spy.calls.isEmpty)
        #expect(r.c.dispatchState.attachments == [shot])

        // 2. 再次发送：冻结的正文逐字一致，到点发出一次，成功后附件条清空
        #expect(r.c.submitDispatch(forceNew: false))
        let secondReq = r.c.dispatchState.send?.request
        #expect(firstReq?.text == secondReq?.text)
        await waitFor { r.spy.calls.count == 1 && r.c.dispatchState.attachments.isEmpty }
        try #require(r.spy.calls.count > 0)
        #expect(r.spy.calls[0].message == "附件（本机文件，请直接打开查看）：\n- \(shot.path)")
        #expect(r.m.text.isEmpty && r.c.dispatchState.attachments.isEmpty)
    }

    @Test("带附件发送失败保留文字与附件；结果不明时原样再发只重放或拦住，绝不新发一条")
    func attachmentFailureKeepAndReplay() async throws {
        let r = makeRig(undo: 0.05)
        defer { r.cleanup() }
        feed(r, local: [QuickDispatchTests.localBot("甲")])
        let shot = try! r.store.attachmentStore.saveImageData(makePNG(), prefix: "drop")

        r.c.addAttachments([shot])
        r.c.summonDispatchAfterDropOrCapture(takeKeyboard: true)
        await waitFor { r.m.chats != nil }
        r.m.setDestination(0)
        r.m.text = "帮我看看这张图"

        // 1. 明确失败（可重试）：文字和附件都原样保留
        r.spy.results = [.failure(DispatchFailure(why: "没发：网络断了", uncertain: false))]
        #expect(r.c.submitDispatch(forceNew: false))
        await waitFor { if case .failed? = r.c.dispatchState.send?.phase { return true }; return false }
        #expect(r.m.text == "帮我看看这张图" && r.c.dispatchState.attachments == [shot])

        // 2. 结果不明带重放 id：再次原样提交走原请求重放（同一份含附件正文）
        let replay = DispatchReplay.send(sessionId: "甲-home", host: .local,
                                         text: DropMessageFormatter.composeMessage(text: "帮我看看这张图", attachments: [shot]),
                                         requestId: "req-att-1")
        r.spy.results = [
            .failure(DispatchFailure(why: "结果不明", uncertain: true, replay: replay)),
            .success(DispatchReceipt(chatId: "甲-home"))
        ]
        r.c.dispatchEdited()
        #expect(r.c.submitDispatch(forceNew: false))
        await waitFor { r.spy.calls.count == 2 && (r.c.dispatchState.send?.phase.isInFlight == false) }
        #expect(r.m.text == "帮我看看这张图" && r.c.dispatchState.attachments == [shot])

        r.c.dispatchEdited()
        #expect(r.c.submitDispatch(forceNew: false))
        await waitFor { r.spy.calls.count == 3 && r.c.dispatchState.attachments.isEmpty }
        try #require(r.spy.calls.count > 2)
        #expect(r.spy.calls[2].replay == replay)
        #expect(r.m.text.isEmpty && r.c.dispatchState.attachments.isEmpty)
    }

    // MARK: - 翻车点 2：两个全局快捷键按 ID 分发 + 录键隔离 + 开关联动

    @Test("双全局热键按 ID 分发互不串台；暂停/恢复快速派活热键不误伤截屏热键")
    func dualHotKeyRoutingAndPauseIsolation() {
        let router = HotKeyRouter()
        let quickId = router.allocateId()
        let captureId = router.allocateId()
        #expect(quickId != captureId)

        var quickHits = 0
        var captureHits = 0
        router.setHandler(id: quickId) { quickHits += 1 }
        router.setHandler(id: captureId) { captureHits += 1 }

        #expect(router.dispatch(id: quickId))
        #expect(quickHits == 1 && captureHits == 0)
        #expect(router.dispatch(id: captureId))
        #expect(quickHits == 1 && captureHits == 1)

        // 模拟录键小窗 pause() 只移除 quickId，captureId 照常响应
        router.removeHandler(id: quickId)
        #expect(!router.dispatch(id: quickId))
        #expect(router.dispatch(id: captureId))
        #expect(quickHits == 1 && captureHits == 2)

        // 恢复 quickId
        router.setHandler(id: quickId) { quickHits += 1 }
        #expect(router.dispatch(id: quickId))
        #expect(quickHits == 2 && captureHits == 2)
    }

    @Test("截屏热键 ⌃⇧A 随「显示刘海动态岛」开关自动注册与注销；注册失败给出明示错误")
    func captureHotKeyFollowsIslandSwitch() {
        var regCalls = 0, unregCalls = 0
        var allow = true
        let d = UserDefaults(suiteName: "test.island.capkey.\(UUID())")!
        d.set(true, forKey: NotchIslandHub.enabledKey)
        let store = MonitorStore(
            autoStart: false,
            defaults: d,
            dropSupport: MonitorDropSupport(
                autoStart: false,
                captureHotKeyRegistrar: { combo in
                    #expect(combo == .capture)
                    regCalls += 1
                    return allow
                },
                captureHotKeyUnregistrar: { unregCalls += 1 }
            )
        )
        #expect(store.captureHotKey.isRegistered && store.captureHotKey.problem == nil && regCalls == 1)

        // 关掉刘海动态岛 → ⌃⇧A 必须注销
        store.showNotchIsland = false
        #expect(!store.captureHotKey.isRegistered && store.captureHotKey.problem == nil && unregCalls == 1)

        // 打开时模拟被占用 → 给出错误提示
        allow = false
        store.showNotchIsland = true
        #expect(!store.captureHotKey.isRegistered && store.captureHotKey.problem?.contains("⌃⇧ A") == true)

        // 再次关→开并恢复可用 → 错误清空
        store.showNotchIsland = false
        allow = true
        store.showNotchIsland = true
        #expect(store.captureHotKey.isRegistered && store.captureHotKey.problem == nil)
    }

    // MARK: - 翻车点 3：拖放开合、热区尺寸不变大、外接屏禁用、锁屏清理

    @Test("刘海屏拖入展开 376pt 大接收区、拖走收回、松手落进派活卡并稳定扣住；热区尺寸不变大")
    func notchDragEnterExitAndDrop() async {
        let r = makeRig(screen: Self.notch)
        defer { r.cleanup() }
        feed(r, local: [QuickDispatchTests.localBot("甲")])

        // 热区大小必须精确等于物理刘海，绝不放大吃掉菜单栏点击
        #expect(NotchIslandHotZone.frame(for: Self.notch) == CGRect(x: 680, y: 950, width: 152, height: 32))
        #expect(r.c.dispatchState.hotZoneWanted)

        let imgFile = sampleFile(in: r.tempDir, name: "demo.png")
        let pb = NSPasteboard.withUniqueName()
        pb.writeObjects([imgFile as NSURL])

        // 1. 拖入：展开接收区、宽度 376pt、扣住不收
        #expect(r.c.dragEntered(pasteboard: pb, fromHotZone: true))
        #expect(r.c.ui.dropPreview == IslandDropPreview(kind: .images(1)))
        #expect(r.c.isHeldOpen)
        #expect(r.c.targetSize().width == IslandGeometry.dropZoneWidth)
        #expect(r.c.isShown)
        // 移开鼠标 280ms 计时不得收起接收区
        r.c.pointerExited()
        await pause(0.15)
        #expect(r.c.isDropActive && r.c.isShown)

        // 2. 拖走没松手：收回原状并恢复热区
        r.c.dragExited(fromHotZone: false)
        await waitFor { !r.c.isDropActive && !r.c.isShown }
        #expect(r.c.dispatchState.hotZoneWanted)

        // 3. 再次拖入并松手：访达文件不复制，直接切到派活卡，且移开鼠标不被自动收起
        #expect(r.c.dragEntered(pasteboard: pb, fromHotZone: true))
        #expect(r.c.performDrop(pasteboard: pb))
        #expect(!r.c.isDropActive)
        #expect(r.c.ui.expanded && r.c.isDispatchVisible)
        #expect(r.c.dispatchState.attachments.count == 1)
        #expect(r.c.dispatchState.attachments[0].path == imgFile.standardizedFileURL.path)
        #expect(!r.c.dispatchState.attachments[0].isManaged, "访达文件直接用原路径，不复制")
        r.c.pointerExited()
        await pause(0.15)
        #expect(r.c.ui.expanded, "带附件的派活卡移开鼠标不自动收起")
    }

    @Test("同一份拖拽内容连续进入与更新多次，只触发一次展开重画")
    func repeatedDragEnterAndUpdateDoesNotRedraw() async {
        let r = makeRig(screen: Self.notch)
        defer { r.cleanup() }
        feed(r, local: [QuickDispatchTests.localBot("甲")])

        let imgFile = sampleFile(in: r.tempDir, name: "stay.png")
        let pb = NSPasteboard.withUniqueName()
        pb.writeObjects([imgFile as NSURL])

        #expect(r.c.dragEntered(pasteboard: pb, fromHotZone: true))
        #expect(r.c.dropRenderCount == 1)

        var uiPublishCount = 0
        let sink = r.c.ui.objectWillChange.sink { _ in uiPublishCount += 1 }
        defer { sink.cancel() }

        // 模拟鼠标在刘海与接收区上连续移动触发多次 draggingUpdated 与交接进入
        for _ in 0..<8 {
            #expect(r.c.dragUpdated(pasteboard: pb))
        }
        #expect(r.c.dragEntered(pasteboard: pb, fromHotZone: false))
        // 触发移出计时后立刻更新，应取消收回计时且仍不触发重画
        r.c.dragExited(fromHotZone: true)
        #expect(r.c.dragUpdated(pasteboard: pb))
        await pause(0.08)

        #expect(r.c.isDropActive && r.c.isShown)
        #expect(r.c.dropRenderCount == 1, "同一份拖拽连续进入/更新只应展开重画一次")
        #expect(uiPublishCount == 0, "接收区已展开且预览未变时不应反复发布 UI 变更")
    }

    @Test("拖入无路径网页图片数据落盘到本应用目录；拖入选中文字以引用格式填入输入框且已有草稿换行追加")
    func dropRawImageAndSelectedText() {
        let r = makeRig(screen: Self.notch)
        defer { r.cleanup() }
        feed(r, local: [QuickDispatchTests.localBot("甲")])

        // 1. 网页拖图（只有 PNG 数据、没有文件 URL）
        let imgPB = NSPasteboard.withUniqueName()
        imgPB.setData(makePNG(), forType: .png)
        #expect(r.c.dragEntered(pasteboard: imgPB, fromHotZone: true))
        #expect(r.c.performDrop(pasteboard: imgPB))
        #expect(r.c.dispatchState.attachments.count == 1)
        #expect(r.c.dispatchState.attachments[0].isManaged)
        #expect(FileManager.default.fileExists(atPath: r.c.dispatchState.attachments[0].path))

        // 2. 拖入选中文字：已有草稿则换行追加 `> ` 引用，不占附件条
        r.m.text = "帮我查这段日志"
        let textPB = NSPasteboard.withUniqueName()
        textPB.setString("ERROR 502\nretry failed", forType: .string)
        #expect(r.c.dragEntered(pasteboard: textPB, fromHotZone: false))
        #expect(r.c.ui.dropPreview == IslandDropPreview(kind: .text))
        #expect(r.c.performDrop(pasteboard: textPB))
        #expect(r.c.dispatchState.attachments.count == 1, "选中文字不进附件条")
        #expect(r.m.text == "帮我查这段日志\n> ERROR 502\n> retry failed")
    }

    @Test("外接屏不启用拖放接收；锁屏 / 关开关不留拖放窗口")
    func externalAndPauseDisableDrop() {
        let ext = makeRig(screen: Self.external)
        defer { ext.cleanup() }
        feed(ext, local: [QuickDispatchTests.localBot("甲")])
        #expect(!ext.c.isDropAllowed)
        #expect(ext.c.dropContainer?.dropEnabled == false)
        let pb = NSPasteboard.withUniqueName()
        pb.setString("一段文字", forType: .string)
        #expect(!ext.c.dragEntered(pasteboard: pb, fromHotZone: false))
        #expect(!ext.c.isDropActive)

        // 刘海屏锁屏 → 立刻取消接收区、注销拖放、撤热区
        let notchRig = makeRig(screen: Self.notch)
        defer { notchRig.cleanup() }
        feed(notchRig, local: [QuickDispatchTests.localBot("甲")])
        #expect(notchRig.c.dragEntered(pasteboard: pb, fromHotZone: true))
        notchRig.c.setPaused(true)
        #expect(!notchRig.c.isDropActive && !notchRig.c.isShown)
        #expect(notchRig.c.dropContainer?.dropEnabled == false)
        #expect(!notchRig.c.dispatchState.hotZoneWanted)

        // 关刘海开关 → 彻底拆除不留任何窗口
        notchRig.store.showNotchIsland = false
        #expect(notchRig.store.island.controller == nil)
    }

    // MARK: - VPS 无法收图提示态 & 下拉行尾文字 & 换本机机器人

    @Test("VPS 机器人 + 附件：禁止发送、下拉行尾显示「无法收本机图」、一键「换本机机器人」切回可发")
    func vpsAttachmentBlockedAndSwitchLocal() async throws {
        let r = makeRig(undo: 0.05)
        defer { r.cleanup() }
        let localBot = QuickDispatchTests.localBot("本机助手")
        let vpsBot = BotStatus(name: "VPS-同步助手", host: .remote("demo-vps"), lastActivity: Date())
        feed(r, local: [localBot], remote: [vpsBot])

        let shot = try! r.store.attachmentStore.saveImageData(makePNG(), prefix: "screenshot")
        r.c.addAttachments([shot])
        r.c.summonDispatchAfterDropOrCapture(takeKeyboard: true)
        await waitFor { r.m.chats != nil }

        // 选到 VPS 机器人
        let vpsIdx = try! #require(r.m.bots.firstIndex(where: { $0.host.isRemote }))
        r.m.select(vpsIdx)
        #expect(IslandDispatchCard.isVPSBlocked(bot: r.m.current, attachments: r.c.dispatchState.attachments))
        #expect(IslandDispatchCard.botRowTrailingText(vpsBot, hasAttachments: true) == "无法收本机图")
        #expect(IslandDispatchCard.botRowTrailingText(vpsBot, hasAttachments: false) == "空闲")
        #expect(IslandDispatchCard.placeholder(bot: localBot, destination: .home, hasAttachments: true) == "补充一句话（可选，直接回车也能发）…")
        #expect(IslandDispatchCard.footerHint(isExternal: false) == "⌃⇧A 截屏丢进来 · Tab 换人 · Esc 收起")
        #expect(IslandDispatchCard.footerHint(isExternal: true) == "外接屏用 ⌃⇧A 截屏丢进来 · Tab 换人 · Esc 收起")

        // 试图发送：被拦截，一条不发
        #expect(!r.c.submitDispatch(forceNew: false))
        #expect(r.spy.calls.isEmpty)

        // 点「换本机机器人」：自动切回本机机器人，此时允许发送
        r.c.switchToLocalBot()
        #expect(r.m.current?.host.isRemote == false)
        #expect(!IslandDispatchCard.isVPSBlocked(bot: r.m.current, attachments: r.c.dispatchState.attachments))
        #expect(r.c.submitDispatch(forceNew: false))
        await waitFor { r.spy.calls.count == 1 }
        try #require(r.spy.calls.count > 0)
        #expect(r.spy.calls[0].bot.name == "本机助手")
    }

    // MARK: - ⌃⇧A 截屏流程（外接屏胶囊 + 取消无动作 + 失败暴露）

    @Test("外接屏按 ⌃⇧A 截屏：取消什么都不做；成功展开顶部胶囊带截图；出错暴露不吞错")
    func externalScreenCaptureFlow() async {
        let r = makeRig(screen: Self.external)
        defer { r.cleanup() }
        feed(r, local: [QuickDispatchTests.localBot("甲")])

        // 1. 按 Esc 取消 → 什么都不做
        r.c.screenCapturer = FakeCapturer(mode: .cancel)
        r.store.triggerIslandScreenCapture()
        await pause(0.1)
        #expect(!r.c.isShown && !r.c.ui.expanded && r.c.dispatchState.attachments.isEmpty)

        // 2. 截屏成功 → 外接屏展开胶囊带截图
        r.c.screenCapturer = FakeCapturer(mode: .writePNG(makePNG()))
        r.store.triggerIslandScreenCapture()
        await waitFor { r.c.ui.expanded && r.c.dispatchState.attachments.count == 1 }
        #expect(r.c.ui.isExternal && r.c.isDispatchVisible)
        #expect(r.c.dispatchState.attachments[0].isManaged)
        #expect(r.c.dispatchState.dropError == nil)

        // 3. 截屏工具异常 → Fail Fast 明说错误
        r.c.screenCapturer = FakeCapturer(mode: .fail("缺少屏幕录制权限"))
        r.store.triggerIslandScreenCapture()
        await waitFor { r.c.dispatchState.dropError != nil }
        #expect(r.c.dispatchState.dropError?.contains("缺少屏幕录制权限") == true)
    }

    // MARK: - Quick Look 预览期间扣住不收

    @Test("点缩略图打开 Quick Look 预览：预览期间岛扣住不自动收起，关闭后恢复")
    func quickLookHoldsIslandOpen() async {
        let r = makeRig(screen: Self.notch)
        defer { r.cleanup() }
        feed(r, local: [QuickDispatchTests.localBot("甲")])
        let shot = try! r.store.attachmentStore.saveImageData(makePNG(), prefix: "screenshot")
        var opened: ([URL], Int)?
        r.c.quickLook.customPresenter = { urls, idx in opened = (urls, idx) }

        r.c.addAttachments([shot])
        r.c.summonDispatchAfterDropOrCapture(takeKeyboard: false)
        r.c.previewAttachment(at: 0)
        #expect(opened?.0 == [shot.url] && opened?.1 == 0)
        #expect(r.c.quickLook.isOpen && r.c.isHeldOpen)

        r.c.quickLook.close()
        #expect(!r.c.quickLook.isOpen)
    }

    // MARK: - 必查：倒数中与编辑中后台刷新、机器人消失绝不跑偏

    @Test("倒数中后台刷新让选中机器人消失并改附件：到点仍发给原机器人并带原附件；编辑中机器人消失则保留草稿附件并拦住不发给别人")
    func vanishedBotDoesNotMisrouteAttachments() async throws {
        let r = makeRig(undo: 0.25)
        defer { r.cleanup() }
        let a = QuickDispatchTests.localBot("甲")
        let b = QuickDispatchTests.localBot("乙", ago: 10)
        feed(r, local: [a, b])

        let shot1 = try! r.store.attachmentStore.saveImageData(makePNG(), prefix: "drop")
        let shot2 = try! r.store.attachmentStore.saveImageData(makePNG(), prefix: "drop")

        r.c.addAttachments([shot1])
        r.c.summonDispatchAfterDropOrCapture(takeKeyboard: true)
        await waitFor { r.m.chats != nil }
        r.m.setDestination(0)
        r.m.text = "发给甲的图"

        // 1. 倒数中：甲从后台列表消失，且主人改了字、换了附件 → 到点仍原样发给甲，且不误清主人新写的内容
        #expect(r.c.submitDispatch(forceNew: false))
        r.m.text = "下一件新任务"
        r.c.dispatchState.attachments = [shot2]
        feed(r, local: [b])
        // 等这一发真正结束（离开发送中、停留结束），下面「拦住不发」才是因为机器人消失而不是因为还在发
        await waitFor { r.spy.calls.count == 1 && r.c.dispatchState.send?.phase.isInFlight != true && !r.c.dispatchState.lingering && !r.m.isSending }
        try #require(r.spy.calls.count > 0)
        #expect(r.spy.calls[0].bot.name == "甲")
        #expect(r.spy.calls[0].message == "发给甲的图\n\n附件（本机文件，请直接打开查看）：\n- \(shot1.path)")
        #expect(r.m.text == "下一件新任务" && r.c.dispatchState.attachments == [shot2])

        // 2. 编辑中（未倒数）：当前仍选中已消失的「甲」且有草稿与附件 → 提示缺失、保留草稿附件、拦住绝不发给「乙」
        #expect(r.m.current?.name == "甲")
        #expect(r.c.dispatchState.missingBotName == "甲")
        #expect(!r.c.submitDispatch(forceNew: false))
        #expect(r.spy.calls.count == 1, "机器人消失时绝不误发给别人")
        #expect(r.m.text == "下一件新任务" && r.c.dispatchState.attachments == [shot2])

        // 主人改选「乙」后清除缺失提示并可正常发出
        let idxB = try! #require(r.m.bots.firstIndex(where: { $0.name == "乙" }))
        r.m.select(idxB)
        r.c.dispatchSelectionChanged()
        #expect(r.c.dispatchState.missingBotName == nil)
        #expect(r.c.submitDispatch(forceNew: false))
        await waitFor { r.spy.calls.count == 2 }
        try #require(r.spy.calls.count > 1)
        #expect(r.spy.calls[1].bot.name == "乙")
        #expect(r.spy.calls[1].message.contains(shot2.path))
    }
}
