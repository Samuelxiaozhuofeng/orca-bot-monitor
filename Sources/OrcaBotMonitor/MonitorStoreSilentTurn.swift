import Foundation
import OrcaMonitorCore

/// 系统类消息唤醒后的「本轮是否静默」检测状态（仅存内存，App 退出即丢；不落盘、不改已读记录格式）。
@MainActor
final class SilentTurnState {
    enum Verdict: Equatable {
        /// 本轮静默（无 assistant 消息、正文为空或正好是 NO_REPLY）：所有出口都不算未读。
        case silent
        /// 本轮说了正经话，或读取失败 / 超时 / 20 条内拿不准：照常算未读，且同一 marker 不再重查。
        case passThrough
    }

    /// 正在 `agent read` 中的条目：`host.key|marker` → `(host, marker)`。
    var inFlight: [String: (host: HostRef, marker: String)] = [:]
    /// 在途任务，用于机器断连 / 关闭 VPS / marker 消失时取消。
    var tasks: [String: Task<Void, Never>] = [:]
    /// 已有结论的条目：`host.key|marker` → `(host, marker, verdict)`。
    var verdicts: [String: (host: HostRef, marker: String, verdict: Verdict)] = [:]

    static func scopedKey(host: HostRef, marker: String) -> String {
        "\(host.key)|\(marker)"
    }
}

/// 系统类消息唤醒后的按需静默检测：
/// - 放在智能过滤之前，复用 `FullMessageReader`（每台机器同一时刻只飞一个、按 marker 缓存、失败不缓存）；
/// - 等结果期间借用 `ChangeDetector.pendingUnread` 与面板/岛的 `suppressedUnread` 暂扣，同步按住该轮「刚忙完」；
/// - 判为静默后所有出口（面板、岛、菜单栏圆点与数字、通知、提示音、智能过滤）都看不到；
/// - 主人亲口发出的对话完全不走这一步，零额外读取；面板关着、岛关着时照常生效。
extension MonitorStore {
    /// 收到一台机器完整快照后的未读准入流程：先静默检测，再智能过滤。
    func processUnreadGates(for snap: HostSnapshot) {
        pruneSilentTurnState(host: snap)
        scheduleSilentTurnChecks(for: snap)
        pruneSmartFilterState(host: snap)
        if smartFilter.isActive {
            scheduleSmartFilterChecks(for: snap)
        }
    }

    /// 机器断连时取消该机器的在途检测（保留已有静默结论以免恢复后重读同一条）。
    func cancelUnreadGates(for host: HostRef) {
        cancelSilentTurnTasks(for: host)
        cancelSmartFilterTasks(for: host)
    }

    /// 关闭「扫描 VPS」移除远程机器时，同时取消在途任务并清掉该远程机器的内存结论。
    func clearRemoteUnreadGates(for host: HostRef) {
        cancelSilentTurnTasks(for: host)
        let prefix = "\(host.key)|"
        for scoped in Array(silentTurn.verdicts.keys) where scoped.hasPrefix(prefix) {
            silentTurn.verdicts.removeValue(forKey: scoped)
        }
        cancelSmartFilterTasks(for: host)
    }

    func silentTurnPendingMarkers(for host: HostRef) -> Set<String> {
        Set(silentTurn.inFlight.values.compactMap { $0.host == host ? $0.marker : nil })
    }

    func silentTurnSilentMarkers(for host: HostRef) -> Set<String> {
        Set(silentTurn.verdicts.values.compactMap { ($0.host == host && $0.verdict == .silent) ? $0.marker : nil })
    }

    func silentTurnAllSuppressedMarkers() -> Set<String> {
        var set = Set<String>()
        for item in silentTurn.inFlight.values where !item.host.isRemote || scanVPS {
            set.insert(item.marker)
        }
        for item in silentTurn.verdicts.values where item.verdict == .silent && (!item.host.isRemote || scanVPS) {
            set.insert(item.marker)
        }
        return set
    }

    /// 该未读是否正在等静默检测结果，或已被判为静默（智能过滤必须跳过）。
    func isHeldOrSilencedBySilentTurn(host: HostRef, marker: String) -> Bool {
        let scoped = SilentTurnState.scopedKey(host: host, marker: marker)
        if silentTurn.inFlight[scoped] != nil { return true }
        return silentTurn.verdicts[scoped]?.verdict == .silent
    }

