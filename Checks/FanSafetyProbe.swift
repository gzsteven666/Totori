import AppKit

/// 取消手势回归：驱动控制器状态，不发送桌面事件，也不执行转换或文件动作。
@MainActor
enum FanSafetyProbe {
    /// 验证 Esc 后的同次按住不会重新打开花瓣，抬起后新手势与菜单仍可使用。
    static func run() -> Int32 {
        _ = NSApplication.shared
        let expect = ProbeReport()
        let file = ProbeFixtures.inputs.appendingPathComponent("抓取测试-B.png")
        let drag = SimulatedDrag(file)
        let controller = drag.controller
        defer { drag.close() }
        drag.tick(down: false)
        controller.debugPresentDrag(urls: [file])
        controller.debugHighlight(1)
        let before = controller.debugApplyCount
        controller.debugKey(53)
        expect(!controller.debugVisible && controller.model.pawPhase == .idle, "Esc 收起花瓣并复位爪子")
        for index in 0..<50 {
            drag.tick(.maskShift, CGFloat(index * 10))
        }
        expect(!controller.debugVisible, "Esc 后同次按住并移动不重开花瓣")
        drag.tick(.maskShift, 490, down: false)
        expect(controller.debugApplyCount == before, "取消后的松手不执行缓存目标")
        drag.begin()   // 来源应用开始新的文件拖动
        drag.tick(.maskShift)
        drag.tick(.maskShift, 20)
        expect(controller.debugVisible, "抬起后下一次拖动可以重新呼出花瓣")
        controller.hide()
        drag.tick(down: false)

        // 没有新的文件拖动时，修饰键 + 按住鼠标 + 移动（例如 Excel 里按 ⌘ 拖选多列）不能呼出花瓣，
        // 即使拖放粘贴板里还留着上一次拖动的文件
        drag.begin()                     // 上一次拖动的残留
        drag.tick(.maskCommand, down: false)
        drag.tick(.maskCommand)
        for step in 1...20 {
            drag.tick(.maskCommand, CGFloat(step * 12))
        }
        expect(!controller.debugVisible, "拖放粘贴板里是旧文件、没有新拖动：⌘ + 拖动不呼出花瓣")
        drag.tick(.maskCommand, 300, down: false)
        expect(controller.debugApplyCount == before, "没有呼出时松手不执行任何动作")

        // 新的拖动不含文件（拖文字）：同样不呼出
        drag.tick(.maskCommand, down: false)
        drag.begin(text: true)
        drag.tick(.maskCommand)
        drag.tick(.maskCommand, 60)
        expect(!controller.debugVisible, "拖的不是文件：不呼出花瓣")
        drag.tick(down: false)

        // 先按住鼠标开始拖，之后才有新的文件拖动（来源应用稍后才写入粘贴板）：仍应呼出
        drag.tick(.maskCommand, down: false)
        drag.tick(.maskCommand)
        drag.tick(.maskCommand, 20)
        expect(!controller.debugVisible, "拖动还没开始（粘贴板未变）：暂不呼出")
        drag.begin()
        drag.tick(.maskCommand, 40)
        expect(controller.debugVisible, "文件拖动随后开始：呼出花瓣")
        controller.hide()
        drag.tick(down: false)
        controller.showMenu(mode: .convert, urls: [file])
        let beforeMenu = controller.debugApplyCount
        controller.selectMenuItem(at: 1)
        controller.selectMenuItem(at: 1)
        expect(controller.debugApplyCount == beforeMenu + 1 && !controller.debugVisible, "菜单入口仍执行一次并收起")

        // 覆盖五种结束事件，迟到的 AppKit 回调不能触发下一轮。
        enum End: CaseIterable { case escape, enter, keypad, fallback, drop }
        for end in End.allCases {
            drag.begin()
            controller.debugPresentDrag(urls: [file])
            let host = NSApp.windows.compactMap { $0 as? FanPanel }.first(where: \.isVisible)?
                .contentView?.subviews.compactMap { $0 as? DropHostingView<FanView> }.first
            guard let drop = host?.onDropFiles else {
                expect(false, "找不到花瓣拖放入口")
                break
            }
            let target = controller.model.petalCenter(0)
            controller.debugKey(124)
            let count = controller.debugApplyCount
            switch end {
            case .escape: controller.debugKey(53)
            case .enter: controller.debugKey(36)
            case .keypad: controller.debugKey(76)
            case .fallback: drag.tick(down: false)
            case .drop: drop([file], target)
            }
            let expected = count + (end == .escape ? 0 : 1)
            expect(!controller.debugVisible && controller.debugApplyCount == expected, "\(end) 结束手势")
            if end == .escape || end == .enter || end == .keypad {
                for dx in [0, 20, 40] {
                    drag.tick(.maskShift, CGFloat(dx))
                }
                expect(!controller.debugVisible, "\(end) 后继续按住鼠标不能重新呼出")
            }
            drop([file], target)
            controller.debugKey(36)
            drag.tick(down: false)
            expect(controller.debugApplyCount == expected, "\(end) 后重复投递不再执行")
            controller.showMenu(mode: .convert, urls: [file])
            drop([file], target)
            expect(controller.debugVisible && controller.debugApplyCount == expected, "\(end) 的旧回调不干扰新菜单")
            controller.hide()
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        expect(!controller.model.appeared, "已排队入场的旧动画不能复活关闭的花瓣")
        return expect.finish()
    }
}
