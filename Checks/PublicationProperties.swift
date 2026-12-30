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
        let results = ConversionService.orderedMap(pending.count) { i in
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
        precondition(OutputNaming.path(for: target, suffix: "").lastPathComponent == "图集.v2 35.png")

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
        print("PASS 32 concurrent publications, file identity and dangling link")
    }
}