    func pruneSilentTurnState(host snap: HostSnapshot) {
        let prefix = "\(snap.host.key)|"
        let activeScoped = Set(snap.bots.flatMap { $0.unreadChats.map { prefix + $0.marker } })
        for (scoped, task) in silentTurn.tasks where scoped.hasPrefix(prefix) && !activeScoped.contains(scoped) {
            task.cancel()
            silentTurn.tasks.removeValue(forKey: scoped)
            silentTurn.inFlight.removeValue(forKey: scoped)
        }
        for scoped in Array(silentTurn.verdicts.keys) where scoped.hasPrefix(prefix) && !activeScoped.contains(scoped) {
            silentTurn.verdicts.removeValue(forKey: scoped)
        }
    }

    func cancelSilentTurnTasks(for host: HostRef) {
        let prefix = "\(host.key)|"
        for (scoped, task) in silentTurn.tasks where scoped.hasPrefix(prefix) {
            task.cancel()
            silentTurn.tasks.removeValue(forKey: scoped)
            silentTurn.inFlight.removeValue(forKey: scoped)
        }
    }

    func scheduleSilentTurnChecks(for snap: HostSnapshot) {
        let readMarkers = readUnread.markers
        let reader = preview.reader
        for bot in snap.bots {
            for chat in bot.unreadChats {
                guard !chat.marker.isEmpty else { continue }
                guard ChatPreview.isSystemMessage(chat.wakingPrompt) else { continue }
                if readMarkers.contains(chat.marker) { continue }
                let scoped = SilentTurnState.scopedKey(host: snap.host, marker: chat.marker)
                if silentTurn.verdicts[scoped] != nil || silentTurn.inFlight[scoped] != nil { continue }

                silentTurn.inFlight[scoped] = (host: snap.host, marker: chat.marker)
                let hostRef = snap.host
                let botName = bot.name
                let task = Task { [weak self] in
                    let status: TurnReplyStatus?
                    do {
                        status = try await reader.checkTurnReply(
                            sessionId: chat.sessionId, marker: chat.marker, host: hostRef
                        )
                    } catch {
                        status = nil
                    }
                    await MainActor.run {
                        self?.finishSilentTurnCheck(
                            scoped: scoped, host: hostRef, botName: botName, chat: chat, status: status
                        )
                    }
                }
                silentTurn.tasks[scoped] = task
            }
        }
    }

    private func finishSilentTurnCheck(
        scoped: String, host: HostRef, botName: String, chat: UnreadChat, status: TurnReplyStatus?
    ) {
        silentTurn.tasks.removeValue(forKey: scoped)
        let wasInFlight = silentTurn.inFlight.removeValue(forKey: scoped) != nil
        guard wasInFlight, !debugFrozen else { return }
        if host.isRemote && !scanVPS { return }

        // 读取返回时该 marker 可能已被主人读掉或换成了新 marker：不写回旧结论，也不再冒出来。
        guard let snap = hosts[host],
              snap.bots.contains(where: { b in b.unreadChats.contains(where: { $0.marker == chat.marker }) }) else {
            return
        }

        let verdict: SilentTurnState.Verdict
        switch status {
        case .silent:
            verdict = .silent
            AppLog.info("静默唤醒过滤「\(botName)」：本轮未发言，不算未读（\(chat.marker)）")
        case .spoken:
            verdict = .passThrough
        case .indeterminate:
            verdict = .passThrough
            AppLog.info("静默唤醒检测「\(botName)」：20 条内未见起点与回复，照常算未读（\(chat.marker)）")
        case nil:
            verdict = .passThrough
            AppLog.info("静默唤醒检测失败「\(botName)」：照常算未读（\(chat.marker)）")
        }
        silentTurn.verdicts[scoped] = (host: host, marker: chat.marker, verdict: verdict)

        // 通过静默检测且未被本机标为已读时，若智能过滤开启则无缝衔接进智能过滤（先暂扣再重算面板与通知）。
        if verdict == .passThrough,
           smartFilter.isActive,
           snap.reachable, !snap.isLoading, !snap.isStale {
            scheduleSmartFilterChecks(for: snap)
        }

        reapplyAfterUnreadGate(host: host)
    }

    /// 供单元测试等待在途的静默唤醒检测全部收口。
    func waitForSilentTurnIdle() async {
        while let task = silentTurn.tasks.values.first {
            await task.value
        }
    }
}
