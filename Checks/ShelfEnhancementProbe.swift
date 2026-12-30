import AppKit

/// 浮窗增强回归：拖出提示与撤销、紧凑/展开尺寸与持久化、拖动期间不缩放、原件不动。
@MainActor
enum ShelfEnhancementProbe {
    static func run() -> Int32 {
        let expect = ProbeReport(title: "浮窗增强")

        _ = NSApplication.shared
        let defaults = UserDefaults.standard
        let keys = ["totori.shelfCompact", "totori.shelfOrigin", "totori.shelfPinned", "totori.shelfViewMode"]
        let saved = keys.map { ($0, defaults.object(forKey: $0)) }
        defer {
            for (key, value) in saved { defaults.set(value, forKey: key) }
        }
        defaults.set(false, forKey: "totori.shelfCompact")
        defaults.set("grid", forKey: "totori.shelfViewMode")

        let folder = SelfTest.scratch.appendingPathComponent("shelf-enhance-\(UUID())", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let urls = (1...3).map { index in
            let url = folder.appendingPathComponent("样本\(index).png")
            FileManager.default.createFile(atPath: url.path, contents: Data(repeating: 0x41, count: 64))
            return url
        }

        print("== 浮窗增强 ==")
        let canvas = ShelfCanvas(frame: NSRect(x: 0, y: 0, width: 328, height: 440))
        canvas.add(urls)
        expect(canvas.files.count == 3, "添加 3 个文件")

        canvas.selection = [0, 1]
        canvas.finishDrag(urls: [urls[0], urls[1]], operation: .copy, returnedToShelf: false)
        expect(canvas.files.count == 1, "拖出交付后移除 2 个")
        expect(canvas.notice == "已拖出 2 个", "显示已拖出数量")
        expect(canvas.canUndo, "拖出后可撤销")

        canvas.undo()
        expect(canvas.files.count == 3, "撤销恢复 3 个")
        expect(canvas.notice == "已撤销", "撤销后提示一致")

        canvas.finishDrag(urls: [urls[0]], operation: [], returnedToShelf: false)
        expect(canvas.files.count == 3, "取消不移除")
        canvas.finishDrag(urls: [urls[0]], operation: .copy, returnedToShelf: true)
        expect(canvas.files.count == 3 && canvas.notice != "已拖出 1 个", "拖回自身不伪报成功")

        canvas.selection = [2]
        canvas.removeSelected()
        expect(canvas.files.count == 2 && canvas.notice == "已移除 1 个", "手动移除有提示")
        canvas.undo()
        expect(canvas.files.count == 3, "手动移除可撤销")

        canvas.clear()
        expect(canvas.files.count == 0 && canvas.notice == "已清空 3 个", "清空有提示")
        canvas.undo()
        expect(canvas.files.count == 3, "清空可撤销")

        // 枚举每种选择和交付子集，顺序与选中项都应按原路径还原。
        let subsets = (0..<(1 << urls.count)).map { mask in
            urls.indices.filter { mask & (1 << $0) != 0 }
        }
        expect(subsets.allSatisfy { selected in
            subsets.allSatisfy { delivered in
                canvas.selection = Set(selected)
                canvas.finishDrag(urls: delivered.map { urls[$0] }, operation: .copy, returnedToShelf: false)
                let kept = urls.indices.filter { !delivered.contains($0) }
                guard canvas.files == kept.map({ urls[$0] }),
                      canvas.selectedURLs == selected.filter({ kept.contains($0) }).map({ urls[$0] }),
                      canvas.canUndo == !delivered.isEmpty else { return false }
                canvas.undo()
                return canvas.files == urls && canvas.selection == Set(selected) && !canvas.canUndo
            }
        }, "所有选择×拖出组合保留未交付项，撤销还原顺序和选择")

        let alias = URL(string: urls[0].absoluteString + "#drag")!
        canvas.selection = [0, 2]
        canvas.finishDrag(urls: [alias, urls[0], alias], operation: .copy, returnedToShelf: false)
        canvas.add([alias])
        canvas.undo()
        expect(canvas.files.map(\.path) == [urls[1].path, urls[2].path, alias.path] && canvas.selection == [1, 2],
               "同路径重新加入后撤销不重复，按路径恢复选择")
        canvas.finishDrag(urls: [urls[0]], operation: .copy, returnedToShelf: false)
        expect(canvas.canUndo && canvas.files == Array(urls.dropFirst()), "同路径不同 URL 交付记录撤销")
        canvas.undo()
        expect(canvas.files.last == alias && canvas.selection == [1, 2], "撤销保留原引用")

        let mixed = ShelfCanvas(frame: canvas.frame)
        let other = ["video.mp4", "note.pdf", "data.zip", "file.xyz"].map { folder.appendingPathComponent($0) }
        for url in other { FileManager.default.createFile(atPath: url.path, contents: Data()) }
        mixed.add([other[0], urls[0], other[1], urls[1], other[2], other[3]])
        expect(mixed.debugGroups == ["图片:2", "文档:1", "音视频:1", "压缩包:1", "其他:1"], "分组顺序与组内数量")
        expect(mixed.debugCellFrames == ["0@10,390", "1@10,58", "2@10,224", "3@115,58", "4@10,556", "5@10,722"],
               "网格组间距与排列")
        mixed.selectFile(at: 1)
        mixed.moveSelection(by: 1)
        expect(mixed.selection == [3], "箭头键按显示顺序移动")
        mixed.debugToggleCollapse("文档")
        mixed.selectFile(at: 0, modifiers: .shift)
        expect(mixed.selection == [0, 3] && mixed.headerTitle(at: CGPoint(x: 20, y: 210)) == "文档" &&
               mixed.cellIndex(at: CGPoint(x: 20, y: 260)) == 0, "范围选择跨过折叠组，与标题和单元命中一致")

        expect(urls.allSatisfy { FileManager.default.fileExists(atPath: $0.path) }, "磁盘原件未被删除")

        let shelf = FileShelf.shared
        shelf.show()
        expect(shelf.debugFrame.height == FileShelf.regularHeight, "默认普通高度 440")
        expect(shelf.toggleCompact(), "可切换紧凑")
        expect(shelf.debugFrame.height == FileShelf.compactHeight, "紧凑高度 260")
        expect(UserDefaults.standard.bool(forKey: "totori.shelfCompact"), "紧凑写入偏好")
        shelf.toggleCompact()
        expect(shelf.debugFrame.height == FileShelf.regularHeight, "可切回普通")

        shelf.debugCanvas?.isDragSourceActive = true
        expect(shelf.toggleCompact() == false, "拖动会话中拒绝切换")
        expect(shelf.debugFrame.height == FileShelf.regularHeight, "拒绝切换时尺寸不变")
        shelf.debugCanvas?.isDragSourceActive = false

        // 外部拖入：进入/退出后可切换
        shelf.debugCanvas?.isDragDestinationActive = true
        expect(shelf.toggleCompact() == false, "外部拖入期间拒绝切换")
        shelf.debugCanvas?.isDragDestinationActive = false
        expect(shelf.toggleCompact(), "外部进入退出后可切换")
        expect(shelf.debugFrame.height == FileShelf.compactHeight, "退出后尺寸生效")
        shelf.toggleCompact()

        // 源会话：离开目标区不解除保护
        shelf.debugCanvas?.isDragSourceActive = true
        shelf.debugCanvas?.isDragDestinationActive = true
        shelf.debugCanvas?.isDragDestinationActive = false
        expect(shelf.toggleCompact() == false, "源会话离开目标仍拒绝切换")
        expect(shelf.debugFrame.height == FileShelf.regularHeight, "源会话尺寸不变")
        shelf.debugCanvas?.isDragSourceActive = false
        if let view = shelf.debugCanvas, let window = view.window,
           let click = NSEvent.mouseEvent(with: .rightMouseDown, location: view.convert(NSPoint(x: 24, y: 80), to: nil),
                                          modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                          eventNumber: 1, clickCount: 1, pressure: 1) {
            view.add(urls)
            view.selection = [0, 2]
            let menu = view.menu(for: click)
            let remove = menu?.indexOfItem(withTitle: "从浮窗移除") ?? -1
            if remove >= 0 { menu?.performActionForItem(at: remove) }
            expect(view.files == [urls[1]] && view.canUndo, "右键菜单保留多选并执行移除")
            let undo = view.menu(for: click)?.item(withTitle: "撤销移除")
            expect(undo?.keyEquivalent == "z" && undo?.keyEquivalentModifierMask == .command,
                   "菜单撤销快捷键为 ⌘Z")
            let controls = view.accessibilityChildren() as? [ShelfAXElement]
            let action = controls?.first { $0.accessibilityIdentifier() == "shelf.notice.undo" }
            expect(action?.accessibilityPerformPress() == true && view.files == urls && view.selection == [0, 2],
                   "辅助功能撤销共享菜单移除记录")
        } else { expect(false, "浮窗具备菜单和辅助功能测试条件") }
        shelf.hide()

        return expect.finish()
    }
}
