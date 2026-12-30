# Totori

**把文件拖进来，交给小爪子。**

Totori 是一个常驻菜单栏的 macOS 本地文件转换工具。森林绿、凝胶质感和会主动抓住文件的小爪子，让格式转换、文件暂存与结果对比集中在一个轻巧的界面里。

[下载 Apple Silicon 完整安装包](https://github.com/gzsteven666/Totori/releases/latest) · [安装说明](docs/INSTALL.zh.md) · [详细操作](README-zh.md) · [第三方依赖](THIRD_PARTY_NOTICES.md)

![源码版的五种主题。上排为主窗口拖入区，下排为花瓣和抓取状态。](docs/screenshots/themes.png)

[查看 0.3.9 版主窗口](docs/screenshots/main.jpg)

## 从拖入到拿走

- **拖拽花瓣**：拖动文件时按住 ⇧ Shift，移到目标格式，小爪子抓住文件后松手转换。顶部 JPEG 花瓣会提示透明背景的变化。
- **批量转换**：转换全部或选中项；支持取消当前任务、只重试失败项、继续未完成项。保留原件，同名输出自动避让。
- **文件简介**：图片显示像素与大小，视频增加时长，音频显示时长，PDF 显示页数。
- **文件浮窗**：拖入暂存、拖到访达拿走，支持撤销、网格/列表、紧凑模式与位置记忆。移除的是引用，磁盘原文件保留。
- **转换前后对比**：并排、分界线、缩放、锁定原图与批量上一张/下一张；显示体积变化。
- **最近任务**：查看本次运行中的最近十个批次，打开结果、对比或重试；退出后清空。
- **文件工具**：裁剪、标注、压缩、修剪、PDF 合并与拆页、ZIP 打包等。

| 图片对比 | 文件浮窗 |
| --- | --- |
| ![转换前后对比](docs/screenshots/comparison.jpg) | ![文件浮窗与撤销](docs/screenshots/shelf.jpg) |

截图使用合成测试文件；森林绿、凝胶质感与爪子保留在正式版中。

## 安装到另一台 Mac

1. 打开 [Releases](https://github.com/gzsteven666/Totori/releases/latest)。
2. 推荐下载 **`Totori-0.3.9-macOS-arm64.dmg`**，双击打开安装镜像。
3. 将窗口左侧的 **Totori.app** 拖到右侧 **Applications（应用程序）**，等待复制完成，再从“应用程序”启动 Totori 并推出安装磁盘。

也提供 ZIP 版，解压后把 App 拖入“应用程序”。GitHub 自动生成的“Source code”是源码，不是安装包。

首次使用按应用提示开启辅助功能权限；使用读取访达选中项的功能时，允许对访达的自动化访问。

支持 **M 系列 Mac（arm64），macOS 13 或更高版本**。完整包已内置 FFmpeg、ffprobe、cwebp 和 LibreOffice，无需安装 Homebrew、Python、Java 或另一个 LibreOffice。App 的体积主要来自文档转换引擎。

Totori 使用本地签名，**尚未经过 Apple Developer ID 签名及公证**。若 macOS 阻止首次打开，确认来自本仓库后，在“系统设置 → 隐私与安全性”中使用“仍要打开”；不要关闭系统安全保护。公司管理策略禁止时需由公司管理员处理。原始 LibreOffice 子包保留 The Document Foundation 签名。

文件在本机处理。转换不需要联网；访问 GitHub 下载需要联网。

## 格式范围

0.3.9 (30) 修复文档转 PDF 的中文字体发现：使用 App 内独立配置读取系统及用户字体。Excel（`.xlsx` / `.xls`）转 PDF 新增“Excel 排版”选项，默认保留原表设置；“适配页宽”按 A4 横向、1 页宽、高度自动导出，不修改原件。该选项位于主窗口，长表仍纵向分页。

| 类型 | 常用输出 |
| --- | --- |
| 图片 | PNG、JPEG、HEIC、TIFF、WebP、PDF 等 |
| 文档 | PDF、DOCX、ODT、RTF、HTML、TXT 等 |
| 视频 | MP4、MOV、MKV、WebM、AVI、WMV、GIF |
| 音频 | MP3、M4A、WAV、FLAC、AIFF、Opus 等 |
| 压缩包 | ZIP 打包 |

可用输出格式随输入文件变化：演示文稿、电子表格和 PDF 只提供 PDF / HTML；csv / tsv 不提供 EPUB / Markdown；纯音频不提供视频与 GIF。多个文件一起转换时取共同支持的格式。文档复杂排版、字体和特殊编码可能影响结果；先用副本检查重要文件。大图对比采用有提示的缩略预览，动图对比显示第一帧。`.pages` 输出未实现。

### 当前源码相对 0.3.9 的变化（尚未发版）

- 修复竖拍照片转 WebP / AVIF / JP2 后方向错误；AVIF / BMP / GIF / JP2 改走 ImageIO，遵守“清除元数据”和缩边选项，JP2 在新系统上可正常写出。
- 清除元数据时保留原图色彩空间（如 Display P3）。
- MP4、MOV、MKV、WebM、AVI 和 WMV 转换时映射所有音轨，核对输出轨数与已知声道数。AVI 和 WMV 将环绕声及不支持的采样率保存为 PCM，文件可能增大。视频检查需要 ffprobe。
- MP4、MOV、MKV 和 WebM 将字幕写入视频。无法保留全部字幕时提示改用 MKV。AVI、WMV 在视频旁生成同名字幕。多条字幕加序号和可用的语言代码，如 `旅行.1.eng.srt`。同名冲突时视频与字幕一起改名，原文件保留。
- 兼容的音轨可在画面重编码时逐条复制。重编码时按源时间戳处理变帧率素材。旧播放器的限制见[影音说明](README-zh.md#视频音轨与字幕)。转码连续 120 秒没有进展才判定卡住，总时长没有固定上限。
- 图片、音视频和文档分别排队。独立的静态图片及纯音频支持批内并发。小视频可同时准备和检查，同批逐个编码画面。压缩时把外挂字幕计入总大小，没有变小就保留原件。无扩展名或扩展名不认识的文件按文件头识别类型。清元数据保留 16 位位深。
- 五套主题可在设置中切换。冥滩以深色衬托白色手印，拖入文件时泛起涟漪。其他主题使用伸爪和抓取两种姿态。
- 名字统一：可执行文件改为 `Totori`，bundle id 改为 `com.local.totori`，偏好键前缀改为 `totori.`，日志为 `~/Library/Logs/Totori.log`（超过 1 MB 自动转存为 `.1`）。首次启动会把旧版本的设置复制过来；因为 bundle id 变了，系统会重新询问“读取访达选中项”的自动化授权。
- 子进程输出读到 EOF，不再丢尾部输出或多字节字符。
- 文档引擎复用专用配置目录（`~/Library/Application Support/Totori/lo-profile`），10 个 docx 转 PDF 从 22.0 秒降到 11.9 秒（Apple M5，3 轮）。

## 从源码构建

原生 Swift / SwiftUI / AppKit，编译需要 Apple Command Line Tools：

```sh
./build.sh
```

开发构建使用本机可用的转换工具。完整分发构建还需要 Python 3.12+：

```sh
python3 scripts/build-runtime.py --work-dir "$PWD/work/portable"
python3 scripts/package-release.py --runtime-work-dir "$PWD/work/portable" --output-dir "$PWD/dist"
```

制作传统拖拽安装镜像时，可使用已签名的 App（包括从正式 ZIP 解压的 App），无需重编译程序：

```sh
python3 -m venv work/dmg-venv
work/dmg-venv/bin/python -m pip install -r scripts/dmg-requirements.txt
work/dmg-venv/bin/python scripts/build-dmg.py --app /path/to/Totori.app --output-dir dist
```

固定版本、来源与校验值见 `scripts/runtime-lock.json`、`scripts/libreoffice-lock.json`。许可证与对应源码随 Releases 提供。详见 [第三方说明](THIRD_PARTY_NOTICES.md)。仓库不包含个人测试文件、运行记录、签名证书或 Homebrew 安装目录。

## 验证

[文件转换实测、属性检查与证明范围](docs/PROPERTIES.zh.md) · [分发验收记录](docs/RELEASE_CHECKS.md)

运行安装包内的自检：

```sh
"/Applications/Totori.app/Contents/MacOS/Totori" --probe-runtime
"/Applications/Totori.app/Contents/MacOS/Totori" --selftest
"/Applications/Totori.app/Contents/MacOS/Totori" --probe-document-pdf
```

正式包只带 `--probe-runtime`、`--selftest`、`--probe-document-pdf` 三个自检入口。其余约 25 个界面与验收探针（`--probe-*`、`--dump-*` 等）放在 `Checks/`，只在开发构建里编译：

```sh
TOTORI_CHECKS=1 ./build.sh    # 带验收探针的开发构建；分发构建会拒绝这个选项
swift build                   # 可选：用 Package.swift 做 IDE 索引或快速编译检查（始终带探针）
```

`--probe-runtime` 检查四个引擎均来自当前 App；`--selftest` 生成合成样本并测试转换。测试时先退出正在运行的 Totori。分发检查脚本 `scripts/verify-release.py` 还会检查架构、签名与非系统动态依赖。

当前发行版：**0.3.9 (30)**。在 Apple Silicon / macOS 27.2 上验证；macOS 13 是编译部署目标，尚未逐个实机验证所有旧版系统。

## License

Totori's own source code is released under the [MIT License](LICENSE). The bundled
  third-party programs (FFmpeg, x264, LAME, libvpx, Opus, libwebp, libpng, LibreOffice) are independent
  programs under their own licenses; see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
