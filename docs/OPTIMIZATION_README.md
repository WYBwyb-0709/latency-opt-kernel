# Linux Kernel Latency Optimization (linux-6.18)

对 linux-6.18 内核的**真实源码级**响应速度优化。所有改动已落地并进入编译验证流程。

## 总览

| 类别 | 改动数 | 核心思路 |
|------|--------|---------|
| 调度器 | 4 文件 | 交互任务全程优待：唤醒打标 → 短切片 → 权重翻倍 → 预测性抢占 |
| 内存管理 | 5 文件 | 缓存保留 + 积极后台回收 + 定时器降噪 + THP 加速成型 |
| 文件系统 | 1 文件 | VFS 缓存压力减半 + 预读模式预留 |
| 网络 | 3 文件 | busy-poll 默认开 + 发送缓冲限额 + 积压队列扩容 + TCP 低延迟 |
| 内核配置 | 8 项 | THP 大页 + NO_HZ_FULL + BBR + 性能 governor + 低 console 噪音 |

**补丁规模**：14 文件，+63/-23 行（`latency-opt-v1.patch`）

## 调度器（响应速度核心）

设计主线：**"刚从 I/O 睡醒的任务"得到全方位优待**。

```
任务从 I/O 等待醒来 (core.c)
    └→ p->in_iowait → 打 PF_INTERACTIVE 标志
         ├→ place_entity: 用一半 base_slice → EEVDF 截止期更早，优先被 pick
         ├→ reweight_eevdf: in_iowait 时权重 ×2 → vruntime 累积更慢
         ├→ wakeup_preempt_fair: vruntime 差 < 1 切片 → 立即抢占当前任务
         └→ NEXT_BUDDY: 直接落在唤醒者 CPU 上（缓存热）
```

