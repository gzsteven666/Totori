import Foundation
import Combine

struct RecentTaskRecord: Identifiable, Sendable {
    enum Origin: String, Sendable {
        case mainWindow = "主窗口", petals = "格式花瓣", compression = "压缩工具"
    }

    let id = UUID()
    let finishedAt = Date()
    let title: String
    let origin: Origin
    let items: [ConversionResult]
    var detail: String? = nil

    var outputs: [URL] { items.compactMap(\.output) }
    var comparisons: [OutputComparison] { items.compactMap(\.comparison) }
    var counts: ConversionCounts { ConversionCounts(items) }

    var summary: String {
        let n = counts
        let labels = [("成功", n.converted), ("保留原文件", n.retained), ("失败", n.failed), ("已取消", n.cancelled)]
        let parts = labels.compactMap { label, count in count > 0 ? "\(label) \(count) 个" : nil }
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
        records = [record] + records.filter { $0.id != record.id }.prefix(Self.capacity - 1)
    }
}
