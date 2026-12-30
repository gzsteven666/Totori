# 批量图片与重试

用户可以一次转换一批图片，保留同名文件并只重试失败项。

## Sub-features

批量写出、同名避让、取消和重试。

## How to get to it (user POV)

从主窗口选择或拖入多张图片，选择 JPEG 和统一输出目录，点击转换。也可以拖入格式花瓣。

## Driving it with verify.sh

运行 `smoke`。输出必须为两张可解码的 JPEG，原有目标内容不变。运行 `full` 查看工作流、最近任务、任务选项和交互探针的逐项结果。核对重试沿用原设置，取消没有未发布文件残留。

## Gotchas

脚本测量主窗口模型到文件写出，不包含列表绘制。花瓣触发和主窗口重试须分别核对。

## 批量计时和内容核对

```sh
python3 scripts/bench-long.py "$before" "$after" --icons --webp --rounds 5
python3 scripts/bench-long.py "$before" "$after" --audio-only --rounds 5
```

用两个带检查入口的 Release 构建。脚本交替运行，核对输出文件名、数量及每个文件的内容。WAV 与 FLAC 互转还要把整组解码后对照 PCM。不要把主窗口模型计时称为绘制耗时。两版都支持时可设置 `TOTORI_BENCH_WINDOW=1` 纳入隐藏窗口布局，单独汇报。
