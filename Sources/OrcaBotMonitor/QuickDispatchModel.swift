import Foundation
import OrcaMonitorCore

/// 快速派活（收起式，主人已拍板）：平时只有「机器人 ▾ / 对话 ▾」一行和输入框；
/// 只有「＋新对话」能挑这次用哪个模型（真换大脑）。键位见 handle。
@MainActor
final class QuickDispatchModel: ObservableObject {
    /// 展开着的下拉列表：机器人列表 / 对话列表。
    enum Menu: Equatable { case bot, destination }

    /// 发完给主人看的：发给了谁的哪个对话、谁来干、点一下去哪。id 让自动收起只认自己这一条。
    struct Sent: Equatable {
        var id: Int
        var bot: String
        var destination: String
        var note: String?
        var text: String
        var open: JumpTarget
        /// 开新对话的回执不对劲（退成终端 / 开场白没送到）：如实说，不说成「已发到新对话」。
        var warning: LaunchWarning?
        var summary: String {
            switch warning {
            case .terminal?: return "在 \(bot) 的主页开出来的是终端、不是对话，去 Orca 看一眼"
            case .promptNotDelivered?: return "给 \(bot) 开了新对话，但回执没说开场白送到了，去 Orca 看一眼"
            case nil: return "已发给 \(bot) › \(destination)" + (note.map { "（\($0)）" } ?? "")
            }
        }
    }

    /// 每个状态都记着实际发给了哪个 bot（不读当前选中项）。canRetry = 提示「按回车重试」是安全的。
    enum Phase: Equatable {
        case editing, sending(bot: String), sent(Sent), failed(bot: String, why: String, canRetry: Bool, uncertain: Bool = false)
    }

    /// VPS 上按 ⌘↵：如实说回车会发到哪（当前选的目的地）。
    static func vpsNoNewChat(_ dest: DispatchDestination) -> String {
        "VPS 上的机器人暂时不能开新对话，这句没有发出；按回车会发到「\(dest.shortLabel)」"
    }
    static let unconfirmedBlocked = "上一次这句可能已经发出去了（没拿到 Orca 的确认），先去 Orca 看一眼；确实没有的话改一下这句话再发"
    private static let lastKey = "quickDispatchLastBot"

    @Published private(set) var bots: [BotStatus] = []
    @Published private(set) var selected = 0
    @Published private(set) var menu: Menu?
    @Published private(set) var destinationIndex = 0
    /// 「＋新对话」由谁来当这个 bot；只在目的地是新对话时有意义，离开新对话就回到「它自己」。
    @Published private(set) var helper: DispatchHelper = .itself
    /// 当前 bot 的对话一览（异步加载；没到或失败时为 nil，只是没有「接着聊」）。
    @Published private(set) var chats: ChatList?
    @Published var text = ""
    /// 输入框当前是否因超宽自动折成多行（由输入框排版更新，不触发重绘）。
    var inputWrapped = false
    /// 输入框内容是否占了多行（含手动换行或自动折行）；多行且列表收起时 ↑↓ 留给光标移动。
    var isInputMultiline: Bool { text.contains("\n") || inputWrapped }
    @Published private(set) var phase: Phase = .editing
    /// 每次重新打开（且没有在途发送）加一；迟到的回调只认自己那一次。
    private(set) var generation = 0
    /// 加一就让输入框重新拿到焦点：每次打开、每次发送结束（成功或失败）。
    @Published private(set) var focusRequest = 0
    /// 读某个 bot 的对话一览（App 里接 `bot chats`，测试里换成假的）。
    var chatLoader: ((BotStatus) async -> ChatList?)?
    /// 展开列表最多多高（按屏幕可用高度算，超过就滚动）；呼出面板时由小窗设置。
    @Published var listMaxHeight: CGFloat = 320
    /// 发完提示停留多久后自动收起小窗；只收起属于自己的那条提示。
    var autoCloseDelay: TimeInterval = 5
    var onAutoClose: (() -> Void)?
    /// 每次换 bot 加一；晚到的对话一览只认最新那一次，免得显示到别的 bot 头上。
    private var chatRequest = 0
    private var sentSerial = 0
    /// 上一次写了却没确认的那条请求（跨重新打开面板保留，App 退出即丢）。
    private(set) var unconfirmed: UnconfirmedDispatch?
    /// 主人动过面板（按键、打字、点选）就加一；发完后 5 秒内动过就不自动关面板。
    private var activity = 0
    private let defaults: UserDefaults
    /// 从浮卡点「回复」预选的那段对话（对话一览到达前先占位，到达后合并进主对话或最近对话）。
    private var pinnedChat: (id: String, title: String)?
    private var pinnedBotId: String?
    private var userChangedDestination = false

