import Foundation

/// 智能过滤策略常量（使用 Google Gemini Decision 1 判定未读回复是否需要打扰主人）。
public enum SmartFilterPolicy {
    public static let model = "gemini-decision-1"
    public static let endpoint = URL(string: "https://generativelanguage.googleapis.com/v1beta/decisions")!
    /// 单次判定超时：3 秒；超时不重试，照常推送。
    public static let timeout: TimeInterval = 3
    /// 拿不准就推送：判为可过滤类别但置信度低于 0.7 时，仍然推送。
    public static let minFilterConfidence: Double = 0.7
    /// 面板「已过滤 N 条」入口里最多保留最近几条，方便主人抽查是否误判。
    public static let maxRecentFiltered = 20
}

/// Gemini Decisions API 选择题的 5 个判定类别。
public enum SmartFilterCategory: String, Codable, CaseIterable, Hashable, Sendable {
    case needsInfo = "needs_info"
    case needsDecision = "needs_decision"
    case readyForReview = "ready_for_review"
    case progressUpdate = "progress_update"
    case internalOrFyi = "internal_or_fyi"

    /// 给主人看的中文类别名。
    public var label: String {
        switch self {
        case .needsInfo: return "需要主人补充信息"
        case .needsDecision: return "需要主人拍板"
        case .readyForReview: return "交付完成待查看"
        case .progressUpdate: return "开工或进度通知"
        case .internalOrFyi: return "内部处理或纯告知"
        }
    }

    /// 传给 Gemini Decisions API `criteria` 的判定说明。
    public var criteriaDescription: String {
        switch self {
        case .needsInfo:
            return "机器人向主人提问、需要主人补充信息、确认前提条件或提供输入才能继续。"
        case .needsDecision:
            return "机器人提出多个方案或选项，需要主人做选择、拍板或确认方向。"
        case .readyForReview:
            return "机器人已经完成任务、交付成果或修改完毕，需要主人查看、测试或验收。"
        case .progressUpdate:
            return "机器人只是汇报开工、已派工人、正在执行或阶段进度，不需要主人现在回复或验收。"
        case .internalOrFyi:
            return "机器人处理内部交接（如收到工人汇报转交审查）、定时巡检一切正常或纯告知，不需要主人介入。"
        }
    }

    /// 前三类推送，后两类在置信度达标时过滤。
    public var isFilterable: Bool {
        switch self {
        case .progressUpdate, .internalOrFyi: return true
        case .needsInfo, .needsDecision, .readyForReview: return false
        }
    }

    /// 根据类别和置信度得出最终动作（拿不准就推送）。
    public func decision(confidence: Double) -> SmartFilterDecision {
        if isFilterable && confidence >= SmartFilterPolicy.minFilterConfidence {
            return .filter
        }
        return .notify
    }
}

/// 一条未读回复的最终过滤动作。
public enum SmartFilterDecision: String, Codable, Hashable, Sendable {
    case notify
    case filter
}

/// 发给 Gemini Decision 1 的输入内容（只包含对话标题、触发消息与最后回复原文）。
public struct SmartFilterInput: Hashable, Sendable {
    public var chatTitle: String?
    public var wakingPrompt: String?
    public var replyText: String

    public init(chatTitle: String? = nil, wakingPrompt: String? = nil, replyText: String) {
        self.chatTitle = chatTitle
        self.wakingPrompt = wakingPrompt
        self.replyText = replyText
    }

    public static func from(chat: UnreadChat) -> SmartFilterInput {
        let reply = chat.fullReply ?? chat.summary ?? "（无回复正文）"
        return SmartFilterInput(chatTitle: chat.chatTitle, wakingPrompt: chat.wakingPrompt, replyText: reply)
    }

    /// 组装为发给 Decisions API `input` 的纯文本。
    public var formattedInput: String {
        var sections: [String] = []
        if let title = chatTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            let friendly = title == "Home" ? "主对话" : title
            sections.append("对话标题：\(Self.clamp(friendly, max: 120))")
        }
        if let prompt = wakingPrompt?.trimmingCharacters(in: .whitespacesAndNewlines), !prompt.isEmpty {
            sections.append("触发本次回复的来信（仅供参考上下文）：\n\(Self.clamp(prompt, max: 600))")
        }
        let reply = replyText.trimmingCharacters(in: .whitespacesAndNewlines)
        sections.append("机器人最新回复（主要判断依据）：\n\(reply.isEmpty ? "（无回复正文）" : reply)")
        return sections.joined(separator: "\n\n")
    }

    private static func clamp(_ s: String, max: Int) -> String {
        guard s.count > max else { return s }
        return String(s.prefix(max)) + "…"
    }
}

/// 一次分类接口返回的判定结果。
public struct SmartFilterVerdict: Hashable, Sendable {
    public var category: SmartFilterCategory
    public var confidence: Double
    public var decision: SmartFilterDecision
    public var elapsed: TimeInterval

    public init(category: SmartFilterCategory, confidence: Double, elapsed: TimeInterval = 0) {
        self.category = category
        self.confidence = confidence
        self.decision = category.decision(confidence: confidence)
        self.elapsed = elapsed
    }
}

/// 被自动过滤掉的一条未读回复（供面板底部「已过滤 N 条」查看和点击跳转）。
public struct FilteredUnreadItem: Codable, Hashable, Sendable, Identifiable {
    public var id: String { "\(hostKey)|\(marker)" }
    public var hostKey: String
    public var botName: String
    public var sessionId: String
    public var marker: String
    public var summary: String
    public var category: SmartFilterCategory
    public var confidence: Double
    public var botId: String?
    public var filteredAt: Date

