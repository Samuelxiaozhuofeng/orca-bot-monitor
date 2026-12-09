import Foundation

/// 刷新调度（省电，主人 2026-12-07 拍板）：什么时候读什么。纯逻辑、时间由调用方给，方便用假时钟测。
///
/// - 本机：`worktree ps` 在有人干活或窗口开着时按「定时检查频率」，全员空闲且窗口全关时放慢到 60 秒；
///   Orca 数据文件「动了」（只看动没动、不读内容）去抖后补一轮：事项库动了连等你拍板一起读，对话库动了只读 ps（更新忙闲与未读）。
///   去抖：最后一次动静后静 `debounce` 秒再查，一直在动最多拖 `maxDelay` 秒；同类之间至少隔各自的最小间隔（事项 20 秒、对话库 15 秒）。
///   每 5 分钟保底全量（含等你拍板）；找不到事项数据文件时退回 60 秒，防 Orca 升级改了文件名后收不到信号。
/// - 远程（VPS）：没有本机文件可盯，只能定时：窗口开着按「定时检查频率」；有人干活时插电按刷新频率、用电池 30 秒；
///   全员空闲且窗口全关时插电 30 秒、用电池 60 秒。关掉「扫描 VPS」后完全不排远程。
/// - 窗口打开时立即补查一次；锁屏 / 睡眠时什么都不读；解锁 / 唤醒立即全量补查一次。
public struct RefreshPlanner: Sendable {
    public enum Signal: Hashable, Sendable { case items, sessions }

    public struct Timing: Sendable {
        public var debounce: TimeInterval = 1.5
        public var maxDelay: TimeInterval = 5
        /// 信号触发的读取，同一类至少隔这么久（从上次读这类数据算）。机器人干活时两组库都可能每 3 秒就变，
        /// 事项库一动要读全部机器人的等你拍板（每个机器人一条命令）；这组间隔保证两组一起吵时，
        /// 2 分钟的子进程总数也不超过「每轮定时读事项」的旧做法（守卫：PowerSavingTests 的忙时上限）。
        public var minGap: TimeInterval = 5
        public var itemsGap: TimeInterval = 20
        public var sessionsGap: TimeInterval = 15
        /// 刘海动态岛展开并停在「在忙」页期间，对话库信号的最小间隔（约 3 秒；离开立刻恢复 `sessionsGap`）。
        public var watchingBusySessionsGap: TimeInterval = 3
        /// 找得到事项数据文件时的本机保底全量间隔（5 分钟）。
        public var fallback: TimeInterval = 300
        /// 找不到事项数据文件时的保底全量间隔（60 秒，防 Orca 改文件名）。
        public var fallbackWithoutFiles: TimeInterval = 60
        public var botListEvery: TimeInterval = 300
        /// VPS 有人在干活、用电池且窗口全关时的间隔。
        public var batteryRemote: TimeInterval = 30
        /// 全员空闲且窗口全关时，本机定时查忙闲的间隔（60 秒）。
        public var idleLocal: TimeInterval = 60
        /// 全员空闲且窗口全关时，VPS 插电间隔（30 秒）。
        public var idleRemoteAC: TimeInterval = 30
        /// 全员空闲且窗口全关时，VPS 用电池间隔（60 秒）。
        public var idleRemoteBattery: TimeInterval = 60
        /// 定时那一轮也读等你拍板。默认关：事项变化靠文件信号 + 保底全量。
        public var itemsOnTimer = false
        public init() {}
    }

    public struct Conditions: Equatable, Sendable {
        public var onBattery = false
        /// 菜单栏面板、快速派活任一开着。
        public var windowsOpen = false
        /// 锁屏或睡眠。
        public var paused = false
        /// 本机事项数据文件是否存在；找不到时保底全量退回 60 秒。
        public var itemsFilePresent = true
        /// 上一轮结果里，本机是否有 bot 或工人在干活。
        public var localActive = false
        /// 上一轮结果里，VPS 是否有 bot 或工人在干活。
        public var remoteActive = false
        /// 齿轮里的「扫描 VPS」开关（关掉后绝不排任何远程查询）。
        public var scanRemote = true
        /// 刘海动态岛正展开并停在「在忙」页（不算窗口开着，只把对话库信号最小间隔缩到约 3 秒）。
        public var watchingBusy = false

