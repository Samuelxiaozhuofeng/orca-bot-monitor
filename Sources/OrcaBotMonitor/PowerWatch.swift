import AppKit
import IOKit.ps

/// 电源与屏幕状态（省电调度用）：用电池还是插电、锁屏 / 睡眠，以及本应用的窗口开没开。
/// 变化时回调一次，由调度重新算节奏；只看系统状态，不碰 Orca。
@MainActor
final class PowerWatch {
    private(set) var onBattery = false
    private(set) var locked = false
    private(set) var asleep = false
    var paused: Bool { locked || asleep }

    /// 状态变了（resumed：刚从锁屏 / 睡眠回来，要马上补查）。
    var onChange: (_ resumed: Bool) -> Void = { _ in }

    private var tokens: [(NotificationCenter, NSObjectProtocol)] = []
    private var powerSource: CFRunLoopSource?

    func start() {
        onBattery = Self.readOnBattery()
        let ws = NSWorkspace.shared.notificationCenter
        observe(ws, NSWorkspace.willSleepNotification) { $0.asleep = true }
        observe(ws, NSWorkspace.didWakeNotification) { $0.asleep = false }
        let dist = DistributedNotificationCenter.default()
        observe(dist, Notification.Name("com.apple.screenIsLocked")) { $0.locked = true }
        observe(dist, Notification.Name("com.apple.screenIsUnlocked")) { $0.locked = false }
        // 本应用窗口开合（菜单栏面板、快速派活）：任一窗口显隐都重新算一下。
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
                     NSWindow.willCloseNotification, NSWindow.didChangeOcclusionStateNotification] {
            observe(NotificationCenter.default, name) { _ in }
        }
        let info = Unmanaged.passUnretained(self).toOpaque()
        if let src = IOPSNotificationCreateRunLoopSource({ ctx in
            guard let ctx else { return }
            let me = Unmanaged<PowerWatch>.fromOpaque(ctx).takeUnretainedValue()
            MainActor.assumeIsolated {
                let now = PowerWatch.readOnBattery()
                guard now != me.onBattery else { return }
                me.onBattery = now
                AppLog.info(now ? "改用电池" : "接上电源")
                me.onChange(false)
            }
        }, info)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), src, .defaultMode)
            powerSource = src
        }
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name, _ apply: @escaping (PowerWatch) -> Void) {
        let t = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let was = self.paused
                apply(self)
                if was != self.paused { AppLog.info(self.paused ? "锁屏 / 睡眠：暂停读取" : "解锁 / 唤醒：马上补查") }
                self.onChange(was && !self.paused)
            }
        }
        tokens.append((center, t))
    }

    static func readOnBattery() -> Bool {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(blob)?.takeRetainedValue() as String? else { return false }
        return type == kIOPSBatteryPowerValue
    }

    /// 菜单栏面板开着没有（SwiftUI 的 MenuBarExtra 窗口，没有公开的开合回调，只能看它的窗口在不在屏上）。
    static var menuPanelOpen: Bool {
        NSApp.windows.contains { w in
            w.isVisible && w.occlusionState.contains(.visible) && String(describing: type(of: w)).contains("MenuBarExtraWindow")
        }
    }
}
