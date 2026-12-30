---
name: verify-totori-invariants
description: Check Totori process cancellation, ordered batches, media preservation and cache contracts with bounded Swift traces and Z3 after changes to guards, concurrency or retry behavior.
---

# 验证 Totori 不变量

在仓库根目录执行 `.agents/skills/verify-totori-invariants/scripts/verify.sh --mutation`，需要 Swift、uv 和 Z3 4.13.4.0。日常检查可省略 `--mutation`。把输出保存在脚本临时目录外，核对退出码。

## 覆盖范围

- 同步基线 `065a471`。在 `Sources/ConversionCancellation.swift` 核对 `registerProcess`、`unregisterProcess` 和 `cancel`。先注销的回调不能再触发。先取消的令牌必须通知后来注册的进程，否则取消后仍可能启动转换。
- `Checks/CancellationProperties.swift` 调用真实实现，枚举 0 到 3 个注册及对应注销与两次取消的 2,617 种顺序。在每步检查返回标识、取消状态和回调次数。正数为注册，负数为注销，0 为取消。故障注入只在副本删除迟注册的通知，必须捕获 `[0, 0, 1, -1]`，随后原版恢复通过。
- `scripts/prove-invariants.py` 用 Z3 验证锁内操作的先后关系。第一次取消取出回调后，即使注销已返回，回调仍可能在锁外执行。模型不证明进程终止的时限、操作系统调度或所有并发交错。脚本还检查媒体选流、批次、文件标识和几何等独立数学模型，见 [验证记录](../../../docs/PROPERTIES.zh.md)。

## 判断结果

先确认 Swift 轨迹，再检查对应模型。预期错误命题输出 sat 和反例，性质的否定输出 unsat。任何不同结果、不可满足的前提或未能捕获故障都会使脚本失败。用最短失败顺序复现真实调用，检查锁的作用范围与模型是否相符。不要为通过检查而删掉反例。

比较同步基线以来的实现和断言。修改语义时先记录新契约，更新两类验证，重新注入故障和执行原版。确认一致后才更新同步基线。可用 `/maintain-formal-verification-skill` 复核。