    /// 默认选中「＋新对话」（应用里开着；老测试按「默认主对话」写的，不传就是关）。
    let preferNewChat: Bool

    init(defaults: UserDefaults = .standard, preferNewChat: Bool = false) {
        self.defaults = defaults; self.preferNewChat = preferNewChat
    }

    /// 排序：上次派过活的在最前，其余本机按最近活动、远程在后。传了 `preselect` 时直接选中该机器人与对话；
    /// 无预选但还有未发出草稿时，按机器人编号保持关掉前选中的机器人、对话与模型不变。
    func load(_ all: [BotStatus], preselect: QuickDispatchPreselect? = nil) {
        focusRequest += 1
        // 上一条还在发：保持「正在发」的样子，不重置、不能再发，免得同一件事发两条、回执串到新输入上。
        if isSending { return }
        generation += 1
        let prevBot = current
        let prevDest = destination
        let prevHelper = helper
        let hasDraft = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        var list = sortedBots(all)
        var targetIndex = 0
        if let p = preselect {
            if let i = list.firstIndex(where: { $0.name == p.botName && $0.host == p.host }) {
                targetIndex = i
            } else {
                list.append(BotStatus(name: p.botName, host: p.host))
                targetIndex = list.count - 1
            }
        }
        bots = list
        // 误关不丢字：只保留未发出的草稿，只在发送成功时清空。
        phase = .editing
        if preselect == nil, hasDraft, let prevBot,
           let keptIndex = list.firstIndex(where: { $0.id == prevBot.id }) {
            restoreDraftSelection(at: keptIndex, destination: prevDest, helper: prevHelper)
            return
        }
        pickBot(targetIndex, force: true)
        if let p = preselect {
            applyPreselect(p)
        }
    }

    private func applyPreselect(_ p: QuickDispatchPreselect) {
        guard let bot = current else { return }
        userChangedDestination = false
        if let sid = p.sessionId, !sid.isEmpty {
            pinnedChat = (sid, p.fallbackTitle)
            pinnedBotId = bot.id
            destinationIndex = destinations.firstIndex {
                if case .chat(let id, _) = $0 { return id == sid }
                return false
            } ?? 0
        } else {
            pinnedChat = nil
            pinnedBotId = nil
            destinationIndex = 0 // 主对话
        }
    }

    /// 小窗开着时后台有新数据到：只原地更新已有 bot 的状态并追加新出现的 bot，不把列表里已有的 bot 删掉
    /// （避免 VPS 临时失联时悄悄改选别的 bot 导致回车发错对象；下次重新呼出小窗再按最新列表重排）。
    func refreshBots(_ all: [BotStatus]) {
        guard !isSending else { return }
        if bots.isEmpty {
            guard !all.isEmpty else { return }
            bots = sortedBots(all)
            pickBot(0, force: true)
            return
        }
        let byId = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
        let existingIds = Set(bots.map(\.id))
        let kept = bots.map { byId[$0.id] ?? $0 }
        let added = sortedBots(all.filter { !existingIds.contains($0.id) })
        let nextBots = kept + added
        guard nextBots != bots else { return }
        bots = nextBots
        if !destinations.indices.contains(destinationIndex) { setDestination(0) }
    }

    private func sortedBots(_ all: [BotStatus]) -> [BotStatus] {
        let last = defaults.string(forKey: Self.lastKey)
        return all.sorted { a, b in
            if (a.id == last) != (b.id == last) { return a.id == last }
            if a.host.isRemote != b.host.isRemote { return !a.host.isRemote }
            return (a.lastActivity ?? .distantPast) > (b.lastActivity ?? .distantPast)
        }
    }