        public init(onBattery: Bool = false, windowsOpen: Bool = false, paused: Bool = false,
                    itemsFilePresent: Bool = true, localActive: Bool = false, remoteActive: Bool = false,
                    scanRemote: Bool = true, watchingBusy: Bool = false) {
            self.onBattery = onBattery
            self.windowsOpen = windowsOpen
            self.paused = paused
            self.itemsFilePresent = itemsFilePresent
            self.localActive = localActive
            self.remoteActive = remoteActive
            self.scanRemote = scanRemote
            self.watchingBusy = watchingBusy
        }
    }

    /// 本机一轮：ps 一定读。
    public struct Local: Equatable, Sendable {
        public var items: Bool
        /// 本轮是保底全量（或首次 / 强制刷新）。
        public var full: Bool
        public var botList: Bool
    }
    /// 远程一轮：ps + 等你拍板一定读。
    public struct Remote: Equatable, Sendable {
        public var botList: Bool
    }
    public struct Work: Equatable, Sendable {
        public var local: Local?
        public var remote: Remote?
        public var isEmpty: Bool { local == nil && remote == nil }
    }
    /// 正在跑、这次不排的通道。
    public struct Busy: Equatable, Sendable {
        public var local = false, remote = false
        public init(local: Bool = false, remote: Bool = false) {
            self.local = local; self.remote = remote
        }
    }

    /// 「定时检查频率」：有人干活或窗口开着时本机 ps、插电 VPS 的间隔。
    public var interval: TimeInterval
    public var timing: Timing
    public var conditions = Conditions()

    private var lastLocal: Date?
    private var lastItems: Date?
    private var lastLocalFull: Date?
    private var lastLocalBotList: Date?
    private var lastRemote: Date?
    private var lastRemoteBotList: Date?
    private var pending: [Signal: (first: Date, last: Date)] = [:]
    private var activeHosts: [HostRef: Bool] = [:]

    public init(interval: TimeInterval, timing: Timing = Timing()) {
        self.interval = interval
        self.timing = timing
    }

    // MARK: 节奏

    /// 本机定时查忙闲的间隔：有人干活或窗口开着按刷新间隔，全员空闲且窗口全关放慢到 60 秒。
    public var localEvery: TimeInterval {
        (conditions.windowsOpen || conditions.localActive) ? interval : max(timing.idleLocal, interval)
    }

    /// 本机保底全量间隔：找得到事项数据文件 5 分钟，找不到退回 60 秒。
    public var fallbackEvery: TimeInterval {
        conditions.itemsFilePresent ? timing.fallback : timing.fallbackWithoutFiles
    }

    /// VPS 定时间隔：窗口开着按刷新间隔；有人干活时插电按刷新间隔、用电池 30 秒；全员空闲且窗口全关时插电 30 秒、用电池 60 秒。
    public var remoteEvery: TimeInterval {
        if conditions.windowsOpen { return interval }
        if conditions.remoteActive {
            return conditions.onBattery ? max(timing.batteryRemote, interval) : interval
        }
        let idle = conditions.onBattery ? timing.idleRemoteBattery : timing.idleRemoteAC
        return max(idle, interval)
    }

    /// 调度休眠容差：长定时等待加 1～2 秒方便系统合并唤醒；短等待（文件信号 1.5 秒去抖、最多 5 秒）不加大。
    public static func sleepTolerance(for wait: TimeInterval) -> TimeInterval {
        if wait < 8 { return 0 }
        if wait < 30 { return 1 }
        return 2
    }

    // MARK: 事件

    /// Orca 的数据文件动了（暂停时也记，不影响：恢复时本来就全量补查）。
    public mutating func signal(_ s: Signal, at now: Date) {
        if let p = pending[s] { pending[s] = (p.first, now) } else { pending[s] = (now, now) }
    }

    /// 记下某台机器上一轮是否有人在干活（本机、VPS 各自独立判断）。
    public mutating func recordActivity(host: HostRef, active: Bool) {
        activeHosts[host] = active
        syncActiveConditions()
    }

    /// 关掉「扫描 VPS」：清掉远程忙闲状态与定时起点，重开后可立即补查。
    public mutating func clearRemote() {
        activeHosts = activeHosts.filter { !$0.key.isRemote }
        lastRemote = nil
        syncActiveConditions()
    }

    private mutating func syncActiveConditions() {
        conditions.localActive = activeHosts[.local] ?? false
        conditions.remoteActive = activeHosts.contains { $0.key.isRemote && $0.value }
    }

