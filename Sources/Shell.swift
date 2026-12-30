import Foundation
import Darwin

// MARK: - 错误

enum ConversionError: LocalizedError {
    case unsupported(String)
    case toolMissing(String)
    case failed(String)

    var errorDescription: String? {
        switch self {
        case let .unsupported(message), let .toolMissing(message), let .failed(message): return message
        }
    }
}

// MARK: - 子进程

enum Shell {
    /// Process 的启动、停止与收尾共用一把锁；定时回调不会作用于后续任务。
    private final class ProcessControl: @unchecked Sendable {
        let process: Process
        private let lock = NSLock()
        private var started = false
        private var finished = false
        private var cancelled = false
        private var didTimeOut = false
        private var timeoutWork: DispatchWorkItem?
        private var killWork: DispatchWorkItem?

        init(_ process: Process) { self.process = process }

        func start() throws {
            lock.lock()
            defer { lock.unlock() }
            if cancelled { throw CancellationError() }
            try process.run()
            started = true
        }

        func cancel() { stop(isTimeout: false) }

        private var lastActivity = Date()
        private var idleWork: DispatchWorkItem?

        /// 记录一次"有进展"，长任务据此区分仍在工作与已卡死。
        func touch() {
            lock.lock()
            lastActivity = Date()
            lock.unlock()
        }

        /// 连续 `interval` 秒没有 touch 才终止进程；只要持续有进展，总耗时不设上限。
        func scheduleIdleTimeout(_ interval: TimeInterval) {
            guard interval > 0 else { return }
            lock.lock()
            lastActivity = Date()
            lock.unlock()
            armIdleCheck(after: interval, interval: interval)
        }

        private func armIdleCheck(after delay: TimeInterval, interval: TimeInterval) {
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.lock.lock()
                let remaining = interval - Date().timeIntervalSince(self.lastActivity)
                let done = self.finished
                self.lock.unlock()
                if done { return }
                if remaining <= 0 { self.stop(isTimeout: true) }
                else { self.armIdleCheck(after: remaining, interval: interval) }
            }
            lock.lock()
            guard !finished else { lock.unlock(); return }
            idleWork = work
            lock.unlock()
            DispatchQueue.global().asyncAfter(deadline: .now() + delay, execute: work)
        }

        func scheduleTimeout(_ interval: TimeInterval) {
            guard interval > 0 else { return }
            let work = DispatchWorkItem { [weak self] in self?.stop(isTimeout: true) }
            lock.lock()
            guard !finished else { lock.unlock(); return }
            timeoutWork = work
            lock.unlock()
            DispatchQueue.global().asyncAfter(deadline: .now() + interval, execute: work)
        }

