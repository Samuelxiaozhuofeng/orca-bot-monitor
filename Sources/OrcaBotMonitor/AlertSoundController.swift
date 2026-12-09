import Foundation
import AppKit
import os
import OrcaMonitorCore

/// 提示音设置与播放控制：记住总开关与两类音效，按纯判定规则出声；测试或调试状态下默认静音。
@MainActor
final class AlertSoundController: ObservableObject {
    static let enabledKey = "alertSoundsEnabled"
    static let finishedKey = "alertSoundFinished"
    static let needsYouKey = "alertSoundNeedsYou"

    @Published var isEnabled: Bool {
        didSet {
            guard oldValue != isEnabled else { return }
            defaults.set(isEnabled, forKey: Self.enabledKey)
            syncSnapshot()
        }
    }

    @Published var finished: AlertSound {
        didSet {
            guard oldValue != finished else { return }
            defaults.set(finished.rawValue, forKey: Self.finishedKey)
            syncSnapshot()
        }
    }

    @Published var needsYou: AlertSound {
        didSet {
            guard oldValue != needsYou else { return }
            defaults.set(needsYou.rawValue, forKey: Self.needsYouKey)
            syncSnapshot()
        }
    }

    var config: AlertSoundConfig {
        AlertSoundConfig(isEnabled: isEnabled, finished: finished, needsYou: needsYou)
    }

    /// 供测试核对是否接入了真实系统播放器（单测与 `--debug-state=` / `--debug-shot=` 必须为 false）。
    let usesSystemPlayer: Bool

    /// 可替换的播放层：生产走 NSSound，单测和调试默认空实现，绝不真响。
    var player: (AlertSound) -> Void

    /// 可替换的前台检测：生产看最前台应用是不是 Orca。
    var isOrcaFrontmost: () -> Bool = {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier == Navigator.orcaBundleId
    }

    private let defaults: UserDefaults
    private let configLock: OSAllocatedUnfairLock<AlertSoundConfig>

    init(defaults: UserDefaults = .standard, useSystemPlayer: Bool = true) {
        self.defaults = defaults
        self.usesSystemPlayer = useSystemPlayer

        let savedEnabled = defaults.object(forKey: Self.enabledKey) as? Bool ?? true
        let savedFinished = defaults.string(forKey: Self.finishedKey).flatMap(AlertSound.init(rawValue:)) ?? .defaultFinished
        let savedNeedsYou = defaults.string(forKey: Self.needsYouKey).flatMap(AlertSound.init(rawValue:)) ?? .defaultNeedsYou

        self.isEnabled = savedEnabled
        self.finished = savedFinished
        self.needsYou = savedNeedsYou
        self.configLock = OSAllocatedUnfairLock(initialState: AlertSoundConfig(
            isEnabled: savedEnabled, finished: savedFinished, needsYou: savedNeedsYou
        ))

        if useSystemPlayer {
            let systemPlayer = SystemSoundPlayer()
            self.player = { systemPlayer.play($0) }
        } else {
            self.player = { _ in }
        }
    }

    /// 只有在真实运行且不带 `--debug-state=` / `--debug-shot=` 时才启用系统声音播放。
    static func shouldUseSystemPlayer(autoStart: Bool, arguments: [String] = CommandLine.arguments) -> Bool {
        guard autoStart else { return false }
        return !arguments.contains { $0.hasPrefix("--debug-state=") || $0.hasPrefix("--debug-shot=") }
    }

    /// 在齿轮里选择「忙完」音效并试听。
    func selectFinished(_ sound: AlertSound) {
        finished = sound
        preview(sound)
    }

    /// 在齿轮里选择「等你拍板」音效并试听。
    func selectNeedsYou(_ sound: AlertSound) {
        needsYou = sound
        preview(sound)
    }

    /// 试听所选音效（「无」不出声）。
    func preview(_ sound: AlertSound) {
        guard sound != .none else { return }
        player(sound)
    }

    /// 按本轮变化事件播放提示音（一轮最多一声，Orca 在最前台时不响）。
    func handle(events: [MonitorEvent]) {
        guard !events.isEmpty else { return }
        guard let sound = AlertSoundPlanner.soundToPlay(
            for: events,
            config: config,
            orcaFrontmost: isOrcaFrontmost()
        ) else { return }
        player(sound)
    }

    /// 通知中心在任意线程都可安全询问：该类通知是否应关闭系统默认通知声，避免叠响。
    nonisolated func suppressesNotificationSound(for kind: MonitorEvent.Kind) -> Bool {
        let snapshot = configLock.withLock { $0 }
        return AlertSoundPlanner.suppressesNotificationSound(for: kind, config: snapshot)
    }

    private func syncSnapshot() {
        let next = config
        configLock.withLock { $0 = next }
    }
}

/// 真实系统音效播放层：使用 macOS 自带 NSSound，连点试听时先停上一声再播新一声。
@MainActor
private final class SystemSoundPlayer {
    private var current: NSSound?

    func play(_ sound: AlertSound) {
        guard let name = sound.systemName else { return }
        current?.stop()
        let base = NSSound(named: NSSound.Name(name))
        let instance = (base?.copy() as? NSSound) ?? base
        current = instance
        instance?.play()
    }
}
