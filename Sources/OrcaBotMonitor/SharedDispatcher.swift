import Foundation
import OrcaMonitorCore

/// 快速派活与刘海动态岛共用的防重发发送器：
/// 只记一条「写命令已调用、却没拿到确切结果」的请求（App 退出即丢），
/// 按完整身份（机器、机器人、规范化目的地、模型、正文）比对：
/// - 每一项都相同：有回执编号就原样重放，没有或已过期就拦住请主人核实；
/// - 任何一项不同：当作新请求正常发，不重放也不拦。
@MainActor
final class SharedDispatcher {
    static let unconfirmedBlocked = "上一次这句可能已经发出去了（没拿到 Orca 的确认），先去 Orca 看一眼；确实没有的话改一下这句话再发"

    enum Outcome: Equatable {
        case sent(DispatchReceipt)
        /// canRetry = false 表示结果不明或被防重发拦住，不能直接重试。
        case failed(why: String, canRetry: Bool, uncertain: Bool)
    }

    /// 上一次写了却没确认的那条请求（跨重新打开面板与跨入口共享，App 退出即丢）。
    private(set) var unconfirmed: UnconfirmedDispatch?

    /// 按完整身份执行一次发送（或原样重放 / 拦住）。
    func send(
        text: String,
        bot: BotStatus,
        destination: DispatchDestination,
        helper: DispatchHelper = .itself,
        homeChatId: String? = nil,
        using dispatch: (DispatchRequest) async -> Result<DispatchReceipt, DispatchFailure>
    ) async -> Outcome {
        let who: DispatchHelper = destination == .newChat ? helper : .itself
        let target: DispatchIdentity.Target
        switch destination {
        case .home:
            if let cid = homeChatId, !cid.isEmpty { target = .chat(id: cid) }
            else { target = .homeUnknown }
        case .newChat: target = .newChat
        case .chat(let cid, _): target = .chat(id: cid)
        }
        let id = DispatchIdentity(host: bot.host.key, bot: bot.name, destination: target, helper: who, text: text)
        var replay: DispatchReplay?
        if let u = unconfirmed, u.identity == id {
            guard let r = u.replay, !u.expired else {
                let why = u.expired
                    ? SendErrorText.describe(DispatchUncertain(launch: destination == .newChat, replay: u.replay, expired: true))
                    : Self.unconfirmedBlocked
                return .failed(why: why, canRetry: false, uncertain: u.expired)
            }
            replay = r
        }
        let result = await dispatch(DispatchRequest(message: text, bot: bot, destination: destination,
                                                    helper: who, homeChatId: homeChatId, replay: replay))
        switch result {
        case .failure(let f):
            if f.uncertain {
                // 重放没拿到结果时保留原请求的重放 id，不会退成重新启动 / 重新发送。
                unconfirmed = UnconfirmedDispatch(identity: id, replay: f.replay ?? replay, expired: f.expired)
            }
            return .failed(why: f.why, canRetry: !f.uncertain, uncertain: f.uncertain)
        case .success(let receipt):
            if unconfirmed?.identity == id { unconfirmed = nil }
            return .sent(receipt)
        }
    }
}
