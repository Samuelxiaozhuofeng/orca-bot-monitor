import Foundation
import os
import Testing
@testable import OrcaMonitorCore

/// 省电调度（主人 2026-12-07 拍板）：节奏、空闲放慢、去抖、5 分钟保底、扫描 VPS 开关、暂停补查。全部用假时钟。
struct RefreshPlannerTests {
    static let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    static func at(_ s: TimeInterval) -> Date { t0.addingTimeInterval(s) }

    /// 刚启动：第一轮全读完，之后从 t0 开始算。
    /// signalOnly：只靠文件信号读事项（定时轮只看忙闲）的模式。
    static func started(interval: TimeInterval = 15, _ c: RefreshPlanner.Conditions = .init(),
                        signalOnly: Bool = true) -> RefreshPlanner {
        var t = RefreshPlanner.Timing()
        t.itemsOnTimer = !signalOnly
        var p = RefreshPlanner(interval: interval, timing: t)
        p.conditions = c
        _ = p.take(now: t0)
        return p
    }

    @Test("可选「定时也读事项」模式：有人干活时定时那一轮读等你拍板；对话库信号那轮只看忙闲")
    func itemsOnTimerDefault() {
        var p = Self.started(interval: 30, .init(localActive: true), signalOnly: false)
        #expect(p.take(now: Self.at(30)).local == .init(items: true, full: false, botList: false))
        p.signal(.sessions, at: Self.at(46))
        #expect(p.take(now: Self.at(47.5)).local == .init(items: false, full: false, botList: false))
        #expect(p.take(now: Self.at(77.5)).local?.items == true)
    }

    @Test("启动第一轮：本机（事项 + 保底全量 + bot 列表）、VPS 全读")
    func firstRound() {
        var p = RefreshPlanner(interval: 15)
        let w = p.take(now: Self.t0)
        #expect(w.local == .init(items: true, full: true, botList: true))
        #expect(w.remote == .init(botList: true))
    }

    @Test("有人干活且没有文件动静：本机保持原节奏（15 秒只看忙闲），5 分钟保底全量；bot 列表 5 分钟一次")
    func activeSteadyStateAnd5MinFallback() {
        var p = Self.started(.init(localActive: true, remoteActive: true))
        #expect(p.nextDue() == Self.at(15))
        #expect(p.take(now: Self.at(14.9)).isEmpty)
        let w = p.take(now: Self.at(15))
        #expect(w.local == .init(items: false, full: false, botList: false))
        #expect(w.remote == .init(botList: false))   // 插电且有人干活：VPS 保持刷新间隔
        // 60 秒不再保底全量，一直到 300 秒（5 分钟）才保底全量 + bot 列表
        for s in stride(from: 30.0, through: 285, by: 15) {
            let step = p.take(now: Self.at(s))
            #expect(step.local == .init(items: false, full: false, botList: false))
        }
        let full = p.take(now: Self.at(300))
        #expect(full.local == .init(items: true, full: true, botList: true))
    }

    @Test("找不到事项数据文件时，保底全量退回 60 秒（防 Orca 升级改文件名）")
    func missingItemsFileFallsBackTo60s() {
        var p = Self.started(.init(itemsFilePresent: false, localActive: true))
        #expect(p.fallbackEvery == 60)
        _ = p.take(now: Self.at(15)); _ = p.take(now: Self.at(30)); _ = p.take(now: Self.at(45))
        let full = p.take(now: Self.at(60))
        #expect(full.local == .init(items: true, full: true, botList: false))
        // 文件找回后切回 5 分钟
        p.conditions.itemsFilePresent = true
        #expect(p.fallbackEvery == 300)
        #expect(p.take(now: Self.at(120)).local?.full == false)
    }

    /// 本机通道下一次到点（不看 VPS）。
    static func localNext(_ p: RefreshPlanner) -> Date? { p.nextDue(busy: .init(remote: true)) }