    public init(host: HostRef, botName: String, sessionId: String, marker: String,
                summary: String, category: SmartFilterCategory, confidence: Double,
                botId: String? = nil, filteredAt: Date = Date()) {
        self.hostKey = host.key
        self.botName = botName
        self.sessionId = sessionId
        self.marker = marker
        self.summary = summary
        self.category = category
        self.confidence = confidence
        self.botId = botId
        self.filteredAt = filteredAt
    }

    public var host: HostRef {
        if hostKey.hasPrefix("remote:") {
            return .remote(String(hostKey.dropFirst("remote:".count)))
        }
        return .local
    }

    public var jump: JumpTarget {
        .botChat(bot: botName, chatId: sessionId, host: host, botId: botId)
    }
}

/// 判定簿：按机器 + marker（会话 id@更新时间）记住每条未读回复的判定结果，重启后不重判。
/// 同时也记住最近被过滤的若干条，方便主人在面板里抽查误判并点跳原对话。
public struct SmartFilterBook: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public var decision: SmartFilterDecision
        public var category: SmartFilterCategory
        public var confidence: Double
        public var decidedAt: Date

        public init(decision: SmartFilterDecision, category: SmartFilterCategory,
                    confidence: Double, decidedAt: Date = Date()) {
            self.decision = decision
            self.category = category
            self.confidence = confidence
            self.decidedAt = decidedAt
        }
    }

    /// hostKey → (marker → Entry)
    public var entriesByHost: [String: [String: Entry]]
    /// 最近被过滤的条目（最新在前，上限 `SmartFilterPolicy.maxRecentFiltered`）。
    public var recentFiltered: [FilteredUnreadItem]

    public init(entriesByHost: [String: [String: Entry]] = [:], recentFiltered: [FilteredUnreadItem] = []) {
        self.entriesByHost = entriesByHost.filter { !$0.value.isEmpty }
        self.recentFiltered = Array(recentFiltered.prefix(SmartFilterPolicy.maxRecentFiltered))
    }

    public static func scopedKey(host: HostRef, marker: String) -> String {
        "\(host.key)|\(marker)"
    }

    public func entry(host: HostRef, marker: String) -> Entry? {
        entriesByHost[host.key]?[marker]
    }

    public func hasJudgment(host: HostRef, marker: String) -> Bool {
        entry(host: host, marker: marker) != nil
    }

    /// 全部被判为过滤的 marker 集合（供 PanelModel / ChangeDetector 隐藏与静音）。
    public var filteredMarkers: Set<String> {
        var set: Set<String> = []
        for map in entriesByHost.values {
            for (marker, e) in map where e.decision == .filter {
                set.insert(marker)
            }
        }
        return set
    }

    public func filteredMarkers(for host: HostRef) -> Set<String> {
        guard let map = entriesByHost[host.key] else { return [] }
        return Set(map.compactMap { $0.value.decision == .filter ? $0.key : nil })
    }

    /// 记录一次判定结果。
    public mutating func record(host: HostRef, botName: String, chat: UnreadChat,
                                verdict: SmartFilterVerdict, now: Date = Date()) {
        guard !chat.marker.isEmpty else { return }
        entriesByHost[host.key, default: [:]][chat.marker] = Entry(
            decision: verdict.decision,
            category: verdict.category,
            confidence: verdict.confidence,
            decidedAt: now
        )
        if verdict.decision == .filter {
            let summaryText = chat.summary
                ?? chat.fullReply.map { Summary.oneLine($0, max: 80) }
                ?? chat.chatTitle.map { Summary.oneLine($0, max: 80) }
                ?? "（无摘要）"
            let botId: String? = if case .botChat(_, _, _, let id, _) = chat.jump { id } else { nil }
            let item = FilteredUnreadItem(
                host: host, botName: botName, sessionId: chat.sessionId, marker: chat.marker,
                summary: summaryText, category: verdict.category, confidence: verdict.confidence,
                botId: botId, filteredAt: now
            )
            recentFiltered.removeAll { $0.id == item.id }
            recentFiltered.insert(item, at: 0)
            if recentFiltered.count > SmartFilterPolicy.maxRecentFiltered {
                recentFiltered = Array(recentFiltered.prefix(SmartFilterPolicy.maxRecentFiltered))
            }
        }
    }

    /// 完整读到某台机器时，清掉这台上已经不在任何未读里的旧判定（已在 Orca 读掉或来了新回复）；
    /// 没连上、读取中或没读全时不清理，也不动其它机器。最近过滤列表照常保留，并顺带补齐新拿到的 botId。
    public mutating func prune(host snap: HostSnapshot) {
        guard snap.reachable, !snap.isLoading, !snap.isStale else { return }
        let key = snap.host.key
        if var map = entriesByHost[key], !map.isEmpty {
            let active = Set(snap.bots.flatMap { $0.unreadChats.map(\.marker) })
            map = map.filter { active.contains($0.key) }
            entriesByHost[key] = map.isEmpty ? nil : map
        }
        // 顺带给最近过滤条目补齐 botId（如果记录时 bot list 还没拉到）。
        var botIds: [String: String] = [:]
        for bot in snap.bots {
            if case .botChat(_, _, _, let id?, _) = bot.jump { botIds[bot.name] = id }
        }
        if !botIds.isEmpty {
            for i in recentFiltered.indices where recentFiltered[i].hostKey == key && recentFiltered[i].botId == nil {
                if let id = botIds[recentFiltered[i].botName] {
                    recentFiltered[i].botId = id
                }
            }
        }
    }

    public func encodeData() -> Data? {
        try? JSONEncoder().encode(self)
    }

    public static func decodeData(_ data: Data) -> SmartFilterBook? {
        try? JSONDecoder().decode(SmartFilterBook.self, from: data)
    }
}
