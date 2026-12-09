import Foundation
import UserNotifications
import AppKit
import OrcaMonitorCore

/// 弹 macOS 系统通知；点通知跳到对应位置。
final class Notifier: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    private var center: UNUserNotificationCenter? {
        // 不在 .app 包里运行（比如命令行直接跑）时没有通知中心可用。
        Bundle.main.bundleIdentifier == nil ? nil : UNUserNotificationCenter.current()
    }

    /// 当前运行环境能不能访问系统通知中心（非 .app 包运行时为 false）。
    var isAvailable: Bool { center != nil }

    /// 系统是否允许本应用弹通知（nil = 还不知道）。
    var onPermission: (@Sendable (Bool) -> Void)?
    /// 启动时查完通知中心里现存的「稍后提醒」后回调（是否还有带事项的提醒）。
    var onInitialReminders: (@Sendable (Bool) -> Void)?
    /// 用户点了某条事项通知的「30 分钟后再提醒」并成功写入通知中心后回调。
    var onSnoozeItem: (@Sendable () -> Void)?
    /// 这类事件是否由应用自己的「提示音」接管声音；返回 true 时通知本身不带声音，避免叠着响两次。
    var shouldMuteSound: ((MonitorEvent.Kind) -> Bool)?
    /// 测试替身（生产环境为 nil，走真实系统通知中心）。
    var onPost: ((MonitorEvent) -> Void)?
    var onPostWithSound: ((MonitorEvent, Bool) -> Void)?
    var pendingLoader: ((@escaping ([(id: String, bot: String, keys: [String])]) -> Void) -> Void)?
    var pendingRemover: (([String]) -> Void)?
    /// 测试替身：记录通过通知中心排入的「稍后提醒」。
    var onScheduleSnooze: ((String, UNNotificationContent, TimeInterval) -> Void)?

    func setUp() {
        guard let center else { return }
        center.delegate = self
        // 先登记通用类别（只记在登记簿里，不写）；读到系统里原有的类别后合并，再一次性写入，然后才弹合并期间攒下的通知。
        _ = register(NotificationPlan.chat)
        center.getNotificationCategories { [weak self] existing in
            guard let self else { return }
            self.lock.lock()
            self.categories.merge(existing: existing.map { ($0.identifier, $0) })
            let all = Set(self.categories.values)
            let held = self.held
            self.held = []
            self.lock.unlock()
            center.setNotificationCategories(all)
            for req in held { self.add(req) }
        }
        center.requestAuthorization(options: [.alert, .sound]) { [weak self] granted, error in
            AppLog.info(granted ? "通知权限：已允许" : "通知权限未开：\(error.map { "\($0)" } ?? "用户未允许")")
            self?.onPermission?(granted)
        }
        // 启动时只查一次通知中心里有没有上次重启前留下的「稍后提醒」；没有的话之后平时就不必再查。
        center.getPendingNotificationRequests { [weak self] reqs in
            let hasItem = reqs.contains { r in
                guard let reply = NotificationReply.decode(r.content.userInfo) else { return false }
                return !(reply.itemKeys.isEmpty && reply.answerKey == nil)
            }
            self?.onInitialReminders?(hasItem)
        }
    }

    /// 重新查一次系统设置里的通知权限（用户可能刚去设置里打开）。
    func recheck() {
        center?.getNotificationSettings { [weak self] settings in
            let ok = settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
            self?.onPermission?(ok)
        }
    }

    static func openSystemSettings() {
        let id = Bundle.main.bundleIdentifier ?? ""
        let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)")!
        NSWorkspace.shared.open(url)
    }

    /// 点了通知上的按钮：选了某个选项 / 写了回复（answer 为要发的话）。
    var onReply: ((NotificationReply, String) -> Void)?
    /// 按需生成的按钮组合（每种组合一个类别）；系统要求先登记再弹。
    /// 每次登记都会整体替换系统里的类别，所以启动时先并入系统里已有的，超上限先进先出，通用类别永远保留。
    private var categories = CategoryBook<UNNotificationCategory>(cap: 30, keep: [Notifier.categoryId(NotificationPlan.chat)])
    private let lock = NSLock()
    /// 类别合并完成前要弹的通知，先攒着。
    private var held: [UNNotificationRequest] = []

    func post(_ event: MonitorEvent) {
        let withSound = !(shouldMuteSound?(event.kind) ?? false)
        onPost?(event)
        onPostWithSound?(event, withSound)
        guard center != nil else { return }
        let content = makeContent(for: event, withSound: withSound)
        let req = UNNotificationRequest(identifier: event.key, content: content, trigger: nil)
        lock.lock()
        if !categories.merged {
            held.append(req)
            lock.unlock()
            return
        }
        lock.unlock()
        add(req)
    }

    /// 构造通知内容（独立出来方便单测直接核对是否带系统提示音）。
    func makeContent(for event: MonitorEvent, withSound: Bool) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = event.title
        content.body = event.body
        content.sound = withSound ? .default : nil
        var info: [String: String] = JumpCodec.encode(event.jump)
        if let r = event.reply, !event.buttons.isEmpty {
            info.merge(r.encode()) { a, _ in a }
            content.categoryIdentifier = register(event.buttons)
        }
        content.userInfo = info
        return content
    }

    private func add(_ req: UNNotificationRequest) {
        center?.add(req) { error in
            if let error { AppLog.info("通知没发出去：\(error)") }
        }
    }

    /// 一条不响铃的小通知（告诉主人通知上的回复发出去了没有）。
    func postNote(title: String, body: String, jump: JumpTarget = .appOnly) {
        guard let center else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.userInfo = JumpCodec.encode(jump)
        center.add(UNNotificationRequest(identifier: "note:\(UUID().uuidString)", content: content, trigger: nil))
    }

    /// 登记这一组按钮，返回类别名。
    private func register(_ buttons: [NotificationButton]) -> String {
        let actions: [UNNotificationAction] = buttons.map { b in
            switch b {
            case .option(let i, let title): return UNNotificationAction(identifier: "opt.\(i)", title: title, options: [])
            case .reply(let title):
                return UNTextInputNotificationAction(identifier: "reply", title: title, options: [],
                                                     textInputButtonTitle: "发送", textInputPlaceholder: "写下你的回复…")
            case .open: return UNNotificationAction(identifier: "open", title: "在 Orca 里打开", options: [.foreground])
            case .snooze: return UNNotificationAction(identifier: "snooze", title: "30 分钟后再提醒", options: [])
            }
        }
        let id = Self.categoryId(buttons)
        lock.lock()
        let isNew = categories.add(id, UNNotificationCategory(identifier: id, actions: actions, intentIdentifiers: [], options: []))
        let all = Set(categories.values)
        lock.unlock()
        if isNew { center?.setNotificationCategories(all) }
        return id
    }

    /// 类别名由按钮组合决定（同样的按钮每次同名，重启后旧通知也认得）。
    static func categoryId(_ buttons: [NotificationButton]) -> String {
        "c." + buttons.map { b -> String in
            switch b {
            case .option(let i, let title): return "opt.\(i):\(title)"
            case .reply(let title): return "reply:\(title)"
            case .open: return "open"
            case .snooze: return "snooze"
            }
        }.joined(separator: "|")
    }

    /// 通知中心里还没弹的「稍后提醒」，各自属于哪些问题。完成回调在主线程。
    func pendingReminders(_ done: @escaping ([(id: String, bot: String, keys: [String])]) -> Void) {
        if let loader = pendingLoader { loader(done); return }
        guard let center else { return }
        center.getPendingNotificationRequests { reqs in
            let list = reqs.compactMap { r -> (id: String, bot: String, keys: [String])? in
                guard let reply = NotificationReply.decode(r.content.userInfo) else { return nil }
                let keys = reply.itemKeys.isEmpty ? [reply.answerKey].compactMap { $0 } : reply.itemKeys
                return (r.identifier, reply.target.botName, keys)
            }
            DispatchQueue.main.async { done(list) }
        }
    }

    func removePending(ids: [String]) {
        if let remover = pendingRemover { remover(ids); return }
        center?.removePendingNotificationRequests(withIdentifiers: ids)
        AppLog.info("撤掉 \(ids.count) 条已不需要的稍后提醒")
    }

    /// 有问题答掉了：撤掉涉及的问题已全部答过的「稍后提醒」（answered 为至今发出过的全部问题）。
    func removeReminders(for answered: Set<String>) {
        pendingReminders { [weak self] list in
            let ids = NotificationAnswer.remindersToDrop(pending: list, answered: answered)
            if !ids.isEmpty { self?.removePending(ids: ids) }
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        let hasSound = notification.request.content.sound != nil
        completionHandler(hasSound ? [.banner, .sound] : [.banner])
    }

    /// 排一条稍后提醒（默认 30 分钟后）：通知上的按钮与刘海动态岛拍板卡共用。
    func scheduleSnooze(identifier: String, content: UNNotificationContent, hasItemKeys: Bool, delay: TimeInterval = 30 * 60) {
        onScheduleSnooze?(identifier, content, delay)
        guard let center else {
            if hasItemKeys { onSnoozeItem?() }
            return
        }
        let again = UNNotificationRequest(
            identifier: identifier + "#later\(Int(Date().timeIntervalSince1970))",
            content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: max(1, delay), repeats: false)
        )
        center.add(again) { [weak self] error in
            if error == nil && hasItemKeys { self?.onSnoozeItem?() }
        }
        AppLog.info("通知：\(max(1, Int(delay / 60))) 分钟后再提醒")
    }

    /// 刘海动态岛拍板卡点「30 分钟后再提醒」：按同样格式排一条系统通知（到点弹出、答完自动撤掉）。
    func snoozeNeedsYou(_ item: NeedsYouItem, delay: TimeInterval = 30 * 60) {
        let tag = item.host.isRemote ? "（VPS）" : ""
        let content = UNMutableNotificationContent()
        content.title = "「\(item.botName)」\(tag)等你拍板"
        content.body = item.summary ?? item.title
        let withSound = !(shouldMuteSound?(.needsYou) ?? false)
        content.sound = withSound ? .default : nil
        var info: [String: String] = JumpCodec.encode(item.jump)
        let buttons = NotificationPlan.needsYou(item)
        if !buttons.isEmpty {
            info.merge(NotificationReply.forItem(item).encode()) { a, _ in a }
            content.categoryIdentifier = register(buttons)
        }
        content.userInfo = info
        scheduleSnooze(identifier: "needs:\(item.host.key):\(item.questionKey)", content: content, hasItemKeys: true, delay: delay)
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let content = response.notification.request.content
        let info = content.userInfo
        let action = response.actionIdentifier
        let reply = NotificationReply.decode(info)
        switch action {
        case "snooze":
            let hasItemKeys = reply.map { !($0.itemKeys.isEmpty && $0.answerKey == nil) } ?? false
            scheduleSnooze(identifier: response.notification.request.identifier, content: content, hasItemKeys: hasItemKeys)
        case "reply":
            if let reply, let text = (response as? UNTextInputNotificationResponse)?.userText,
               !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                onReply?(reply, text)
            }
        case let a where a.hasPrefix("opt."):
            if let reply, let i = Int(a.dropFirst(4)), reply.options.indices.contains(i) {
                onReply?(reply, reply.options[i])
            }
        default:
            // 点通知本身或「在 Orca 里打开」
            let target = JumpCodec.decode(info)
            Task.detached { await Navigator.jump(target) }
        }
        completionHandler()
    }
}

