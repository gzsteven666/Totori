import SwiftUI
import UniformTypeIdentifiers
import QuickLook
import os

// MARK: - 主界面

struct ContentView: View {
    @ObservedObject var model: AppModel
    @State private var isTargeted = false
    @State private var selection = FileListSelection()
    @FocusState private var focusedControl: FileControl?
    private enum FileControl { case addFiles, outputFormat, settings, cancel }
    @State private var previewURL: URL?
    @State private var previewItems: [URL] = []
    @State private var fileListFocusRequest = 0
    @State private var dragShortcutHint = KeyMap.conversionDragHint
    @AppStorage("totori.convertQuality") private var convertQuality = ""
    @AppStorage("totori.theme") private var themeRaw: String = FanTheme.forest.rawValue
    private var theme: FanTheme { FanTheme(rawValue: themeRaw) ?? .forest }

    private var defaultQualityTitle: String {
        CompressionPreset(rawValue: convertQuality)?.title ?? "标准"
    }
    private var hasPartialSelection: Bool { !selection.ids.isEmpty && selection.ids.count < model.files.count }
    private var saveLocation: String {
        model.useSourceFolder ? "原文件所在文件夹" : model.outputDirectory.path
    }
    private var actionNote: String? {
        if model.primaryAction == .start && hasPartialSelection {
            return "主按钮转换全部 \(model.files.count) 个；仅处理所选请点“转换所选 \(selection.ids.count) 个”"
        }
        return model.primaryActionNote
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(Palette.line.opacity(0.5))
            if let notice = model.importNotice { noticeBar(notice) }
            if model.files.isEmpty {
                emptyState
            } else {
                importBar
                fileList
                Divider().overlay(Palette.line.opacity(0.5))
                options.disabled(model.isConverting)
            }
            Divider().overlay(Palette.line.opacity(0.5))
            footer
        }
        .tint(Palette.brand)
        .frame(minWidth: 760, minHeight: 560)
        .onDrop(of: [.fileURL], isTargeted: $isTargeted) { providers in
            guard !model.isConverting else {
                model.importNotice = "正在转换，请在这一批结束后添加文件"
                return false
            }
            Self.load(providers) { model.add(urls: $0) }
            return true
        }
        .background(Palette.canvas)
        .onReceive(NotificationCenter.default.publisher(for: KeyMap.didChange)) { _ in
            dragShortcutHint = KeyMap.conversionDragHint
        }
        .onReceive(model.$files) { files in
            selection.prune(files.map(\.id))
            guard !previewItems.isEmpty || previewURL != nil else { return }
            let available = Set(files.map(\.url))
            previewItems.removeAll { !available.contains($0) }
            if let previewURL, !available.contains(previewURL) { self.previewURL = nil }
        }
        .quickLookPreview($previewURL, in: previewItems)
    }

    private var header: some View {
        HStack(spacing: 10) {
            // 直接画图标，跟随当前主题配色（图标四周按 macOS 规格留了白，所以框比原来大一点）
            AppIconArt(theme: theme)
                .frame(width: 44, height: 44)
                .padding(-4)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Totori").font(.system(size: Palette.TypeSize.title, weight: .semibold))
                    .foregroundStyle(Palette.textPrimary)
                Text("本地文件转换").font(.system(size: Palette.TypeSize.caption))
                    .foregroundStyle(Palette.textSecondary)
            }
            Spacer()
            Button { RecentTasksWindow.present() } label: { Label("最近任务", systemImage: "clock.arrow.circlepath") }
                .controlSize(.small).accessibilityIdentifier("recent.open")
            Button { FileShelf.shared.toggle() } label: { Label("文件浮窗", systemImage: "square.on.square") }
                .controlSize(.small).disabled(model.isConverting)
            Button { SettingsWindow.present() } label: { Label("设置", systemImage: "gearshape") }
                .controlSize(.small).keyboardShortcut(",", modifiers: .command)
                .focusable().focused($focusedControl, equals: .settings)
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
        .background(Palette.surface)
    }

    private func noticeBar(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.warning)
            ScrollView {
                Text(text).font(.system(size: Palette.TypeSize.caption)).foregroundStyle(Palette.textPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
            }.frame(height: min(88, CGFloat(text.split(separator: "\n").count) * 16 + 4))
            Spacer(minLength: 0)
            Button("知道了") { model.importNotice = nil }.buttonStyle(.plain)
                .font(.system(size: Palette.TypeSize.caption)).foregroundStyle(Palette.textSecondary)
        }
        .padding(.horizontal, 20).padding(.vertical, 10)
        .background(Palette.warning.opacity(0.12))
    }

    /// 空态只有一个导入入口，导入后由紧凑工具条接管，不挤占文件列表。
    private var emptyState: some View {
        VStack(spacing: 20) {
            Spacer(minLength: 12)
            Group {
                if theme.isBeach {
                    // 冥滩：不用凝胶球和小爪子，只留一个 BT 手印；拖文件进来时手印微微放大、变亮
                    BTHandprint(seed: 23)
                        .frame(width: 74, height: 118)
                        .scaleEffect(isTargeted && !Palette.reduceMotion ? 1.06 : 1)
                        .brightness(isTargeted ? 0.08 : 0)
                        .animation(.easeOut(duration: 0.18), value: isTargeted)
                } else {
                    JellyOrb(diameter: 104, active: isTargeted) {
                        if let paw = PawAssets.open {
                            Image(nsImage: paw).resizable().scaledToFit()
                        } else {
                            Image(systemName: "tray.and.arrow.down").font(.system(size: 30, weight: .light))
                                .foregroundStyle(Palette.brand)
                        }
                    }
                }
            }.accessibilityHidden(true)
            VStack(spacing: 9) {
                Text("把文件拖到这里").font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(Palette.textPrimary)
                Text("图片 · 文档 · 音视频 · 压缩包")
                    .font(.system(size: Palette.TypeSize.body)).foregroundStyle(Palette.textSecondary)
                Text("同类文件可批量转换，原文件会保留")
                    .font(.system(size: Palette.TypeSize.caption)).foregroundStyle(Palette.textSecondary)
            }
            Button("选择文件…") { choose() }
                .buttonStyle(BrandPrimaryButtonStyle()).accessibilityIdentifier("import.choose")
            Text(dragShortcutHint)
                .font(.system(size: Palette.TypeSize.caption)).foregroundStyle(Palette.textSecondary)
            Spacer(minLength: 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(28)
        .background(
            RoundedRectangle(cornerRadius: Palette.Radius.panel)
                .fill(isTargeted ? Palette.brandSoft.opacity(0.75) : Palette.surface.opacity(0.45))
                .overlay(RoundedRectangle(cornerRadius: Palette.Radius.panel)
                    .strokeBorder(isTargeted ? Palette.brand : Palette.line.opacity(0.8),
                                  style: StrokeStyle(lineWidth: isTargeted ? 2 : 1, dash: [6, 5])))
                .padding(24)
        )
    }

    private var importBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "tray.and.arrow.down").foregroundStyle(Palette.brand).accessibilityHidden(true)
            Text("\(model.files.count) 个文件").font(.system(size: Palette.TypeSize.label, weight: .semibold))
                .foregroundStyle(Palette.textPrimary)
            Text(isTargeted ? "松手添加到列表" : "可继续拖入同类文件")
                .font(.system(size: Palette.TypeSize.caption)).foregroundStyle(Palette.textSecondary)
            Spacer()
            Button("添加文件…") { choose() }.controlSize(.small)
                .focusable().focused($focusedControl, equals: .addFiles)
                .accessibilityIdentifier("import.choose")
            Button("清空") { model.clear() }.buttonStyle(.plain)
                .foregroundStyle(Palette.textSecondary).help("清空列表，保留磁盘上的文件")
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
        .background(isTargeted ? Palette.brandSoft : Palette.surfaceSecondary.opacity(0.5))
        .disabled(model.isConverting)
    }

    private var fileList: some View {
        ScrollViewReader { proxy in
        VStack(spacing: 0) {
            ScrollView {
              LazyVStack(spacing: 0) {
                ForEach(model.files) { file in
                    let job = model.jobs[file.url]
                    let result = job?.result
                    let selected = selection.ids.contains(file.id)
                    HStack(spacing: 12) {
                        Button { selectFileRow(file) } label: {
                            Image(systemName: selected ? "checkmark.square.fill" : "square")
                                .foregroundStyle(Palette.brand).frame(width: 22)
                        }
                        .buttonStyle(.plain).help("选择文件；⌘ 点击多选，⇧ 点击范围选择")
                        .accessibilityLabel("选择 \(file.name)")
                        .accessibilityValue(selected ? "已选" : "未选")
                        .accessibilityIdentifier("file.select.\(file.id)")
                        FileRowThumbnail(url: file.url, kind: file.kind, revision: model.metadataRevision)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(file.name).font(.system(size: Palette.TypeSize.body, weight: .medium))
                                .foregroundStyle(Palette.textPrimary).lineLimit(1).truncationMode(.middle)
                                .help(file.url.path)
                            FileSummaryLabel(url: file.url, revision: model.metadataRevision)
                            if let summary = result?.outputSummary {
                                Text(summary.text).font(.system(size: Palette.TypeSize.caption)).monospacedDigit()
                                    .foregroundStyle(summary.isSmaller ? Palette.success : Palette.textSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .accessibilityIdentifier("file.outputSummary.\(file.id)")
                            }
                            if let error = result?.error {
                                Text(error).font(.system(size: Palette.TypeSize.caption)).foregroundStyle(Palette.danger)
                                    .lineLimit(2).help(error)
                            }
                        }
                        Spacer(minLength: 12)
                        if let job { JobStateBadge(job: job) }
                        Button {
                            selection.select(file.id, order: model.files.map(\.id))
                            showPreview(file)
                        } label: { Image(systemName: "eye") }
                            .buttonStyle(.plain).foregroundStyle(Palette.textSecondary)
                            .help("快速查看原文件（空格）")
                            .accessibilityLabel("快速查看 \(file.name)")
                            .accessibilityIdentifier("file.preview.\(file.id)")
                        if let output = result?.output {
                            Button("对比结果") {
                                ComparisonWindow.shared.present(pairs: model.results.compactMap(\.comparison), selectedOutput: output)
                            }
                                .buttonStyle(.plain)
                                .font(.system(size: Palette.TypeSize.caption, weight: .medium))
                                .foregroundStyle(Palette.brand)
                                .padding(.horizontal, 9).padding(.vertical, 4)
                                .background(Capsule().fill(Palette.brandSoft))
                                .contentShape(Capsule())
                                .accessibilityLabel("对比 \(file.name) 的转换结果")
                                .accessibilityIdentifier("file.compare.\(file.id)")
                        }
                        if !model.isConverting {
                            Button { model.remove(file) } label: { Image(systemName: "xmark").font(.system(size: Palette.TypeSize.caption)) }
                                .buttonStyle(.plain).foregroundStyle(Palette.textSecondary)
                                .padding(5).contentShape(Rectangle())
                                .help("从列表移除，保留原文件")
                                .accessibilityLabel("移除 \(file.name)")
                                .accessibilityIdentifier("file.remove.\(file.id)")
                        }
                    }
                    .padding(.vertical, 12).padding(.horizontal, 10)
                    .background(selected ? Palette.brandSoft.opacity(0.65) : Color.clear)
                    .clipShape(RoundedRectangle(cornerRadius: Palette.Radius.control))
                    .contentShape(Rectangle()).onTapGesture { selectFileRow(file) }
                    .accessibilityElement(children: .contain)
                    .id(file.id)
                    .contextMenu {
                        Button("快速查看") { showPreview(file) }
                        Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([file.url]) }
                        Button(selected && selection.ids.count > 1 ? "移除选中的 \(selection.ids.count) 个文件" : "从列表移除") {
                            model.remove(ids: selected ? selection.ids : [file.id])
                        }.disabled(model.isConverting)
                    }
                    Divider().overlay(Palette.line.opacity(0.35))
                }
              }.padding(.horizontal, 10).padding(.top, 4)
            }
            .accessibilityIdentifier("files.list")
            .background(FileListKeyboardHandler(focusRequest: fileListFocusRequest, onTab: { backwards in
                if model.isConverting {
                    focusedControl = backwards || model.cancelRequested ? .settings : .cancel
                } else { focusedControl = backwards ? .addFiles : .outputFormat }
            }) { action in
                switch action {
                case .preview: showPreview()
                case .remove:
                    if !model.isConverting { model.remove(ids: selection.ids) }
                case .selectAll:
                    selection.selectAll(model.files.map(\.id))
                case .clear: selection.clear()
                case let .move(step, extend):
                    if let target = selection.move(step, order: model.files.map(\.id), extend: extend) {
                        proxy.scrollTo(target, anchor: .center)
                    }
                }
            })
            HStack {
                Text(selection.ids.isEmpty ? "⌘ 点击多选" : "已选 \(selection.ids.count) / \(model.files.count)")
                Spacer()
                // 快捷键提示只在选中文件后出现；平时列表底部不常驻一整行说明
                if !selection.ids.isEmpty { Text("空格预览 · Delete 移除 · 原文件保留") }
            }
            .font(.system(size: Palette.TypeSize.micro)).foregroundStyle(Palette.textSecondary)
            .padding(.horizontal, 20).padding(.vertical, 7)
        }
        .frame(maxHeight: .infinity)
        .background(
            // 冥滩：转换期间文件列表底下陆续浮现 BT 手印，完成后消散
            HandprintField(active: theme.isBeach && model.isConverting, size: 40, maxOpacity: 0.32)
                .background(Palette.surface)
        )
        }
    }

    /// 行选择保留独立的预览/对比/移除按钮；范围按当前列表顺序计算。
    private func selectFileRow(_ file: InputFile) {
        let modifiers = NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags
        selection.select(file.id, order: model.files.map(\.id), extend: modifiers.contains(.shift), toggle: modifiers.contains(.command))
        focusedControl = nil
        fileListFocusRequest += 1
    }

    /// 多选时只预览选中组；眼睛按钮先选中单项，右键未选行只预览该行。
    private func showPreview(_ target: InputFile? = nil) {
        if let target, !selection.ids.contains(target.id) { previewItems = [target.url] }
        else { previewItems = model.files.filter { selection.ids.contains($0.id) }.map(\.url) }
        previewURL = target?.url ?? previewItems.first
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 0) {
            if model.supportsSpreadsheetPDFLayout {
                HStack(spacing: 12) {
                    Text("Excel 排版").font(.system(size: Palette.TypeSize.label)).foregroundStyle(Palette.textSecondary)
                        .frame(width: 60, alignment: .leading)
                    Picker("Excel 排版", selection: $model.spreadsheetPDFLayout) {
                        ForEach(SpreadsheetPDFLayout.allCases) { layout in
                            Text(layout.title).tag(layout)
                        }
                    }.labelsHidden().frame(width: 160)
                        .accessibilityIdentifier("task.spreadsheet-pdf-layout")
                    Text("适配页宽：A4 横向，1 页宽，高度自动")
                        .font(.system(size: Palette.TypeSize.caption)).foregroundStyle(Palette.textSecondary)
                    Spacer(minLength: 0)
                }.padding(.bottom, 10)
            }
            HStack(alignment: .top, spacing: 12) {
                Text("输出格式").font(.system(size: Palette.TypeSize.label)).foregroundStyle(Palette.textSecondary)
                    .frame(width: 60, alignment: .leading).padding(.top, 5)
                VStack(alignment: .leading, spacing: 8) {
                    formatSelector
                    HStack(spacing: 12) {
                        if let format = model.selectedFormat {
                            Text(format.conversionHint)
                                .font(.system(size: Palette.TypeSize.caption)).foregroundStyle(Palette.textSecondary)
                                .lineLimit(1).layoutPriority(-1).help(format.hint)
                        }
                        Spacer()
                        if model.selectedFormat?.supportsTaskQuality == true {
                            Text("本次质量").font(.system(size: Palette.TypeSize.caption)).foregroundStyle(Palette.textSecondary)
                            Picker("本次质量", selection: $model.taskQuality) {
                                ForEach(TaskConversionQuality.allCases) { quality in
                                    Text(quality == .defaults ? "默认（\(defaultQualityTitle)）" : quality.title).tag(quality)
                                }
                            }.labelsHidden().frame(width: 138)
                                .accessibilityIdentifier("task.quality")
                                .help("仅用于按当前设置开始的新批次；重试沿用原批次参数。不会更改设置中的默认质量，也不会缩小图片尺寸。")
                        }
                        if model.currentKind == .image {
                            Toggle("移除元数据", isOn: $model.stripMetadata).font(.system(size: Palette.TypeSize.caption))
                                .toggleStyle(BrandCheckboxStyle()).help("仅影响输出图片，保留原文件")
                        }
                    }
                }
            }.padding(.bottom, 10)
            if let format = model.selectedFormat {
                ConversionImpactLabel(input: .main(model.files, revision: model.metadataRevision), format: format).equatable()
            }
            HStack(spacing: 12) {
                Text("保存到").font(.system(size: Palette.TypeSize.label)).foregroundStyle(Palette.textSecondary)
                    .frame(width: 60, alignment: .leading)
                Menu {
                    Button("原文件所在文件夹") { model.useSourceFolder = true }
                    Button("选择文件夹…") { choose(directory: true) }
                } label: {
                    Label(saveLocation, systemImage: "folder").font(.system(size: Palette.TypeSize.label))
                        .lineLimit(1).truncationMode(.middle)
                }.help(saveLocation).accessibilityIdentifier("output.location")
                    .frame(maxWidth: 430, alignment: .leading)
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 12).background(Palette.canvas)
    }

    /// 格式不多（≤ 12 个，窄窗口会折成两行）时直接排成胶囊，一眼看全；格式再多才退回下拉框。
    @ViewBuilder
    private var formatSelector: some View {
        let formats = model.availableFormats
        if formats.count <= 12 {
            FormatChips(formats: formats, selection: $model.selectedFormat)
                .focusable().focused($focusedControl, equals: .outputFormat)
        } else {
            Picker("输出格式", selection: $model.selectedFormat) {
                ForEach(formats) { format in Text(format.name).tag(Optional(format)) }
            }.labelsHidden().frame(width: 140)
                .focusable().focused($focusedControl, equals: .outputFormat)
        }
    }

    /// 转换前底部左侧给出本批的去向，不再重复顶部已有的“N 个文件”。
    private var footerSummary: String {
        guard !model.isConverting, model.jobs.isEmpty, !model.files.isEmpty,
              let format = model.selectedFormat else { return model.taskSummary }
        let place = model.useSourceFolder ? "原文件所在文件夹" : model.outputDirectory.lastPathComponent
        return "将转换为 \(format.name) · 保存到 \(place)"
    }

    /// 每个阶段只强调一个动作，取消与重新转换不会冒充默认的下一步。
    private var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.isConverting {
                ProgressView(value: model.progress).progressViewStyle(BrandProgressStyle())
            }
            if let note = actionNote {
                Label(note, systemImage: model.primaryAction == .newBatch ? "info.circle" : "arrow.clockwise")
                    .font(.system(size: Palette.TypeSize.caption)).foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 12) {
                Text(footerSummary).font(.system(size: Palette.TypeSize.caption)).foregroundStyle(Palette.textSecondary)
                    .lineLimit(2)
                Spacer(minLength: 16)
                if !model.files.isEmpty {
                    if model.isConverting {
                        Button(model.cancelRequested ? "取消中…" : "取消任务") { model.cancelConversion() }
                            .disabled(model.cancelRequested).accessibilityIdentifier("task.cancel")
                            .focusable().focused($focusedControl, equals: .cancel)
                    } else if !model.jobs.isEmpty {
                        if model.primaryAction == .reveal {
                            Button("新建一批") { model.clear() }.accessibilityIdentifier("task.newBatch")
                        } else if model.succeededCount > 0 {
                            Button("查看已完成") { model.revealLastOutput() }
                        }
                        Menu {
                            if model.failedCount > 0 && model.primaryAction != .retry {
                                Button("重试失败项（\(model.failedCount)）") { model.retryFailed() }
                            }
                            if model.cancelledCount > 0 && model.primaryAction != .resume {
                                Button("继续未完成（\(model.unfinishedCount)）") { model.resumeUnfinished() }
                            }
                            Button("用当前设置重新转换全部（\(model.files.count)）") { model.convertAll() }
                                .disabled(model.selectedFormat == nil)
                        } label: { Image(systemName: "ellipsis") }
                            .menuStyle(.borderlessButton).fixedSize().help("其他转换操作")
                            .accessibilityLabel("其他转换操作")
                    }
                    if !model.isConverting && hasPartialSelection {
                        Button("转换所选 \(selection.ids.count) 个") { model.convertSelected(ids: selection.ids) }
                            .disabled(model.selectedFormat == nil)
                            .help("按当前设置开始新批次，仅处理所选文件；替换上次批次状态，磁盘文件保留")
                            .accessibilityIdentifier("task.selected")
                    }
                    Button(model.primaryActionTitle) { model.performPrimaryAction() }
                        .keyboardShortcut(.return, modifiers: .command)
                        .buttonStyle(BrandPrimaryButtonStyle()).disabled(!model.primaryActionEnabled)
                        .help(model.primaryActionNote ?? "⌘ Return 执行")
                        .accessibilityIdentifier("task.primary")
                } else {
                    Label("文件在本机处理", systemImage: "lock.shield")
                        .font(.system(size: Palette.TypeSize.caption)).foregroundStyle(Palette.textSecondary)
                }
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 14).background(Palette.surface)
    }

    // MARK: 动作

    private func choose(directory: Bool = false) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = directory
        panel.canChooseFiles = !directory
        panel.allowsMultipleSelection = !directory
        guard panel.runModal() == .OK else { return }
        if !directory { model.add(urls: panel.urls) }
        else if let url = panel.url {
            model.outputDirectory = url
            model.useSourceFolder = false
        }
    }

    static func load(_ providers: [NSItemProvider], completion: @escaping ([URL]) -> Void) {
        let group = DispatchGroup()
        let urls = OSAllocatedUnfairLock(initialState: Array<URL?>(repeating: nil, count: providers.count))
        for (index, provider) in providers.enumerated() {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                urls.withLock { $0[index] = url }
                group.leave()
            }
        }
        group.notify(queue: .main) { completion(urls.withLock { $0.compactMap { $0 } }) }
    }
}

/// 文件简介在后台读取；列表重试或任务完成后重新核验修改时间，避免显示旧的分辨率与体积。
struct FileSummaryLabel: View {
    let url: URL
    var revision = 0
    @State private var metadata: FileMetadataSnapshot?

    var body: some View {
        Text(metadata?.summary ?? "正在读取文件信息…")
            .font(.system(size: Palette.TypeSize.caption))
            .foregroundStyle(Palette.textSecondary)
            .lineLimit(1)
            .help([metadata?.summary, metadata?.exactSizeText].compactMap { $0 }.joined(separator: "\n"))
            .task(id: revision) {
                let snapshot = await FileMetadataReader.read(url)
                guard !Task.isCancelled else { return }
                metadata = snapshot
            }
    }
}
