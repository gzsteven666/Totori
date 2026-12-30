import Foundation

/// 主按钮只表达当前最合适的动作；恢复旧批次与重新转换整个列表保持明确区分。
enum MainTaskAction: Equatable {
    case start, newBatch, working, retry, resume, reveal
}

@MainActor
extension AppModel {
    var pendingInputCount: Int { files.count - succeededCount - unfinishedCount }
    var unfinishedCount: Int { failedCount + cancelledCount }

    /// 标题、说明和启用条件随同一个状态决定。恢复和查看沿用上次参数。
    var primary: (action: MainTaskAction, title: String, enabled: Bool, note: String?) {
        if isConverting { return (.working, cancelRequested ? "正在取消…" : "转换中…", false, nil) }
        let start = files.isEmpty || jobs.isEmpty
        if !start {
            let retry = "沿用上次的格式、质量和保存位置，保留已完成文件"
            if cancelledCount > 0 { return (.resume, "继续未完成（\(unfinishedCount)）", true, retry) }
            if failedCount > 0 { return (.retry, "重试失败项（\(failedCount)）", true, retry) }
            if pendingInputCount <= 0 { return (.reveal, "查看结果", true, nil) }
        }
        let title = start && files.count == 1 ? "转换 1 个" : "转换全部 \(files.count) 个"
        let note = start ? nil : "将转换列表中全部 \(files.count) 个文件，已完成项也会重新生成"
        return (start ? .start : .newBatch, title, !files.isEmpty && selectedFormat != nil, note)
    }

    /// 摘要从当前列表与结果推导，增删文件不会留下旧批次的成功/失败计数。
    var taskSummary: String {
        if isConverting { return statusText }
        if files.isEmpty { return "准备好文件，就可以开始" }
        if jobs.isEmpty { return "已添加 \(files.count) 个文件" }
        if cancelledCount > 0 { return "已取消：完成 \(succeededCount) · 失败 \(failedCount) · 未完成 \(cancelledCount)" }
        if failedCount > 0 { return "处理结束：完成 \(succeededCount) · 失败 \(failedCount)" }
        if pendingInputCount > 0 { return "已完成 \(succeededCount) 个 · 待转换 \(pendingInputCount) 个" }
        return "已完成 \(succeededCount) 个文件"
    }

    /// 工作中的重复按键没有副作用；完成态默认查看，重新转换需显式选择。
    func performPrimaryAction() {
        let control = primary
        guard control.enabled else { return }
        switch control.action {
        case .start, .newBatch: convertAll()
        case .retry: retryFailed()
        case .resume: resumeUnfinished()
        case .reveal: revealLastOutput()
        case .working: break
        }
    }
}
