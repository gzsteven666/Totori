# 文件转换性能与回归验证

## 第二轮 · 实际文件转换

本轮与上一轮提交 `14af837` 比较。两侧使用相同的开发命令入口与 SwiftPM Release 设置。输入是合成后写到磁盘的真实文件，包括 3840×2160 带噪测试图、3 秒 720p/24 视频、10 秒音频、12 页 A4 PDF 和 4 份中文 DOCX。每项先预热一对，再交替顺序运行 5 对，表中为各自中位数。

计时从调用转换引擎到结果发布完成，包含启动外部工具、读写和编码。DOCX 还包括整批预取。计时不含 Totori 本身启动、输入生成、结果校验和 UI 刷新。短音视频受进程启动影响较大，结果不能外推到长片。每对检查输出名称、数量和非空，首对解码比较，后续先比较字节，字节不同再用 ffmpeg 的 framemd5 比对解码结果。该检查不保证所有元数据完全相同。

| 工作负载 | 上轮 ms | 本轮 ms | 倍数 |
|---|---:|---:|---:|
| 4K JPEG 缩到 1600 px，输出 JPEG | 122.96 | 49.10 | 2.50× |
| 4K JPEG 缩到 1600 px，输出 PNG | 177.21 | 103.21 | 1.72× |
| 4K PNG → WebP | 1142.97 | 663.68 | 1.72× |
| MP4 → PNG 封面 | 225.57 | 112.10 | 2.01× |
| MP4 → MP3 | 199.37 | 59.92 | 3.33× |
| WAV → FLAC | 199.75 | 70.37 | 2.84× |
| MP4 → MKV | 333.84 | 164.83 | 2.03× |
| 12 页 PDF → PNG | 247.22 | 132.69 | 1.86× |
| 4K JPEG → PNG 原尺寸 | 390.19 | 390.38 | 1.00× |
| 4 份 DOCX → PNG | 5538.95 | 1493.74 | 3.71× |

4 份 DOCX 共产出 12 张图片，最后一轮预取命中从 0 份增到 4 份。原尺寸 JPEG 转 PNG 的耗时差异约 0.05%，视为持平。测试使用 ffmpeg 9.0.1、cwebp 1.6.0 和 LibreOffice 26.8.0.3。

### 调整和边界

- 缩图直接交给目标编码器。普通单帧、无透明通道、无需旋转或缩放的 8 位 RGB PNG 可直接交给 cwebp。其余保留 ImageIO 路径。未改变质量档位、码率、帧率和分辨率设置。
- 一次 ffprobe 读取流信息、字幕及片长。子进程退出由通知唤醒，保留管道读取、取消和停滞超时。
- 原生 PDF 只打开一次。主调用线程逐页渲染，每批至多三张位图并行编码，大页立即提交。并行会增加峰值内存。DOCX 等转图片可在一次 LibreOffice 启动中生成中间 PDF，同名文件、SVG 和需要适配页宽的表格继续走单文件路径。
- 文档预取在转换前记录大小、修改时间和文件编号。读取时不匹配就丢弃结果。相同编号、大小和修改时间无法排除内容发生变化。
- 合并编辑器、视频封面及逐页图片的写出逻辑，保留各自 JPEG 参数。生产源码本轮删除 197 行、新增 164 行，净减 33 行至 14,383 行。相对最初版本净减 27 行，测试和验证脚本另计。

### 复现

需要本机安装 ffmpeg、ffprobe、cwebp、LibreOffice，以及 macOS 的 Swift 和 textutil。两个版本在独立构建目录中使用相同的字体配置。不要同时运行其他使用 Totori 专用 LibreOffice 配置的任务。

```sh
set -eu
base=$(mktemp -d)
git archive 14af837 | tar -x -C "$base"
cp Checks/ChecksMain.swift "$base/Checks/"
(cd "$base" && swift build -c release && cp Resources/fonts.conf .build/release/)
swift build -c release
cp Resources/fonts.conf .build/release/
python3 scripts/bench-convert.py "$base/.build/release/Totori" .build/release/Totori --docs --rounds 5
```

