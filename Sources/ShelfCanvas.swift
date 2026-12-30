import AppKit
import Quartz

final class ShelfCanvas: NSView, NSDraggingSource, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    private(set) var files: [URL] = []
    var selection: Set<Int> = []
    private var selectionAnchor: String?
    weak var shelf: FileShelf?

    struct Section {
        let title: String
        let count: Int
        let frame: CGRect
        let indices: [Int]    // 折叠时保留标题和数量，不参与键盘移动、绘制与命中。
    }

    private(set) var sections: [Section] = []
    private var displayOrder: [Int] { sections.flatMap(\.indices) }
    var cellFrames: [Int: CGRect] = [:]
    var collapsed: Set<String> = []
    var scrollY: CGFloat = 0
    var contentHeight: CGFloat = 0

    var isPinned: Bool { shelf?.isPinned == true }
    var isCompact: Bool { shelf?.isCompact == true }
    private(set) var notice: String? { didSet { needsDisplay = true } }
    var isDragSourceActive = false
    var isDragDestinationActive = false
    var hasActiveDragSession: Bool { isDragSourceActive || isDragDestinationActive }

    var undoLinkRect: CGRect { CGRect(x: bounds.width - 148, y: bounds.height - footerHeight, width: 66, height: footerHeight) }
    var compactRect: CGRect { CGRect(x: bounds.width - 76, y: bounds.height - footerHeight, width: 66, height: footerHeight) }

    var draggedURLs: [URL] = []
    var snapshots: [String: FileMetadataSnapshot] = [:]
    var thumbnails: [String: (stamp: FileMetadataKey, image: CGImage)] = [:]
    var thumbnailLoading: Set<String> = []
    var wantedThumbnailPaths: Set<String> = []
    var loadingPaths: Set<String> = []

    // 加入、拖出和撤销共用同一身份：路径。URL 的表示（如片段）不影响去重。
    enum Removal: String { case clear = "已清空", selected = "已移除", delivered = "已拖出" }
    private struct RemovalRecord {
        let removed: [(offset: Int, element: URL)]
        let selection: Set<String>
    }
    private var undoStack: [RemovalRecord] = []
    var canUndo: Bool { !undoStack.isEmpty }

    private func selectPaths(_ paths: Set<String>) {
        selection = Set(files.indices.filter { paths.contains(files[$0].path) })
    }

    @objc func clear() { remove(files, as: .clear) }
    @objc func removeSelected() { remove(selectedURLs, as: .selected) }

    func remove(_ urls: [URL], as action: Removal) {
        let paths = Set(urls.map(\.path))
        let removed = files.enumerated().filter { paths.contains($0.element.path) }
        if action == .delivered && removed.isEmpty { return }
        let selected = action == .selected ? paths : Set(selectedURLs.map(\.path))
        if !removed.isEmpty {
            undoStack.append(RemovalRecord(removed: removed, selection: selected))
            if undoStack.count > 20 { undoStack.removeFirst() }
        }
        for path in paths {
            snapshots[path] = nil
            thumbnails[path] = nil
        }
        files.removeAll { paths.contains($0.path) }
        if action == .clear {
            selectionAnchor = nil
            scrollY = 0
        }
        selectPaths(selected)
        notice = "\(action.rawValue) \(removed.count) 个"
        refreshVisibleThumbnails()
    }

    /// 按原下标合并，避免逐项插入反复移动尾部。只恢复仍存在、尚未重新加入的引用。
    @objc func undo() {
        guard let record = undoStack.popLast() else { return }
        let existing = Set(files.map(\.path))
        var remaining = files.makeIterator()
        var merged: [URL] = []
        var inserted: [URL] = []
        for (index, url) in record.removed {
            guard !existing.contains(url.path), FileManager.default.fileExists(atPath: url.path) else { continue }
            while merged.count < index, let kept = remaining.next() { merged.append(kept) }
            merged.append(url)
            inserted.append(url)
        }
        merged.append(contentsOf: remaining)
        files = merged
        selectPaths(record.selection)
        notice = inserted.isEmpty ? nil : "已撤销"
        loadMetadata(for: inserted, force: true)
        if let first = inserted.first, let index = files.firstIndex(of: first) { ensureVisible(index) }
        refreshVisibleThumbnails()
    }

    /// 重新读取简介：reader 内部按 mtime 缓存，force 用于 show/undo/add 后刷新
    func loadMetadata(for urls: [URL], force: Bool = false) {
        for url in urls {
            let key = url.path
            if loadingPaths.contains(key) { continue }
            if !force, snapshots[key] != nil { continue }
            loadingPaths.insert(key)
            Task { @MainActor [weak self] in
                let snapshot = await FileMetadataReader.read(url)
                guard let self else { return }
                self.loadingPaths.remove(key)
                // 迟到结果：文件已不在浮窗里就丢弃，避免缓存无限增长
                guard self.files.contains(url) else { self.snapshots[key] = nil; return }
                self.snapshots[key] = snapshot
                self.needsDisplay = true
            }
        }
    }

    func refreshMetadata() {
        loadMetadata(for: files, force: true)
        refreshVisibleThumbnails()
    }

    /// 只保留可见项 + 少量预取的缩略图，滚动后补载
    func refreshVisibleThumbnails() {
        relayout()
        let corrected = min(max(0, scrollY), maxScroll)
        if corrected != scrollY { scrollY = corrected; relayout() }
        let visible = cellFrames.filter { $0.value.intersects(contentViewport) }.keys.sorted()
        var wanted = Array(visible.prefix(12))
        // 最后一个文件已经可见时没有预取项，不能构造下界大于上界的 ClosedRange。
        if let last = visible.last, last + 1 < files.count {
            wanted += Array((last + 1)...min(files.count - 1, last + 4))
        }
        wanted = Array(Set(wanted)).sorted()
        let keep = Set(wanted.compactMap { files.indices.contains($0) ? files[$0].path : nil })
        wantedThumbnailPaths = keep
        thumbnails = thumbnails.filter { keep.contains($0.key) }
        loadThumbnails(for: wanted.compactMap { files.indices.contains($0) ? files[$0] : nil })
    }

    /// 后台生成缩略图；迟到结果按文件版本校验，过期就丢弃并补排新的
    func loadThumbnails(for urls: [URL], force: Bool = false) {
        for url in urls {
            let key = url.path
            let currentStamp = FileMetadataKey(url)
            if thumbnails[key]?.stamp != currentStamp {
                thumbnails[key] = nil
                needsDisplay = true
            }
            if thumbnailLoading.contains(key) { continue }
            if !force, thumbnails[key] != nil { continue }
            thumbnailLoading.insert(key)
            Task { @MainActor [weak self] in
                let result = await ShelfThumbnailStore.shared.load(url)
                guard let self else { return }
                self.thumbnailLoading.remove(key)
                guard let result, self.files.contains(url), self.wantedThumbnailPaths.contains(key) else { return }

                // 文件已被替换：丢弃旧结果并立即排新的一次
                guard FileMetadataKey(url) == result.stamp else {
                    self.loadThumbnails(for: [url], force: true)
                    return
                }
                self.thumbnails[key] = result.image.map { (result.stamp, $0) }
                self.needsDisplay = true
            }
        }
    }

    /// 撤销后把恢复项滚进可视区，避免「看起来没恢复」
    func ensureVisible(_ index: Int) {
        relayout()
        guard let frame = cellFrames[index] else { return }
        let top = headerHeight + 4 + groupHeight  // 留出一行分组标题，首行恢复时不会压到标题栏
        let bottom = bounds.height - footerHeight
        if frame.minY < top {
            scrollY = max(0, scrollY - (top - frame.minY))
        } else if frame.maxY > bottom {
            scrollY = min(maxScroll, scrollY + (frame.maxY - bottom))
        }
    }
    var rubberStart: NSPoint?
    var rubberRect: CGRect = .zero
    var dragOrigin: NSPoint?
    var startedDrag = false

    let headerHeight: CGFloat = 32
    let footerHeight: CGFloat = 24
    let groupHeight: CGFloat = 22
    let gridSpacing: CGFloat = 8
    let gridCellH: CGFloat = 138
    let listRowH: CGFloat = 62

    enum ShelfViewMode: String { case grid, list }

    private(set) var viewMode: ShelfViewMode =
        ShelfViewMode(rawValue: UserDefaults.standard.string(forKey: "totori.shelfViewMode") ?? "") ?? .grid

    let helpText = """
    拖文件进来：加入暂存
    拖出去：交付后自动移出，取消则保留
    空格：快速查看；⌘ 点击：多选；⇧ 点击：范围选择
    ⌘A：全选；Delete：移除引用，保留原文件
    ⌘Z：撤销移除
    顶部按钮：添加、钉住、网格/列表切换
    """

    var debugScrollOffset: CGFloat { scrollY }
    var debugMaximumScroll: CGFloat { maxScroll }
    var debugVisibleFileCount: Int {
        relayout()
        return cellFrames.filter { $0.value.intersects(contentViewport) }.count
    }
    func debugThumbnailSize(for url: URL) -> NSSize? {
        thumbnails[url.path].map { NSSize(width: $0.image.width, height: $0.image.height) }
    }
    var debugThumbnailCount: Int { thumbnails.count }
    func debugDragPreviewFrame(for index: Int) -> CGRect? {
        relayout()
        return cellFrames[index].map { dragPreviewFrame(for: $0) }
    }
    func debugScrollToBottom() {
        relayout()
        scrollY = maxScroll
        refreshVisibleThumbnails()
        needsDisplay = true
    }

    var maxScroll: CGFloat { max(0, contentHeight - bounds.height) }

    func toggleViewMode() {
        relayout()
        // 记录切换前最上方的可见文件，切换后让它继续停在顶部附近
        let anchor = displayOrder.first { (cellFrames[$0]?.maxY ?? 0) > headerHeight + 2 }
        viewMode = viewMode == .grid ? .list : .grid
        UserDefaults.standard.set(viewMode.rawValue, forKey: "totori.shelfViewMode")
        relayout()
        if let anchor, let frame = cellFrames[anchor] {
            scrollY += frame.minY - (headerHeight + 4)
        }
        scrollY = min(max(0, scrollY), maxScroll)
        refreshVisibleThumbnails()
        needsDisplay = true
    }
    let padding: CGFloat = 10

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    /// 让 AppKit 不要把这里的按下当成"拖动窗口"：
    /// 文件拖出、多选拖出、空白框选都走自己的路径，只有标题栏显式 performDrag。
    override var mouseDownCanMoveWindow: Bool { false }

    private var axElements: [String: ShelfAXElement] = [:]

    override func accessibilityChildren() -> [Any]? {
        relayout()
        guard let window else { return [] }
        var children: [ShelfAXElement] = []
        func add(_ id: String, _ label: String, _ rect: CGRect, value: String? = nil, action: @escaping () -> Void) {
            let item = axElements[id] ?? ShelfAXElement()
            item.setAccessibilityRole(.button)
            item.setAccessibilityEnabled(true)
            item.setAccessibilityLabel(label)
            item.setAccessibilityValue(value)
            item.setAccessibilityIdentifier(id)
            item.setAccessibilityParent(self)
            item.setAccessibilityFrame(window.convertToScreen(convert(rect, to: nil)))
            item.press = action
            axElements[id] = item
            children.append(item)
        }
        add("shelf.close", "关闭文件浮窗", closeRect) { [weak self] in self?.shelf?.hide() }
        add("shelf.add", "添加文件…", addRect) { [weak self] in self?.shelf?.chooseFiles() }
        if canUndo {
            add("shelf.notice.undo", "撤销移除", undoLinkRect, value: notice ?? "") { [weak self] in self?.undo() }
        }
        add("shelf.compactToggle", isCompact ? "展开浮窗" : "紧凑浮窗", compactRect) { [weak self] in self?.shelf?.toggleCompact() }
        add("shelf.viewMode", viewModeLabel + "视图", viewModeHitRect) { [weak self] in self?.toggleViewMode() }
        if canUndo {
            add("shelf.undo", "撤销移除", undoRect) { [weak self] in self?.undo() }
        }
        if !files.isEmpty {
            add("shelf.pin", pinLabel, pinHitRect) { [weak self] in self?.shelf?.togglePin() }
        }
        for section in sections {
            let title = section.title
            let action = collapsed.contains(title) ? "展开" : "折叠"
            add("shelf.group.\(title)", "\(action)\(title)，\(section.count) 个文件", section.frame) { [weak self] in
                self?.debugToggleCollapse(title)
            }
        }
        for index in files.indices {
            guard let frame = cellFrames[index] else { continue }
            let snapshot = snapshots[files[index].path]
            let help = [snapshot?.summary, snapshot?.exactSizeText].compactMap { $0 }.joined(separator: "，")
            add("shelf.file.\(index)", files[index].lastPathComponent, frame,
                value: "\(selection.contains(index) ? "已选" : "未选")· \(help)") { [weak self] in
                guard let self else { return }
                self.window?.makeFirstResponder(self)
                self.selectFile(at: index, modifiers: NSEvent.modifierFlags)
            }
        }
        let activeIDs = Set(children.compactMap { $0.accessibilityIdentifier() })
        axElements = axElements.filter { activeIDs.contains($0.key) }
        return children
    }

    // MARK: 数据

    /// 与原生列表一致：⌘ 切换单项，⇧ 按显示顺序连续选择；锚点用路径避免增删后错位。
    /// 鼠标准备拖出已选多项时保留整组，AX 单击则选中这一项。
    func selectFile(at index: Int, modifiers: NSEvent.ModifierFlags = [], preserveGroup: Bool = false) {
        relayout()
        guard files.indices.contains(index), cellFrames[index] != nil else { return }
        if modifiers.contains(.shift) {
            let ordered = displayOrder
            let anchor = selectionAnchor.flatMap { path in files.firstIndex { $0.path == path } }
                ?? selection.min() ?? index
            if let from = ordered.firstIndex(of: anchor), let to = ordered.firstIndex(of: index) {
                let range = Set(ordered[min(from, to)...max(from, to)])
                selection = modifiers.contains(.command) ? selection.union(range) : range
            } else { selection = [index]; selectionAnchor = files[index].path }
        } else {
            if modifiers.contains(.command) {
                if selection.contains(index) { selection.remove(index) } else { selection.insert(index) }
            } else if !preserveGroup || !selection.contains(index) { selection = [index] }
            selectionAnchor = files[index].path
        }
        needsDisplay = true
        NSAccessibility.post(element: self, notification: .selectedChildrenChanged)
    }

    /// 全选只改变暂存引用的选择状态，移除仍可通过既有撤销恢复。
    func selectAllFiles() {
        selection = Set(files.indices)
        selectionAnchor = files.first?.path
        needsDisplay = true
        NSAccessibility.post(element: self, notification: .selectedChildrenChanged)
    }

    /// 方向键移动后滚动到选中项，避免长列表中焦点落到屏幕外。
    func moveSelection(by step: Int) {
        relayout()
        let ordered = displayOrder
        guard !ordered.isEmpty else { return }
        let current = selection.min().flatMap { ordered.firstIndex(of: $0) }
        let target = min(ordered.count - 1, max(0, (current ?? (step > 0 ? -1 : ordered.count)) + step))
        selectFile(at: ordered[target])
        ensureVisible(ordered[target])
        refreshVisibleThumbnails()
    }

    func add(_ urls: [URL]) {
        var existing = Set(files.map(\.path))
        let added = urls.filter { FileManager.default.fileExists(atPath: $0.path) && existing.insert($0.path).inserted }
        files.append(contentsOf: added)
        notice = nil
        loadMetadata(for: added)
        refreshVisibleThumbnails()
    }

    var selectedIndices: [Int] { selection.sorted().filter(files.indices.contains) }
    var selectedURLs: [URL] { selectedIndices.map { files[$0] } }

    // 自检用
    var debugGroups: [String] {
        relayout()
        return sections.map { "\($0.title):\($0.count)" }
    }
    var debugCellCount: Int { relayout(); return cellFrames.count }
    var debugCellFrames: [String] { relayout(); return cellFrames.sorted { $0.key < $1.key }.map { "\($0.key)@\(Int($0.value.minX)),\(Int($0.value.minY))" } }
    var debugPreviewCount: Int { selectedURLs.count }
    func debugToggleCollapse(_ title: String) {
        if collapsed.contains(title) { collapsed.remove(title) } else { collapsed.insert(title) }
        refreshVisibleThumbnails()
        needsDisplay = true
    }

    /// 分组、绘制、命中和范围选择共用显示顺序。列表相当于每行一个文件。
    func relayout() {
        let groups = Dictionary(grouping: files.indices) { FormatCatalog.kind(of: files[$0]) }
        let list = viewMode == .list
        let columns = list ? 1 : 3
        let rowHeight = list ? listRowH : gridCellH
        let width = (bounds.width - padding * 2 - CGFloat(columns - 1) * gridSpacing) / CGFloat(columns)
        var y = headerHeight + 4 - scrollY
        sections.removeAll(keepingCapacity: true)
        cellFrames.removeAll(keepingCapacity: true)
        for kind in FileKind.allCases {
            guard let group = groups[kind] else { continue }
            let title = kind == .unknown ? "其他" : kind.title
            let indices = collapsed.contains(title) ? [] : group
            let header = CGRect(x: 0, y: y, width: bounds.width, height: groupHeight)
            sections.append(Section(title: title, count: group.count, frame: header, indices: indices))
            y += groupHeight
            for (position, index) in indices.enumerated() {
                let x = padding + CGFloat(position % columns) * (width + gridSpacing)
                let top = y + CGFloat(position / columns) * rowHeight + (list ? 2 : 0)
                cellFrames[index] = CGRect(x: x, y: top, width: width, height: rowHeight - 4)
            }
            let rows = (indices.count + columns - 1) / columns
            y += CGFloat(rows) * rowHeight + (indices.isEmpty ? 4 : 6)
        }
        contentHeight = y + scrollY + footerHeight
    }

    var themeObserver: NSObjectProtocol?

    /// 浮窗是自绘的，主题变了不会自动重画；挂到窗口后监听偏好变化并刷新。
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let themeObserver { NotificationCenter.default.removeObserver(themeObserver) }
        themeObserver = nil
        guard window != nil else { return }
        themeObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.needsDisplay = true }
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas where area.owner === self { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: bounds,
                                       options: [.mouseMoved, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if helpRect.insetBy(dx: -3, dy: -3).contains(point) {
            toolTip = helpText
            return
        }
        if let index = cellIndex(at: point), files.indices.contains(index),
           let snapshot = snapshots[files[index].path] {
            toolTip = [files[index].lastPathComponent,
                       files[index].path,
                       snapshot.summary,
                       snapshot.exactSizeText].compactMap { $0 }.joined(separator: "\n")
        } else {
            toolTip = nil
        }
    }

    func cellIndex(at point: NSPoint) -> Int? {
        guard contentViewport.contains(point) else { return nil }
        relayout()
        return cellFrames.first { $0.value.contains(point) }?.key
    }

    func headerTitle(at point: NSPoint) -> String? {
        guard contentViewport.contains(point) else { return nil }
        relayout()
        return sections.first { $0.frame.contains(point) }?.title
    }

    required override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("文件浮窗列表")
    }

    required init?(coder: NSCoder) { fatalError() }
}
