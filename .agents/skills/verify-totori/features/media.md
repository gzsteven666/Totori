# 长视频导出

用户可保留兼容音轨和字幕，也可按质量选项重编码。

## Sub-features

重编码、直接复制、字幕映射及不兼容拒绝。

## How to get to it (user POV)

从主窗口添加视频并选择目标容器。也可将视频拖到格式花瓣。需要多轨保留时选 MKV。

## Driving it with verify.sh

先运行 `full` 检查多音轨、字幕和超时。比较版本时另运行 `python3 scripts/bench-reencode.py "$before" "$after" --rounds 5`，两个变量分别指向基线和本轮带探针的 Release 可执行文件。核对视频包数、与输入不同的重编码载荷、两版视频哈希、逐轨音频数据和字幕文字及时间。

## Gotchas

默认造样需要 libx264、libx265、libvpx-vp9、libmp3lame 和 libopus。原有 AVI 和 WMV 只输出第一条音轨且不支持字幕。测试片不能代表所有 HDR 输入。