### 额外验证

- 实际构建、严格签名复核、转换自检 56/56、中文 PDF 和表格检查 13/13 均通过。未更新已安装应用或验证完整分发包。
- Debug 和 Release 的属性测试覆盖交错音轨、封面与字幕流，1、2、3、4、10 页 PDF 输出名称、进度、取消及暂存清理，预取筛选，PNG、JPEG、TIFF 的裁剪、涂黑与原件保护。另以 32 份 TIFF 输入开关元数据清除做了 64 组缩图对照，解码后 RGBA 像素一致。
- Z3 本轮新增 5 条成立的模型断言、2 个反例，累计 12 条成立、4 个反例。旧版三页 PDF 末次进度为 0.9999999999999999。调整除法顺序后，IEEE 754 双精度模型在 1 至 128 页验证末次为 1。另一个反例是转换期间源文件被替换，事后才采样的旧缓存会把新版源文件和旧结果配对。模型证明新旧文件标记不同时不会命中。未对整个 Swift 程序、操作系统调度或外部编码器做形式化证明。

## 第一轮 · 格式选择

基线为 `4e743001dc5491f45e2da68b774f217bd4365f72`，本地环境为 Apple M4、macOS 27.4、Swift 6.2.1。本节数字只描述格式选择。未测量整批文件编码、磁盘读写或整窗渲染的加速比。

### 基准

每批 1,000 个不同路径，按脚本中的扩展名循环，文件内容不参与判断。两版分别预热后取 11 轮中位数，逐轮校验返回值，两版输出格式及顺序相同。模型测试每轮先重新赋值文件列表，使首次读取从空缓存开始。10 次重复读取是设定的负载，没有假定实际窗口固定刷新 10 次。

| 测量范围 | 原版 ms | 本版 ms | 加速倍数 |
|---|---:|---:|---:|
| 图片，目录函数单次 | 26.362 | 0.556 | 47.4 |
| 文档，目录函数单次 | 12.183 | 0.534 | 22.8 |
| 媒体，目录函数单次 | 12.707 | 0.483 | 26.3 |
| 压缩包，目录函数单次 | 11.595 | 0.677 | 17.1 |
| 图片，AppModel 首次加 10 次重复读取 | 291.315 | 0.706 | 412.4 |

单次测试用 `swiftc -O`。模型测试使用 SwiftPM Release。在仓库根目录执行以下命令，基线只引入同一份测速入口。

```sh
set -eu
scripts/bench-formats.sh 4e74300
scripts/bench-formats.sh
base=$(mktemp -d)
git archive 4e74300 | tar -x -C "$base"
cp Checks/FormatBench.swift "$base/Checks/"
sed '/if CommandLine.arguments.contains("--properties") {/,/^    }$/d' Checks/ChecksMain.swift > "$base/Checks/ChecksMain.swift"
(cd "$base" && swift run -c release Totori --bench-available)
swift run -c release Totori --bench-available
```

同一批次只为每种稳定扩展名计算一次候选集合。GIF 看帧数，gz 看完整文件名，ts 先检查同步字节。文件列表变更使模型缓存失效。GIF、ts、未知后缀及无后缀输入不跨刷新复用。假设一次查询期间文件内容稳定，进程内系统编码能力不变。

## 历史修复与测试边界

基线有 45 个提交，GitHub Issues 查询返回空列表。首个提交已是 0.3.8，无法从这段历史枚举之前的所有缺陷。下表列出能定位的行为及测试边界。用 `swift run Totori --properties` 运行确定性生成测试，CI 的 build 任务执行同一命令。

