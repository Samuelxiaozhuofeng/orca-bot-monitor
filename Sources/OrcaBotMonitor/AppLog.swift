import Foundation
import os

/// 运行日志：写到系统日志（`log show --predicate 'subsystem == "local.orca-bot-monitor"'` 可查）和标准错误。
enum AppLog {
    private static let logger = Logger(subsystem: "local.orca-bot-monitor", category: "app")
    static func info(_ s: String) {
        logger.info("\(s, privacy: .public)")
        FileHandle.standardError.write(("[OrcaBotMonitor] " + s + "\n").data(using: .utf8)!)
    }
}
