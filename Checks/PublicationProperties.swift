import Foundation

enum PublicationProperties {
    static func verify(_ root: URL) throws {
        let fm = FileManager.default
        let dir = root.appendingPathComponent("并发发布", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false)
        let target = dir.appendingPathComponent("图集.v2.png")
        let link = dir.appendingPathComponent("图集.v2 3.png")
        let sentinel = Data("existing".utf8)
        try sentinel.write(to: target, options: .withoutOverwriting)
        try fm.createSymbolicLink(atPath: link.path, withDestinationPath: "missing")

        func identities(_ files: [URL]) throws -> [NSNumber] {
            try files.map { file in
                let attrs = try fm.attributesOfItem(atPath: file.path)
                guard let id = attrs[.systemFileNumber] as? NSNumber else {
                    throw ConversionError.failed("读不到文件编号")
                }
                return id
            }
        }
        let pending = try (0..<32).map { i in
            let file = dir.appendingPathComponent("pending-\(i)")
            try Data([UInt8(i)]).write(to: file, options: .withoutOverwriting)
            return file
        }
        let before = try identities([target, link] + pending)
        let results = orderedMap(pending.count) { i in
            Result { try Engine.publish(pending[i], as: target) }
        }
        let outputs = try results.map { try $0.get() }
        let expected = Set((2...34).filter { $0 != 3 }.map { "图集.v2 \($0).png" })
        precondition(Set(outputs.map(\.lastPathComponent)) == expected)
        let after = try identities([target, link] + outputs)
        precondition(before == after && Set(before).count == 34)
        for (i, output) in outputs.enumerated() {
            let data = try Data(contentsOf: output)
            precondition(data == Data([UInt8(i)]) && !fm.fileExists(atPath: pending[i].path))
        }
        let saved = try Data(contentsOf: target)
        let destination = try fm.destinationOfSymbolicLink(atPath: link.path)
        precondition(saved == sentinel && destination == "missing" && !fm.fileExists(atPath: link.path))
        // 输出统计不能把空文件、目录和断链当成不存在，也不能沿符号链接读到目标大小。
        let empty = dir.appendingPathComponent("空白")
        precondition(Engine.byteCount(empty) == nil)
        try Data().write(to: empty)
        for url in [target, link, dir, empty] + outputs {
            let stat = try fm.attributesOfItem(atPath: url.path)
            precondition(Engine.byteCount(url) == (stat[.size] as? NSNumber)?.int64Value)
        }
        try fm.removeItem(at: empty)
        precondition(Engine.available(target).lastPathComponent == "图集.v2 35.png")

        // 文件、文件夹互相占位时保留原件，目录名里的点不参与拆分。
        let folder = dir.appendingPathComponent("待发布目录", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        let published = try Engine.publish(folder, as: target)
        precondition(published.lastPathComponent == "图集.v2.png 2")
        let file = dir.appendingPathComponent("待发布文件")
        try sentinel.write(to: file, options: .withoutOverwriting)
        let reserved = dir.appendingPathComponent("目录.png", isDirectory: true)
        try fm.createDirectory(at: reserved, withIntermediateDirectories: false)
        let next = try Engine.publish(file, as: reserved)
        let keptDirectory = try reserved.resourceValues(forKeys: [.isDirectoryKey]).isDirectory
        precondition(next.lastPathComponent == "目录 2.png" && keptDirectory == true)
        // 模拟其他进程在工具导出期间创建同名文件。不能覆盖，也不能把失败的半成品留给用户。
        let first = dir.appendingPathComponent("图集.v2-编辑.png")
        let edited = try Engine.export(target, suffix: "-编辑") { pending in
            try sentinel.write(to: first, options: .withoutOverwriting)
            try Data([42]).write(to: pending, options: .withoutOverwriting)
        }
        let kept = try Data(contentsOf: first), changed = try Data(contentsOf: edited)
        precondition(edited.lastPathComponent == "图集.v2-编辑 2.png" && kept == sentinel && changed == Data([42]))
        let initial = try fm.contentsOfDirectory(atPath: dir.path).sorted()
        for cancel in [false, true] {
            let token = ConversionCancellation()
            do {
                _ = try ConversionCancellation.withCurrent(token) {
                    try Engine.export(target, suffix: "-失败") { pending in
                        try sentinel.write(to: pending, options: .withoutOverwriting)
                        if cancel { token.cancel() } else { throw CocoaError(.fileWriteUnknown) }
                    }
                }
                preconditionFailure("错误结果被发布")
            } catch is CancellationError { precondition(cancel) }
            catch let error as CocoaError { precondition(!cancel && error.code == .fileWriteUnknown) }
            let remaining = try fm.contentsOfDirectory(atPath: dir.path).sorted()
            precondition(remaining == initial)
        }
        // 连续同名时旧编号可复用。外部预占、删除和恢复目录修改时间都不能跳过最早空位。
        let workspace = try Engine.Workspace(dir)
        let same = "同名.png"
        func add(_ number: UInt8) throws -> String {
            let pending = workspace.root.appendingPathComponent(UUID().uuidString)
            try Data([number]).write(to: pending)
            return try workspace.finish(pending, named: same).lastPathComponent
        }
        let existing = dir.appendingPathComponent("同名 3.png")
        try sentinel.write(to: existing)
        for number: UInt8 in [1, 2, 4, 5, 6] {
            let name = try add(number)
            precondition(name == (number == 1 ? same : "同名 \(number).png"))
        }
        let modified = try fm.attributesOfItem(atPath: dir.path)[.modificationDate] as! Date
        try fm.removeItem(at: dir.appendingPathComponent("同名 2.png"))
        try fm.setAttributes([.modificationDate: modified], ofItemAtPath: dir.path)
        let chosen = try add(7)
        guard chosen == "同名 2.png", try Data(contentsOf: existing) == sentinel else {
            throw ConversionError.failed("批内有空号时发布了错误文件名 \(chosen)")
        }
        print("PASS 32 concurrent publications, file identity, links, failed writes and cancellation")
    }
}
