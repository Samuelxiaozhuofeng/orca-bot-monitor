import Foundation
import AppKit
import Quartz
import SwiftUI
import Testing
import OrcaMonitorCore
@testable import OrcaBotMonitor

private func acceptPause(_ s: TimeInterval) async {
    try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000))
}

@MainActor
private func acceptWaitFor(_ timeout: TimeInterval = 10, _ cond: () -> Bool) async {
    let end = Date().addingTimeInterval(timeout)
    while !cond() && Date() < end { await acceptPause(0.02) }
}

/// 刘海动态岛：交付就地验收全流程验证（三按钮不踩草稿、冻结目标、连点撤销、无会话拦住、
/// 刚忙完按需读全文四态与互不取消、缩略图渲染与缺失占位、Quick Look 扣住放开、高度 ≤ 340pt）。
@MainActor
@Suite("刘海动态岛：交付就地验收", .serialized)
struct DeliveryAcceptTests {
    let protoScreen = IslandGeometry.screen(
        frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
        safeTop: 32, leftAreaWidth: 680, rightAreaWidth: 680
    )
    /// 岛的悬停展开 / 收起用假钟：不推进就永远不会「自己收起」，整套并行跑时也不会在测到一半时被收走。
    let clock = ManualClock()

    @MainActor final class Spy {
        nonisolated init() {}
        var calls: [DispatchRequest] = []
        var results: [Result<DispatchReceipt, DispatchFailure>] = []
        func send(_ r: DispatchRequest) async -> Result<DispatchReceipt, DispatchFailure> {
            calls.append(r)
            return results.isEmpty ? .success(DispatchReceipt(chatId: "ok-1")) : results.removeFirst()
        }
    }

    final class MockReader: CommandRunning, @unchecked Sendable {
        private let lock = NSLock()
        private var _calls: [[String]] = []
        var handler: ([String]) async throws -> Data = { _ in
            Data(#"{"ok":true,"result":{"entries":[{"kind":"message","role":"assistant","text":"默认全文"}]}}"#.utf8)
        }
        var calls: [[String]] { lock.withLock { _calls } }
        func run(_ args: [String], timeout: TimeInterval) async throws -> Data {
            lock.withLock { _calls.append(args) }
            return try await handler(args)
        }
    }

    /// 把假读取挂起、由测试按名字放行；挂起与放行都上锁（读取在后台线程挂起，测试在主线程放行）。
    final class Parked: @unchecked Sendable {
        private let lock = NSLock()
        private var conts: [String: CheckedContinuation<Data, Never>] = [:]
        func park(_ name: String) async -> Data {
            await withCheckedContinuation { c in lock.withLock { conts[name] = c } }
        }
        func isParked(_ name: String) -> Bool { lock.withLock { conts[name] != nil } }
        var names: [String] { lock.withLock { Array(conts.keys) } }
        @discardableResult
        func release(_ name: String, _ data: Data) -> Bool {
            let c = lock.withLock { conts.removeValue(forKey: name) }
            c?.resume(returning: data)
            return c != nil
        }
    }

    private func makeController(
        reader: MockReader = MockReader(),
        undo: TimeInterval = 0.2,
        linger: TimeInterval = 0.05
    ) -> (NotchIslandController, Spy, MockReader) {
        _ = NSApplication.shared
        let spy = Spy()
        let replies = ReplyCenter(sender: MessageSender(runner: DebugSendRunner()), undoDelay: undo, linger: linger)
        let c = NotchIslandController(
            model: NotchIslandModel(),
            replies: replies,
            reader: FullMessageReader(runner: reader),
            dispatcher: SharedDispatcher()
        )
        c.replyDispatch = { await spy.send($0) }
        c.replyUndoDelay = undo
        c.replyLinger = linger
        c.hoverInDelay = 0.05
        c.hoverOutDelay = 0.1
        c.clock = clock.clock
        c.screenOverride = protoScreen
        c.start(offscreen: true)
        return (c, spy, reader)
    }

