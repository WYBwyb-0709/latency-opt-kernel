# latency-opt-kernel

面向桌面交互响应速度的 **Linux 6.18 内核优化补丁集**。

目标：让"刚从 I/O 睡醒的任务"获得全方位优待——更早被调度、更快拿到 CPU、更少被回收路径拖累。

- 源码改动：**16 个文件，+66/-24 行**
- 配置改动：**11 项**（含 `PREEMPT=full`、THP、BBR、TEO idle、performance governor）
- 状态：已在 `linux-6.18` 上完整编译通过，产出 `bzImage` 15,123,968 字节

## 目录结构

```
patches/latency-opt-v1.patch   # 源码补丁（git apply 到干净 linux-6.18）
config/latency-opt.config      # 完整内核配置（可直接替换 .config）
scripts/apply-optimizations.sh # 一键应用补丁 + 配置
scripts/setup-env.sh           # 安装依赖 → 应用 → 编译 → 校验和 → QEMU 冒烟启动
docs/OPTIMIZATION_README.md    # 逐项说明、运行时调参、回退方法
```

## 快速开始

```bash
git clone --depth 1 --branch v6.18 https://github.com/torvalds/linux.git linux-6.18
cd linux-6.18
./../latency-opt-kernel/scripts/apply-optimizations.sh "$PWD"
make -j$(nproc)
```

或一条命令完成依赖安装、打补丁、编译、QEMU 冒烟启动：

```bash
./scripts/setup-env.sh /path/to/linux-6.18
```

## 优化主线

### 1. 调度器：交互任务全链路优待

```
任务从 I/O 等待醒来
  └→ 打 PF_INTERACTIVE 标志              (kernel/sched/core.c)
       ├→ 用一半 base_slice 放置          → EEVDF 截止期更早，优先被选中
       ├→ I/O 等待期间权重 ×2            → vruntime 增长更慢
       ├→ vruntime 差 < 1 切片即抢占     → 唤醒延迟压到最小
       └→ NEXT_BUDDY 落在唤醒者 CPU      → 缓存热，无跨核迁移
```

配套调参：`base_slice` 0.7ms→0.5ms、`migration_cost` 500μs→200μs、`cfs_bandwidth_slice` 5ms→1ms。

### 2. 内存：保留缓存 + 提前回收 + 大页

| 参数 | 变化 |
|---|---|
| `vm.swappiness` | 60 → 10 |
| `watermark_scale_factor` | 10 → 125（提前后台回收，避免 direct reclaim 卡顿） |
| `dirty_writeback_interval` / `dirty_expire_interval` | 5s→1s / 30s→10s |
| `vm_dirty_ratio` / `dirty_background_ratio` | 20→10 / 10→5 |
| `min_free_kbytes` | 计算式 ×2 |
| `vmstat` 汇总间隔 | 1s → 10s |
| THP | 关闭 → **always**，khugepaged 扫描 10s→5s、分配等待 60s→10s |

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
| `CONFIG_TRANSPARENT_HUGEPAGE_ALWAYS` | 开启 |
| `CONFIG_NO_HZ_FULL` | 开启（配合 `nohz_full=` 隔离 CPU） |
| `CONFIG_DEFAULT_BBR` | cubic → bbr |
| `CONFIG_CPU_IDLE_GOV_TEO` | menu → teo |
| `CONFIG_INTEL_IDLE` | 未启用 → **启用**（用 MWAIT 精确控制 C-state 驻留与延迟，x86 通用） |
| `CONFIG_SCHED_CORE` | 未启用 → **启用**（SMT 核调度，游戏/Proton 可用 PR_SCHED_CORE 降低兄弟线程争抢） |
| `CONFIG_CPU_FREQ_DEFAULT_GOV_PERFORMANCE` | userspace → performance |
| `CONFIG_CONSOLE_LOGLEVEL_DEFAULT` | 7 → 4 |

## 运行时调参 / 回退

```bash
echo 1 > /sys/kernel/debug/sched/features/PREDICTIVE_PREEMPT   # 关闭预测抢占
echo 1 > /sys/kernel/debug/sched/features/NEXT_BUDDY           # 关闭缓存亲和
sysctl -w vm.swappiness=60
sysctl -w net.ipv4.tcp_congestion_control=cubic
echo madvise > /sys/kernel/mm/transparent_hugepage/enabled
```

## 已知取舍

- `watermark_scale_factor=125` 提高后台回收积极度；内存 < 4GB 的机器建议降到 50。
- THP=always 在极端内存压力下可能触发 compaction；可切 `madvise`。
- `PREEMPT=full` 略降吞吐，换取最低唤醒延迟；可用内核参数 `preempt=lazy` 回退。
- `netdev_budget_usecs` 保持默认 2000μs：源码注释要求不得低于 2 jiffy，减半会破坏超时保证，已明确放弃。

## 许可

MIT，见 [LICENSE](LICENSE)。
