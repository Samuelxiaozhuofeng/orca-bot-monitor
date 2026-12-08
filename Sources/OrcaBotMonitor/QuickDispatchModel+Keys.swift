import Foundation
import OrcaMonitorCore

/// 快速派活的键位与下拉列表交互（主人已拍板，见 AGENTS.md）。
extension QuickDispatchModel {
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

    private func wrap(_ i: Int, _ n: Int) -> Int { n == 0 ? 0 : ((i % n) + n) % n }
}