    /// 面板已经在屏上、只是没拿着焦点：把焦点要回输入框，不清掉打了一半的话。
    func requestFocus() { focusRequest += 1 }

    var current: BotStatus? { bots.indices.contains(selected) ? bots[selected] : nil }
    var isSending: Bool { if case .sending = phase { return true }; return false }

    /// 当前 bot 可选的目的地：主对话、（本机且知道主页时）新对话，加上对话一览到了之后的「接着聊」。
    var destinations: [DispatchDestination] {
        var list: [DispatchDestination] = [.home] + (current?.canStartNewChat == true ? [.newChat] : [])
        let recent = chats?.recent ?? []
        if let pin = pinnedChat, current?.id == pinnedBotId,
           chats?.homeId != pin.id, !recent.contains(where: { $0.id == pin.id }) {
            list.append(.chat(id: pin.id, title: pin.title))
        }
        return list + recent.map { .chat(id: $0.id, title: $0.title) }
    }

    /// 默认目的地：能开新对话就是「＋新对话」（主人 2026-12-07 改），否则主对话。
    var defaultDestinationIndex: Int { preferNewChat ? (destinations.firstIndex(of: .newChat) ?? 0) : 0 }

    var destination: DispatchDestination {
        destinations.indices.contains(destinationIndex) ? destinations[destinationIndex] : .home
    }

    /// 主对话在忙、又要发到主对话时的提示。只有对话一览到了、确认主对话本身在忙才提示（没到或失败都不提示）。
    var busyHint: String? {
        guard let bot = current, destination == .home, let id = chats?.homeId,
              bot.workingChatIds.contains(id) else { return nil }
        let doing = chats?.homeAsked ?? bot.workingTitles.first
        let what = doing.map { "「\(Summary.oneLine($0, max: 30))」" } ?? ""
        let alt = bot.canStartNewChat ? "⌘↵ 可直接开新对话。" : ""
        return "主对话正在忙\(what)，现在发会排队。\(alt)"
    }

    /// 顶部和对话列表里「用 <模型>」那段。
    var modelLabel: String { helper.modelName ?? "它自己" }

    /// 对话列表里第 i 行的短预览：只有当前选中的那一行有，「＋新对话」没有，两样都没有也没有。
    func preview(at i: Int) -> ChatPreview? {
        guard i == destinationIndex, destinations.indices.contains(i) else { return nil }
        return chats?.chat(for: destinations[i])?.preview
    }

    /// 输入框下面那行提示：只在需要时出现。优先级：发送失败 / 已发出（另外显示）> 主对话在忙 > 列表收起时「它上次回：…」> 新对话模型说明 / VPS 限制。
    var hint: String? {
        guard let bot = current else { return nil }
        if let busy = busyHint { return busy }
        if menu == nil, let said = chats?.chat(for: destination)?.preview?.it { return "它上次回：\(said)" }
        if destination == .newChat, let m = helper.modelName {
            return "这段新对话直接由 \(m) 来当「\(bot.name)」，照旧读它的身份和规矩。"
        }
        if bot.host.isRemote, destination == .home { return "VPS 上的机器人暂时只能发到主对话或已有对话。" }
        return nil
    }

    /// 选第 i 个机器人（⌥数字、点机器人列表）。
    func select(_ i: Int) {
        noteActivity()
        guard !isSending else { return }
        pickBot(i)
    }

    /// 点对话列表里的某一行：选到哪就是哪；选「＋新对话」时列表留着，方便接着 ←→ 挑模型。
    func pickDestination(_ i: Int) {
        noteActivity()
        guard !isSending, destinations.indices.contains(i) else { return }
        setDestination(i)
        if destination != .newChat { menu = nil }
    }

    /// 点顶部的「机器人 ▾」/「对话 ▾」：展开或收起那个列表。
    func toggleMenu(_ m: Menu) {
        noteActivity()
        guard !isSending else { return }
        menu = menu == m ? nil : m
    }