| 文件 | 改动 | 默认值变化 |
|------|------|-----------|
| [fair.c#L85](file:///workspace/linux-6.18/kernel/sched/fair.c#L85) | `sysctl_sched_base_slice` | 0.7ms → **0.5ms** |
| [fair.c#L88](file:///workspace/linux-6.18/kernel/sched/fair.c#L88) | `sysctl_sched_migration_cost` | 500μs → **200μs**（更积极的均衡） |
| [fair.c#L6350](file:///workspace/linux-6.18/kernel/sched/fair.c#L6350) | 交互任务半切片放置 | 新增 |
| [fair.c#L4874](file:///workspace/linux-6.18/kernel/sched/fair.c#L4874) | I/O 等待权重 ×2 | 新增 |
| [fair.c#L10247](file:///workspace/linux-6.18/kernel/sched/fair.c#L10247) | PREDICTIVE_PREEMPT 预测性抢占 | 新增（debugfs 可关） |
| [core.c#L3903](file:///workspace/linux-6.18/kernel/sched/core.c#L3903) | I/O 唤醒自动打标 | 新增 |
| [sched.h#L1835](file:///workspace/linux-6.18/include/linux/sched.h#L1835) | `PF_INTERACTIVE` 标志位 0x02000000 | 新增（原空闲位） |
| [features.h#L34](file:///workspace/linux-6.18/kernel/sched/features.h#L34) | `NEXT_BUDDY` | false → **true** |
| [fair.c#L135](file:///workspace/linux-6.18/kernel/sched/fair.c#L135) | `sched_cfs_bandwidth_slice` | 5ms → **1ms**（cgroup 配额更快重分配） |

## 内存管理

| 文件 | 参数 | 默认值变化 | 理由 |
|------|------|-----------|------|
| [vmscan.c#L221](file:///workspace/linux-6.18/mm/vmscan.c#L221) | `vm.swappiness` | 60 → **10** | 保匿名页，回收文件缓存（可从 page cache 恢复） |
| [page_alloc.c#L279](file:///workspace/linux-6.18/mm/page_alloc.c#L279) | `watermark_scale_factor` | 10 → **125** | Google 推荐；提前后台回收，避免 direct reclaim 卡顿 |
| [page-writeback.c#L102](file:///workspace/linux-6.18/mm/page-writeback.c#L102) | `dirty_writeback_interval` | 5s → **1s** | 快速刷盘防 I/O 风暴 |
| [page-writeback.c#L109](file:///workspace/linux-6.18/mm/page-writeback.c#L109) | `dirty_expire_interval` | 30s → **10s** | 脏页早老化 |
| [vmstat.c#L1992](file:///workspace/linux-6.18/mm/vmstat.c#L1992) | `sysctl_stat_interval` | 1s → **10s** | 每核定时器开销 -90% |
| [page-writeback.c#L91](file:///workspace/linux-6.18/mm/page-writeback.c#L91) | `vm_dirty_ratio` | 20 → **10** | 限制阻塞式回写的脏页上限 |
| [page-writeback.c#L74](file:///workspace/linux-6.18/mm/page-writeback.c#L74) | `dirty_background_ratio` | 10 → **5** | 更早启动后台回写线程 |
| [khugepaged.c#L47](file:///workspace/linux-6.18/mm/khugepaged.c#L47) | `khugepaged_scan_sleep` | 10s → **5s** | 大页扫描频率翻倍 |
| [khugepaged.c#L49](file:///workspace/linux-6.18/mm/khugepaged.c#L49) | `khugepaged_alloc_sleep` | 60s → **10s** | 大页分配等待缩短 6 倍 |

## 文件系统 / VFS

| 文件 | 参数 | 默认值变化 |
|------|------|-----------|
| [dcache.c#L79](file:///workspace/linux-6.18/fs/dcache.c#L79) | `vfs_cache_pressure` | 100 → **50**（dentry/inode 缓存保留） |
| [fs.h#L1219](file:///workspace/linux-6.18/include/linux/fs.h#L1219) | `file_ra_state.latency_mode` | 预留字段（供 v3 预读策略） |

## 网络

| 文件 | 参数 | 默认值变化 |
|------|------|-----------|
| [socket.c#L117](file:///workspace/linux-6.18/net/socket.c#L117) | `busy_poll` / `busy_read` | 0 → **50μs** |
| [tcp_ipv4.c#L3469](file:///workspace/linux-6.18/net/ipv4/tcp_ipv4.c#L3469) | `tcp_notsent_lowat` | ∞ → **16KB** |
| [hotdata.c#L19](file:///workspace/linux-6.18/net/core/hotdata.c#L19) | `netdev_max_backlog` | 1000 → **25000** |
| [tcp_ipv4.c#L3482](file:///workspace/linux-6.18/net/ipv4/tcp_ipv4.c#L3482) | `tcp_slow_start_after_idle` | 1 → **0**（空闲后保留 cwnd） |
| [tcp_ipv4.c#L3483](file:///workspace/linux-6.18/net/ipv4/tcp_ipv4.c#L3483) | `tcp_mtu_probing` | 0 → **1**（PMTU 黑洞自愈） |
| [tcp_ipv4.c#L3468](file:///workspace/linux-6.18/net/ipv4/tcp_ipv4.c#L3468) | `tcp_fin_timeout` | 60s → **30s** |

## 内核配置增强（.config）

| 选项 | 变化 | 效果 |
|------|------|------|
| `CONFIG_TRANSPARENT_HUGEPAGE=y` + `ALWAYS=y` | 开启 | 2MB 大页，TLB miss 显著下降 |
| `CONFIG_NO_HZ_FULL=y` | 开启（支持） | 运行时可用 `nohz_full=1-N` 隔离 CPU |
| `CONFIG_TCP_CONG_BBR=y` + `DEFAULT_BBR=y` | cubic → **bbr** | 低延迟拥塞控制 |
| `CONFIG_CONSOLE_LOGLEVEL_DEFAULT=4` | 7 → **4** | printk 不再刷屏阻塞 |
| `CONFIG_CPU_FREQ_DEFAULT_GOV_PERFORMANCE=y` | userspace → **performance** | CPU 立即升频，消除低频导致的卡顿 |
| `CONFIG_PREEMPT=y`（preempt=full 默认） | lazy → **full** | 内核态可立即抢占，交互/音频延迟最低 |
| `CONFIG_CPU_IDLE_GOV_TEO=y` | menu → **teo** | 有 imminent timer 时选浅 C-state，唤醒延迟更低 |
| `CONFIG_HZ_1000` / `PREEMPT_DYNAMIC` | 保持 | 1ms tick；运行时仍可 preempt= 切换 |

## 使用

```bash
# 干净树应用补丁
./optimization-patches/apply-optimizations.sh /path/to/linux-6.18

# 编译（当前树已应用，直接 make）
cd /workspace/linux-6.18 && make -j$(nproc)
```

## 运行时调参（无需重编）

```bash
# 全部调度改动可通过以下路径微调/回退
echo 500000 > /proc/sys/kernel/sched_base_slice_ns
echo 200000 > /proc/sys/kernel/sched_migration_cost_ns
echo 1 > /sys/kernel/debug/sched/features/PREDICTIVE_PREEMPT   # 开关抢占
echo 1 > /sys/kernel/debug/sched/features/NEXT_BUDDY            # 开关亲和
sysctl -w vm.swappiness=10 vm.watermark_scale_factor=125
sysctl -w net.core.busy_poll=50 net.ipv4.tcp_notsent_lowat=16384
# CPU 隔离（需 nohz_full 编译支持）
isolcpus=2,3 nohz_full=2,3 rcu_nocbs=2,3
```

## 风险与回退

- 所有源码默认值均保留 sysctl/debugfs 运行时开关，可即时回退
- `watermark_scale_factor=125` 提高后台回收积极度，内存极小的机器（<4GB）建议 50
- THP=always 在内存压力下可能引起 compaction，`/sys/kernel/mm/transparent_hugepage/enabled` 可切 madvise
- BBR 默认全局启用，回退：`sysctl -w net.ipv4.tcp_congestion_control=cubic`
