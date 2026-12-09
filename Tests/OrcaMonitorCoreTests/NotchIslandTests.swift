import Foundation
import CoreGraphics
import Testing
@testable import OrcaMonitorCore

/// 刘海动态岛的状态归并、排队、翻页认人与尺寸（纯函数）。
@Suite("刘海动态岛：状态与排队")
struct NotchIslandTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func item(_ uid: String, bot: String = "甲", minutesAgo: Double, questions: Int = 1) -> NeedsYouItem {
        NeedsYouItem(uid: uid, questionKey: "q-\(uid)", botName: bot, host: .local, title: "事 \(uid)", summary: "请拍板",
                     updatedAt: now.addingTimeInterval(-minutesAgo * 60), jump: .appOnly, chatId: "chat-\(uid)",
                     decisions: (0..<questions).map { Decision(prompt: "问题 \(uid)-\($0)", options: [.init(label: "好", recommended: true)]) })
    }

    func unreadBot(_ name: String, minutesAgo: Double, markers: [String]) -> BotStatus {
        BotStatus(name: name, host: .local, lastActivity: now.addingTimeInterval(-minutesAgo * 60), hasUnread: true,
                  unreadChats: markers.map { UnreadChat(sessionId: $0, marker: "\($0)@1", summary: "回复 \($0)",
                                                         updatedAt: now.addingTimeInterval(-minutesAgo * 60), jump: .appOnly) })
    }

    func busyBot(_ name: String, minutesAgo: Double) -> BotStatus {
        BotStatus(name: name, host: .local, isWorking: true, workingTitles: ["在做 \(name)"],
                  workingSince: now.addingTimeInterval(-minutesAgo * 60))
    }

    func snap(bots: [BotStatus] = [], items: [NeedsYouItem] = [], loose: [WorkerStatus] = []) -> MonitorSnapshot {
        MonitorSnapshot(hosts: [HostSnapshot(host: .local, reachable: true, bots: bots, looseWorkers: loose, needsYou: items)], takenAt: now)
    }

    @Test("排队：等你拍板 > 有未读 > 刚忙完 > 正在干活 > 空闲")
    func priority() {
        #expect(NotchIsland.build(snap(), now: now).mode == .hidden)
        #expect(NotchIsland.build(snap(bots: [busyBot("乙", minutesAgo: 8)]), now: now).mode == .busy)
        #expect(NotchIsland.build(snap(bots: [busyBot("乙", minutesAgo: 8)]), now: now, justDone: "丙").mode == .justDone)
        let u = snap(bots: [busyBot("乙", minutesAgo: 8), unreadBot("丁", minutesAgo: 1, markers: ["s1"])])
        #expect(NotchIsland.build(u, now: now, justDone: "丙").mode == .unread)
        #expect(NotchIsland.build(u, now: now, justDone: "丙").justDone == nil, "有拍板 / 未读要显示时，刚忙完不露面")
        let d = snap(bots: [unreadBot("丁", minutesAgo: 1, markers: ["s1"])], items: [item("a", minutesAgo: 2)])
        #expect(NotchIsland.build(d, now: now).mode == .decision)
    }

    @Test("同类按最早提出先排；一个事项多个问题逐个成页；已答的问题不再出现")
    func orderingAndPages() {
        let s = snap(items: [item("new", minutesAgo: 1), item("old", minutesAgo: 9, questions: 2)])
        let isl = NotchIsland.build(s, now: now)
        #expect(isl.pages.map(\.id) == [item("old", minutesAgo: 9).answerKey(0), item("old", minutesAgo: 9).answerKey(1),
                                        item("new", minutesAgo: 1).answerKey(0)])
        let answered = NotchIsland.build(s, now: now, answered: [item("old", minutesAgo: 9).answerKey(0)])
        #expect(answered.pages.map(\.question) == [1, 0])
        #expect(answered.pages.first?.questionText == "问题 old-1")
    }

    @Test("未读口径和面板一致：本机标已读 / 智能过滤压掉的不上岛；条数按对话数")
    func unreadSameAsPanel() {
        let s = snap(bots: [unreadBot("丁", minutesAgo: 1, markers: ["s1", "s2"]), unreadBot("戊", minutesAgo: 3, markers: ["s3"])])
        let all = NotchIsland.build(s, now: now)
        #expect(all.pages.map(\.attention.botName) == ["戊", "丁"])
        #expect(all.unreadChatCount == 3)
        let hidden = NotchIsland.build(s, now: now, hiddenUnread: ["s3@1", "s1@1"])
        #expect(hidden.pages.map(\.attention.botName) == ["丁"])
        #expect(hidden.unreadChatCount == 1)
        let panel = PanelModel.build(s, now: now, readUnread: ["s3@1"], suppressedUnread: ["s1@1"])
        #expect(panel.attention.map(\.botName) == hidden.pages.map(\.attention.botName))
    }

    @Test("时长按分钟取整：同一分钟里重算结果相等（相等不发布不重画）")
    func minutesStable() {
        let s = snap(bots: [busyBot("乙", minutesAgo: 8.1)])
        let a = NotchIsland.build(s, now: now)
        let b = NotchIsland.build(s, now: now.addingTimeInterval(40))
        #expect(a == b)
        #expect(a.busy.first?.minutes == 8)
        #expect(NotchIsland.build(s, now: now.addingTimeInterval(60)) != a)
    }

    @Test("两翼文字：单个忙「8 分」，多个忙「2 忙」，展开「忙了 8 分钟」")
    func wingText() {
        let one = NotchIsland.build(snap(bots: [busyBot("乙", minutesAgo: 8)]), now: now)
        #expect(IslandText.busyWing(one.busy) == "8 分")
        let two = NotchIsland.build(snap(bots: [busyBot("乙", minutesAgo: 8), busyBot("丙", minutesAgo: 2)]), now: now)
        #expect(IslandText.busyWing(two.busy) == "2 忙")
        #expect(two.busy.map(\.name) == ["乙", "丙"])
        #expect(IslandText.busyLong(8) == "忙了 8 分钟")
        #expect(IslandText.busyWing([NotchIsland.Busy(id: "x", name: "x", isRemote: false, title: "", workers: [], minutes: 130, jump: .appOnly)]) == "2 时")
    }

    @Test("翻页认人不认位置：刷新重排后眼前这一件不变；它没了且不用扣住就顺位到原位置上的下一件")
    func pagerKeepsIdentity() {
        let a = item("a", minutesAgo: 5), b = item("b", minutesAgo: 4), c = item("c", minutesAgo: 3)
        let first = NotchIsland.build(snap(items: [a, b, c]), now: now).pages
        let onB = IslandPager.resolve(pages: first, selected: b.answerKey(0), held: first[1], holding: false, lastIndex: 1)
        #expect(onB.page?.id == b.answerKey(0) && onB.index == 1)

        // 后台刷新来了一件更早的：b 往后挪了，但眼前仍是 b。
        let early = item("z", minutesAgo: 30)
        let reordered = NotchIsland.build(snap(items: [a, b, c, early]), now: now).pages
        let still = IslandPager.resolve(pages: reordered, selected: b.answerKey(0), held: onB.page, holding: false, lastIndex: 1)
        #expect(still.page?.id == b.answerKey(0) && still.index == 2)

        // b 消失：正在倒数 / 有草稿 → 扣住原来那一件（不换人）。
        let gone = NotchIsland.build(snap(items: [a, c]), now: now).pages
        let held = IslandPager.resolve(pages: gone, selected: b.answerKey(0), held: onB.page, holding: true, lastIndex: 1)
        #expect(held.page?.id == b.answerKey(0) && held.orphaned)
        // 不用扣住（比如已经发完）→ 顺位到原位置上的下一件 c。
        let moved = IslandPager.resolve(pages: gone, selected: b.answerKey(0), held: onB.page, holding: false, lastIndex: 1)
        #expect(moved.page?.id == c.answerKey(0) && !moved.orphaned)
        // 全没了。
        #expect(IslandPager.resolve(pages: [], selected: nil, held: nil, holding: false, lastIndex: 3).page == nil)
    }

    @Test("尺寸：单个忙宽度不变；多忙左翼随虎鲸群紧凑增长且不超刘海左侧可用宽度；其余状态与展开 420 不变")
    func geometry() {
        let notch = IslandGeometry.screen(frame: CGRect(x: 0, y: 0, width: 1728, height: 1117), safeTop: 32,
                                          leftAreaWidth: 771.5, rightAreaWidth: 771.5)
        #expect(notch == .notch(CGRect(x: 771.5, y: 1085, width: 185, height: 32), leftSpace: 771.5))
        let proto = IslandGeometry.screen(frame: CGRect(x: 0, y: 0, width: 1512, height: 982), safeTop: 32,
                                          leftAreaWidth: 680, rightAreaWidth: 680)
        let oneBusy = NotchIsland.build(snap(bots: [busyBot("乙", minutesAgo: 8)]), now: now).busy
        #expect(IslandGeometry.collapsedSize(.busy, busy: oneBusy, screen: proto) == CGSize(width: 254, height: 32),
                "单个忙宽度与原来一致不变")
        #expect(IslandGeometry.collapsedSize(.decision, busy: oneBusy, screen: proto) == CGSize(width: 408, height: 60))
        #expect(IslandGeometry.expandedWidth(.busy, busy: oneBusy, screen: proto) == 420)

        let twoWithWorker = NotchIsland.build(snap(bots: [
            busyBot("甲", minutesAgo: 8),
            BotStatus(name: "乙", host: .local, workers: [
                WorkerStatus(sessionId: "w1", botName: "乙", host: .local, role: "施工工人", title: "干活",
                             isWorking: true, stateSince: now.addingTimeInterval(-120), lastSaid: nil, jump: .appOnly)
            ])
        ]), now: now).busy
        let twoLayout = IslandGeometry.collapsedLayout(.busy, busy: twoWithWorker, screen: proto)
        #expect(twoLayout.flock.items == [.init(kind: .bot), .init(kind: .bot), .init(kind: .worker, attached: true)])
        #expect(twoLayout.flock.overflow == 0)
        #expect(twoLayout.leftWing > 51 && twoLayout.rightWing == 55)
        let twoFrame = IslandGeometry.frame(size: twoLayout.size, leftWing: twoLayout.leftWing, screen: proto)
        #expect(abs((twoFrame.minX + twoLayout.leftWing) - 680) <= 0.5, "左翼增长时窗口仍严格对齐硬件刘海左缘")

        // 可用宽度不够：自动少画并进 +N，左翼不超出刘海左侧可用宽度。
        let narrow = IslandGeometry.screen(frame: CGRect(x: 0, y: 0, width: 322, height: 982), safeTop: 32,
                                           leftAreaWidth: 85, rightAreaWidth: 85)
        let sixBusy = NotchIsland.build(snap(bots: (1...6).map { busyBot("b\($0)", minutesAgo: Double($0)) }), now: now).busy
        let narrowLayout = IslandGeometry.collapsedLayout(.busy, busy: sixBusy, screen: narrow)
        #expect(narrowLayout.leftWing <= 85, "左翼不得超出刘海左侧可用宽度")
        #expect(narrowLayout.flock.items.count < 4 && narrowLayout.flock.items.count + narrowLayout.flock.overflow == 6)

        let ext = IslandGeometry.screen(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), safeTop: 0,
                                        leftAreaWidth: nil, rightAreaWidth: nil)
        #expect(IslandGeometry.collapsedSize(.busy, busy: oneBusy, screen: ext) == CGSize(width: 128, height: 26))
        let twoPlain = NotchIsland.build(snap(bots: [busyBot("甲", minutesAgo: 8), busyBot("乙", minutesAgo: 2)]), now: now).busy
        #expect(IslandGeometry.collapsedSize(.busy, busy: twoPlain, screen: ext).width == 136)
        #expect(IslandGeometry.collapsedSize(.busy, busy: sixBusy, screen: ext).width > 136)
        // 刘海屏顶边齐平、以刘海为中心；外接屏顶部正中、离顶边 3pt。
        let f = IslandGeometry.frame(size: CGSize(width: 287, height: 32), screen: notch)
        #expect(f.maxY == 1117 && abs(f.midX - 864) <= 0.5)
        let e = IslandGeometry.frame(size: CGSize(width: 128, height: 26), screen: ext)
        #expect(e.maxY == 1077 && e.midX == 960)
        #expect(IslandGeometry.collapsedSize(.hidden, busy: oneBusy, screen: notch) == .zero)
    }

    @Test("收起态左翼虎鲸群：2 忙带 1 工人、6 忙出 +2、单机器人超 2 工人、无主工人与宽度自动收拢")
    func busyFlock() {
        let w: (String, String?) -> WorkerStatus = { sid, bot in
            WorkerStatus(sessionId: sid, botName: bot, host: .local, role: "施工工人", title: "施工",
                         isWorking: true, stateSince: now.addingTimeInterval(-120), lastSaid: nil, jump: .appOnly)
        }
        // 两个机器人在忙、其中一个带一个工人 → 大、大、小，无 +N。
        let twoWithOne = NotchIsland.build(snap(bots: [
            busyBot("甲", minutesAgo: 8),
            BotStatus(name: "乙", host: .local, isWorking: true, workingTitles: ["协调"],
                      workingSince: now.addingTimeInterval(-180), workers: [w("w1", "乙")])
        ]), now: now)
        let f2 = IslandBusyFlock.build(twoWithOne.busy)
        #expect(f2.items == [.init(kind: .bot), .init(kind: .bot), .init(kind: .worker, attached: true)])
        #expect(f2.overflow == 0)

        // 六个在忙 → 四只大虎鲸 + 「+2」。
        let six = NotchIsland.build(snap(bots: (1...6).map { busyBot("机\($0)", minutesAgo: Double(10 - $0)) }), now: now)
        let f6 = IslandBusyFlock.build(six.busy)
        #expect(f6.items == Array(repeating: .init(kind: .bot), count: 4))
        #expect(f6.overflow == 2)

        // 单个机器人带 4 个工人 → 1 大 2 小 + 「+2」。
        let manyWorkers = NotchIsland.build(snap(bots: [
            BotStatus(name: "甲", host: .local, isWorking: true, workingTitles: ["协调"],
                      workingSince: now.addingTimeInterval(-300),
                      workers: (1...4).map { w("mw\($0)", "甲") })
        ]), now: now)
        let fmw = IslandBusyFlock.build(manyWorkers.busy)
        #expect(fmw.items == [.init(kind: .bot), .init(kind: .worker, attached: true), .init(kind: .worker, attached: true)])
        #expect(fmw.overflow == 2)

        // 无主工人各算一只小虎鲸（不紧贴前一个机器人）。
        let withLoose = NotchIsland.build(snap(bots: [busyBot("甲", minutesAgo: 5)], loose: [w("l1", nil), w("l2", nil)]), now: now)
        #expect(withLoose.busy.map(\.isLooseWorker) == [false, true, true])
        let fl = IslandBusyFlock.build(withLoose.busy)
        #expect(fl.items == [.init(kind: .bot), .init(kind: .worker, attached: false), .init(kind: .worker, attached: false)])
        #expect(fl.overflow == 0)

        // 可用宽度不够：自动少画并把余数并进 +N，保证最终内容宽度不超限。
        let tight = IslandBusyFlock.build(six.busy, maxContentWidth: 70)
        #expect(tight.items.count == 2 && tight.overflow == 4)
        #expect(tight.contentWidth <= 70)

        // 组成变化：多了一个工人会让状态不等（驱动重画），组成没变则相等。
        let noWorker = NotchIsland.build(snap(bots: [busyBot("甲", minutesAgo: 5)]), now: now)
        let oneWorker = NotchIsland.build(snap(bots: [
            BotStatus(name: "甲", host: .local, isWorking: true, workingTitles: ["在做 甲"],
                      workingSince: now.addingTimeInterval(-300), workers: [w("w1", "甲")])
        ]), now: now)
        #expect(noWorker != oneWorker)
    }

    @Test("展开窗口必须完整覆盖收起窗口范围（185pt 刘海 4 机器人各带工人 + 外接屏）")
    func expandedCoversCollapsedFrame() {
        let notch185 = IslandGeometry.screen(frame: CGRect(x: 0, y: 0, width: 1728, height: 1117), safeTop: 32,
                                             leftAreaWidth: 771.5, rightAreaWidth: 771.5)
        let notch152 = IslandGeometry.screen(frame: CGRect(x: 0, y: 0, width: 1512, height: 982), safeTop: 32,
                                             leftAreaWidth: 680, rightAreaWidth: 680)
        let ext = IslandGeometry.screen(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), safeTop: 0,
                                        leftAreaWidth: nil, rightAreaWidth: nil)
        func botsWithWorkers(_ workersPerBot: Int) -> [NotchIsland.Busy] {
            let bots = (1...4).map { i in
                BotStatus(name: "机\(i)", host: .local, isWorking: true, workingTitles: ["干活"],
                          workingSince: now.addingTimeInterval(Double(-60 * (5 - i))),
                          workers: (1...workersPerBot).map { j in
                              WorkerStatus(sessionId: "w-\(i)-\(j)", botName: "机\(i)", host: .local, role: "施工工人",
                                           title: "施工", isWorking: true, stateSince: now.addingTimeInterval(-60),
                                           lastSaid: nil, jump: .appOnly)
                          })
            }
            return NotchIsland.build(snap(bots: bots), now: now).busy
        }

        for screen in [notch185, notch152, ext] {
            for busy in [botsWithWorkers(1), botsWithWorkers(2)] {
                let collapsed = IslandGeometry.collapsedLayout(.busy, busy: busy, screen: screen)
                let collapsedFrame = IslandGeometry.frame(size: collapsed.size, leftWing: collapsed.leftWing, screen: screen)
                let expW = IslandGeometry.expandedWidth(.busy, busy: busy, screen: screen)
                let expFrame = IslandGeometry.frame(size: CGSize(width: expW, height: collapsed.size.height + 100),
                                                    screen: screen)
                #expect(expFrame.minX <= collapsedFrame.minX, "展开左边界须覆盖收起左边界（鼠标停最左虎鲸上不触发收起）")
                #expect(expFrame.maxX >= collapsedFrame.maxX, "展开右边界须覆盖收起右边界")
                #expect(expFrame.contains(collapsedFrame), "展开窗口范围必须完整包含收起窗口")
            }
        }
    }
}
