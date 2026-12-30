import Foundation

enum ServiceProperties {
    static func verify(_ root: URL) throws {
        // 跨组必须可以同时进入，同组任务始终用同一条串行队列。
        let samples = [["a.jpg","a.gif","a.tar.gz","a.zip","a.unknown"], ["a.mp4","a.m4a","a.mkv"], ["a.xlsx","a.pdf","a.txt"]]
        let queues = samples.map { $0.map { ConversionPlan.queue(for: root.appendingPathComponent($0)) } }
        precondition(Set(queues.map { ObjectIdentifier($0[0]) }).count == queues.count)
        let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        let group = DispatchGroup()
        for family in queues {
            precondition(family.allSatisfy { $0 === family[0] })
            family[0].async(group: group) { entered.signal(); release.wait() }
        }
        let overlap = queues.allSatisfy { _ in entered.wait(timeout: .now() + 5) == .success }
        for _ in queues { release.signal() }
        precondition(group.wait(timeout: .now() + 5) == .success && overlap)
        try rotation(root)
        try profiles(root)
        print("PASS 3 queue families and 16 isolated profile traces")
    }

    // 不读取用户的 LibreOffice 配置。故障注入只操作本次临时目录下的两份资料。
    private static func profiles(_ root: URL) throws {
        let fm = FileManager.default
        for mask in 0..<16 {
            let old = mask & 1 != 0, busy = mask & 2 != 0
            let reusable = mask & 4 != 0, clean = mask & 8 != 0
            let shared = root.appendingPathComponent("shared-\(mask)")
            let temporary = root.appendingPathComponent("fallback-\(mask)")
            if old { try fm.createDirectory(at: shared, withIntermediateDirectories: true) }
            if busy { Engine.sharedProfileLock.lock() }
            defer { if busy { Engine.sharedProfileLock.unlock() } }
            var attempts: [URL] = []
            let ok = try Engine.withSharedProfile(shared, fallback: temporary) { url in
                attempts.append(url)
                return url == shared ? reusable : clean
            }
            let retry = !busy && old && !reusable
            precondition(attempts == (busy ? [temporary] : (retry ? [shared,temporary] : [shared])))
            precondition(ok == (busy ? clean : (reusable || (old && clean))))
            precondition(fm.fileExists(atPath: shared.path) == (old && !(retry && clean)))
        }
        do {
            _ = try Engine.withSharedProfile(root.appendingPathComponent("cancel"), fallback: root.appendingPathComponent("unused")) { _ in
                throw CancellationError()
            }
            preconditionFailure("吞掉取消")
        } catch is CancellationError {}
        precondition(Engine.sharedProfileLock.try())
        Engine.sharedProfileLock.unlock()
    }

    static func rotation(_ root: URL) throws {
        let fm = FileManager.default
        let file = root.appendingPathComponent("log")
        let archive = file.appendingPathExtension("1")
        let prior = Data("prior".utf8)
        for n in [0, 63, 64, 65, 128] {
            let data = Data(repeating: UInt8(n), count: n)
            try prior.write(to: archive)
            try data.write(to: file)
            DiagLog.rotateIfNeeded(file, limit: 64)
            let saved = try Data(contentsOf: archive)
            precondition(saved == (n >= 64 ? data : prior) && fm.fileExists(atPath: file.path) == (n < 64))
        }
        // 同名目录不是旧日志，不能递归删除。替换失败时两边都要保留。
        try fm.removeItem(at: archive)
        try fm.createDirectory(at: archive, withIntermediateDirectories: false)
        let sentinel = archive.appendingPathComponent("sentinel")
        try prior.write(to: sentinel)
        try prior.write(to: file)
        DiagLog.rotateIfNeeded(file, limit: 1)
        guard (try? Data(contentsOf: sentinel)) == prior, (try? Data(contentsOf: file)) == prior else {
            throw ConversionError.failed("日志轮换删除了已有目录或原日志")
        }
        print("PASS log boundaries and non-file collision")
    }
}
