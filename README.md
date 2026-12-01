# latency-opt-kernel

面向桌面交互响应速度的**内核低延迟优化补丁集**。

设计主线：让"刚从 I/O 睡醒的任务"获得优待——更早被调度、更快拿到 CPU、更少被回收路径拖累；同时把内核的定时器、空闲状态、回写与网络参数调整到延迟优先。

- 源码改动：**14 个文件，+69/-25 行**
- 配置改动：**13 项**
- 基线内核树：`Makefile` 版本为 **7.4.0-rc2**（工作区目录名 `linux-6.18` 为历史命名，与实际版本不一致）
- 编译验证：已完整编译产出 `bzImage`（见 [BUILD.md](BUILD.md)）

## 目录结构

```
patches/latency-opt-v1.patch   # 源码补丁
config/latency-opt.config      # 完整内核配置（可直接替换 .config）
scripts/apply-optimizations.sh # 一键应用补丁 + 配置
scripts/setup-env.sh           # 安装依赖 → 应用 → 编译 → 校验和 → QEMU 冒烟启动
```

## 应用

```bash
# kernel 目录需与补丁基线为同一版本（7.4.0-rc2）
cd /path/to/kernel
/path/to/latency-opt-kernel/scripts/apply-optimizations.sh "$PWD"
make -j$(nproc)
```

或一条命令完成依赖安装、打补丁、编译与 QEMU 冒烟启动：

```bash
./scripts/setup-env.sh /path/to/kernel
```

> 注意：补丁用 `git apply` 应用，基线版本不一致会失败；这是特性不是缺陷。

## 优化主线

### 1. 调度器：交互任务优待

```
任务阻塞在 I/O（in_iowait=1）
  └→ 唤醒时打 PF_INTERACTIVE                    (kernel/sched/core.c)
       ├→ place_entity: 用半个 base_slice 放置   → EEVDF 截止期更早
       ├→ wakeup_preempt_fair: 满足条件立即抢占  → 不等下一个 tick
       └→ NEXT_BUDDY: 落在唤醒者 CPU 上           → 缓存热
  └→ io_schedule_finish 清除 PF_INTERACTIVE       → 优待只持续一次唤醒
```

配套调参：`base_slice` 0.7ms→0.5ms、`migration_cost` 500μs→200μs、`cfs_bandwidth_slice` 5ms→1ms。

| 文件 | 改动 | 值 |
|---|---|---|
| `kernel/sched/fair.c` | `sysctl_sched_base_slice` | 0.7ms → **0.5ms** |
| `kernel/sched/fair.c` | `sysctl_sched_migration_cost` | 500μs → **200μs** |
| `kernel/sched/fair.c` | `sysctl_sched_cfs_bandwidth_slice` | 5ms → **1ms** |
| `kernel/sched/fair.c` | `place_entity` 交互任务半切片 | 新增 |
| `kernel/sched/fair.c` | `wakeup_preempt_fair` 预测抢占 | 新增（要求 wakee 已 eligible 且领先） |
| `kernel/sched/core.c` | I/O 唤醒打标 + 结束后清标 | 新增 |
| `include/linux/sched.h` | `PF_INTERACTIVE 0x02000000` | 新增（占用原 HOLE 位） |
| `kernel/sched/features.h` | `PREDICTIVE_PREEMPT` / `NEXT_BUDDY` | 开启 |

### 2. 内存：保留缓存 + 提前回收 + 大页

| 参数 | 变化 |
|---|---|
| `vm.swappiness` | 60 → 10 |
| `watermark_scale_factor` | 10 → 125（提前后台回收，避免 direct reclaim 卡顿） |
| `dirty_writeback_interval` / `dirty_expire_interval` | 5s→1s / 30s→10s |
| `vm_dirty_ratio` / `dirty_background_ratio` | 20→10 / 10→5 |
| `min_free_kbytes` | 计算式 ×2 |
| `vmstat` 汇总间隔 | 1s → 10s |
| THP | 关闭 → **madvise**（避免 always 的后台 compaction 抖动） |
| khugepaged | 扫描 10s→5s，分配等待 60s→10s |

