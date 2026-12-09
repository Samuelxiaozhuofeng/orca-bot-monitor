import Foundation
import OrcaMonitorCore

/// 提示音与通知、动态岛的事件分发收口：共用 ChangeDetector 算好的同一份变化事件，不另算一遍。
extension MonitorStore {
    func setUpAlertSounds() {
        let sounds = alertSounds
        notifier.shouldMuteSound = { kind in
            sounds.suppressesNotificationSound(for: kind)
        }
    }

    func deliverEvents(_ events: [MonitorEvent]) {
        if notificationsOn {
            for e in events { notifier.post(e) }
        }
        alertSounds.handle(events: events)
        noteIslandEvents(events)
        if !events.isEmpty { AppLog.info("通知：" + events.map(\.title).joined(separator: "；")) }
    }
}
