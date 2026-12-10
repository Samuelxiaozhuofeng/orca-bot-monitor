import SwiftUI
import AppKit
import OrcaMonitorCore

/// 岛的内容：只有和上一份不同才发布（时长按分钟取整，状态没变就不重画）。
@MainActor
final class NotchIslandModel: ObservableObject {
    @Published private(set) var state = NotchIsland()

    /// 只有和当前不一样才赋值并发布；返回这次有没有真的更新。
    @discardableResult
    func update(_ next: NotchIsland) -> Bool {
        guard state != next else { return false }
        state = next
        return true
    }
}

/// 刘海动态岛总开关与生命周期（齿轮里「显示刘海动态岛」，默认开、记住选择）。
/// 关掉：不建窗口、不算岛的状态、零额外开销。状态由 MonitorStore 在更新菜单栏的同一时机推进来（见 MonitorStore+Island.swift）。
@MainActor
final class NotchIslandHub {
    static let enabledKey = "showNotchIsland"

    let model = NotchIslandModel()
    private(set) var enabled: Bool
    /// 齿轮「刘海主题」（默认暖色俏皮，记住选择）。
    private(set) var theme: IslandTheme
    private(set) var controller: NotchIslandController?
    /// 岛的状态被重算过几次（单测用：开关关着时应一直是 0）。
    private(set) var computeCount = 0
    /// 刚忙完的机器人（露面 justDoneDuration 秒后自动收回）。
    private(set) var justDone: String?
    private(set) var justDoneHost: HostRef?
    var justDoneDuration: TimeInterval = 4
    /// 空闲主页卡开着（这期间岛状态顺带算「最近刚忙完」，关上就不算）。
    var homeOpen = false
    /// 岛正展开并停在「在忙」页（这期间岛状态才带实时动作文字，且对话库信号最小间隔缩到约 3 秒；离开立刻恢复）。
    var watchingBusy = false
    private var justDoneTask: Task<Void, Never>?
    /// 岛上暂隐的拍板问题标识 → 到点时间（只存在内存，到点用一次性等待触发一次重算，不起轮询）。
    private var snoozedUntil: [String: Date] = [:]
    private var snoozeWakeTask: Task<Void, Never>?
    var snoozeDuration: TimeInterval = 30 * 60
    private var started = false
    private var offscreen = false
    private let defaults: UserDefaults

    /// 需要按最新数据重算一次（开关打开、刚忙完到点收回）。
    var onNeedSync: () -> Void = {}
    /// 建窗口控制器（由 MonitorStore 提供发送器、读全文和跳转）。
    var makeController: (() -> NotchIslandController)?

    init(defaults: UserDefaults) {
        self.defaults = defaults
        enabled = defaults.object(forKey: Self.enabledKey) as? Bool ?? true
        theme = IslandTheme.load(defaults)
        IslandTheme.current = theme
    }

    /// 应用启动后开始工作；offscreen：只在背后画（截图 / 自检），不上屏。
    func start(offscreen: Bool = false) {
        started = true
        self.offscreen = offscreen
        guard enabled else { return }
        ensureController()
        onNeedSync()
    }

    func setTheme(_ t: IslandTheme) {
        guard t != theme else { return }
        theme = t
        IslandTheme.current = t
        defaults.set(t.rawValue, forKey: IslandTheme.key)
        controller?.applyTheme()
    }

    func setEnabled(_ on: Bool) {
        guard on != enabled else { return }
        enabled = on
        defaults.set(on, forKey: Self.enabledKey)
        AppLog.info(on ? "打开刘海动态岛" : "关闭刘海动态岛")
        if on {
            guard started else { return }
            ensureController()
            onNeedSync()
        } else {
            justDoneTask?.cancel(); justDoneTask = nil
            justDone = nil; justDoneHost = nil
            snoozeWakeTask?.cancel(); snoozeWakeTask = nil
            controller?.teardown()
            controller = nil
            homeOpen = false
            watchingBusy = false
            model.update(NotchIsland())
        }
    }

    /// 收下一份新算好的状态（相等就什么都不做）。
    func apply(_ next: NotchIsland) {
        computeCount += 1
        let old = model.state
        guard model.update(next) else { return }
        controller?.stateChanged(from: old)
    }

    /// 「干活 → 空闲」那一刻（与「刚忙完」通知同一个变化判定）：岛上没有拍板 / 未读时露面一会儿。
    func flashJustDone(_ name: String, host: HostRef? = nil) {
        guard enabled, model.state.pages.isEmpty else { return }
        justDone = name
        justDoneHost = host
        justDoneTask?.cancel()
        let wait = justDoneDuration
        justDoneTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.justDone = nil
            self.justDoneHost = nil
            self.justDoneTask = nil
            self.onNeedSync()
        }
        onNeedSync()
    }

    /// 4 秒内鼠标移上刚忙完横幅：立刻停止 4 秒收回计时，等主人悬停展开或移开。
    func pauseJustDoneTimer() {
        justDoneTask?.cancel()
        justDoneTask = nil
    }

    /// 刚忙完展开看过没打字移开、或发完接话后直接收回，不重新计 4 秒。
    func clearJustDone() {
        justDoneTask?.cancel()
        justDoneTask = nil
        guard justDone != nil else { return }
        justDone = nil
        justDoneHost = nil
        onNeedSync()
    }

    /// 当前仍在岛上暂隐的拍板问题标识（面板里的卡片不受影响）。
    func activeSnoozedKeys(now: Date = Date()) -> Set<String> {
        Set(snoozedUntil.compactMap { $0.value > now ? $0.key : nil })
    }

    /// 把一件拍板事项在岛上暂隐 30 分钟；到点用一次性等待触发重算（不轮询）。
    func snoozeDecision(_ item: NeedsYouItem, now: Date = Date()) {
        let wake = now.addingTimeInterval(snoozeDuration)
        for i in 0..<item.askCount {
            snoozedUntil[item.answerKey(i)] = wake
        }
        scheduleNextSnoozeWake(now: now)
        onNeedSync()
    }

    private func scheduleNextSnoozeWake(now: Date = Date()) {
        snoozeWakeTask?.cancel()
        snoozeWakeTask = nil
        snoozedUntil = snoozedUntil.filter { $0.value > now }
        guard let nextWake = snoozedUntil.values.min() else { return }
        let wait = max(0.05, nextWake.timeIntervalSince(now))
        snoozeWakeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.snoozeWakeTask = nil
            let current = Date()
            self.snoozedUntil = self.snoozedUntil.filter { $0.value > current }
            self.scheduleNextSnoozeWake(now: current)
            self.onNeedSync()
        }
    }

    private func ensureController() {
        guard controller == nil, let make = makeController else { return }
        let c = make()
        c.start(offscreen: offscreen)
        controller = c
        c.render(duration: 0.22)
    }
}