    @Test("翻车点 1：5 分钟保底下，本机冒出新「等你拍板」靠文件信号在同类间隔内读到；后续新写入照样触发")
    func needsYouUnder5MinFallback() {
        var stamps: [String: DataFileSignals.Stamp] = [
            "bot-items.sqlite": .init(modified: Self.t0, size: 100),
            "bot-items.sqlite-wal": .init(modified: Self.t0, size: 10),
            "agent-session-domain.db": .init(modified: Self.t0, size: 100),
            "agent-session-domain.db-wal": .init(modified: Self.t0, size: 10),
        ]
        var files = DataFileSignals()
        #expect(files.check { stamps[$0] }.isEmpty)
        #expect(files.hasItemsFile)

        var p = Self.started(interval: 15, .init(itemsFilePresent: files.hasItemsFile))
        // 空闲 + 5 分钟保底：定时在 60 秒、保底在 300 秒
        #expect(Self.localNext(p) == Self.at(60))

        // 1) 8 秒时冒出新的「等你拍板」，写 bot-items.sqlite-wal：在同类间隔（20 秒）内按时被读到
        stamps["bot-items.sqlite-wal"] = .init(modified: Self.at(8), size: 50)
        for s in files.check({ stamps[$0] }) { p.signal(s, at: Self.at(8)) }
        #expect(Self.localNext(p) == Self.at(20))
        #expect(p.take(now: Self.at(20)).local == .init(items: true, full: false, botList: false))

        // 2) 之后（46s）再次冒出新写入：照样立刻触发并在去抖 1.5s 后读到
        stamps["bot-items.sqlite-wal"] = .init(modified: Self.at(46), size: 64)
        let realChange = files.check { stamps[$0] }
        #expect(realChange == [.items])
        for s in realChange { p.signal(s, at: Self.at(46)) }
        #expect(Self.localNext(p) == Self.at(47.5))
        #expect(p.take(now: Self.at(47.5)).local == .init(items: true, full: false, botList: false))
    }

    @Test("读事项进行中真实写入事项库，20 秒同类间隔内仍会再读一次（绝不吞掉读期间的新「等你拍板」）")
    func writeDuringItemsFetchStillTriggersWithin20s() {
        // 情况 A：读事项进行中，巡检在读完前就看到了真实写入（此时 busy.local = true）
        var stampsA: [String: DataFileSignals.Stamp] = [
            "bot-items.sqlite": .init(modified: Self.t0, size: 100),
            "bot-items.sqlite-wal": .init(modified: Self.t0, size: 10),
        ]
        var filesA = DataFileSignals()
        _ = filesA.check { stampsA[$0] }
        var pA = Self.started(interval: 15, .init(itemsFilePresent: true))
        stampsA["bot-items.sqlite-wal"] = .init(modified: Self.at(10), size: 40)
        for s in filesA.check({ stampsA[$0] }) { pA.signal(s, at: Self.at(10)) }
        #expect(pA.take(now: Self.at(20)).local?.items == true)   // 20s 开始读事项（busy.local = true）
        stampsA["bot-items.sqlite-wal"] = .init(modified: Self.at(20.3), size: 90)
        for s in filesA.check({ stampsA[$0] }) { pA.signal(s, at: Self.at(20.5)) }
        #expect(pA.take(now: Self.at(20.5), busy: .init(local: true)).local == nil)
        // 读事项结束（不再清信号也不强刷基线），20 秒同类间隔内仍会再读一次
        #expect(Self.localNext(pA) == Self.at(40))
        #expect(pA.take(now: Self.at(40)).local == .init(items: true, full: false, botList: false))

        // 情况 B：读事项进行中真实写入，巡检在读完后（22s）才看到
        var stampsB: [String: DataFileSignals.Stamp] = [
            "bot-items.sqlite": .init(modified: Self.t0, size: 100),
            "bot-items.sqlite-wal": .init(modified: Self.t0, size: 10),
        ]
        var filesB = DataFileSignals()
        _ = filesB.check { stampsB[$0] }
        var pB = Self.started(interval: 15, .init(itemsFilePresent: true))
        stampsB["bot-items.sqlite-wal"] = .init(modified: Self.at(10), size: 40)
        for s in filesB.check({ stampsB[$0] }) { pB.signal(s, at: Self.at(10)) }
        #expect(pB.take(now: Self.at(20)).local?.items == true)
        stampsB["bot-items.sqlite-wal"] = .init(modified: Self.at(20.3), size: 90)
        // 读事项在 20.8s 结束，22s 巡检看文件：新写入未被吞进基线，照常报变化并在 40s 再读一次
        let gotB = filesB.check { stampsB[$0] }
        #expect(gotB == [.items])
        for s in gotB { pB.signal(s, at: Self.at(22)) }
        #expect(Self.localNext(pB) == Self.at(40))
        #expect(pB.take(now: Self.at(40)).local == .init(items: true, full: false, botList: false))
    }