    /// 换「＋新对话」用的模型（首尾相接）；只在目的地是新对话时有效。
    func cycleModel(_ step: Int) {
        guard !isSending, destination == .newChat else { return }
        let all = DispatchHelper.allCases
        helper = all[wrap((all.firstIndex(of: helper) ?? 0) + step, all.count)]
        clearNotice()
    }

    /// 换机器人（首尾相接）：目的地回到默认、模型回到它自己、列表收起，已写的字保留。
    func cycleBot(_ step: Int) {
        guard !isSending, !bots.isEmpty else { return }
        pickBot(wrap(selected + step, bots.count))
    }

    /// 键位（主人已拍板，见 AGENTS.md）：
    /// - ←→：对话列表开着且选中「＋新对话」时挑模型；否则输入框空着时换机器人，有字时留给光标。
    /// - Tab / ⇧Tab 任何时候换机器人；⌥数字直达第 N 个。
    /// - ↑↓：机器人列表开着时在里面移动；对话列表开着时切换对话；列表关着时若输入为多行则留给光标上下移动，否则换对话（↓ 展开并移到下一项，↑ 只展开）。
    /// - ↵：列表开着只收起列表；关着才发出。⌘↵ 任何时候直接开新对话发出。
    /// - Esc：列表开着先收列表，否则关面板。
    func handle(_ key: QuickKey) -> QuickKeyResult {
        noteActivity()
        if isSending {
            switch key {
            case .escape: return .close
            case .enter, .commandEnter: return .handled
            default: return text.isEmpty ? .handled : .passThrough
            }
        }
        switch key {
        case .left, .right:
            let step = key == .left ? -1 : 1
            if menu == .destination, destination == .newChat { cycleModel(step); return .handled }
            guard text.isEmpty else { return .passThrough }
            cycleBot(step)
        case .tab(let back): cycleBot(back ? -1 : 1)
        case .option(let n): select(n - 1)
        case .up, .down:
            let step = key == .up ? -1 : 1
            if menu == .bot {
                cycleBot(step)
                menu = .bot
            } else if menu == .destination {
                setDestination(wrap(destinationIndex + step, destinations.count))
            } else if isInputMultiline {
                return .passThrough
            } else {
                menu = .destination
                if key == .down { setDestination(wrap(destinationIndex + 1, destinations.count)) }
                clearNotice()
            }
        case .enter:
            if menu != nil { menu = nil; return .handled }
            return .submit(forceNew: false)
        case .commandEnter:
            menu = nil
            return .submit(forceNew: true)
        case .escape:
            if menu != nil { menu = nil; return .handled }
            return .close
        }
        return .handled
    }

    /// 打字了：列表收起，「已发给…」的提示让位给新的一句。
    func edited() {
        guard !text.isEmpty else { return }
        noteActivity()
        menu = nil
        clearNotice()
    }

