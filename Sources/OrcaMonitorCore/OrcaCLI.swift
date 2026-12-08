import Foundation

public enum CLIError: Error, CustomStringConvertible, Sendable {
    case notFound
    case timedOut(TimeInterval)
    case failed(code: Int32, stderr: String)
    case badOutput(String)
    case orcaError(String)
    /// Orca 明确说这个 bot 不存在（已删除）。
    case botNotFound(String)

    public var description: String {
        switch self {
        case .notFound: return "找不到 orca 命令"
        case .timedOut(let s): return "超过 \(Int(s)) 秒没有回应"
        case .failed(let code, let err): return "命令出错（\(code)）：\(err.prefix(200))"
        case .badOutput(let s): return "看不懂返回内容：\(s.prefix(200))"
        case .orcaError(let m): return m
        case .botNotFound(let m): return m
        }
    }
}

/// 找到 orca 可执行文件。GUI 应用的 PATH 很短，所以要显式探测，找到后缓存。
public enum OrcaLocator {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cached: String?

    public static func candidates(home: String = NSHomeDirectory(),
                                  env: [String: String] = ProcessInfo.processInfo.environment) -> [String] {
        var list: [String] = []
        if let custom = env["ORCA_MONITOR_CLI"], custom.hasPrefix("/") { list.append(custom) }
        list += [
            "/Applications/Orca.app/Contents/Resources/bin/orca",
            "\(home)/Applications/Orca.app/Contents/Resources/bin/orca",
            "/usr/local/bin/orca",
            "/opt/homebrew/bin/orca",
            "\(home)/.local/bin/orca",
            "\(home)/bin/orca",
        ]
        return list
    }

    public static func locate() -> String? {
        lock.lock(); defer { lock.unlock() }
        if let c = cached, FileManager.default.isExecutableFile(atPath: c) { return c }
        for path in candidates() where FileManager.default.isExecutableFile(atPath: path) {
            cached = path
            return path
        }
        // 最后一招：问一次登录 shell。
        if let resolved = resolveViaLoginShell(), FileManager.default.isExecutableFile(atPath: resolved) {
            cached = resolved
            return resolved
        }
        return nil
    }

    private static func resolveViaLoginShell() -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-lc", "command -v orca"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let deadline = Date().addingTimeInterval(5)
        while p.isRunning && Date() < deadline { usleep(50_000) }
        if p.isRunning { p.terminate(); return nil }
        let s = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return s.hasPrefix("/") ? s : nil
    }
}

/// 运行一条命令，带超时，不阻塞调用线程。
public protocol CommandRunning: Sendable {
    func run(_ args: [String], timeout: TimeInterval) async throws -> Data
}

public struct OrcaCLI: CommandRunning {
    public init() {}

    /// 子进程环境：去掉所有 ORCA_* 变量（避免被当成某个会话里的调用），补全 PATH。
    static func childEnvironment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("ORCA_") }
        let extra = ["/usr/local/bin", "/opt/homebrew/bin", "\(NSHomeDirectory())/.local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        let current = (env["PATH"] ?? "").split(separator: ":").map(String.init)
        env["PATH"] = (current + extra.filter { !current.contains($0) }).joined(separator: ":")
        if env["HOME"] == nil { env["HOME"] = NSHomeDirectory() }
        return env
    }

    public func run(_ args: [String], timeout: TimeInterval) async throws -> Data {
        guard let exe = OrcaLocator.locate() else { throw CLIError.notFound }
        return try await ProcessRunner.run(executable: exe, args: args, env: Self.childEnvironment(), timeout: timeout)
    }
}

enum ProcessRunner {
    /// 一次运行的共享状态：输出缓冲、是否已交回结果、是否超时、挂着的超时定时器。
    final class State: @unchecked Sendable {
        let lock = NSLock()
        var out = Data()
        var err = Data()
        var resumed = false
        var timedOut = false
        var outClosed = false
        var errClosed = false
        private var timers: [DispatchSourceTimer] = []