    @Test("事项库动了（空闲时）：最后一次动静后静 1.5 秒再查，连事项一起读；本机变化 2～3 秒内出现")
    func debounce() {
        var p = Self.started(.init(localActive: true))
        _ = p.take(now: Self.at(15))
        p.signal(.items, at: Self.at(20))
        p.signal(.items, at: Self.at(20.5))
        #expect(Self.localNext(p) == Self.at(22))
        #expect(p.take(now: Self.at(21.9)).local == nil)
        #expect(p.take(now: Self.at(22)).local == .init(items: true, full: false, botList: false))
        // 本机下一轮回到定时（从刚才那轮算起），只看忙闲
        #expect(Self.localNext(p) == Self.at(37))
        #expect(p.take(now: Self.at(37)).local?.items == false)
    }

    @Test("最小间隔：事项 20 秒内只读一次（一次要读全部机器人）；对话库 15 秒")
    func minGap() {
        var p = Self.started(interval: 30, .init(localActive: true))
        p.signal(.items, at: Self.at(1))
        #expect(Self.localNext(p) == Self.at(20))
        #expect(p.take(now: Self.at(20)).local?.items == true)
        p.signal(.items, at: Self.at(21))
        p.signal(.sessions, at: Self.at(21))
        // 对话库到点（距上一轮 15 秒）先读一轮只看忙闲，事项信号留着，到 20 秒间隔再读
        #expect(Self.localNext(p) == Self.at(35))
        #expect(p.take(now: Self.at(35)).local?.items == false)
        #expect(Self.localNext(p) == Self.at(40))
        #expect(p.take(now: Self.at(40)).local?.items == true)
    }

    @Test("一直在动（对话库忙时每秒都写）：最多拖 5 秒、受 15 秒同类间隔限制，只看忙闲不读事项")
    func noisyCap() {
        var p = Self.started(interval: 30, .init(localActive: true))
        for s in stride(from: 1.0, through: 20, by: 1) { p.signal(.sessions, at: Self.at(s)) }
        #expect(Self.localNext(p) == Self.at(15))
        #expect(p.take(now: Self.at(15)).local == .init(items: false, full: false, botList: false))
        for s in stride(from: 16.0, through: 35, by: 1) { p.signal(.sessions, at: Self.at(s)) }
        #expect(Self.localNext(p) == Self.at(30))
        #expect(p.take(now: Self.at(30)).local == .init(items: false, full: false, botList: false))
    }

    /// 模拟 2 分钟，按每轮命令数折算子进程（9 个本机机器人；不算 VPS，两种模式一样）。
    static func simulate(_ p0: RefreshPlanner, sessionsEvery: TimeInterval?, itemsEvery: TimeInterval?,
                         bots: Int = 9) -> Int {
        var p = p0
        var count = 0
        var t = 0.1
        while t < 120 {
            if let e = sessionsEvery, t.truncatingRemainder(dividingBy: e) < 0.1 { p.signal(.sessions, at: Self.at(t)) }
            if let e = itemsEvery, t.truncatingRemainder(dividingBy: e) < 0.1 { p.signal(.items, at: Self.at(t)) }
            let w = p.take(now: Self.at(t), busy: .init(remote: true))
            if let l = w.local { count += 1 + (l.items ? bots : 0) }
            t += 0.1
        }
        return count
    }

    @Test("忙时上限：对话库每 3 秒、事项库每 3 秒不停在变，信号触发的读取总数不超过以前「定时读事项」的做法；空闲少一半以上")
    func busyCap() {
        var safe = RefreshPlanner.Timing(); safe.itemsOnTimer = true
        var base = RefreshPlanner(interval: 15, timing: safe); base.conditions.localActive = true
        var active = RefreshPlanner(interval: 15); active.conditions.localActive = true
        let baseline = Self.simulate(base, sessionsEvery: nil, itemsEvery: nil)
        let busy = Self.simulate(active, sessionsEvery: 3, itemsEvery: 3)
        let idle = Self.simulate(RefreshPlanner(interval: 15), sessionsEvery: nil, itemsEvery: nil)
        #expect(busy <= baseline)
        #expect(idle < baseline / 2)
    }

