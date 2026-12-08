import Foundation

/// 点击条目后把 Orca 带到对应位置。只用「打开/切换显示」类命令，不改任何数据。
public enum Navigator {
    public static let orcaBundleId = "com.stablyai.orca"
    /// 可选的日志出口（应用里接到系统日志）。
    nonisolated(unsafe) public static var log: ((String) -> Void)?

    /// 依次尝试的 orca 命令（第一条成功就停）。
    public static func commands(for target: JumpTarget) -> [[String]] {
        switch target {
        case .botChat(let bot, let chatId, let host, _, let item):
            // 有事项编号时链接已经打开了事项，不再切聊天标签。
            guard item == nil, !chatId.isEmpty else { return [] }
            let env = host.environmentArg.map { ["--environment", $0] } ?? []
            return [["bot", "chats", "open", chatId, "--bot", bot, "--focus", "--json"] + env]
        case .worktree(let id, let host):
            let env = host.environmentArg.map { ["--environment", $0] } ?? []
            return [["worktree", "activate", "--worktree", "id:\(id)", "--json"] + env]
        case .appOnly:
            return []
        }
    }

    /// Orca 自己的链接：`orca://bot/<botId>`（切到这个 bot），`?botItem=<编号>`（打开事项）。
    public static func orcaURL(for target: JumpTarget) -> URL? {
        guard case .botChat(_, _, _, let botId?, let item) = target, !botId.isEmpty,
              let safe = botId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { return nil }
        return URL(string: "orca://bot/\(safe)" + (item.map { "?botItem=\($0)" } ?? ""))
    }

    /// 先把 Orca 切到前台（能精确就用 Orca 链接切到对应 bot/事项），再尝试切到具体聊天或工作区。
    /// 返回是否做了精确跳转。
    @discardableResult
    public static func jump(_ target: JumpTarget, runner: CommandRunning = OrcaCLI()) async -> Bool {
        var precise = false
        if let url = orcaURL(for: target) {
            openWithSystem([url.absoluteString])
            Self.log?("打开 Orca 链接：\(url.absoluteString)")
            precise = true
            try? await Task.sleep(nanoseconds: 400_000_000)
        } else {
            bringOrcaToFront()
        }
        for args in commands(for: target) {
            do {
                let result = try OrcaParser.unwrap(try await runner.run(args, timeout: 12))
                Self.log?("跳转成功：\(args.prefix(3).joined(separator: " ")) → \(result)")
                return true
            } catch {
                Self.log?("跳转没成功（已把 Orca 切到前台）：\(error)")
            }
        }
        return precise
    }

    public static func bringOrcaToFront() { openWithSystem(["-b", orcaBundleId]) }

    private static func openWithSystem(_ args: [String]) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
    }
}
