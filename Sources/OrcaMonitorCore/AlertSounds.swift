import Foundation

/// 提示音可选项：全部为 macOS 自带短音效（另加「无」），界面只显示中文名称。
public enum AlertSound: String, CaseIterable, Identifiable, Sendable, Hashable {
    case none
    case pop
    case glass
    case tink
    case ping
    case hero
    case bottle
    case submarine

    public var id: String { rawValue }

    /// 默认的两款短音效：气泡（极短轻快，适合忙完）与水晶（清脆醒目，适合等你拍板）。
    public static let defaultFinished: AlertSound = .pop
    public static let defaultNeedsYou: AlertSound = .glass

    /// 菜单里展示的中文名。
    public var label: String {
        switch self {
        case .none: return "无"
        case .pop: return "气泡"
        case .glass: return "水晶"
        case .tink: return "轻敲"
        case .ping: return "清铃"
        case .hero: return "和弦"
        case .bottle: return "木瓶"
        case .submarine: return "低音"
        }
    }

    /// 对应的 macOS 系统音效文件名（位于 `/System/Library/Sounds/`，不带后缀）；「无」为 nil。
    public var systemName: String? {
        switch self {
        case .none: return nil
        case .pop: return "Pop"
        case .glass: return "Glass"
        case .tink: return "Tink"
        case .ping: return "Ping"
        case .hero: return "Hero"
        case .bottle: return "Bottle"
        case .submarine: return "Submarine"
        }
    }
}

/// 提示音偏好配置（纯值类型，方便单测与跨线程只读核对）。
public struct AlertSoundConfig: Equatable, Sendable {
    public var isEnabled: Bool
    public var finished: AlertSound
    public var needsYou: AlertSound

    public init(isEnabled: Bool = true,
                finished: AlertSound = .defaultFinished,
                needsYou: AlertSound = .defaultNeedsYou) {
        self.isEnabled = isEnabled
        self.finished = finished
        self.needsYou = needsYou
    }
}

/// 纯判定逻辑：决定这一轮变化「该不该响、响哪个」，以及系统通知本身是否应静音避免叠响。
public enum AlertSoundPlanner {
    /// 一轮最多响一声：
    /// - 关闭提示音、Orca 正在最前台、或事件为空 → 不响；
    /// - 只响应「等你拍板」与「刚忙完（含工人干完）」，「新未读」不响；
    /// - 同轮出现多件同类只响一次；同轮既有拍板又有忙完时优先响拍板（若拍板选了「无」则回退忙完）。
    public static func soundToPlay(for events: [MonitorEvent],
                                   config: AlertSoundConfig,
                                   orcaFrontmost: Bool) -> AlertSound? {
        guard config.isEnabled, !orcaFrontmost, !events.isEmpty else { return nil }
        if events.contains(where: { $0.kind == .needsYou }), config.needsYou != .none {
            return config.needsYou
        }
        if events.contains(where: { $0.kind == .botFinished || $0.kind == .workerFinished }),
           config.finished != .none {
            return config.finished
        }
        return nil
    }

    /// 提示音总开关开着时，这两类通知由应用自己的提示音接管，系统通知自身不带声音，
    /// 避免叠着响两次，也确保选了「无」或 Orca 在最前台时真正静音。「新未读」保持原样。
    public static func suppressesNotificationSound(for kind: MonitorEvent.Kind,
                                                   config: AlertSoundConfig) -> Bool {
        guard config.isEnabled else { return false }
        switch kind {
        case .needsYou, .botFinished, .workerFinished:
            return true
        case .unread:
            return false
        }
    }
}
