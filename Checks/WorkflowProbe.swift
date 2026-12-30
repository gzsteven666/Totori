import Foundation

/// 主操作的状态回归只构造内存数据，不转换文件、不打开访达、不改偏好。
@MainActor
enum WorkflowProbe {
    static func run() -> Int32 {
        let expect = ProbeReport()

        let base = URL(fileURLWithPath: "/totori-workflow-probe", isDirectory: true)
        func file(_ name: String) -> InputFile {
            InputFile.make(base.appendingPathComponent(name + ".png"))
        }
        func success(_ input: InputFile) -> ConversionResult {
            let output = base.appendingPathComponent(input.name + ".jpg")
            return ConversionResult(source: input.url, outcome: .converted(output), outputSummary: nil)
        }
        func failure(_ input: InputFile) -> ConversionResult {
            ConversionResult(source: input.url, outcome: .failed("合成失败状态"), outputSummary: nil)
        }
        func cancelled(_ input: InputFile) -> ConversionResult {
            ConversionResult(source: input.url, outcome: .cancelled, outputSummary: nil)
        }

        func jobs(_ items: [ConversionResult]) -> [URL: AppModel.Job] {
            Dictionary(uniqueKeysWithValues: items.map { ($0.source, .finished($0)) })
        }

        let first = file("已完成一")
        let second = file("已完成二")
        let broken = file("待重试")
        let stopped = file("待继续")
        let added = file("新增")
        let jpeg = FormatCatalog.images.first { $0.ext == "jpg" }

        let empty = AppModel()
        expect(empty.primary.action == .start && !empty.primary.enabled,
               "空列表显示开始转换并禁用主操作")
        expect(empty.pendingInputCount == 0 && empty.unfinishedCount == 0,
               "空列表没有待处理或未完成数量")

        let initial = AppModel()
        initial.files = [first, second]
        initial.selectedFormat = jpeg
        expect(initial.primary.action == .start && initial.primary.enabled,
               "首次导入显示开始转换而非新批次")
        expect(initial.pendingInputCount == 2, "首次导入的全部文件均为待处理输入")
        initial.selectedFormat = nil
        expect(!initial.primary.enabled, "首次转换缺少目标格式时禁用")

        let running = AppModel()
        running.files = [first, second]
        running.jobs = [first.url: .finished(success(first)), second.url: .running(0.75)]
        running.selectedFormat = jpeg
        running.activeCancellation = ConversionCancellation()
        running.progress = 0.375
        running.statusText = "合成运行状态"
        let runningResultIDs = running.results.map(\.id)
        let runningFileIDs = running.files.map(\.id)
        let runningJobStates = running.jobs
        expect(running.primary.action == .working && !running.primary.enabled,
               "处理中主操作禁用")
        running.performPrimaryAction()
        expect(running.isConverting && running.progress == 0.375 &&
               running.statusText == "合成运行状态" && running.results.map(\.id) == runningResultIDs &&
               running.files.map(\.id) == runningFileIDs && running.jobs == runningJobStates,
               "处理中重复执行主操作不改当前运行状态或结果")
        running.cancelConversion()
        expect(running.primary.action == .working && !running.primary.enabled,
               "正在取消期间仍禁用主操作")
        running.performPrimaryAction()
        expect(running.isConverting && running.cancelRequested &&
               running.results.map(\.id) == runningResultIDs && running.progress == 0.375,
               "正在取消时重复主操作不启动新批次")

        let failedBatch = AppModel()
        failedBatch.files = [first, broken]
        failedBatch.jobs = jobs([success(first), failure(broken)])
        failedBatch.selectedFormat = nil
        expect(failedBatch.primary.action == .retry && failedBatch.primary.enabled,
               "部分失败优先重试且不依赖当前目标格式")
        expect(failedBatch.failedCount == 1 && failedBatch.unfinishedCount == 1 &&
               failedBatch.pendingInputCount == 0,
               "失败计入未完成而不误算为新增输入")
        expect(failedBatch.primary.title.contains("重试") &&
               failedBatch.primary.title.contains("1"),
               "重试主按钮说明动作及失败数量")

        let interrupted = AppModel()
        interrupted.files = [first, broken, stopped]
        interrupted.jobs = jobs([success(first), failure(broken), cancelled(stopped)])
        interrupted.selectedFormat = nil
        expect(interrupted.primary.action == .resume && interrupted.primary.enabled,
               "失败与取消并存时继续未完成且不依赖当前格式")
        expect(interrupted.failedCount == 1 && interrupted.cancelledCount == 1 &&
               interrupted.unfinishedCount == 2 && interrupted.pendingInputCount == 0,
               "继续数量包含失败和取消且不重复统计")
        expect(interrupted.primary.title.contains("继续") &&
               interrupted.primary.title.contains("2"),
               "继续主按钮显示全部未完成数量")

        let completed = AppModel()
        completed.files = [first, second]
        completed.jobs = jobs([success(first), success(second)])
        completed.selectedFormat = nil
        expect(completed.primary.action == .reveal && completed.primary.enabled,
               "全部成功后查看结果且不依赖当前目标格式")
        expect(completed.unfinishedCount == 0 && completed.pendingInputCount == 0,
               "已完成批次没有未完成或新增输入")

        completed.files.append(added)
        completed.selectedFormat = jpeg
        expect(completed.primary.action == .newBatch && completed.primary.enabled,
               "成功批次新增文件后主按钮转换新批次而非仅看旧结果")
        expect(completed.pendingInputCount == 1 && completed.files.count == 3,
               "新增数量与当前全列表数量分别保留")
        expect(completed.primary.title.contains("3"),
               "新批次主按钮显示当前列表全部三个文件")
        let newBatchNote = completed.primary.note ?? ""
        expect(newBatchNote.contains("全部") && newBatchNote.contains("3"),
               "新批次说明明确将处理全部当前文件")
        completed.selectedFormat = nil
        expect(!completed.primary.enabled, "新批次缺少当前目标格式时禁用")
        completed.remove(added)
        expect(completed.primary.action == .reveal && completed.primary.enabled &&
               completed.pendingInputCount == 0,
               "移除新增文件后恢复查看结果")

        interrupted.remove(broken)
        expect(interrupted.primary.action == .resume && interrupted.unfinishedCount == 1,
               "移除失败项后只保留取消项待继续")
        interrupted.remove(stopped)
        expect(interrupted.primary.action == .reveal && interrupted.primary.enabled &&
               interrupted.unfinishedCount == 0 && interrupted.failedCount == 0 &&
               interrupted.cancelledCount == 0,
               "移除全部失败和取消项后恢复查看结果")
        interrupted.clear()
        expect(interrupted.files.isEmpty && interrupted.results.isEmpty &&
               interrupted.primary.action == .start && !interrupted.primary.enabled,
               "清空批次后回到空列表开始状态")

        let remainingNew = AppModel()
        remainingNew.files = [first, added]
        remainingNew.jobs = jobs([success(first)])
        remainingNew.selectedFormat = jpeg
        remainingNew.remove(first)
        expect(remainingNew.primary.action == .start && remainingNew.primary.enabled &&
               remainingNew.pendingInputCount == 1 && remainingNew.results.isEmpty,
               "移除旧结果只剩新输入时恢复首次开始语义")

        // 穷举三个槽位的四种状态和全部移除子集，按保留下来的输入定义期望结果。
        let inputs = [first, second, broken]
        for states in 0..<64 {
            let slots = inputs.enumerated().map { i, file -> ConversionResult? in
                switch (states >> (i * 2)) & 3 {
                case 1: return success(file)
                case 2: return failure(file)
                case 3: return cancelled(file)
                default: return nil
                }
            }
            for mask in 0..<8 {
                let model = AppModel()
                model.files = inputs
                model.jobs = jobs(slots.compactMap { $0 })
                let survivors = inputs.indices.filter { mask & (1 << $0) == 0 }
                let results = survivors.compactMap { slots[$0] }
                let removed = inputs.indices.filter { !survivors.contains($0) }.map { inputs[$0].id }
                model.remove(ids: Set(removed + [added.id]))
                let failures = results.filter { $0.error != nil }.count
                let cancellations = results.filter { $0.outcome == .cancelled }.count
                let pending = survivors.count - results.count
                let expected: MainTaskAction
                if results.isEmpty { expected = .start }
                else if cancellations > 0 { expected = .resume }
                else if failures > 0 { expected = .retry }
                else { expected = pending > 0 ? .newBatch : .reveal }
                guard model.files.map(\.id) == survivors.map({ inputs[$0].id }),
                      model.results.map(\.id) == results.map(\.id), model.pendingInputCount == pending,
                      model.failedCount == failures, model.cancelledCount == cancellations,
                      model.primary.action == expected,
                      model.primary.enabled == (!survivors.isEmpty && (model.selectedFormat != nil ||
                          [.retry, .resume, .reveal].contains(expected))) else {
                    expect(false, "移除后顺序、计数或主操作不一致 states=\(states) mask=\(mask)")
                    return expect.finish()
                }
                let previous = model.primary
                let count = [.retry, .resume].contains(expected) ? failures + cancellations : survivors.count
                guard expected == .reveal || previous.title.contains(String(count)) else {
                    expect(false, "主按钮没有显示应处理的文件数")
                    return expect.finish()
                }
                model.selectedFormat = nil
                guard model.primary.action == expected, model.primary.title == previous.title,
                      model.primary.enabled == [.retry, .resume, .reveal].contains(expected),
                      (model.primary.note != nil) == [.newBatch, .retry, .resume].contains(expected) else {
                    expect(false, "移除目标格式后主操作错误 states=\(states) mask=\(mask)")
                    return expect.finish()
                }
            }
        }
        expect(true, "穷举 512 种结果与移除组合，顺序、计数和主操作一致")
        return expect.finish()
    }
}
