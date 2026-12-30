# 浮窗与花瓣

用户暂存文件引用，通过菜单或拖放选择动作。

## Sub-features

多选、移除、撤销、浮窗预览、花瓣点击和键盘确认。

## How to get to it (user POV)

从菜单栏打开浮窗或拖入文件，选择文件后移除再撤销。拖到花瓣或从菜单启动，使用回车确认或 Esc 退出。

## Driving it with verify.sh

运行 `full`。分别检查 shelf-ui、shelf-enhancements、fan-safety、menu-mode、interactions 的输出。核对撤销次序和选择、原件未变、单次确认只触发一次和取消不执行。

## Gotchas

菜单探针会抑制最终动作。它可以验证触发次数，转换内容还需用批量入口检查。

## 主题和动效

检查 `theme`、`assets`、`paw`、`paw-tick` 和 `fan-safety`。快速切换主题时设置页应保留当前标签，反复拖入和离开后抓取姿态应恢复。冥滩的白手印要保留掌心留白和两条长滴痕，拖入时出现涟漪。轮盘手印应让开文件名，轨迹应停止刷新。核对“减少动态效果”下的静态提示。集中和展开的花瓣都要让开文件卡片和标题。

查看离屏绘制成本可运行 `"$bin" --bench-fan --offscreen -totori.theme beach`，加入 `--all` 可看完整菜单。此项测量视图渲染，不反映 Finder 的真实帧率或拖放授权。
