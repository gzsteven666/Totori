# 文档导出

用户可将宽表适配到单页宽度，也可保留原布局。

## Sub-features

原布局、适配页宽、文档逐页出图。

## How to get to it (user POV)

将 XLSX 拖入主窗口，选择 PDF，切换页宽选项并转换。另选 PNG 导出页面。

## Driving it with verify.sh

运行 `full`。核对 `--probe-document-pdf` 的中文文本、宽表页数、长表完整性和原件字节。检查 `--selftest` 的分页、文档批次隔离与损坏配置恢复。

## Gotchas

SwiftPM 二进制缺少打包字体配置。应使用脚本生成的应用。恢复检查会写坏测试配置，禁止指向生产配置。