    /// 发出去。正在发时再按回车不理会。防重发（见 AGENTS.md）：
    /// - 和「上一次写了却没确认」的那条请求身份完全相同（机器、机器人、目的地、模型、正文）才算原样再发：
    ///   有 id 只重放原请求，没有 id 或重放已过期就拦住、请主人先核实；
    /// - 有任何一项不同就是新请求，正常发，不重放、不拦；
    /// - 只有写命令真的调用过才算「可能已发出」，发送前的查询出错可直接重试。
    @discardableResult
    func send(forceNew: Bool = false, using dispatch: (DispatchRequest) async -> Result<DispatchReceipt, DispatchFailure>) async -> Bool {
        guard !isSending, let bot = current else { return false }
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return false }
        if forceNew {
            // ⌘↵：真的选到「＋新对话」再发，失败后按回车重试也还是新对话。VPS 上没有新对话，如实说回车会发到哪。
            guard let i = destinations.firstIndex(of: .newChat) else {
                phase = .failed(bot: bot.name, why: Self.vpsNoNewChat(destination), canRetry: false)
                return false
            }
            setDestination(i)
        }
        menu = nil
        let dest = destination, who: DispatchHelper = dest == .newChat ? helper : .itself
        var homeChatId: String?
        if dest == .home {
            // 发到主对话：绑定面板读到的那份主对话编号；还没读到就先查再发（查的时候显示正在发，防连按）。
            homeChatId = chats?.homeId
            if homeChatId == nil, let loader = chatLoader {
                phase = .sending(bot: bot.name)
                let list = await loader(bot)
                if current?.id == bot.id, chats == nil { chats = list }
                homeChatId = list?.homeId
                phase = .editing
            }
        }
        let target: DispatchIdentity.Target
        switch dest {
        case .home: target = .home(chatId: homeChatId)
        case .newChat: target = .newChat
        case .chat(let cid, _): target = .chat(id: cid)
        }
        let id = DispatchIdentity(host: bot.host.key, bot: bot.name, destination: target, helper: who, text: t)
        var replay: DispatchReplay?
        if let u = unconfirmed, u.identity == id {
            guard let r = u.replay, !u.expired else {
                let why = u.expired ? SendErrorText.describe(DispatchUncertain(launch: dest == .newChat, replay: u.replay, expired: true))
                    : Self.unconfirmedBlocked
                phase = .failed(bot: bot.name, why: why, canRetry: false, uncertain: u.expired)
                return false
            }
            replay = r
        }
        phase = .sending(bot: bot.name)
        let result = await dispatch(DispatchRequest(message: t, bot: bot, destination: dest, helper: who,
                                                    homeChatId: homeChatId, replay: replay))
        focusRequest += 1
        switch result {
        case .failure(let f):
            if f.uncertain {
                // 重放没拿到结果时保留原请求的重放 id，不会退成重新启动 / 重新发送。
                unconfirmed = UnconfirmedDispatch(identity: id, replay: f.replay ?? replay, expired: f.expired)
            }
            phase = .failed(bot: bot.name, why: f.why, canRetry: !f.uncertain, uncertain: f.uncertain)
            return false
        case .success(let receipt):
            if unconfirmed?.identity == id { unconfirmed = nil }
            defaults.set(bot.id, forKey: Self.lastKey)
            text = ""
            inputWrapped = false
            // 发完回到默认（这个 bot、主对话、它自己、列表收起），接着派下一件也不会误发到新对话。
            pickBot(selected, force: true)
            sentSerial += 1
            let note: String? = dest == .newChat ? who.modelName.map { "由 \($0) 来当" } : nil
            phase = .sent(Sent(id: sentSerial, bot: bot.name, destination: dest.shortLabel, note: note, text: t,
                               open: bot.dispatchedChatTarget(chatId: receipt.chatId), warning: receipt.warning))
            scheduleAutoClose(sentSerial)
            return true
        }
    }

    /// 面板已经收起时要用系统通知告诉主人的事：失败（没发 / 结果不明）和开新对话回执不对劲。标题和原因用同一套文案。
    static func lateNotice(_ phase: Phase) -> (title: String, body: String)? {
        switch phase {
        case .failed(let bot, let why, _, let uncertain):
            return (SendErrorText.headline(bot: bot, uncertain: uncertain), why)
        case .sent(let s) where s.warning != nil:
            return ("派给「\(s.bot)」的新对话要看一眼", s.summary + "。原话：「\(Summary.oneLine(s.text, max: 60))」（已经启动过，不会再启动一次）")
        default: return nil
        }
    }

    func send(forceNew: Bool = false, using replies: ReplyCenter) async -> Bool {
        await send(forceNew: forceNew) { await replies.dispatch($0) }
    }

    /// 主人在面板上做了任何操作（按键、打字、点选、点面板）：发完后的自动收起取消。
    func noteActivity() { activity += 1 }

    /// 只在「这一条」提示还挂着时才动。期间主人动过面板：不关面板，只让这条提示自己消失；
    /// 回执不对劲（warning）的提示不自动关，留给主人看。
    private func scheduleAutoClose(_ id: Int) {
        let delay = autoCloseDelay, before = activity
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard let self, case .sent(let s) = self.phase, s.id == id else { return }
            if self.activity != before || s.warning != nil {
                if s.warning == nil { self.phase = .editing }
                return
            }
            self.onAutoClose?()
        }
    }

    /// 误关后仍有草稿：保持原机器人、原对话与模型不变，并异步刷新该机器人的对话一览（晚到时不重置已选对话）。
    private func restoreDraftSelection(at index: Int, destination prevDest: DispatchDestination, helper prevHelper: DispatchHelper) {
        selected = index
        menu = nil
        userChangedDestination = false
        switch prevDest {
        case .home:
            pinnedChat = nil
            pinnedBotId = nil
            destinationIndex = 0
            helper = .itself
        case .newChat:
            pinnedChat = nil
            pinnedBotId = nil
            if let newIdx = destinations.firstIndex(of: .newChat) {
                destinationIndex = newIdx
                helper = prevHelper
            } else {
                destinationIndex = defaultDestinationIndex
                helper = .itself
            }
        case .chat(let cid, let title):
            pinnedChat = (cid, title)
            pinnedBotId = current?.id
            destinationIndex = destinationIndex(chatId: cid) ?? defaultDestinationIndex
            helper = .itself
        }
        reloadChatsForCurrentBot()
    }

    /// 换 bot：目的地回到默认（能开新对话就是新对话，否则主对话）、模型回到它自己、列表收起，重新读它的对话一览（旧的晚到结果丢弃）。
    private func pickBot(_ i: Int, force: Bool = false) {
        guard bots.indices.contains(i) || (force && bots.isEmpty) else { return }
        let changed = i != selected || force
        selected = bots.isEmpty ? 0 : i
        menu = nil
        clearNotice()
        guard changed else { return }
        pinnedChat = nil; pinnedBotId = nil; userChangedDestination = false
        destinationIndex = defaultDestinationIndex
        helper = .itself
        chats = nil
        reloadChatsForCurrentBot()
    }

    private func reloadChatsForCurrentBot() {
        chatRequest += 1
        guard let bot = current, let loader = chatLoader else { return }
        let ticket = chatRequest
        Task { [weak self] in
            let list = await loader(bot)
            guard let self, self.chatRequest == ticket, self.current?.id == bot.id else { return }
            self.applyLoadedChats(list)
        }
    }

    private func applyLoadedChats(_ list: ChatList?) {
        let prevDest = destination
        chats = list
        // 不论当前处于编辑、发送中还是失败态，都按对话编号重新对位下标（发送中的那次请求已捕获原目的地，不受影响）。
        if !userChangedDestination, let pin = pinnedChat, current?.id == pinnedBotId {
            if list?.homeId == pin.id {
                pinnedChat = nil; pinnedBotId = nil; destinationIndex = 0
            } else if let idx = destinationIndex(chatId: pin.id) {
                if list?.recent.contains(where: { $0.id == pin.id }) == true { pinnedChat = nil; pinnedBotId = nil }
                destinationIndex = idx
            }
            return
        }
        if case .chat(let cid, _) = prevDest {
            if list?.homeId == cid {
                destinationIndex = 0
            } else if let idx = destinationIndex(chatId: cid) {
                destinationIndex = idx
            } else if !destinations.indices.contains(destinationIndex) {
                destinationIndex = defaultDestinationIndex
            }
        } else if let idx = destinations.firstIndex(of: prevDest) {
            destinationIndex = idx
        } else if !destinations.indices.contains(destinationIndex) {
            destinationIndex = defaultDestinationIndex
        }
    }

    private func destinationIndex(chatId: String) -> Int? {
        destinations.firstIndex {
            if case .chat(let id, _) = $0 { return id == chatId }
            return false
        }
    }

    /// 换对话；离开「＋新对话」时模型回到它自己（模型只属于新对话）。
    private func setDestination(_ i: Int) {
        guard destinations.indices.contains(i) else { return }
        userChangedDestination = true
        destinationIndex = i
        if destination != .newChat { helper = .itself }
        clearNotice()
    }

    /// 主人动了选项：出错说明和「已发给…」都让位（发完的提示也就不会再自动关小窗）。
    private func clearNotice() {
        switch phase {
        case .failed, .sent: phase = .editing
        default: break
        }
    }

    private func wrap(_ i: Int, _ n: Int) -> Int { n == 0 ? 0 : ((i % n) + n) % n }
}