/// 把跳转目标塞进通知的 userInfo。
enum JumpCodec {
    static func encode(_ t: JumpTarget) -> [String: String] {
        func host(_ h: HostRef) -> String { h.environmentArg ?? "" }
        switch t {
        case .botChat(let bot, let chat, let h, let id, let item):
            return ["kind": "chat", "bot": bot, "chat": chat, "env": host(h), "botId": id ?? "",
                    "item": item.map(String.init) ?? ""]
        case .worktree(let id, let h): return ["kind": "worktree", "id": id, "env": host(h)]
        case .appOnly: return ["kind": "app"]
        }
    }

    static func decode(_ info: [AnyHashable: Any]) -> JumpTarget {
        let s = { (k: String) in info[k] as? String ?? "" }
        let host: HostRef = s("env").isEmpty ? .local : .remote(s("env"))
        switch s("kind") {
        case "chat": return .botChat(bot: s("bot"), chatId: s("chat"), host: host,
                                     botId: s("botId").isEmpty ? nil : s("botId"), itemNumber: Int(s("item")))
        case "worktree": return .worktree(id: s("id"), host: host)
        default: return .appOnly
        }
    }
}

/// 通知按钮类别的登记簿：保留系统里已有的；自定义类别超过上限时先进先出淘汰最旧的，keep 里的永远保留。
struct CategoryBook<T> {
    let cap: Int
    let keep: Set<String>
    private(set) var ids: [String] = []
    private var items: [String: T] = [:]
    /// 已经并入系统里原有的类别。这之前不能写（系统的写入是整体替换，会把原有的冲掉）。
    private(set) var merged = false

