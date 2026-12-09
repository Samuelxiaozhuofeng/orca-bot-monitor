import Foundation
import OrcaMonitorCore

/// 智能过滤在 MonitorStore 里的调度与状态收口：
/// - 只有「开关打开且已填好钥匙」才生效，否则完全保持原有行为；
/// - 每个（机器 + marker）最多判一次：已判过的持久化在判定簿里，重启不重判；在途不重发；失败不重试；
/// - 判定未返回前先按住（不弹通知、不进卡片、不计入菜单栏数字），返回后再更新面板、菜单栏与通知；
/// - 面板关着时判定返回同样遵守「不向隐藏面板发 objectWillChange」的省电红线。
extension MonitorStore {
    func pendingUnreadMarkers(for host: HostRef) -> Set<String> {
        var set = silentTurnPendingMarkers(for: host)
        if smartFilter.isActive {
            for item in smartFilterInFlight.values where item.host == host {
                set.insert(item.marker)
            }
        }
        return set
    }

    func filteredUnreadMarkers(for host: HostRef) -> Set<String> {
        var set = silentTurnSilentMarkers(for: host)
        if let read = readUnread.byHost[host.key] {
            set.formUnion(read)
        }
        if smartFilter.isActive {
            set.formUnion(smartFilterBook.filteredMarkers(for: host))
        }
        return set
    }

    func allSuppressedUnreadMarkers() -> Set<String> {
        var set = silentTurnAllSuppressedMarkers()
        if smartFilter.isActive {
            set.formUnion(smartFilterBook.filteredMarkers)
            for item in smartFilterInFlight.values {
                set.insert(item.marker)
            }
        }
        return set
    }

    func visibleFilteredItems() -> [FilteredUnreadItem] {
        if debugFrozen { return smartFilterBook.recentFiltered }
        guard smartFilter.isActive else { return [] }
        return smartFilterBook.recentFiltered.filter { !$0.host.isRemote || scanVPS }
    }

    func pruneSmartFilterState(host snap: HostSnapshot) {
        smartFilterBook.prune(host: snap)
        let prefix = "\(snap.host.key)|"
        let activeScoped = Set(snap.bots.flatMap { $0.unreadChats.map { prefix + $0.marker } })
        smartFilterFailed = smartFilterFailed.filter { !$0.hasPrefix(prefix) || activeScoped.contains($0) }
    }

    func cancelSmartFilterTasks(for host: HostRef) {
        let prefix = "\(host.key)|"
        for (scoped, task) in smartFilterTasks where scoped.hasPrefix(prefix) {
            task.cancel()
            smartFilterTasks.removeValue(forKey: scoped)
            smartFilterInFlight.removeValue(forKey: scoped)
        }
    }

    func cancelAllSmartFilterTasks() {
        for task in smartFilterTasks.values { task.cancel() }
        smartFilterTasks.removeAll()
        smartFilterInFlight.removeAll()
    }

    /// 扫描一台机器上还没判过的未读聊天，异步调 Gemini Decision 1 各判一次。
    func scheduleSmartFilterChecks(for snap: HostSnapshot) {
        guard let apiKey = smartFilter.apiKeyForRequest else { return }
        let readMarkers = readUnread.markers
        for bot in snap.bots {
            for chat in bot.unreadChats {
                guard !chat.marker.isEmpty else { continue }
                if readMarkers.contains(chat.marker) { continue }
                if isHeldOrSilencedBySilentTurn(host: snap.host, marker: chat.marker) { continue }
                if smartFilterBook.hasJudgment(host: snap.host, marker: chat.marker) { continue }
                let scoped = SmartFilterBook.scopedKey(host: snap.host, marker: chat.marker)
                if smartFilterFailed.contains(scoped) || smartFilterInFlight[scoped] != nil { continue }

                smartFilterInFlight[scoped] = (host: snap.host, marker: chat.marker)
                let input = SmartFilterInput.from(chat: chat)
                let classifier = smartClassifier
                let hostRef = snap.host
                let botName = bot.name
                let task = Task { [weak self] in
                    let result: Result<SmartFilterVerdict, Error>
                    do {
                        let verdict = try await classifier.classify(input, apiKey: apiKey)
                        result = .success(verdict)
                    } catch {
                        result = .failure(error)
                    }
                    await MainActor.run {
                        self?.finishSmartFilterCheck(
                            scoped: scoped, host: hostRef, botName: botName, chat: chat, result: result
                        )
                    }
                }
                smartFilterTasks[scoped] = task
            }
        }
    }

