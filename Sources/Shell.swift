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
        private enum Phase { case ready, running, cancelled, timedOut, finished }
        private let process: Process
        private let lock = NSLock()
        private var phase = Phase.ready
        private var pending: DispatchWorkItem?
        private var absolute = DispatchTime.distantFuture
        private var idle = DispatchTime.distantFuture

        init(_ process: Process) { self.process = process }

        func start(timeout: TimeInterval, idleTimeout: TimeInterval) throws {
            try lock.withLock {
                guard phase == .ready else { throw CancellationError() }
                try process.run()
                phase = .running
                if timeout > 0 { absolute = .now() + timeout }
                if idleTimeout > 0 { idle = .now() + idleTimeout }
                if min(absolute, idle) != .distantFuture { armTimeout() }
            }
        }

        /// 用单调时钟计时。只更新空闲期限，已有闹钟醒来时在锁内复查。
        func touch(_ interval: TimeInterval) {
            lock.withLock { idle = .now() + interval }
        }

        func cancel() { stop(timeout: false) }

        private func armTimeout() {
            let work = DispatchWorkItem { [weak self] in self?.stop(timeout: true) }
            pending = work
            DispatchQueue.global().asyncAfter(deadline: min(absolute, idle), execute: work)
        }

        private func stop(timeout: Bool) {
            lock.withLock {
                if phase == .ready { phase = .cancelled; return }
                guard phase == .running, process.isRunning else { return }
                if timeout && DispatchTime.now() < min(absolute, idle) { return armTimeout() }
                phase = timeout ? .timedOut : .cancelled
                pending?.cancel()
                process.terminate()
                let work = DispatchWorkItem { [weak self] in self?.forceStop() }
                pending = work
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.4, execute: work)
            }
        }

        private func forceStop() {
            lock.withLock {
                // 只回收自己启动且仍在停止中的进程。
                guard phase == .cancelled || phase == .timedOut, process.isRunning else { return }
                _ = Darwin.kill(process.processIdentifier, SIGKILL)
            }
        }

        func finish() -> Bool {
            lock.withLock {
                pending?.cancel()
                defer { phase = .finished }
                return phase == .timedOut
            }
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
        if !portable, name == "soffice" { dirs.append("/Applications/LibreOffice.app/Contents/MacOS") }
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
                    stdin: Data? = nil,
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
                throw ConversionError.failed("文档引擎缺少字体配置，请重新安装 \(AppIdentity.name)")
            }
            environment["FONTCONFIG_FILE"] = fonts.path
        }
        process.environment = environment
        let control = ProcessControl(process)

        let input = stdin.map { _ in Pipe() }
        if let input {
            guard fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else {
                return Result(status: 1, stdout: "", stderr: "无法配置输入管道", timedOut: false)
            }
            process.standardInput = input
        }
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
        try control.start(timeout: timeout, idleTimeout: idleTimeout)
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
                if (isProgress?(line) ?? true) && idleTimeout > 0 { control.touch(idleTimeout) }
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
        // 读线程先就绪。取消或子进程提前退出时，写入返回 EPIPE，不能让 SIGPIPE 终止应用。
        var sent = true
        if let stdin, let writer = input?.fileHandleForWriting {
            do { try writer.write(contentsOf: stdin) } catch { sent = false }
            try? writer.close()
        }
        exited.wait()
        let timedOut = control.finish()
        try cancellation?.check()
        // 子进程若留下继续持有管道的孙进程，EOF 可能迟迟不来；最多再等 2 秒，不无限挂起。
        _ = readers.wait(timeout: .now() + 2)

        return lock.withLock {
            Result(status: sent ? process.terminationStatus : 1, stdout: String(decoding: output, as: UTF8.self),
                   stderr: String(decoding: errors, as: UTF8.self), timedOut: timedOut)
        }
    }
}