| 提交 | 生成或穷举的情形 | 仍依赖其他验证 |
|---|---|---|
| 4e74300 | 长错误尾部、缺失音视频流、ProRes 和字幕重试 108 种状态组合 | 真实硬件失败由模拟返回值代替 |
| c993f7d、8c8b8f5、fab6f79 | HUD 显隐和进度、旧计时器、新旧拖拽计数与文件数量 | 另跑拖拽模拟，未测 CPU |
| b1e2e85 | 面板、窗口标识和标题组合 | 未在真实菜单关闭后重开窗口 |
| 3daed2a、caf8938、caf360a、24ea09a | 文件头、TS 长度、编码能力、混合批次、重复和换序、ODS/ODP、GIF 失效 | 目录过滤不能保证任意文件可解码 |
| 388c629、0efaa2e | 多音轨映射、码率上下界、字幕源序号和连续输出序号 | 另跑真实媒体自检 |
| 379d334、58a5b52、8f2b25e | 8 种 EXIF 方向 × 两种色域 × 两种位深、持续进展与空闲中止 | 检查方向尺寸、位深、色域，未做镜像逐像素比对 |
| c3f3080 | 读缓冲边界、分块中文、无换行末行、长 stderr 尾部 | 孙进程持管道时仍有两秒等待上限 |
| cecc1e2 | 1、6、160 行工作簿的中文、页面属性和原件字节 | 另用 LibreOffice 验证分页与字体 |
| 本次发现 | 同名避让、无后缀 input 同格式转换、裁剪边界、花瓣间距 | 未穷举外部进程同时改名 |

队列调度、共享 LibreOffice 配置、文档批处理、安装与 CI 环境故障未全部转成属性测试。没有证明所有功能等价。保留原自检、开发探针和发布脚本。生产 Swift 行数由 14,410 变为 14,416，合并了输出命名、编辑坐标和花瓣半径算法，未实现减半。

## 形式化模型

运行 `uv run --no-project --with z3-solver==4.13.4.0 scripts/prove-invariants.py`。脚本先检查前提可满足，再让 Z3 寻找违反断言的赋值。第一轮的七个否定式不可满足，两条旧假设有反例。模型手工对应实现，使用布尔值、数学整数与实数，不涵盖 Swift 浮点舍入、线程交错或外部工具行为。

- 格式交集以全目录为初值，对任一候选逐步取逻辑与。重复、交换输入保持成员资格，增加输入不能扩大集合。删除元素保留目录顺序。
- 裁剪按轴独立计算。最小长度在 [0,1] 内时，区间包含裁到边界后的两端且不越界。旧实现从 0.99 拖到 1，最小长度 0.02 导致右端为 1.01。
- 码率在 0.5 至 50 Mbps 之间。源为 100 kbps、估算为 800 kbps 时会得到 500 kbps，推翻了无条件不超过源码率的说法。保留既有下限策略。
- 字幕从已读数和已保留数均为零开始，归纳步保证保留数不超过已读数，每步最多加一。实际参数序号另由 Swift 测试核对。
- 转码初始最多有软件编码和去字幕两次回退，每次消耗一个选项。模型证明预算递减。实际分支的终止和编码器由穷举测试核对。

## 本机复验

使用独立输出目录，依赖本机 ffmpeg、ffprobe、cwebp 和 LibreOffice。未替换已安装应用，未做带运行时的分发、公证或跨系统验证。

```sh
set -eu
tmp=$(mktemp -d)
TOTORI_OUTPUT_APP="$tmp/Totori.app" ./build.sh
"$tmp/Totori.app/Contents/MacOS/Totori" --selftest
"$tmp/Totori.app/Contents/MacOS/Totori" --probe-document-pdf
codesign --verify --deep --strict "$tmp/Totori.app"
swift run Totori --properties
swift run -c release Totori --properties
swift run Totori --simulate-drag
swift run Totori --probe-fan-safety
swift run Totori --probe-favorite-preview
```

转换自检 56/56，文档 13/13，模拟拖动 22 项，取消手势 10 项，花瓣预览 28 项。拖动探针会使用系统拖放粘贴板，应避开真实拖动操作。