    private func finishSmartFilterCheck(
        scoped: String, host: HostRef, botName: String, chat: UnreadChat,
        result: Result<SmartFilterVerdict, Error>
    ) {
        smartFilterTasks.removeValue(forKey: scoped)
        let wasInFlight = smartFilterInFlight.removeValue(forKey: scoped) != nil
        guard wasInFlight, !debugFrozen, smartFilter.isActive else { return }

        switch result {
        case .success(let verdict):
            smartFilterBook.record(host: host, botName: botName, chat: chat, verdict: verdict)
            if verdict.decision == .filter {
                readUnread.markRead(host: host, markers: [chat.marker])
            }
            let ms = Int((verdict.elapsed * 1000).rounded())
            let action = verdict.decision == .filter ? "自动收起" : "推送"
            AppLog.info("智能过滤「\(botName)」：\(verdict.category.label)（置信度 \(String(format: "%.2f", verdict.confidence))，\(ms)ms）→ \(action)")
        case .failure(let error):
            // 失败不重试，照常推送，同时把错误原文和时间记到设置里。
            smartFilterFailed.insert(scoped)
            let msg = error.localizedDescription
            smartFilter.recordAPIError(msg)
            AppLog.info("智能过滤失败（照常推送）「\(botName)」：\(msg)")
        }

        reapplyAfterUnreadGate(host: host)
    }

    func reapplyAfterUnreadGate(host: HostRef) {
        rebuildPanel()
        guard let snap = hosts[host], snap.reachable, !snap.isLoading, !snap.isStale else { return }
        if host.isRemote && !scanVPS { return }
        let events = detector.process(
            host: snap,
            pendingUnread: pendingUnreadMarkers(for: host),
            filteredUnread: filteredUnreadMarkers(for: host)
        )
        deliverEvents(events)
    }

    /// 主人切换智能过滤开关、保存或清除钥匙时调用。
    func handleSmartFilterStateChange() {
        guard !debugFrozen else { return }
        if smartFilter.isActive {
            for host in hostOrder {
                guard let snap = hosts[host], snap.reachable, !snap.isLoading, !snap.isStale else { continue }
                if host.isRemote && !scanVPS { continue }
                scheduleSmartFilterChecks(for: snap)
            }
            rebuildPanel()
        } else {
            let hadPending = !smartFilterInFlight.isEmpty
            cancelAllSmartFilterTasks()
            rebuildPanel()
            // 若关闭开关前有在途未读被按住，立刻放行通知判断（已判为过滤的已在 detector 已见集合里，不会补弹）。
            if hadPending {
                for host in hostOrder {
                    guard let snap = hosts[host], snap.reachable, !snap.isLoading, !snap.isStale else { continue }
                    if host.isRemote && !scanVPS { continue }
                    let events = detector.process(
                        host: snap,
                        pendingUnread: pendingUnreadMarkers(for: host),
                        filteredUnread: filteredUnreadMarkers(for: host)
                    )
                    deliverEvents(events)
                }
            }
        }
    }

    /// 供单元测试等待在途的智能过滤请求全部收口。
    func waitForSmartFilterIdle() async {
        while let task = smartFilterTasks.values.first {
            await task.value
        }
    }

    /// 调试摆拍：注入若干条示例过滤记录（仅用于 `--debug-filtered` 背后截图）。
    func debugSeedFiltered(_ items: [FilteredUnreadItem]) {
        smartFilterBook = SmartFilterBook(recentFiltered: items)
        rebuildPanel()
    }
}
