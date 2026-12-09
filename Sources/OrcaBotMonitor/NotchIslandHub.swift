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
    private(set) var controller: NotchIslandController?
    /// 岛的状态被重算过几次（单测用：开关关着时应一直是 0）。
    private(set) var computeCount = 0
    /// 刚忙完的机器人（露面 justDoneDuration 秒后自动收回）。
    private(set) var justDone: String?
    var justDoneDuration: TimeInterval = 4
    private var justDoneTask: Task<Void, Never>?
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
    }

    /// 应用启动后开始工作；offscreen：只在背后画（截图 / 自检），不上屏。
    func start(offscreen: Bool = false) {
        started = true
        self.offscreen = offscreen
        guard enabled else { return }
        ensureController()
        onNeedSync()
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
            justDone = nil
            controller?.teardown()
            controller = nil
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
    func flashJustDone(_ name: String) {
        guard enabled, model.state.pages.isEmpty else { return }
        justDone = name
        justDoneTask?.cancel()
        let wait = justDoneDuration
        justDoneTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.justDone = nil
            self.justDoneTask = nil
            self.onNeedSync()
        }
        onNeedSync()
    }

    private func ensureController() {
        guard controller == nil, let make = makeController else { return }
        let c = make()
        c.start(offscreen: offscreen)
        controller = c
        c.render(duration: 0.22)
    }
}