    /// 面板或快速派活刚打开：立即补查一次（已经在跑的通道不重排；本机只补忙闲，不白重查全部事项）。
    public mutating func windowOpened(busy: Busy = Busy()) {
        if !busy.local { lastLocal = nil }
        if conditions.scanRemote && !busy.remote { lastRemote = nil }
    }

    /// 解锁 / 唤醒 / 主人点「立即刷新」：全部马上全量读一次（关掉扫描 VPS 时只刷本机）。
    public mutating func forceAll() {
        lastLocal = nil; lastItems = nil; lastLocalFull = nil; lastLocalBotList = nil
        lastRemote = nil; lastRemoteBotList = nil
        pending = [:]
    }

    /// 本机 ps 发现了新的远程环境（或刚重新打开「扫描 VPS」）：开启扫描时远程马上读。
    public mutating func remoteDiscovered() {
        guard conditions.scanRemote else { return }
        lastRemote = nil
    }

    // MARK: 到期

    private static func after(_ d: Date?, _ s: TimeInterval) -> Date { d.map { $0.addingTimeInterval(s) } ?? .distantPast }

    private func signalDue(_ s: Signal, gapFrom last: Date?, gap: TimeInterval) -> Date? {
        guard let p = pending[s] else { return nil }
        let quiet = min(p.last.addingTimeInterval(timing.debounce), p.first.addingTimeInterval(timing.maxDelay))
        return max(quiet, Self.after(last, gap))
    }

    /// 当前对话库信号的最小间隔：正常 15 秒，正在看刘海「在忙」页期间缩到约 3 秒。
    public var effectiveSessionsGap: TimeInterval {
        conditions.watchingBusy ? timing.watchingBusySessionsGap : max(timing.minGap, timing.sessionsGap)
    }

    var itemsSignalDue: Date? { signalDue(.items, gapFrom: lastItems, gap: max(timing.minGap, timing.itemsGap)) }
    /// 对话库动了：读 ps（更新忙闲与未读）。正在看刘海「在忙」页期间把最小间隔缩到约 3 秒，离开立刻恢复。
    var sessionsSignalDue: Date? {
        guard let p = pending[.sessions] else { return nil }
        let gap = effectiveSessionsGap
        let maxDelay = conditions.watchingBusy ? min(timing.maxDelay, gap) : timing.maxDelay
        let quiet = min(p.last.addingTimeInterval(timing.debounce), p.first.addingTimeInterval(maxDelay))
        return max(quiet, Self.after(lastLocal, gap))
    }

    var localDue: Date {
        [Self.after(lastLocal, localEvery), Self.after(lastLocalFull, fallbackEvery),
         itemsSignalDue, sessionsSignalDue].compactMap { $0 }.min()!
    }
    var remoteDue: Date { Self.after(lastRemote, remoteEvery) }

    /// 下一次有事要做的时刻（正在跑的通道不算；暂停时为 nil；关掉扫描 VPS 时不算远程）。
    public func nextDue(busy: Busy = Busy()) -> Date? {
        guard !conditions.paused else { return nil }
        var all: [Date] = []
        if !busy.local { all.append(localDue) }
        if conditions.scanRemote && !busy.remote { all.append(remoteDue) }
        return all.min()
    }

    /// 取出现在该做的事，并记下「这次做了」。
    public mutating func take(now: Date, busy: Busy = Busy()) -> Work {
        var w = Work()
        guard !conditions.paused else { return w }
        if !busy.local, localDue <= now {
            let full = Self.after(lastLocalFull, fallbackEvery) <= now
            let onTimer = timing.itemsOnTimer && Self.after(lastLocal, localEvery) <= now
            let itemsNow = itemsSignalDue.map { $0 <= now } ?? false
            let items = full || onTimer || lastItems == nil || itemsNow
            let botList = Self.after(lastLocalBotList, timing.botListEvery) <= now
            w.local = Local(items: items, full: full, botList: botList)
            lastLocal = now
            if items { lastItems = now; pending[.items] = nil }   // 事项还没到间隔：信号留着，到点再读
            if full { lastLocalFull = now }
            if botList { lastLocalBotList = now }
            pending[.sessions] = nil
        }
        if conditions.scanRemote && !busy.remote && remoteDue <= now {
            let botList = Self.after(lastRemoteBotList, timing.botListEvery) <= now
            w.remote = Remote(botList: botList)
            lastRemote = now
            if botList { lastRemoteBotList = now }
        }
        return w
    }
}