### 3. VFS 与网络

| 参数 | 变化 |
|---|---|
| `vfs_cache_pressure` | 100 → 50 |
| `busy_poll` / `busy_read` | 0 → 50μs |
| `netdev_max_backlog` | 1000 → 25000 |
| `tcp_notsent_lowat` | ∞ → 16KB |
| `tcp_slow_start_after_idle` | 1 → 0 |
| `tcp_mtu_probing` | 0 → 1 |
| `tcp_fin_timeout` | 60s → 30s |

### 4. 内核配置

| 选项 | 变化 |
|---|---|
| `CONFIG_PREEMPT` | lazy → **full**（运行时 `preempt=` 仍可切换） |
| `CONFIG_HZ` | 1000 |
| `CONFIG_TRANSPARENT_HUGEPAGE_MADVISE` | 开启 |
| `CONFIG_NO_HZ_FULL` | 开启（配合 `nohz_full=` 隔离 CPU） |
| `CONFIG_DEFAULT_BBR` | cubic → bbr |
| `CONFIG_CPU_IDLE_GOV_TEO` | menu → teo |
| `CONFIG_INTEL_IDLE` | 启用（精确 C-state 控制） |
| `CONFIG_SCHED_CORE` | 启用（SMT 核调度） |
| `CONFIG_SCHED_AUTOGROUP` | 启用（会话级公平分组） |
| `CONFIG_CPU_FREQ_DEFAULT_GOV_PERFORMANCE` | userspace → performance |
| `CONFIG_CONSOLE_LOGLEVEL_DEFAULT` | 7 → 4 |

## 审查修复记录

第一轮实现存在四个问题，已修复：

1. **标志位永不清理**：`PF_INTERACTIVE` 只在唤醒时置位，导致曾 I/O 过的任务永久享受半切片与预测抢占。现在在 `io_schedule_finish()` 中清除，优待只覆盖一次唤醒。
2. **破坏负载均衡不变量**：原方案在 `reweight_eevdf()` 内篡改入参权重，使 `se->h_load.weight` 与 `se->load.weight` 不一致，影响 `h_load` 计算。已整段移除，改用半切片达成同样目的。
3. **预测抢占抖动**：原判据只看 `|Δvruntime| < base_slice`，对落后于当前的 wakee 也会抢占。现在要求 `entity_eligible()` 为真且 wakee 确实领先，保持 EEVDF 公平性。
4. **标志位取值冲突**：`0x02000000` 与占位宏 `PF__HOLE__02000000` 同值，已删除占位宏。

## 运行时调参 / 回退

```bash
echo 1 > /sys/kernel/debug/sched/features/PREDICTIVE_PREEMPT   # 关闭预测抢占
echo 1 > /sys/kernel/debug/sched/features/NEXT_BUDDY           # 关闭缓存亲和
sysctl -w vm.swappiness=60
sysctl -w net.ipv4.tcp_congestion_control=cubic
echo always > /sys/kernel/mm/transparent_hugepage/enabled
```

## 已知取舍

- `watermark_scale_factor=125` 提高后台回收积极度；内存 < 4GB 的机器建议降到 50。
- THP 用 `madvise`：显式 `MADV_HUGEPAGE` 的程序仍能拿到大页，其余走普通页以减少抖动。
- `PREEMPT=full` 略降吞吐换最低唤醒延迟；可用内核参数 `preempt=lazy` 回退。
- `CPU_FREQ_DEFAULT_GOV_PERFORMANCE` 会让 `intel_pstate` 拉满频率，笔记本建议改 `schedutil`。
- `CONFIG_CONSOLE_LOGLEVEL_DEFAULT=4` 会隐藏部分早期日志，排障时加 `loglevel=7`。
- `netdev_budget_usecs` 保持默认：源码注释要求不得低于 2 jiffy，减半会破坏超时保证，已明确放弃。

## 许可

MIT，见 [LICENSE](LICENSE)。
