import Foundation
import OrcaMonitorCore

/// 省电调度（主人 2026-12-07 拍板）：什么时候读什么由 RefreshPlanner 定，这里只负责接信号、按点叫醒、开跑。
/// 信号：Orca 数据文件动了（OrcaFileWatcher，只看动没动不读内容）、电池 / 插电、锁屏 / 睡眠、本应用窗口开合、定时检查频率改了。
/// 本机、远程各自一条通道，同一通道同一时刻只跑一轮；远程慢不拖本机。
extension MonitorStore {
    func startScheduling() {
        planner.interval = TimeInterval(refreshInterval)
        planner.conditions.scanRemote = scanVPS
        power.onChange = { [weak self] resumed in
            guard let self else { return }
            if resumed { self.planner.forceAll() }
            self.fileWatcher?.setPaused(self.power.paused)
            self.schedule()
        }
        power.start()
        let watcher = OrcaFileWatcher { [weak self] signals in
            guard let self else { return }
            let now = Date()
            for s in signals { self.planner.signal(s, at: now) }
            self.fileSignals += 1
            if signals.contains(.items) { AppLog.info("信号：Orca 事项库有变化") }
            self.schedule()
        }
        watcher.setCadence(desiredWatcherCadence)
        let started = watcher.start()
        AppLog.info(started
                    ? (watcher.hasItemsFile ? "开始看 Orca 数据文件动没动（只看修改时间和大小）"
                                            : "找不到 Orca 事项数据文件，保底全量暂按 60 秒")
                    : "找不到 Orca 数据目录，只按定时读")
        fileWatcher = watcher
        schedule()
    }

    /// 用电池且窗口全关时文件巡检放宽到 4 秒（容差 1 秒），插电或开窗保持 2 秒。
    var desiredWatcherCadence: OrcaFileWatcher.Cadence {
        (power.onBattery && !(PowerWatch.menuPanelOpen || quick.isShown)) ? .slow : .normal
    }

    /// 收到一台机器的查询结果：按本机、VPS 各自记下上一轮是否有人在干活，决定要不要空闲放慢。
    func didReceiveHost(_ host: HostSnapshot) {
        guard !host.isLoading, !host.isStale else { return }
        if host.host.isRemote && !scanVPS { return }
        let active = host.reachable && (host.bots.contains(where: \.isBusy) || host.looseWorkers.contains(where: \.isWorking))
        let wasLocal = planner.conditions.localActive
        let wasRemote = planner.conditions.remoteActive
        planner.recordActivity(host: host.host, active: active)
        if wasLocal != planner.conditions.localActive || wasRemote != planner.conditions.remoteActive {
            AppLog.info("活跃态变化：本机\(planner.conditions.localActive ? "有人干活" : "全闲")，"
                        + "VPS \(planner.conditions.remoteActive ? "有人干活" : "全闲")")
        }
    }

    /// 主人切换齿轮里的「扫描 VPS」开关。
    func didChangeScanVPS() {
        if scanVPS {
            AppLog.info("已打开扫描 VPS：立即读取一次")
            planner.conditions.scanRemote = true
            planner.remoteDiscovered()
            schedule()
        } else {
            AppLog.info("已关闭扫描 VPS")
            planner.conditions.scanRemote = false
            planner.clearRemote()
            clearRemoteHosts()
            schedule()
        }
    }

    /// 同步外部条件（电池、窗口开合、暂停、事项文件、扫描 VPS、刘海在忙页观看态）到调度器。
    func syncPlannerConditions() {
        planner.conditions.onBattery = power.onBattery
        planner.conditions.windowsOpen = PowerWatch.menuPanelOpen || quick.isShown
        planner.conditions.paused = power.paused
        if let fileWatcher { planner.conditions.itemsFilePresent = fileWatcher.hasItemsFile }
        planner.conditions.scanRemote = scanVPS
        planner.conditions.watchingBusy = island.enabled && island.watchingBusy && !power.paused
    }

    /// 把现在该做的发出去，再约好下次醒来的时间。
    func schedule() {
        wakeTask?.cancel()
        wakeTask = nil
        guard !debugFrozen else { return }
        let was = planner.conditions
        syncPlannerConditions()
        fileWatcher?.setCadence(desiredWatcherCadence)
        if !was.windowsOpen && planner.conditions.windowsOpen {
            planner.windowOpened(busy: busy)
        }
        if was != planner.conditions {
            let c = planner.conditions
            let vpsText = c.scanRemote ? "VPS 每 \(Int(planner.remoteEvery)) 秒" : "不扫 VPS"
            let busyWatch = c.watchingBusy ? "，在忙页对话信号每 \(Int(planner.effectiveSessionsGap)) 秒" : ""
            AppLog.info("读取节奏：\(c.paused ? "暂停" : "本机每 \(Int(planner.localEvery)) 秒，\(vpsText)，保底 \(Int(planner.fallbackEvery)) 秒\(busyWatch)")"
                        + "（\(c.onBattery ? "用电池" : "插电")，窗口\(c.windowsOpen ? "开着" : "都关着")）")
        }
        guard autoStart else { return }
        start(planner.take(now: Date(), busy: busy))
        guard let next = planner.nextDue(busy: busy) else { return }
        let wait = max(0.05, next.timeIntervalSinceNow)
        let tolerance = RefreshPlanner.sleepTolerance(for: wait)
        wakeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait), tolerance: tolerance > 0 ? .seconds(tolerance) : nil)
            guard !Task.isCancelled else { return }
            self?.schedule()
        }
    }

    private func start(_ work: RefreshPlanner.Work) {
        if let l = work.local {
            busy.local = true
            Task { [weak self] in
                await self?.runLocal(l)
                self?.busy.local = false
                self?.schedule()
            }
        }
        if let r = work.remote {
            busy.remote = true
            Task { [weak self] in
                await self?.runRemote(r)
                self?.busy.remote = false
                self?.schedule()
            }
        }
    }

    private func runLocal(_ l: RefreshPlanner.Local) async {
        let before = await fetcher.remotes
        let snap = await fetcher.fetchAll(local: .init(items: l.items, botList: l.botList), remote: nil) { [weak self] host in
            await self?.receive(host)
        }
        lastRefresh = snap.takenAt
        if scanVPS, await fetcher.remotes != before {
            planner.remoteDiscovered()
            schedule()                      // 马上排 VPS
        }
        AppLog.info("本机读取完成（\(l.full ? "保底全量" : l.items ? "含事项" : "只看忙闲")，期间文件信号 \(fileSignals) 次）："
                    + snap.hosts.map { String(format: "%.2f", $0.elapsed) + "s" }.joined())
        fileSignals = 0
    }

    private func runRemote(_ r: RefreshPlanner.Remote) async {
        guard scanVPS else { return }
        let snap = await fetcher.fetchAll(local: nil, remote: .init(items: true, botList: r.botList)) { [weak self] host in
            await self?.receive(host)
        }
        guard scanVPS, !snap.hosts.isEmpty else { return }
        lastRefresh = snap.takenAt
        AppLog.info("VPS 读取完成：" + snap.hosts.map { "\($0.host.key)=\(String(format: "%.2f", $0.elapsed))s\($0.reachable ? "" : "(连不上)")" }
            .joined(separator: " "))
    }

    /// 主人点「立即刷新」：全部马上全量读一次。
    func refreshNow() {
        planner.forceAll()
        schedule()
    }

    /// 立即全量读一次并等本机、远程都读完（调试用）。
    func refresh() async {
        refreshNow()
        while busy.local || busy.remote { try? await Task.sleep(nanoseconds: 100_000_000) }
    }
}
