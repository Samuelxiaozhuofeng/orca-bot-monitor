import Foundation
import Testing
@testable import OrcaBotMonitor
@testable import OrcaMonitorCore

/// 定时看 Orca 数据文件的修改时间和大小（假文件属性，不碰真实 Orca 目录）。
@MainActor
struct FileWatchTests {
    final class FakeFiles {
        var stamps: [String: DataFileSignals.Stamp] = [:]
        func touch(_ name: String, grow: UInt64 = 10) {
            let old = stamps[name] ?? .init(modified: Date(timeIntervalSince1970: 0), size: 0)
            stamps[name] = .init(modified: old.modified.addingTimeInterval(1), size: old.size + grow)
        }
    }

    static func make(_ files: FakeFiles) -> (OrcaFileWatcher, () -> [Set<RefreshPlanner.Signal>]) {
        var got: [Set<RefreshPlanner.Signal>] = []
        let w = OrcaFileWatcher(directory: NSTemporaryDirectory(), stat: { files.stamps[$0] }) { got.append($0) }
        return (w, { got })
    }

    @Test("第一眼只记基线；-wal 追加写（大小变）就报对应那类；别的文件动了不算")
    func classify() {
        let files = FakeFiles()
        for f in DataFileSignals.files { files.touch(f.name) }
        let (w, got) = Self.make(files)
        w.start()
        #expect(got().isEmpty)
        files.touch("bot-items.sqlite-wal")
        w.tick()
        files.touch("agent-session-domain.db-wal")
        w.tick()
        files.stamps["orcad.lock"] = .init(modified: Date(), size: 1)
        files.stamps["orchestration.db-wal"] = .init(modified: Date(), size: 10)
        w.tick()
        #expect(got() == [[.items], [.sessions]])
        w.stop()
    }

    @Test("锁屏 / 睡眠：计时器停掉；回来重新记基线，暂停期间的变化不再报一遍（回来时本来就全量补查）")
    func pauseStops() {
        let files = FakeFiles()
        for f in DataFileSignals.files { files.touch(f.name) }
        let (w, got) = Self.make(files)
        w.start()
        #expect(w.isRunning)
        w.setPaused(true)
        #expect(!w.isRunning)
        files.touch("bot-items.sqlite-wal")
        w.setPaused(false)
        #expect(w.isRunning && got().isEmpty)
        files.touch("bot-items.sqlite-wal")
        w.tick()
        #expect(got() == [[.items]])
        w.stop()
    }

    @Test("文件不存在 → 出现，也算变了；同步反映事项文件找不找得到")
    func appears() {
        let files = FakeFiles()
        let (w, got) = Self.make(files)
        w.start()
        #expect(!w.hasItemsFile)
        files.touch("agent-session-domain.db-wal")
        w.tick()
        #expect(got() == [[.sessions]])
        #expect(!w.hasItemsFile)
        files.touch("bot-items.sqlite")
        w.tick()
        #expect(w.hasItemsFile)
        #expect(got() == [[.sessions], [.items]])
        w.stop()
    }

    @Test("文件巡检节奏：插电/开窗 2 秒（容差 0.5 秒），用电池且窗口全关放宽到 4 秒（容差 1 秒），切换不丢基线")
    func cadenceSwitchKeepsBaseline() {
        let files = FakeFiles()
        for f in DataFileSignals.files { files.touch(f.name) }
        let (w, got) = Self.make(files)
        w.start()
        #expect(w.cadence == .normal && w.cadence.every == 2 && w.cadence.leeway == 0.5)
        w.setCadence(.slow)
        #expect(w.cadence == .slow && w.cadence.every == 4 && w.cadence.leeway == 1)
        files.touch("bot-items.sqlite-wal")
        w.setCadence(.normal)             // 切回 2 秒时不丢旧基线
        w.tick()
        #expect(got() == [[.items]])
        w.stop()
    }
}
