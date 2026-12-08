import Foundation
import OrcaMonitorCore

/// 定时看一眼 Orca 两组数据库文件的修改时间和大小（`stat`，**绝不打开、不读内容**，也不起子进程），
/// 变了就告诉调度去用 CLI 查对应那类数据。插电或开窗每 2 秒，用电池且窗口全关放宽到 4 秒（容差 1 秒）；锁屏 / 睡眠时停掉。
/// 为什么不用系统文件通知（FSEvents）：实测它几乎收不到 SQLite 往 -wal 里追加写。
@MainActor
final class OrcaFileWatcher {
    struct Cadence: Equatable {
        var every: TimeInterval
        var leeway: TimeInterval
        static let normal = Cadence(every: 2, leeway: 0.5)
        static let slow = Cadence(every: 4, leeway: 1)
    }

    nonisolated static let directory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/orca").path
    static let every: TimeInterval = Cadence.normal.every
    static let leeway: TimeInterval = Cadence.normal.leeway

    private var signals = DataFileSignals()
    private var timer: DispatchSourceTimer?
    private let stat: (String) -> DataFileSignals.Stamp?
    private let directory: String
    private let onSignal: (Set<RefreshPlanner.Signal>) -> Void
    private(set) var cadence: Cadence = .normal

    var isRunning: Bool { timer != nil }
    /// 事项库数据文件当前是否存在；找不到时调度把保底全量退回 60 秒。
    var hasItemsFile: Bool { isRunning && signals.hasItemsFile }

    init(directory: String = OrcaFileWatcher.directory,
         stat: @escaping (String) -> DataFileSignals.Stamp? = OrcaFileWatcher.realStat,
         onSignal: @escaping (Set<RefreshPlanner.Signal>) -> Void) {
        self.directory = directory
        self.stat = stat
        self.onSignal = onSignal
    }

    /// 只读文件属性（修改时间、大小），不打开文件。
    nonisolated static func realStat(_ name: String) -> DataFileSignals.Stamp? {
        let path = (directory as NSString).appendingPathComponent(name)
        guard let a = try? FileManager.default.attributesOfItem(atPath: path),
              let m = a[.modificationDate] as? Date else { return nil }
        return DataFileSignals.Stamp(modified: m, size: (a[.size] as? NSNumber)?.uint64Value ?? 0)
    }

    /// 开始看；目录不在（没装 Orca）就不看，返回 false。先记一次基线。
    @discardableResult
    func start() -> Bool {
        guard timer == nil, FileManager.default.fileExists(atPath: directory) else { return timer != nil }
        signals.reset()
        tick()
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now() + cadence.every, repeating: cadence.every,
                   leeway: .milliseconds(Int(cadence.leeway * 1000)))
        t.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.tick() } }
        t.resume()
        timer = t
        return true
    }

    func stop() {
        timer?.cancel()
        timer = nil
    }

    /// 切换巡检节奏（只改定时器周期与容差，不丢基线）。
    func setCadence(_ next: Cadence) {
        guard next != cadence else { return }
        cadence = next
        timer?.schedule(deadline: .now() + next.every, repeating: next.every,
                        leeway: .milliseconds(Int(next.leeway * 1000)))
    }

    /// 锁屏 / 睡眠时停，回来再开（回来时重新记基线）。
    func setPaused(_ paused: Bool) {
        if paused { stop() } else { start() }
    }

    /// 看一眼（计时器到点时调；测试直接调）。
    func tick() {
        let got = signals.check(stat)
        if !got.isEmpty { onSignal(got) }
    }
}