    private func makeTempPNG(_ name: String) -> String {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("orca-test-accept-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("\(name)-\(UUID().uuidString).png")
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 24,
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = ctx
            NSColor.systemTeal.setFill()
            NSRect(x: 0, y: 0, width: 40, height: 24).fill()
            NSGraphicsContext.restoreGraphicsState()
        }
        if let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: url)
        }
        return url.path
    }

    private func unreadBot(_ name: String, sid: String?, title: String = "交付验收", minutesAgo: Double = 1) -> BotStatus {
        let now = Date()
        let chat = sid.map {
            UnreadChat(
                sessionId: $0, marker: "\($0)@1", summary: "交付已完成",
                updatedAt: now.addingTimeInterval(-minutesAgo * 60),
                jump: .botChat(bot: name, chatId: $0, host: .local),
                chatTitle: title
            )
        }
        return BotStatus(
            name: name, host: .local, lastActivity: now.addingTimeInterval(-minutesAgo * 60),
            hasUnread: true, unreadSummary: "交付已完成",
            unreadChats: chat.map { [$0] } ?? []
        )
    }

    private func recentBot(_ name: String, sid: String?, said: String = "前600字摘要", minutesAgo: Double = 5) -> BotStatus {
        var b = BotStatus(
            name: name, host: .local, isWorking: false,
            lastActivity: Date().addingTimeInterval(-minutesAgo * 60),
            lastSaid: said, lastTopic: "视觉精修"
        )
        b.lastSaidChatId = sid
        return b
    }

    private func push(_ c: NotchIslandController, bots: [BotStatus], justDone: String? = nil) {
        let old = c.model.state
        let snap = MonitorSnapshot(hosts: [HostSnapshot(host: .local, reachable: true, bots: bots)], takenAt: Date())
        let next = NotchIsland.build(snap, justDone: justDone)
        if c.model.update(next) { c.stateChanged(from: old) } else { c.render(duration: 0) }
    }

    private func renderedTexts<V: View>(_ view: V, width: CGFloat = 396) -> [String] {
        let host = NSHostingView(rootView: view.frame(width: width))
        host.frame = NSRect(x: 0, y: 0, width: width, height: 500)
        host.layoutSubtreeIfNeeded()
        func walk(_ v: NSView) -> [String] {
            var out: [String] = []
            if let tf = v as? NSTextField { out.append(tf.stringValue) }
            for sub in v.subviews { out += walk(sub) }
            return out
        }
        return walk(host)
    }

    // MARK: 1. 三按钮话术、不踩草稿、冻结目标、连点撤销与无会话拦住

    @Test("翻车点 1：三按钮发出对应话术、不覆盖/不清空已有草稿、倒数中刷新/翻页不换目标、连点撤销不多发")
    func quickButtonsPreserveDraftFreezeTargetAndDeduplicate() async throws {
        let (c, spy, _) = makeController(undo: 0.25, linger: 0.05)
        var marked: [String] = []
        c.actions.markRead = { marked.append($0.id) }

        let u1 = unreadBot("甲", sid: "chat-1", minutesAgo: 3)
        let u2 = unreadBot("乙", sid: "chat-2", minutesAgo: 1)
        push(c, bots: [u1, u2])
        c.setExpanded(true)

        let t1 = IslandReplyTarget.forUnread(c.ui.unreadResolved.page!)
        // 主人在输入框里写了一半草稿，然后直接点「通过」
        c.setAcceptMode(.rework, for: t1)
        c.updateReplyDraft("还有一点小想法", for: t1.draftKey)

        // 连点两次「通过」只算一次；撤销不发送，草稿原样还在
        #expect(c.submitAcceptQuick(t1, text: "通过"))
        #expect(!c.submitAcceptQuick(t1, text: "通过"), "倒数中连点不能重复提交")
        c.undoReply(t1.draftKey)
        #expect(c.ui.drafts[t1.draftKey] == "还有一点小想法")
        await acceptPause(0.32)
        #expect(spy.calls.isEmpty, "撤销后绝不发出")

        // 再次点「通过」，倒数期间翻到下一页、甚至后台刷新让甲消失 → 仍发给原对话 chat-1，草稿原样还在
        #expect(c.submitAcceptQuick(t1, text: "通过"))
        c.next()
        #expect(c.ui.unreadResolved.page?.attention.botName == "乙")
        push(c, bots: [u2])
        // 等发完并停留结束（已按本机标已读），不靠固定时长踩点
        await acceptWaitFor { spy.calls.count == 1 && !marked.isEmpty }
        try #require(spy.calls.count == 1)
        #expect(spy.calls[0].message == "通过")
        #expect(spy.calls[0].destination == .chat(id: "chat-1", title: "交付验收"))
        #expect(c.ui.drafts[t1.draftKey] == "还有一点小想法", "固定话术绝不能覆盖或清空主人已写草稿")
        #expect(marked == ["unread|local|甲"], "未读卡发完后按本机标已读收起")

        // 乙点「可以合并」→ 发出「可以合并」
        let t2 = IslandReplyTarget.forUnread(c.ui.unreadResolved.page!)
        #expect(c.submitAcceptQuick(t2, text: "可以合并"))
        await acceptWaitFor { spy.calls.count == 2 }
        try #require(spy.calls.count == 2)
        #expect(spy.calls[1].message == "可以合并")
        #expect(spy.calls[1].destination == .chat(id: "chat-2", title: "交付验收"))
    }

    @Test("翻车点 1：「要返工」发出带前缀的话、失败与撤销保留不带前缀的原话，固定话术失败也不踩草稿")
    func reworkPrefixAndFailurePreservesOriginalDraft() async throws {
        let (c, spy, _) = makeController(undo: 0.05, linger: 0.05)
        push(c, bots: [unreadBot("甲", sid: "chat-rw")])
        c.setExpanded(true)
        let target = IslandReplyTarget.forUnread(c.ui.unreadResolved.page!)

        // 场景 A：「通过」发送失败，已有草稿不被「通过」覆盖
        c.updateReplyDraft("半截草稿", for: target.draftKey)
        spy.results = [.failure(DispatchFailure(why: "没发：网络超时", uncertain: false))]
        #expect(c.submitAcceptQuick(target, text: "通过"))
        await acceptWaitFor { if case .failed? = c.ui.replySends[target.draftKey]?.phase { return true }; return false }
        #expect(c.ui.drafts[target.draftKey] == "半截草稿", "通过失败后绝不能把草稿覆盖成「通过」")

        // 点重试发出的是「通过」，仍不踩草稿
        spy.results = [.success(DispatchReceipt(chatId: "chat-rw"))]
        c.retryReply(target.draftKey)
        // 发送器收到 ≠ 发送结束：还要等这一发离开「发送中」，否则紧接着的提交会被当成连点拦掉
        await acceptWaitFor { spy.calls.count == 2 && c.ui.replySends[target.draftKey]?.isInFlight != true }
        try #require(spy.calls.count == 2)
        #expect(spy.calls[1].message == "通过")
        #expect(c.ui.drafts[target.draftKey] == "半截草稿")

        // 场景 B：「要返工」失败保留原话（不带「要返工：」前缀），重试发出带前缀的「要返工：…」
        c.setAcceptMode(.rework, for: target)
        c.updateReplyDraft("圆角改 12px", for: target.draftKey)
        spy.results = [.failure(DispatchFailure(why: "没发：服务忙", uncertain: false))]
        #expect(c.submitAcceptComposer(target))
        await acceptWaitFor { spy.calls.count == 3 }
        try #require(spy.calls.count == 3)
        #expect(spy.calls[2].message == "要返工：圆角改 12px")
        await acceptWaitFor { if case .failed? = c.ui.replySends[target.draftKey]?.phase { return true }; return false }
        #expect(c.ui.drafts[target.draftKey] == "圆角改 12px", "失败后输入框仍保留主人原话，不重复叠前缀")

        spy.results = [.success(DispatchReceipt(chatId: "chat-rw"))]
        c.retryReply(target.draftKey)
        await acceptWaitFor { spy.calls.count == 4 && c.ui.drafts[target.draftKey] == nil }
        try #require(spy.calls.count == 4)
        #expect(spy.calls[3].message == "要返工：圆角改 12px")
        #expect(c.ui.drafts[target.draftKey] == nil)
    }

    @Test("翻车点 1：刚忙完对话编号为空时拦住不发并明说，按钮置灰")
    func recentWithoutSessionIdBlocksAndDisablesButtons() {
        let (c, spy, _) = makeController()
        let noSid = recentBot("无会话甲", sid: nil, said: "做好了")
        push(c, bots: [noSid], justDone: "无会话甲")
        c.setExpanded(true)
        let target = IslandReplyTarget.forRecent(c.model.state.justDoneDetail!, isJustDoneBanner: true)

        #expect(!c.submitAcceptQuick(target, text: "通过"))
        #expect(spy.calls.isEmpty)
        if case .failed(let why, false, false)? = c.ui.replySends[target.draftKey]?.phase {
            #expect(why.contains("确定不了"))
        } else {
            Issue.record("无 sessionId 时必须拦住并明说失败")
        }

        // 按钮置灰判断与渲染不崩溃验证
        c.ui.replySends[target.draftKey] = nil
        #expect(!IslandAcceptCardBody.canAccept(target), "对话编号为空时三按钮与回复必须置灰禁用")
        #expect(!renderedTexts(IslandRecentCard(state: c.model.state, ui: c.ui, act: IslandViewActions(c))).isEmpty)
    }

    // MARK: 2. 刚忙完按需读全文四态 & 未读/刚忙完互不取消

    @Test("翻车点 3：刚忙完展开才按需读全文（未展开零读取、读完有图/无图/失败三态、缓存命中、与未读读取互不取消）")
    func recentOnDemandReadStatesAndNonCancellation() async throws {
        let reader = MockReader()
        let shot = makeTempPNG("recent-shot")
        defer { try? FileManager.default.removeItem(atPath: shot) }

        let parked = Parked()
        reader.handler = { args in
            let sid = args.first { $0.hasPrefix("--id=orca_session_id:") } ?? ""
            if sid.contains("chat-rec-1") { return await parked.park("recent") }
            if sid.contains("chat-unr-1") { return await parked.park("unread") }
            if sid.contains("chat-rec-fail") {
                throw CLIError.timedOut(5)
            }
            return Data(#"{"ok":true,"result":{"entries":[{"kind":"message","role":"assistant","text":"纯文字交付，没有截图。"}]}}"#.utf8)
        }

        let (c, _, _) = makeController(reader: reader)
        let keeperBusy = BotStatus(name: "在忙守门", host: .local, isWorking: true, workingTitles: ["保活"], workingSince: Date())
        let r1 = recentBot("刚忙完甲", sid: "chat-rec-1", said: "前600字摘要", minutesAgo: 2)
        let r2 = recentBot("刚忙完乙", sid: "chat-rec-noimg", said: "纯文字", minutesAgo: 4)
        let r3 = recentBot("刚忙完丙", sid: "chat-rec-fail", said: "保留的前600字", minutesAgo: 6)
        push(c, bots: [keeperBusy, r1, r2, r3])

        // 未展开时不读任何全文
        #expect(reader.calls.isEmpty, "后台刷新与未展开时绝不起 agent read")

        // 展开列表第一项：进入 loading 态（「正在读取交付截图…」），随后读完有图
        c.setExpanded(true)
        c.selectTab(.recent)
        c.toggleRecentRow(r1.id)
        if case .loading(let fb)? = c.recentContent(for: c.model.state.recent[0]) {
            #expect(fb == "前600字摘要")
        } else {
            Issue.record("刚忙完展开那一刻应进入 loading")
        }
        // 验证 loading 态展示数据与静态加载渲染
        let loadingContent = c.recentContent(for: c.model.state.recent[0])!
        let loadingPres = IslandAcceptCardBody.present(content: loadingContent, isUnread: false, showStaticMediaLoading: true)
        #expect(loadingPres.showStaticMediaLoading && loadingPres.imagePaths.isEmpty && loadingPres.markdown == "前600字摘要")
        #expect(renderedTexts(IslandRecentCard(state: c.model.state, ui: c.ui, act: IslandViewActions(c))).contains("前600字摘要"))

        let imgPayload = Data(#"{"ok":true,"result":{"entries":[{"kind":"message","role":"assistant","text":"交付完成 ![图](\#(shot))"}]}}"#.utf8)
        await acceptWaitFor { parked.isParked("recent") }
        #expect(parked.release("recent", imgPayload))
        await acceptWaitFor {
            if case .loaded(let t)? = c.recentContent(for: c.model.state.recent[0]) { return t.contains(shot) }
            return false
        }
        // 收起再展开同一条 → 命中缓存不再起子进程
        let countBeforeCache = reader.calls.count
        c.toggleRecentRow(r1.id)
        c.toggleRecentRow(r1.id)
        #expect(reader.calls.count == countBeforeCache, "相同标识再次展开应直接命中缓存")

        // 展开第二项：无图交付，读完无图且仍显示三按钮
        c.toggleRecentRow(r2.id)
        await acceptWaitFor {
            if case .loaded? = c.recentContent(for: c.model.state.recent[1]) { return true }
            return false
        }
        let noImgPres = IslandAcceptCardBody.present(
            content: c.recentContent(for: c.model.state.recent[1])!, isUnread: false, showStaticMediaLoading: false
        )
        #expect(!noImgPres.showStaticMediaLoading && noImgPres.imagePaths.isEmpty && noImgPres.markdown.contains("纯文字交付"))
        // 无图交付仍可正常点击「通过」发出
        let noImgTarget = IslandReplyTarget.forRecent(c.model.state.recent[1], isJustDoneBanner: false)
        #expect(IslandAcceptCardBody.canAccept(noImgTarget))

        // 展开第三项：读失败明说原因并保留已有前 600 字
        c.toggleRecentRow(r3.id)
        await acceptWaitFor {
            if case .failed? = c.recentContent(for: c.model.state.recent[2]) { return true }
            return false
        }
        let failPres = IslandAcceptCardBody.present(
            content: c.recentContent(for: c.model.state.recent[2])!, isUnread: false, showStaticMediaLoading: false
        )
        #expect(failPres.markdown == "保留的前600字")
        #expect(failPres.errorReason != nil && !failPres.errorReason!.isEmpty)
        #expect(renderedTexts(IslandRecentCard(state: c.model.state, ui: c.ui, act: IslandViewActions(c))).contains("保留的前600字"))

        // 未读与刚忙完同时触发读取，两者任务互不取消（FullMessageReader 排队先后完成）
        let u = unreadBot("未读甲", sid: "chat-unr-1", minutesAgo: 1)
        let rNew = recentBot("新刚忙完", sid: "chat-rec-1", said: "新摘要", minutesAgo: 0.5)
        var rNewWithNewTs = rNew
        rNewWithNewTs.lastActivity = Date().addingTimeInterval(30)
        push(c, bots: [u, rNewWithNewTs])
        // 同一台机器的读取排队：谁先拿到队头不确定，按「谁先挂起就先放谁」依次放行，不赌两个任务的先后
        let payloads = [
            "unread": Data(#"{"ok":true,"result":{"entries":[{"kind":"message","role":"assistant","text":"未读全文"}]}}"#.utf8),
            "recent": Data(#"{"ok":true,"result":{"entries":[{"kind":"message","role":"assistant","text":"刚忙完全文"}]}}"#.utf8),
        ]
        c.loadUnread(c.ui.unreadResolved.page!)
        c.loadRecent(c.model.state.recent[0])
        await acceptWaitFor { parked.names.count == 1 }
        let first = try #require(parked.names.first)
        #expect(c.loadTask != nil && c.recentLoadTask != nil, "未读与刚忙完各自的读取任务必须同时在途、绝不能互相取消")
        #expect(parked.release(first, payloads[first]!))
        let second = first == "unread" ? "recent" : "unread"
        await acceptWaitFor { parked.isParked(second) }
        #expect(c.loadTask != nil || c.recentLoadTask != nil, "排在后面的读取不能被先完成的那个取消")
        #expect(parked.release(second, payloads[second]!), "排在后面的读取必须照样起来，不能被取消")
        await acceptWaitFor { c.loadTask == nil && c.recentLoadTask == nil }
        if case .loaded(let ut)? = c.unreadContent(for: c.ui.unreadResolved.page!) { #expect(ut == "未读全文") } else { Issue.record("未读读取应完成") }
        if case .loaded(let rt)? = c.recentContent(for: c.model.state.recent[0]) { #expect(rt == "刚忙完全文") } else { Issue.record("刚忙完读取应完成") }
    }

    // MARK: 3. 缩略图 1 张 / 2~3 张 / >3 张 (+N) / 缺失占位

    @Test("缩略图排布：1 张宽幅、2~3 张等宽、超 3 张显示 +2 蒙层、缺失图显示静态「图片找不到了」且不可点")
    func thumbnailLayoutsAndMissingPlaceholder() {
        let p1 = makeTempPNG("t1")
        let p2 = makeTempPNG("t2")
        let p3 = makeTempPNG("t3")
        let p4 = makeTempPNG("t4")
        let p5 = makeTempPNG("t5")
        defer { [p1, p2, p3, p4, p5].forEach { try? FileManager.default.removeItem(atPath: $0) } }

        // 1 张图（132×76 宽幅）
        #expect(IslandDeliveryMediaView.slots(for: [p1]) == [.image(path: p1, index: 0, extraCount: 0, single: true)])
        #expect(renderedTexts(IslandDeliveryMediaView(paths: [p1], onOpen: { _, _ in })).isEmpty)

        // 5 张图 → 3 个等宽横排，第 3 张带 +2
        #expect(IslandDeliveryMediaView.slots(for: [p1, p2, p3, p4, p5]) == [
            .image(path: p1, index: 0, extraCount: 0, single: false),
            .image(path: p2, index: 1, extraCount: 0, single: false),
            .image(path: p3, index: 2, extraCount: 2, single: false),
        ])

        // 1 张正常 + 2 张缺失 → 仅第 1 张正常可点，后 2 张缺失占位
        let missingPaths = [p1, "/tmp/not-exists-1.png", "/tmp/not-exists-2.png"]
        #expect(IslandDeliveryMediaView.slots(for: missingPaths) == [
            .image(path: p1, index: 0, extraCount: 0, single: false),
            .missing(extraCount: 0, single: false),
            .missing(extraCount: 0, single: false),
        ])
    }

    // MARK: 4. 快速查看扣住与放开 & 空格键增强

    @Test("翻车点 2：快速查看弹出只收存在图片、期间岛扣住不收、关闭后放开扣住标志，且拿键盘未输入时支持空格键呼出")
    func quickLookHoldsIslandOpenAndReleasesOnClose() async {
        let p1 = makeTempPNG("ql1")
        let p2 = makeTempPNG("ql2")
        let missing = "/tmp/ql-missing-\(UUID().uuidString).png"
        defer { [p1, p2].forEach { try? FileManager.default.removeItem(atPath: $0) } }

        let (c, _, _) = makeController()
        let bot = unreadBot("甲", sid: "chat-ql")
        push(c, bots: [bot])
        c.setExpanded(true)
        let page = c.ui.unreadResolved.page!
        c.loadTask?.cancel(); c.loadTask = nil
        c.ui.unreadContent[IslandUIState.unreadKey(page)] = .loaded("图：![1](\(missing)) ![2](\(p1)) ![3](\(p2))")

        // 点第 3 张（index 2）：过滤掉不存在的 missing，只留 [p1, p2]，起始下标对齐到 1（即 p2）
        #expect(c.openQuickLook(paths: [missing, p1, p2], startAt: 2))
        #expect(c.quickLook.isOpen && c.isHeldOpen)
        #expect(c.quickLook.urls.map(\.path) == [p1, p2])
        #expect(c.quickLook.startIndex == 1)

        // 模拟弹出期间鼠标移出 + 远超收起延时 → 岛必须保持展开
        c.pointerExited()
        await settle()
        clock.advance(by: 1)
        await settle()
        #expect(c.ui.expanded, "快速查看开着期间，移开鼠标绝不能收起岛")

        // 关闭预览后（含切到别的应用结束预览控制）：鼠标停在岛上则继续展开可点三按钮；移走则正常收起
        c.pointerEntered()
        c.closeQuickLook()
        await settle()
        clock.advance(by: 1)
        await settle()
        #expect(!c.quickLook.isOpen && !c.isHeldOpen)
        #expect(c.ui.expanded, "关掉预览且鼠标在岛上时保持展开，方便直接点三按钮")

        // 验证扣住标志确实已放掉：鼠标移开 → 超过 hoverOutDelay 后收起
        c.pointerExited()
        await acceptWaitFor { clock.sleepers >= 1 }
        clock.advance(by: 0.1)
        await acceptWaitFor { !c.ui.expanded }
        #expect(!c.ui.expanded, "预览关闭后扣住标志必须放掉，不能让岛永远不收")

        // 模拟外部切换应用 / 预览窗通过响应链 endControl 关闭：放掉扣住并触发收起
        c.setExpanded(true)
        c.pointerEntered()
        #expect(c.openQuickLook(paths: [p1, p2], startAt: 0))
        #expect(c.quickLook.isOpen && c.isHeldOpen)
        if let panel = QLPreviewPanel.shared() {
            c.quickLook.endControl(panel)
        } else {
            c.closeQuickLook()
        }
        #expect(!c.quickLook.isOpen && !c.isHeldOpen)
        c.pointerExited()
        await acceptWaitFor { clock.sleepers >= 1 }
        clock.advance(by: 0.1)
        await acceptWaitFor { !c.ui.expanded }
        #expect(!c.ui.expanded, "endControl 关闭后必须放掉扣住并触发收起")

        // 空格键增强：仅当岛拿着键盘且未聚焦输入框时响应空格打开快速查看；输入中空格放行
        c.setExpanded(true)
        c.acquireKeyboard()
        c.ui.focusedDraftKey = nil
        #expect(c.handleSpaceKey())
        #expect(c.quickLook.isOpen)
        c.closeQuickLook()

        let target = IslandReplyTarget.forUnread(page)
        c.setAcceptMode(.rework, for: target)
        #expect(!c.handleSpaceKey(), "输入框聚焦时空格不能拦截，要让主人正常打空格")
    }

    @Test("刚忙完列表点开一行：长回复卡片随内容变高（超过原来的 340pt），且不超出阅读预算")
    func recentRowGrowsWithLongText() async {
        let (c, _, _) = makeController()
        let r1 = recentBot("笔记整理", sid: "chat-g1", said: "摘要", minutesAgo: 2)
        let r2 = recentBot("文档助手", sid: "chat-g2", said: "摘要", minutesAgo: 4)
        push(c, bots: [unreadBot("代码助手", sid: "chat-g0"), r1, r2])
        c.setExpanded(true)
        c.selectTab(.recent)
        _ = c.snapshot()
        guard let row = c.model.state.recent.first else { Issue.record("没有刚忙完"); return }
        c.toggleRecentRow(row.id)
        c.recentLoadTask?.cancel(); c.recentLoadTask = nil
        let longText = (1...14).map { "第 \($0) 段交付说明：已完成刘海动态岛的视觉精修与深浅色对比测试。" }.joined(separator: "\n\n")
        c.ui.recentContent[IslandUIState.recentKey(row)] = .loaded(longText)
        var h: CGFloat = 0
        for _ in 0..<6 {
            _ = c.snapshot()
            await acceptPause(0.05)
            h = c.frame.height
            if h > 340 { break }
        }
        #expect(h > 340 && h <= c.ui.readingBudget + 100, "展开行高度 \(h)")
    }

    // MARK: 5. 展开卡总高不超出阅读预算（所有叠加态；长回复随屏幕变高，2026-12-09 主人拍板）

    @Test("翻车点 3：默认态、展开「要返工」多行输入框、倒数条、失败横幅、3 张图 + 长正文叠加全部不超出阅读预算")
    func expandedHeightStaysWithin340ptAcrossAllCombinations() async {
        let p1 = makeTempPNG("h1")
        let p2 = makeTempPNG("h2")
        let p3 = makeTempPNG("h3")
        defer { [p1, p2, p3].forEach { try? FileManager.default.removeItem(atPath: $0) } }

        let (c, _, _) = makeController(undo: 5)
        let u = unreadBot("代码助手", sid: "chat-h")
        let r1 = recentBot("笔记整理", sid: "chat-r1", said: "第一条摘要", minutesAgo: 2)
        let r2 = recentBot("文档助手", sid: "chat-r2", said: "第二条摘要", minutesAgo: 4)
        let r3 = recentBot("媒体助手", sid: "chat-r3", said: "第三条摘要", minutesAgo: 6)
        push(c, bots: [u, r1, r2, r3])
        c.setExpanded(true)

        let page = c.ui.unreadResolved.page!
        c.loadTask?.cancel(); c.loadTask = nil
        let longText = (1...12).map { "第 \($0) 段交付说明：已完成刘海动态岛的视觉精修与深浅色对比测试。" }.joined(separator: "\n\n")
        c.ui.unreadContent[IslandUIState.unreadKey(page)] = .loaded(longText + "\n\n![1](\(p1)) ![2](\(p2)) ![3](\(p3))")

        let cap = c.ui.readingBudget + 100
        @MainActor func measureWindowHeight() async -> CGFloat {
            _ = c.snapshot()
            await acceptPause(0.05)
            return c.frame.height
        }

        // 1. 默认态（3 张图 + 长正文）
        let hDefault = await measureWindowHeight()
        #expect(hDefault > 120 && hDefault <= cap, "默认态高度 \(hDefault) 须 ≤ 阅读预算 \(cap)")

        // 2. 展开「要返工」1 行与 4 行多行输入框（+ 3 张图 + 长正文）
        let target = IslandReplyTarget.forUnread(page)
        c.setAcceptMode(.rework, for: target)
        c.updateReplyDraft("第一行修改意见", for: target.draftKey)
        let hRework1 = await measureWindowHeight()
        #expect(hRework1 <= cap, "要返工 1 行高度 \(hRework1) 须 ≤ 阅读预算 \(cap)")

        c.updateReplyDraft("第 1 行问题\n第 2 行问题\n第 3 行问题\n第 4 行问题", for: target.draftKey)
        let hRework4 = await measureWindowHeight()
        #expect(hRework4 <= cap, "要返工 4 行多行高度 \(hRework4) 须 ≤ 阅读预算 \(cap)")

        // 3. 失败横幅 + 多行输入框 + 3 张图 + 长正文
        c.ui.replySends[target.draftKey] = IslandSendEntry(
            target: target, text: "要返工：第 1 行",
            phase: .failed(why: "没发：Orca 没有回应（Orca 开着吗？）", canRetry: true, uncertain: false),
            isAcceptance: true
        )
        let hFailed = await measureWindowHeight()
        #expect(hFailed <= cap, "失败横幅 + 多行 + 3 图高度 \(hFailed) 须 ≤ 阅读预算 \(cap)")

        // 4. 倒数条 + 3 张图 + 长正文
        c.ui.replySends[target.draftKey] = nil
        #expect(c.submitAcceptQuick(target, text: "通过"))
        let hCounting = await measureWindowHeight()
        #expect(hCounting <= cap, "倒数条高度 \(hCounting) 须 ≤ 阅读预算 \(cap)")
        c.undoReply(target.draftKey)

        // 5. 刚忙完列表展开其中一行（含 3 条列表）
        c.selectTab(.recent)
        c.toggleRecentRow(c.model.state.recent[0].id)
        #expect(c.ui.expandedRecentId == c.model.state.recent[0].id)
        c.recentLoadTask?.cancel(); c.recentLoadTask = nil
        c.ui.recentContent[IslandUIState.recentKey(c.model.state.recent[0])] = .loaded(longText + "\n\n![1](\(p1)) ![2](\(p2))")
        let hRecentList = await measureWindowHeight()
        #expect(hRecentList <= cap, "刚忙完列表展开态高度 \(hRecentList) 须 ≤ 阅读预算 \(cap)")
    }

    // MARK: - 6. 审查回归 3 条（未读返工不串在忙、切换不卡读取中、失败刷新不重读）

    @Test("审查回归 1：未读卡点「要返工」未发后切走，同对话变成在忙追加「继续」回车只发原话，派活卡不受影响")
    func reworkModeDoesNotLeakToBusyOrDispatchOnEnter() async {
        let (c, spy, _) = makeController(undo: 0.05)
        let sameSid = "chat-shared-1"
        let u = unreadBot("甲", sid: sameSid)
        let keeper = recentBot("乙", sid: "chat-other", minutesAgo: 3)
        push(c, bots: [u, keeper])

        // 1. 未读卡点「要返工」（留着模式、不发送）→ 切走
        c.setExpanded(true)
        let unreadTarget = IslandReplyTarget.forUnread(c.ui.unreadResolved.page!)
        c.setAcceptMode(.rework, for: unreadTarget)
        #expect(c.ui.acceptComposerMode[unreadTarget.draftKey] == .rework)
        c.selectTab(.recent)

        // 2. 同一段对话变成在忙 → 展开在忙行输入「继续」→ 回车
        let busy = BotStatus(
            name: "甲", host: .local, isWorking: true,
            workingTitles: ["处理任务"], workingSince: Date(),
            workingJump: .botChat(bot: "甲", chatId: sameSid, host: .local)
        )
        push(c, bots: [busy, keeper])
        c.actions.bots = { [busy, keeper] }
        c.selectTab(.busy)
        c.toggleBusyRow(c.model.state.busy[0].id)
        let busyTarget = IslandReplyTarget.forBusy(c.model.state.busy[0])
        c.updateReplyDraft("继续", for: busyTarget.draftKey)
        #expect(c.handleKey(.enter) == .submitted)

        await acceptWaitFor { !spy.calls.isEmpty }
        #expect(spy.calls.count == 1)
        #expect(spy.calls.first?.message == "继续", "在忙追加回车绝不能带上「要返工：」前缀")

        // 3. 派活卡同样不受 acceptComposerMode 影响
        c.selectTab(.dispatch)
        c.focusDispatchInput()
        c.quickModel.setDestination(0)
        c.quickModel.text = "正常派活"
        #expect(c.handleKey(.enter) == .passThrough)
        #expect(c.handleDispatchKey(.enter))
        #expect(c.dispatchState.send?.request?.text == "正常派活")
    }

    @Test("审查回归 2：刚忙完列表行展开甲未返回就点乙再点回甲，乙甲先后返回后甲正常显示全文")
    func recentRowSwitchBackReloadsInsteadOfStuckLoading() async {
        let parked = Parked()
        let reader = MockReader()
        reader.handler = { args in
            let sid = args.first(where: { $0.hasPrefix("--id=") }) ?? ""
            if sid.contains("chat-ra") { return await parked.park("A") }
            if sid.contains("chat-rb") { return await parked.park("B") }
            return Data(#"{"ok":true,"result":{"entries":[{"kind":"message","role":"assistant","text":"默认"}]}}"#.utf8)
        }

        let (c, _, _) = makeController(reader: reader)
        let keeperBusy = BotStatus(name: "守门", host: .local, isWorking: true, workingTitles: ["干活"], workingSince: Date())
        let a = recentBot("刚忙完甲", sid: "chat-ra", said: "甲摘要", minutesAgo: 1)
        var b = recentBot("刚忙完乙", sid: "chat-rb", said: "乙摘要", minutesAgo: 2)
        b = BotStatus(
            name: b.name, host: .remote("vps1"), isWorking: false,
            lastActivity: b.lastActivity, lastSaid: "乙摘要", lastTopic: "远程"
        )
        b.lastSaidChatId = "chat-rb"
        push(c, bots: [keeperBusy, a, b])

        c.setExpanded(true)
        c.selectTab(.recent)
        let rA = c.model.state.recent[0]
        let rB = c.model.state.recent[1]

        // 展开甲（未返回）→ 点乙（未返回）→ 再点回甲
        c.toggleRecentRow(rA.id)
        await acceptWaitFor { parked.isParked("A") }
        c.toggleRecentRow(rB.id)
        await acceptWaitFor { parked.isParked("B") }
        c.toggleRecentRow(rA.id)

        // 乙先返回、甲后返回
        #expect(parked.release("B", Data(#"{"ok":true,"result":{"entries":[{"kind":"message","role":"assistant","text":"乙完整"}]}}"#.utf8)))
        #expect(parked.release("A", Data(#"{"ok":true,"result":{"entries":[{"kind":"message","role":"assistant","text":"甲完整正文"}]}}"#.utf8)))

        await acceptWaitFor {
            if case .loaded(let t)? = c.recentContent(for: rA) { return t == "甲完整正文" }
            return false
        }
        if case .loaded(let t)? = c.recentContent(for: rA) {
            #expect(t == "甲完整正文")
        } else {
            Issue.record("甲切回后必须重新读出完整内容，不能一直卡在 loading（当前：\(String(describing: c.recentContent(for: rA)))）")
        }
    }

    @Test("审查回归 3：刚忙完读全文失败后保持展开触发多次刷新不再重读，主人收起再展开可重试")
    func recentReadFailureNotRetriedOnBackgroundRefresh() async {
        var shouldFail = true
        let reader = MockReader()
        reader.handler = { args in
            let sid = args.first(where: { $0.hasPrefix("--id=") }) ?? ""
            if sid.contains("chat-jd") && shouldFail {
                throw CLIError.timedOut(5)
            }
            return Data(#"{"ok":true,"result":{"entries":[{"kind":"message","role":"assistant","text":"重读成功全文"}]}}"#.utf8)
        }

        let (c, _, _) = makeController(reader: reader)
        let keeperBusy = BotStatus(name: "守门", host: .local, isWorking: true, workingTitles: ["干活"], workingSince: Date())
        let busyA = BotStatus(name: "甲", host: .local, isWorking: true, workingTitles: ["打包"], workingSince: Date())
        push(c, bots: [keeperBusy, busyA])
        // 从干活变刚忙完 → 进入 justDone 单卡
        let doneA = recentBot("甲", sid: "chat-jd", said: "前600字保留", minutesAgo: 0.2)
        push(c, bots: [keeperBusy, doneA], justDone: "甲")
        #expect(c.ui.mode == .justDone)

        c.pointerEntered()
        c.setExpanded(true)
        let jd = c.model.state.justDoneDetail!
        await acceptWaitFor {
            if case .failed? = c.recentContent(for: jd) { return true }
            return false
        }
        let callsAfterFail = reader.calls.count
        #expect(callsAfterFail == 1)

        // 保持展开触发多次 stateChanged / render → 读取次数不能增加
        for i in 1...3 {
            var updatedBusy = keeperBusy
            updatedBusy.workingSince = Date().addingTimeInterval(Double(-60 * i))
            push(c, bots: [updatedBusy, doneA], justDone: "甲")
        }
        await acceptPause(0.1)
        #expect(reader.calls.count == callsAfterFail, "读失败后保持展开，刷新/render 不得自动重读")

        // 主人收起再展开可以重试并成功
        shouldFail = false
        c.setExpanded(false)
        c.setExpanded(true)
        await acceptWaitFor {
            if case .loaded(let t)? = c.recentContent(for: jd) { return t == "重读成功全文" }
            return false
        }
        #expect(reader.calls.count == 2)
        if case .loaded(let t)? = c.recentContent(for: jd) {
            #expect(t == "重读成功全文")
        } else {
            Issue.record("主人重新展开时应可重试读取并成功")
        }
    }
}
