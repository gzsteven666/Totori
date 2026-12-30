import AppKit

/// 从主窗口模型开始计时，含队列、结果汇总与发布。输入生成与读回核对单独进行。
@MainActor
enum BatchBench {
    static func run(_ args: [String]) -> Never {
        guard args.count == 3 else { exit(2) }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            let root = URL(fileURLWithPath: args[0])
            guard let contents = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil,
                                                                             options: .skipsHiddenFiles) else { exit(2) }
            let urls = contents.sorted { $0.path < $1.path }
            let model = AppModel()
            model.add(urls: urls)
            guard !urls.isEmpty, model.files.count == urls.count,
                  let format = model.availableFormats.first(where: { $0.ext == args[1] }) else { exit(2) }
            model.useSourceFolder = false
            model.outputDirectory = URL(fileURLWithPath: args[2])
            model.selectedFormat = format
            // 只在显式启用时装入完整主窗口，保留模型计时供无窗口对照使用。
            var window: NSWindow?
            if ProcessInfo.processInfo.environment["TOTORI_BENCH_WINDOW"] == "1" {
                window = ProbeFixtures.mainWindow(model, hidden: true)
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
            let start = DispatchTime.now().uptimeNanoseconds
            model.convertAll()
            while model.isConverting {
                if DispatchTime.now().uptimeNanoseconds - start > 600_000_000_000 { exit(3) }
                try? await Task.sleep(nanoseconds: 1_000_000)
            }
            window?.contentView?.layoutSubtreeIfNeeded()
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
            window?.orderOut(nil)
            let outputs = model.results.compactMap(\.output)
            guard model.results.map(\.source) == urls, Set(outputs).count == urls.count, model.progress == 1,
                  outputs.allSatisfy({ Engine.fileSize($0) > 0 }) else { print(model.statusText); exit(1) }
            print("files=\(urls.count) ms=\(elapsed)")
            exit(0)
        }
        app.run()
        exit(2)
    }
}
