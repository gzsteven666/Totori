import Foundation
import Combine

// 历史和本次执行共用值快照，不持有图片或重试闭包。
typealias RecentTaskItem = ConversionResult

struct RecentTaskRecord: Identifiable, Sendable {
    enum Origin: String, Sendable {
        case mainWindow = "主窗口", petals = "格式花瓣", compression = "压缩工具"
    }

    let id = UUID()
    let finishedAt = Date()
    let title: String
    let origin: Origin
    let items: [RecentTaskItem]
    var detail: String? = nil

    var outputs: [URL] { items.compactMap(\.output) }
    var comparisons: [OutputComparison] {
        items.compactMap { item in item.output.map { OutputComparison(source: item.source, output: $0) } }
    }
    var failedCount: Int { items.filter { $0.error != nil && !$0.cancelled && $0.output == nil }.count }
    var cancelledCount: Int { items.filter(\.cancelled).count }

    /// 无收益压缩与失败分开说明，避免把保留原件显示为失败或生成了新文件。
    var summary: String {
        var parts: [String] = []
        if !outputs.isEmpty { parts.append("成功 \(outputs.count) 个") }
        let retained = items.filter(\.keptOriginal).count
        if retained > 0 { parts.append("保留原文件 \(retained) 个") }
        if failedCount > 0 { parts.append("失败 \(failedCount) 个") }
        if cancelledCount > 0 { parts.append("已取消 \(cancelledCount) 个") }
        return parts.isEmpty ? "已结束" : parts.joined(separator: " · ")
    }
}

/// 主窗口与花瓣在主线程写入同一个有界列表；每次执行（含重试）各占一条。
@MainActor
final class RecentTasksStore: ObservableObject {
    static let shared = RecentTasksStore()
    static let capacity = 10
    @Published private(set) var records: [RecentTaskRecord] = []

    /// 新结果排在最前；重复提交同一快照替换原条目，不占用两次名额。
    func record(_ record: RecentTaskRecord) {
        guard !record.items.isEmpty else { return }
        records.removeAll { $0.id == record.id }
        records.insert(record, at: 0)
        records = Array(records.prefix(Self.capacity))
    }
}
