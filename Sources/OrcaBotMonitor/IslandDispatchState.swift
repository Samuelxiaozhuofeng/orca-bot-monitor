import Foundation
import OrcaMonitorCore

/// 刘海里的一次派活请求：按下回车那一刻定死（机器人、目的地、模型、完整正文、原始文字与附件清单、当时读到的主对话编号），
/// 之后换机器人 / 换对话 / 后台刷新 / 机器人从列表里消失都不会改它。
struct IslandDispatchRequest: Equatable {
    var bot: BotStatus
    var destination: DispatchDestination
    var helper: DispatchHelper
    /// 完整发送正文（有附件时含末尾本机附件路径段，送入 SharedDispatcher 保证防重发身份稳定）。
    var text: String
    /// 按回车那一刻输入框里的原始文字（trimmed），用于发成功后精准清空判定。
    var rawText: String
    /// 按回车那一刻定死的附件清单，用于发成功后精准清空判定与倒数条展示。
    var attachments: [DispatchAttachment] = []
    /// 发到主对话时，按回车那一刻派活卡已读到的主对话编号；没读到为 nil，到点再现查。
    var homeChatId: String?

    init(bot: BotStatus, destination: DispatchDestination, helper: DispatchHelper,
         text: String, rawText: String? = nil, attachments: [DispatchAttachment] = [], homeChatId: String? = nil) {
        self.bot = bot
        self.destination = destination
        self.helper = helper
        self.text = text
        self.rawText = rawText ?? text
        self.attachments = attachments
        self.homeChatId = homeChatId
    }
}

/// 刘海里派活的进度：倒数 3 秒可撤销 → 发送中 → 已发出（或开新对话回执不对劲）/ 没发出 / 结果不明。
enum IslandDispatchPhase: Equatable {
    case counting(until: Date)
    case sending
    case sent(QuickDispatchModel.Sent)
    case failed(bot: String, why: String, canRetry: Bool, uncertain: Bool)

    var isInFlight: Bool {
        switch self {
        case .counting, .sending: return true
        case .sent, .failed: return false
        }
    }
}

struct IslandDispatchSend: Equatable {
    /// nil 只出现在按回车前就拦下的情况（如 VPS 上按 ⌘↵）。
    var request: IslandDispatchRequest?
    var phase: IslandDispatchPhase
}

/// 岛上派活与空闲热区的状态。派活卡由与快速派活小窗**同一个** `QuickDispatchModel` 驱动（MonitorStore 持有），
/// 发送一律经同一个 `SharedDispatcher`；这里只多了岛自己的 3 秒倒数与结果展示。
@MainActor
final class IslandDispatchState: ObservableObject {
    static let draftKey = "dispatch|main"

    let model: QuickDispatchModel
    @Published var send: IslandDispatchSend?
    /// 岛派活卡当前挂载的本机附件（加入即定死绝对路径，发成功后与输入框一起清空，撤销 / 失败保留）。
    @Published var attachments: [DispatchAttachment] = []
    /// 当前选中的机器人从后台最新列表里消失时记录其名字：保留草稿与附件并明说，绝不悄悄发给别人。
    @Published var missingBotName: String?
    /// 截屏或落盘失败时的显式报错（Fail Fast，不静默吞错）。
    @Published var dropError: String?
    var isCapturing = false
    var isPickingFiles = false
    var task: Task<Void, Never>?
    var serial = 0
    /// 「已发给…」停留期间扣住不收。
    var lingering = false

    /// 空闲热区（只在「岛空闲 + 刘海屏 + 开关开着 + 未锁屏」时存在）。
    let hotZone = NotchIslandHotZone()
    /// 按当前条件热区该不该在（离屏 / 透明自检时不建真窗口，只记这个判断，供单测核对）。
    private(set) var hotZoneWanted = false

    init(model: QuickDispatchModel) { self.model = model }

    func setHotZone(wanted: Bool, realWindow: Bool) {
        hotZoneWanted = wanted
        if wanted && realWindow { hotZone.start() } else if hotZone.isRunning { hotZone.stop() }
    }

    func cancelAll() {
        task?.cancel(); task = nil
        lingering = false
        setHotZone(wanted: false, realWindow: false)
    }
}
