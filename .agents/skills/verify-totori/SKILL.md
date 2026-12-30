---
name: verify-totori
description: Build and exercise the macOS Totori app after changes to batch conversion, media export, document layout or AppKit and SwiftUI interactions. Verify real outputs and release behavior.
---

# 验证 Totori

## Doctor

在仓库根目录执行 `.agents/skills/verify-totori/scripts/verify.sh doctor`。核对提交、工作树、Apple Silicon、Swift 和工具路径。完整检查需要图形登录会话、LibreOffice 以及支持测试编码器的 ffmpeg。不要在另一个构建持有同一仓库的锁时启动。

## Launch and drive

运行 `.agents/skills/verify-totori/scripts/verify.sh smoke`。脚本使用 `TOTORI_CHECKS=1 ./build.sh` 生成临时签名应用，用两张图片驱动主窗口模型。观察 `files=2`、两个 JPEG 的尺寸、已有文件内容及属性测试结果。退出码为 0 且出现 `PASS verify-totori smoke` 才算成功。

运行 `.agents/skills/verify-totori/scripts/verify.sh full` 增加交互探针、转换自检和中文 PDF 检查。按[功能索引](features/README.md)选择补充检查。正式包只接受 `--probe-runtime`、`--selftest`、`--probe-document-pdf` 三种检查命令。只对带运行时的完整包要求 `--probe-runtime` 中四个工具都在包内。

## Evidence and cleanup

将命令、提交、退出码、完整输出保存在临时根目录以外，例如使用 `set -o pipefail` 后在命令末尾加 `2>&1 | tee verify-totori.log`。记录生成失败和跳过项。脚本给测试进程单独的用户目录和样本目录，退出时删除本次构建和样本，保留调用方的日志。不要同时操作系统里已安装的 Totori。不要用进程名终止应用。

检查实际输出文件。界面探针未覆盖真实的 Finder 指针轨迹或系统授权。验收这些行为时另用隔离副本做手动操作，记录输入动作和界面结果。未执行的入口写明未验证。