    @Test("翻车点 2：全员空闲且窗口全关时放慢；机器人开始干活（文件信号）或打开窗口立刻回快节奏；本机/VPS 各自独立")
    func idleSlowdownAndImmediateWakeup() {
        // 1) 全员空闲 + 窗口全关（刷新间隔 15s）：本机 60s，VPS 插电 30s、电池 60s
        var p = Self.started(interval: 15)
        #expect(p.localEvery == 60)
        #expect(p.remoteEvery == 30)
        #expect(Self.localNext(p) == Self.at(60))
        #expect(p.nextDue(busy: .init(local: true)) == Self.at(30))
        p.conditions.onBattery = true
        #expect(p.remoteEvery == 60)
        #expect(p.nextDue(busy: .init(local: true)) == Self.at(60))

        // 2) 空闲放慢期间，本机机器人开始干活（对话库文件信号在 22s 动了）：1.5s 后立刻读，不卡在 60s
        p.signal(.sessions, at: Self.at(22))
        #expect(Self.localNext(p) == Self.at(23.5))
        #expect(p.take(now: Self.at(23.5)).local == .init(items: false, full: false, botList: false))
        // 收到本机有人在干活的结果：本机立刻回到 15s，VPS 仍全闲保持电池 60s（各自独立）
        p.recordActivity(host: .local, active: true)
        #expect(p.localEvery == 15)
        #expect(p.remoteEvery == 60)
        #expect(Self.localNext(p) == Self.at(38.5))

        // 3) 反过来：本机忙完变空闲、VPS 开始干活：本机回到 60s，VPS 回到有人干活时的原节奏（插电 15s / 电池 30s）
        p.recordActivity(host: .local, active: false)
        p.recordActivity(host: .remote("demo-vps"), active: true)
        #expect(p.localEvery == 60)
        #expect(p.remoteEvery == 30)           // 电池 + 有人干活 = 30s（和改前一样）
        p.conditions.onBattery = false
        #expect(p.remoteEvery == 15)           // 插电 + 有人干活 = 15s（和改前一样）

        // 4) 全闲期间打开窗口：立刻补查一次，并且保持 15s 快节奏，不卡在 60s
        var idle = Self.started(interval: 15, .init(onBattery: true))
        #expect(idle.nextDue() == Self.at(60))
        idle.conditions.windowsOpen = true
        idle.windowOpened()
        #expect(idle.localEvery == 15 && idle.remoteEvery == 15)
        let immediate = idle.take(now: Self.at(5))
        #expect(immediate.local == .init(items: false, full: false, botList: false))
        #expect(immediate.remote == .init(botList: false))
        #expect(idle.nextDue() == Self.at(20))
    }

    @Test("有人干活时的电池节奏和改前一样：用电池且窗口全关 VPS 30 秒；插电或开窗保持刷新间隔")
    func batteryRemoteWhenActive() {
        var p = Self.started(.init(onBattery: true, localActive: true, remoteActive: true))
        #expect(p.remoteEvery == 30)
        let w = p.take(now: Self.at(15))
        #expect(w.local != nil && w.remote == nil)
        let w2 = p.take(now: Self.at(30))
        #expect(w2.remote != nil)
        p.conditions.windowsOpen = true             // 主人打开面板或快速派活：马上按刷新间隔
        #expect(p.remoteEvery == 15)
        #expect(p.take(now: Self.at(45)).remote != nil)
        p.conditions = .init(onBattery: false, localActive: true, remoteActive: true)
        #expect(p.remoteEvery == 15)
        // 刷新间隔 60：电池下也不会比 60 更快
        #expect(Self.started(interval: 60, .init(onBattery: true, remoteActive: true)).remoteEvery == 60)
    }

    @Test("翻车点 3：「扫描 VPS」关掉后任何路径都不排远程；重开后立即读一次")
    func scanRemoteOffBlocksAllPathsAndReenableReadsImmediately() {
        var p = RefreshPlanner(interval: 15)
        p.conditions.scanRemote = false
        // 启动首轮：只读本机，不读 VPS
        let first = p.take(now: Self.t0)
        #expect(first.local != nil && first.remote == nil)
        // 本机发现新 VPS：也不读
        p.remoteDiscovered()
        #expect(p.take(now: Self.at(1)).remote == nil)
        // 打开窗口：也不读 VPS
        p.conditions.windowsOpen = true
        p.windowOpened()
        let onOpen = p.take(now: Self.at(2))
        #expect(onOpen.local != nil && onOpen.remote == nil)
        // 强制刷新（立即刷新 / 解锁唤醒）：也不读 VPS
        p.forceAll()
        let forced = p.take(now: Self.at(3))
        #expect(forced.local != nil && forced.remote == nil)
        // 等很久也不读 VPS
        #expect(p.take(now: Self.at(600)).remote == nil)

        // 重新打开「扫描 VPS」：立刻排一次 VPS 读取
        p.conditions.scanRemote = true
        p.remoteDiscovered()
        let reenabled = p.take(now: Self.at(601))
        #expect(reenabled.remote != nil)
    }