        /// 登记超时定时器；命令已经结束就直接取消，不留僵尸闹钟。
        func register(_ timer: DispatchSourceTimer) {
            lock.lock()
            let done = resumed
            if !done { timers.append(timer) }
            lock.unlock()
            if done { timer.cancel() }
        }

        /// 只交回一次结果，同时立刻取消所有还没响的超时定时器。
        func claim() -> Bool {
            lock.lock()
            if resumed { lock.unlock(); return false }
            resumed = true
            let toCancel = timers
            timers.removeAll()
            lock.unlock()
            for t in toCancel { t.cancel() }
            return true
        }
    }

    private static func after(_ delay: TimeInterval, state: State, handler: @escaping @Sendable () -> Void) {
        let timer = DispatchSource.makeTimerSource(queue: .global())
        timer.schedule(deadline: .now() + delay, leeway: .milliseconds(50))
        timer.setEventHandler {
            timer.cancel()
            handler()
        }
        timer.resume()
        state.register(timer)
    }

    /// 两路输出读到结束（EOF）和进程退出，三件事都完成后才交回结果，避免丢掉或打乱最后的片段。
    static func run(executable: String, args: [String], env: [String: String], timeout: TimeInterval) async throws -> Data {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data, Error>) in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: executable)
            p.arguments = args
            p.environment = env
            p.standardInput = FileHandle.nullDevice
            let outPipe = Pipe(), errPipe = Pipe()
            p.standardOutput = outPipe
            p.standardError = errPipe
            let st = State()
            let group = DispatchGroup()
            group.enter(); group.enter(); group.enter()

            @Sendable func reader(_ isOut: Bool) -> @Sendable (FileHandle) -> Void {
                return { h in
                    let d = h.availableData
                    st.lock.lock()
                    if d.isEmpty {
                        let already = isOut ? st.outClosed : st.errClosed
                        if isOut { st.outClosed = true } else { st.errClosed = true }
                        st.lock.unlock()
                        h.readabilityHandler = nil
                        if !already { group.leave() }
                    } else {
                        if isOut { st.out.append(d) } else { st.err.append(d) }
                        st.lock.unlock()
                    }
                }
            }
            outPipe.fileHandleForReading.readabilityHandler = reader(true)
            errPipe.fileHandleForReading.readabilityHandler = reader(false)
            p.terminationHandler = { _ in group.leave() }

            do {
                try p.run()
            } catch {
                outPipe.fileHandleForReading.readabilityHandler = nil
                errPipe.fileHandleForReading.readabilityHandler = nil
                if st.claim() { cont.resume(throwing: CLIError.failed(code: -1, stderr: "\(error)")) }
                return
            }

            group.notify(queue: .global()) {
                guard st.claim() else { return }
                st.lock.lock()
                let out = st.out, err = st.err, timedOut = st.timedOut
                st.lock.unlock()
                if timedOut {
                    cont.resume(throwing: CLIError.timedOut(timeout))
                } else if p.terminationStatus != 0 && out.isEmpty {
                    cont.resume(throwing: CLIError.failed(code: p.terminationStatus,
                                                          stderr: String(decoding: err, as: UTF8.self)))
                } else {
                    // orca 出错时也可能非零退出但仍输出 JSON 信封，交给解析层判断。
                    cont.resume(returning: out)
                }
            }

            after(timeout, state: st) {
                st.lock.lock()
                let done = st.resumed
                if !done { st.timedOut = true }
                st.lock.unlock()
                guard !done else { return }
                if p.isRunning { p.terminate() }
                after(1, state: st) {
                    if p.isRunning { kill(p.processIdentifier, SIGKILL) }
                    // 万一有孙进程攥着管道不放：再等 1 秒仍没收尾就直接报超时。
                    after(1, state: st) {
                        guard st.claim() else { return }
                        outPipe.fileHandleForReading.readabilityHandler = nil
                        errPipe.fileHandleForReading.readabilityHandler = nil
                        cont.resume(throwing: CLIError.timedOut(timeout))
                    }
                }
            }
        }
    }
}