    init(cap: Int, keep: Set<String>) { self.cap = cap; self.keep = keep }

    var values: [T] { ids.compactMap { items[$0] } }

    /// 登记一个。返回「现在要不要把全部类别写给系统」：新的、且已并入原有类别时才要写；合并前登记的先攒着，合并时一起写。
    @discardableResult
    mutating func add(_ id: String, _ value: T) -> Bool {
        guard items[id] == nil else { return false }
        ids.append(id)
        items[id] = value
        trim()
        return merged
    }

    /// 并入系统里已有的类别：算作更早登记的，本进程已登记的不覆盖。
    mutating func merge(existing: [(String, T)]) {
        let fresh = existing.filter { items[$0.0] == nil }
        for (id, v) in fresh { items[id] = v }
        ids = fresh.map(\.0) + ids
        merged = true
        trim()
    }

    private mutating func trim() {
        while ids.filter({ !keep.contains($0) }).count > cap, let oldest = ids.first(where: { !keep.contains($0) }) {
            ids.removeAll { $0 == oldest }
            items[oldest] = nil
        }
    }
}

/// 决定「这一轮要不要去问通知中心有没有过期的稍后提醒」：
/// 只有手里有（或启动尚未核实完）带事项的「稍后提醒」、且待拍板事项集合相对上次核对有变化时才查，
/// 避免平时根本没有稍后提醒、或事项没变时每轮都跨进程查通知中心。
struct ReminderCheckGate: Equatable {
    struct Snapshot: Equatable {
        var openKeys: Set<String>
        var loadedHosts: Set<String>
        var staleBots: Set<String>
    }