    @Test("调度等待容差：短去抖（<=5 秒）不加容差，15 秒级给 1 秒，30/60 秒级给 2 秒")
    func sleepToleranceValues() {
        #expect(RefreshPlanner.sleepTolerance(for: 1.5) == 0)
        #expect(RefreshPlanner.sleepTolerance(for: 5) == 0)
        #expect(RefreshPlanner.sleepTolerance(for: 15) == 1)
        #expect(RefreshPlanner.sleepTolerance(for: 30) == 2)
        #expect(RefreshPlanner.sleepTolerance(for: 60) == 2)
    }

    @Test("锁屏 / 睡眠：什么都不读、不约下次；解锁 / 唤醒立即全量补查一次")
    func pauseResume() {
        var p = Self.started()
        p.conditions.paused = true
        p.signal(.items, at: Self.at(3))
        #expect(p.nextDue() == nil)
        #expect(p.take(now: Self.at(500)).isEmpty)
        p.conditions.paused = false
        p.forceAll()
        let w = p.take(now: Self.at(501))
        #expect(w.local == .init(items: true, full: true, botList: true))
        #expect(w.remote == .init(botList: true))
    }

    @Test("正在跑的通道不重复发；跑完再排")
    func busy() {
        var p = Self.started()
        p.signal(.items, at: Self.at(25))
        let b = RefreshPlanner.Busy(local: true)
        #expect(p.take(now: Self.at(27), busy: b).local == nil)
        #expect(p.take(now: Self.at(31)).local?.items == true)
    }

    @Test("本机发现新的 VPS：开启扫描 VPS 时马上读，不等下一轮")
    func discovered() {
        var p = Self.started()                       // 启动那一轮还没有 VPS
        #expect(p.take(now: Self.at(1)).remote == nil)
        p.remoteDiscovered()
        let w = p.take(now: Self.at(1))
        #expect(w.remote != nil)
    }
}

/// 每轮发哪些命令、多少条（假命令执行器，不碰真实 Orca）。
struct PowerSavingFetchTests {
    static func kinds(_ calls: [[String]]) -> [String: Int] {
        var out: [String: Int] = [:]
        for c in calls {
            let j = c.joined(separator: " ")
            let k = j.contains("worktree ps") ? "ps" : j.contains("bot list") ? "botList"
                : j.contains("--status needs_you") ? "needsYou" : j
            out[k, default: 0] += 1
        }
        return out
    }

    static func localBots() throws -> Int {
        try OrcaParser.parsePS(Fixture.data("ps_local"), host: .local).bots.count
    }

    @Test("全量轮读 ps + botList + 等你拍板；空闲轮只读 ps 一条")
    func commandsPerRound() async throws {
        let n = try Self.localBots()
        let runner = ScriptedRunner { args in
            args.joined(separator: " ").contains("bot list") ? Fixture.data("bot_list_local") : fixtureResponder(args)
        }
        let f = MonitorFetcher(runner: runner)
        _ = await f.fetchAll(local: .full, remote: nil)
        #expect(Self.kinds(runner.calls) == ["ps": 1, "botList": 1, "needsYou": n])
        let before = runner.calls.count
        _ = await f.fetchAll(local: .init(items: false, botList: false), remote: nil)
        #expect(Self.kinds(Array(runner.calls[before...])) == ["ps": 1])
    }

    @Test("不读事项的轮：等你拍板沿用上次的，不标「没读全」")
    func carriedNotStale() async throws {
        let runner = ScriptedRunner(fixtureResponder)
        let f = MonitorFetcher(runner: runner)
        let first = await f.fetchAll(local: .full, remote: nil).hosts[0]
        let second = await f.fetchAll(local: .init(items: false, botList: false), remote: nil).hosts[0]
        #expect(!first.needsYou.isEmpty)
        #expect(second.needsYou == first.needsYou && second.staleItemBots.isEmpty && second.errorMessage == nil)
    }

