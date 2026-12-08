import Foundation

/// Orca 数据文件「动没动」的判断（主人 2026-12-07 授权：只看修改时间和大小，**绝不打开、不读内容**）。
/// 两组库各自对应一类数据：事项库 → 等你拍板（连带忙闲），对话库 → 忙闲与未读（只读 worktree ps）。
public struct DataFileSignals: Sendable {
    /// 一个文件的样子：修改时间 + 大小；不存在为 nil。
    public struct Stamp: Equatable, Sendable {
        public var modified: Date
        public var size: UInt64
        public init(modified: Date, size: UInt64) { self.modified = modified; self.size = size }
    }

    /// 要看的文件（主库和 -wal；SQLite 平时只往 -wal 里追加写，偶尔整理回主库）。
    public static let files: [(name: String, signal: RefreshPlanner.Signal)] = [
        ("bot-items.sqlite", .items), ("bot-items.sqlite-wal", .items),
        ("agent-session-domain.db", .sessions), ("agent-session-domain.db-wal", .sessions),
    ]

    private var last: [String: Stamp?]?

    public init() {}

    /// 事项库数据文件当前找不找得到（主库或 -wal 任一存在）；找不到时调度把保底全量退回 60 秒。
    public var hasItemsFile: Bool {
        guard let last else { return false }
        return Self.files.contains { $0.signal == .items && (last[$0.name] ?? nil) != nil }
    }

    /// 看一眼：和上一次比，哪几类变了。第一次只记基线、不报变化。
    public mutating func check(_ stat: (String) -> Stamp?) -> Set<RefreshPlanner.Signal> {
        var now: [String: Stamp?] = [:]
        for f in Self.files { now[f.name] = stat(f.name) }
        defer { last = now }
        guard let last else { return [] }
        return Set(Self.files.filter { now[$0.name] != last[$0.name] }.map(\.signal))
    }

    /// 暂停（锁屏 / 睡眠）回来：丢掉旧基线，下一次只重新记基线（回来时本来就全量补查，不用再报一遍）。
    public mutating func reset() { last = nil }
}
