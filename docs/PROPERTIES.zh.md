# 格式选择性能与回归验证

基线为 `4e743001dc5491f45e2da68b774f217bd4365f72`，本地环境为 Apple M4、macOS 27.4、Swift 6.2.1。性能数字只描述格式选择。未测量整批文件编码、磁盘读写或整窗渲染的加速比。

## 基准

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

运行 `uv run --no-project --with z3-solver==4.13.4.0 scripts/prove-invariants.py`。脚本先检查前提可满足，再让 Z3 寻找违反断言的赋值。七个否定式不可满足，两条旧假设有反例。模型手工对应实现，使用布尔值、数学整数与实数，不涵盖 Swift 浮点舍入、线程交错或外部工具行为。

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