    @Test("上一轮某 bot 事项没读到：下一轮即使不读事项也补读它")
    func retryStale() async throws {
        let runner = ScriptedRunner { args in
            if args.joined(separator: " ").contains("--bot 媒体助手") { throw CLIError.failed(code: 1, stderr: "x") }
            return fixtureResponder(args)
        }
        let f = MonitorFetcher(runner: runner)
        _ = await f.fetchAll(local: .full, remote: nil)
        runner.setHandler(fixtureResponder)
        let before = runner.calls.count
        let snap = await f.fetchAll(local: .init(items: false, botList: false), remote: nil).hosts[0]
        let again = runner.calls[before...].filter { $0.joined(separator: " ").contains("item list") }
        #expect(again.count == 1 && again[0].contains("媒体助手"))
        #expect(snap.staleItemBots.isEmpty && !snap.needsYou.isEmpty)
    }

    @Test("VPS 一轮只读远程：ps + 等你拍板；bot 列表按需跳过")
    func remoteRound() async throws {
        let runner = ScriptedRunner { args in
            args.joined(separator: " ").contains("bot list") ? Fixture.data("bot_list_vps") : fixtureResponder(args)
        }
        let f = MonitorFetcher(runner: runner, remotes: ["demo-vps"])
        _ = await f.fetchAll(local: nil, remote: .full)
        let vpsBots = try OrcaParser.parsePS(Fixture.data("ps_vps"), host: .remote("demo-vps")).bots.count
        #expect(Self.kinds(runner.calls) == ["ps": 1, "botList": 1, "needsYou": vpsBots])
        #expect(runner.calls.allSatisfy { $0.contains("demo-vps") })   // 只读远程
        let before = runner.calls.count
        _ = await f.fetchAll(local: nil, remote: .init(items: true, botList: false))
        #expect(Self.kinds(Array(runner.calls[before...])) == ["ps": 1, "needsYou": vpsBots])
    }

    @Test("空闲轮出现新 bot：即使不读事项也不查 bot 列表，仍为新 bot 补查等你拍板与 id")
    func newBotFetchedOnIdleRound() async throws {
        let runner = ScriptedRunner { args in
            args.joined(separator: " ").contains("bot list") ? Fixture.data("bot_list_local") : fixtureResponder(args)
        }
        let f = MonitorFetcher(runner: runner)
        _ = await f.fetchAll(local: .full, remote: nil)
        // 下一轮 ps 多出一个新 bot「新帮手」
        var psObj = try JSONSerialization.jsonObject(with: Fixture.data("ps_local")) as! [String: Any]
        var res = psObj["result"] as! [String: Any]
        var wts = res["worktrees"] as! [[String: Any]]
        wts.append(["bot": "新帮手", "botHome": true, "worktreeId": "folder:new", "workspaceKind": "folder", "agents": []])
        res["worktrees"] = wts; psObj["result"] = res
        let psWithNew = try JSONSerialization.data(withJSONObject: psObj)
        runner.setHandler { args in
            let j = args.joined(separator: " ")
            if j.contains("worktree ps") { return psWithNew }
            if j.contains("bot list") { return Fixture.data("bot_list_local") }
            if j.contains("--bot 新帮手") { return itemsPage(bot: "新帮手", items: [("n1", 1)]) }
            return Fixture.data("items_none")
        }
        let before = runner.calls.count
        let snap = await f.fetchAll(local: .init(items: false, botList: false), remote: nil).hosts[0]
        let kinds = Self.kinds(Array(runner.calls[before...]))
        #expect(kinds == ["ps": 1, "botList": 1, "needsYou": 1])
        #expect(snap.needsYou.contains { $0.uid == "n1" && $0.botName == "新帮手" })
    }