    private(set) var hasReminders: Bool
    private(set) var lastChecked: Snapshot?
    /// 每次新记入稍后提醒就加一，防止更早发起的异步核对回调把新提醒覆盖成「没有」。
    private(set) var version: Int = 0

    init(hasReminders: Bool = false) { self.hasReminders = hasReminders }

    /// 用户点了事项通知的「30 分钟后再提醒」。
    mutating func recordSnooze() {
        version += 1
        hasReminders = true
        lastChecked = nil
    }

    /// 启动时核对完系统里现存的待发提醒（token 为发起核对前的 version）。
    mutating func finishInitialCheck(hasReminders: Bool, token: Int) {
        guard token == version else { return }
        self.hasReminders = hasReminders
        if !hasReminders { lastChecked = nil }
    }

    /// 这一轮要不要查通知中心；需要查时返回 token 并记下本次事项快照，不用查返回 nil。
    mutating func beginCheck(for snapshot: Snapshot) -> Int? {
        guard hasReminders, lastChecked != snapshot else { return nil }
        lastChecked = snapshot
        return version
    }

    /// 核对并撤掉过期项后，按通知中心里剩余的事项提醒数量更新状态。
    mutating func finishCheck(remainingItemReminders: Int, token: Int) {
        guard token == version else { return }
        if remainingItemReminders == 0 {
            hasReminders = false
            lastChecked = nil
        }
    }
}