        private func stop(isTimeout: Bool) {
            lock.lock()
            defer { lock.unlock() }
            guard !finished else { return }
            if isTimeout {
                guard started, process.isRunning else { return }
                didTimeOut = true
            } else {
                cancelled = true
            }
            guard started, process.isRunning, killWork == nil else { return }
            process.terminate()
            let work = DispatchWorkItem { [weak self] in self?.forceStop() }
            killWork = work
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.4, execute: work)
        }

        private func forceStop() {
            lock.lock()
            defer { lock.unlock() }
            guard started, !finished, process.isRunning else { return }
            // 只回收这一只 Process，绝不按名称或进程组终止其他任务。
            _ = Darwin.kill(process.processIdentifier, SIGKILL)
        }

        func finish() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            finished = true
            timeoutWork?.cancel()
            idleWork?.cancel()
            killWork?.cancel()
            return didTimeOut
        }
    }

    /// 分发版优先使用包内运行时；缺失时报告错误，避免悄悄依赖开发机的 Homebrew。
    static func which(_ name: String) -> String? {
        let app = Bundle.main.bundleURL
        let portable = FileManager.default.fileExists(atPath:
            app.appendingPathComponent("Contents/Resources/RuntimeManifest.json").path)
        if ["ffmpeg", "ffprobe", "cwebp", "soffice"].contains(name) {
            let relative = name == "soffice"
                ? "Contents/Frameworks/LibreOffice.app/Contents/MacOS/soffice"
                : "Contents/Helpers/\(name)"
            let bundled = app.appendingPathComponent(relative).path
            if FileManager.default.isExecutableFile(atPath: bundled) { return bundled }
            if portable { return nil }
        }
        var dirs = portable ? ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]
            : ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin"]
        if !portable, let path = ProcessInfo.processInfo.environment["PATH"] {
            dirs.append(contentsOf: path.split(separator: ":").map(String.init))
        }
        for dir in dirs {
            let p = dir + "/" + name
            if FileManager.default.isExecutableFile(atPath: p) { return p }
        }
        return nil
    }

    struct Result {
        let status: Int32
        let stdout: String
        let stderr: String
        let timedOut: Bool
    }

    @discardableResult
    static func run(_ executable: String,
                    _ arguments: [String],
                    stdoutTo file: URL? = nil,
                    captureOutput: Bool? = nil,
                    timeout: TimeInterval = 0,
                    idleTimeout: TimeInterval = 0,
                    isProgress: ((String) -> Bool)? = nil,
                    currentDirectory: URL? = nil,
                    cancellation: ConversionCancellation? = nil,
                    onStdoutLine: ((String) -> Void)? = nil) throws -> Result {
        let cancellation = cancellation ?? ConversionCancellation.current
        try cancellation?.check()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = currentDirectory
        var environment = ProcessInfo.processInfo.environment
        if URL(fileURLWithPath: executable).lastPathComponent == "soffice" {
            // 禁止文档引擎在已签名的包内重写 Python 字节码缓存，保持搬移后签名有效。
            environment["PYTHONDONTWRITEBYTECODE"] = "1"
            guard let fonts = Bundle.main.url(forResource: "fonts", withExtension: "conf") else {
                throw ConversionError.failed("文档引擎缺少字体配置，请重新安装 Totori")
            }
            environment["FONTCONFIG_FILE"] = fonts.path
        }
        process.environment = environment
        let control = ProcessControl(process)

        let errPipe = Pipe()
        process.standardError = errPipe

        // 有回调时默认仍返回原文。长视频只消费进度行，显式关闭原文收集。
        let streamLines = onStdoutLine != nil || idleTimeout > 0
        let outPipe = file == nil && (streamLines || captureOutput == true) ? Pipe() : nil
        let outHandle = try file.map { url in
            FileManager.default.createFile(atPath: url.path, contents: nil)
            return try FileHandle(forWritingTo: url)
        }
        if let outHandle { process.standardOutput = outHandle }
        else if let outPipe { process.standardOutput = outPipe }

        let registration = cancellation?.registerProcess { control.cancel() }
        defer {
            cancellation?.unregisterProcess(registration)
            _ = control.finish()
            outHandle?.closeFile()
        }
        // 用退出通知唤醒等待线程，避免短任务在 waitUntilExit 的运行循环中多等一轮。
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        try control.start()
        // 启动成功后才启动读线程。若启动失败，管道写端没有子进程负责关闭。
        let readers = DispatchGroup()
        let lock = NSLock()
        var output = Data(), errors = Data()
        func drain(_ pipe: Pipe, read: @escaping (Data) -> Void, end: @escaping () -> Void = {}) {
            DispatchQueue.global().async(group: readers) {
                let fd = pipe.fileHandleForReading.fileDescriptor
                var buffer = [UInt8](repeating: 0, count: 65_536)
                // read(2) 有多少返回多少。按字节切行，避免多字节字符在分块处损坏。
                while true {
                    let n = Darwin.read(fd, &buffer, buffer.count)
                    if n > 0 { read(Data(buffer[..<n])) }
                    else if n < 0 && errno == EINTR { continue }
                    else { break }
                }
                end()
            }
        }
        drain(errPipe) { data in
            lock.withLock {
                errors.append(data)
                if errors.count > 64_000 { errors = errors.suffix(32_000) }
            }
        }
        if let outPipe {
            var pending = Data()
            func emit(_ bytes: Data) {
                let line = String(decoding: bytes, as: UTF8.self)
                if (isProgress?(line) ?? true) && idleTimeout > 0 { control.touch() }
                onStdoutLine?(line)
            }
            drain(outPipe) { data in
                if captureOutput != false { lock.withLock { output.append(data) } }
                guard streamLines || isProgress != nil else { return }
                pending.append(data)
                while let newline = pending.firstIndex(of: 0x0A) {
                    emit(pending[..<newline])
                    pending.removeSubrange(...newline)
                }
            } end: {
                if !pending.isEmpty { emit(pending) }
            }
        }
        // 单文件上限保留；退出后取消超时工作，避免旧计时器误报。
        control.scheduleTimeout(timeout)
        control.scheduleIdleTimeout(idleTimeout)
        exited.wait()
        let timedOut = control.finish()
        try cancellation?.check()
        // 子进程若留下继续持有管道的孙进程，EOF 可能迟迟不来；最多再等 2 秒，不无限挂起。
        _ = readers.wait(timeout: .now() + 2)

        return lock.withLock {
            Result(status: process.terminationStatus, stdout: String(decoding: output, as: UTF8.self),
                   stderr: String(decoding: errors, as: UTF8.self), timedOut: timedOut)
        }
    }
}