    @Test("翻车点 3 整条链路：关掉扫描 VPS 后发现新 VPS 也不起任何 VPS 子进程；重开后立即读一次且第一轮不误弹通知")
    func scanVPSOffZeroSubprocessesAndReenableSilentBaseline() async throws {
        let vps = HostRef.remote("demo-vps")
        let runner = ScriptedRunner { args in
            let j = args.joined(separator: " ")
            if j.contains("bot list") { return Fixture.data(j.contains("demo-vps") ? "bot_list_vps" : "bot_list_local") }
            return fixtureResponder(args)
        }
        let fetcher = MonitorFetcher(runner: runner)
        var planner = RefreshPlanner(interval: 15)
        var detector = ChangeDetector()

        // 1) 初始开着扫描 VPS：先跑一轮建立 VPS 基线（假设工头正在干活）
        let t0 = RefreshPlannerTests.t0
        let firstWork = planner.take(now: t0)
        if let l = firstWork.local { _ = await fetcher.fetchAll(local: .init(items: l.items, botList: l.botList), remote: nil) }
        #expect(await fetcher.remotes == ["demo-vps"])
        let vpsWorking = hostSnap(vps, bots: [bot("云端助手", host: vps, working: true)])
        #expect(detector.process(host: vpsWorking).isEmpty)

        // 2) 关掉「扫描 VPS」：清掉远程状态并忘掉远程基线
        planner.conditions.scanRemote = false
        planner.clearRemote()
        _ = detector.process(host: .unreachable(vps, elapsed: 0, error: ""))

        let callsAfterOff = runner.calls.count
        // 即使本机刷新又看到新远程、强制刷新、打开窗口，也绝不起任何带 --environment 的子进程
        planner.forceAll()
        planner.remoteDiscovered()
        planner.conditions.windowsOpen = true
        planner.windowOpened()
        let offWork = planner.take(now: t0.addingTimeInterval(30))
        #expect(offWork.remote == nil)
        if let l = offWork.local { _ = await fetcher.fetchAll(local: .init(items: l.items, botList: l.botList), remote: nil) }
        let remoteCallsWhileOff = runner.calls[callsAfterOff...].filter { $0.contains("--environment") }
        #expect(remoteCallsWhileOff.isEmpty)

        // 3) 重新打开「扫描 VPS」：立即读一次 VPS，即使期间工头忙完 + 冒出新拍板 + 有未读，第一轮只建基线不弹通知
        planner.conditions.scanRemote = true
        planner.remoteDiscovered()
        let onWork = planner.take(now: t0.addingTimeInterval(35))
        #expect(onWork.remote != nil)
        let beforeReopen = runner.calls.count
        if let r = onWork.remote {
            _ = await fetcher.fetchAll(local: nil, remote: .init(items: true, botList: r.botList))
        }
        let remoteCallsAfterOn = runner.calls[beforeReopen...].filter { $0.contains("demo-vps") }
        #expect(!remoteCallsAfterOn.isEmpty)

        let reopenedSnap = hostSnap(vps, bots: [bot("云端助手", host: vps, working: false, unread: true)],
                                    needs: [needs("n-during-off", bot: "云端助手", host: vps)])
        #expect(detector.process(host: reopenedSnap).isEmpty)

        // 4) 第二轮真正冒出新事项时，照常弹通知
        let nextSnap = hostSnap(vps, bots: [bot("云端助手", host: vps, working: false, unread: true)],
                                needs: [needs("n-during-off", bot: "云端助手", host: vps),
                                        needs("n-after-on", bot: "云端助手", host: vps)])
        let events = detector.process(host: nextSnap)
        #expect(events.map(\.title) == ["「云端助手」（VPS）等你拍板"])
    }

    @Test("命令结束后立刻取消超时定时器；慢命令到点正常超时")
    func processRunnerCancelsTimeoutAndStillTimesOut() async throws {
        // 登记一个短超时定时器，提前 claim() 后它必须被取消、绝不会再醒来触发
        let state = ProcessRunner.State()
        let fired = OSAllocatedUnfairLock(initialState: false)
        let timer = DispatchSource.makeTimerSource(queue: .global())
        timer.schedule(deadline: .now() + 0.12)
        timer.setEventHandler { fired.withLock { $0 = true } }
        timer.resume()
        state.register(timer)
        #expect(state.claim())
        try await Task.sleep(for: .milliseconds(220))
        #expect(!fired.withLock { $0 })

        // 快命令：给 30 秒超时，瞬间返回不阻塞
        let fastStart = Date()
        let out = try await ProcessRunner.run(executable: "/bin/echo", args: ["ok"], env: [:], timeout: 30)
        #expect(String(decoding: out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == "ok")
        #expect(Date().timeIntervalSince(fastStart) < 2)

        // 慢命令：给 0.2 秒超时，按时超时并终止子进程
        let slowStart = Date()
        var timedOut = false
        do {
            _ = try await ProcessRunner.run(executable: "/bin/sleep", args: ["5"], env: [:], timeout: 0.2)
        } catch CLIError.timedOut {
            timedOut = true
        }
        #expect(timedOut)
        #expect(Date().timeIntervalSince(slowStart) < 2)
    }
}
