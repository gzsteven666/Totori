# 在另一台 M 系列 Mac 安装 Forma

Forma 原名 Totori。当前源码生成 `Forma.app`，旧版安装包里是 `Totori.app`。二者使用相同的偏好设置。

1. 打开 [GitHub Releases](https://github.com/gzsteven666/Totori/releases/latest)，查看发布页列出的版本和文件名。
2. 下载安装镜像并双击挂载，或下载 ZIP 后解压。
3. 将应用拖入“应用程序”。复制完成后启动应用，再推出安装磁盘。
4. 按提示开启辅助功能权限。需要读取访达选中项时，允许应用控制访达。
5. 拖入一张图片转成 JPEG 或 WebP，再试视频和文档，核对输出。

系统要求：Apple Silicon（M1 或更新），macOS 13+。无需 Homebrew、Java、Python 或另装 LibreOffice。App 占用约 1 GB，文档引擎占主要空间。

此版尚未使用 Apple Developer ID 签名或公证。如果被系统阻止，确认本包来源后，到“系统设置 → 隐私与安全性”查看“仍要打开”。不要关闭 Gatekeeper。若公司 MDM 不允许，应交由管理员批准。

升级时先退出正在运行的版本。确认新应用能启动、设置保留后，可移除旧的应用副本。另一台 Mac 使用默认设置，拖拽格式快捷键为 Shift。

核对安装包时，在终端输入 `shasum -a 256` 和空格，将下载文件拖进终端，按回车。将结果与同版发布页的 `SHA256SUMS.txt` 比对。

0.3.9 使用内置字体配置读取 Mac 系统及用户字体，修复中文 PDF 空白。Excel（`.xlsx` / `.xls`）转 PDF 时，主窗口的“Excel 排版”默认保留原表设置；选“适配页宽”后按 A4 横向、1 页宽、高度自动导出，长表仍纵向分页。原文件不修改。缺少原字体时会使用替代字体，换行可能不同。

依赖许可证在 App 的 `Contents/Resources/ThirdPartyLicenses` 和内置 LibreOffice 的 `Contents/Resources` 中。对应编码工具源码随同版 Release 提供。
