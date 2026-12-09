# Sina Kernel Optimisation & KMI Notes (`amethyst`)

Technical notes for **Sina Kernel v1.1** on Redmi Note 14 Pro+ 5G (`amethyst`, SM7635 "volcano", HyperOS 3.0 vendor modules), built on **Linux 6.1.176** (`android14-6.1-2026-09_r10`) with **AOSP Clang 20 (`r547379`)**, `-mtune=cortex-a720`, `-O2`, and full LTO.

## 1. What the GKI `Image` actually controls

On `amethyst`, much of runtime scheduling, frequency scaling, thermal management, and memory reclaim lives in **prebuilt Xiaomi/Qualcomm vendor modules**, not inside our `Image`:

| Area | Owned by (stock `.ko`) | Controlled by Sina Kernel `Image`? |
|---|---|---|
| Task placement / scheduler policy | `sched-walt`, `mi_schedule`, `sched-penalty` (via vendor hooks) | Mostly no — `sched-walt` registers RVH hooks (`select_task_rq_fair`, `find_busiest_queue`, `nohz_balancer_kick`, `newidle_balance`, `can_migrate_task`, `update_misfit_status`), bypassing most CFS load-balancer edits. |
| CPU frequency / DCVS | `qcom-cpufreq-hw`, `c1dcvs_scmi_v2`, `qcom_cpucp` (firmware via SCMI) | No (only core `cpufreq.c` governor selection path, e.g. early-boot low-battery guard). |
| CPU idle | `qcom_lpm` | Core `__CPU_PM_CPU_IDLE_ENTER()` entry macro only. |
| Thermal / throttling | `thermal_*`, `bcl_*`, `mi_thermal_interface` | No. |
| GPU, display | `msm_kgsl`, `msm_drm`, `mi_disp` | Core DRM atomic helpers (includes the `possible_clones` revert enabling 6.1.176 without flicker). |
| ZRAM / zsmalloc | `zram.ko`, `zsmalloc.ko` (`system_dlkm`) | Partly — the **LZ4 compressor/decompressor** (`lib/lz4`) is built into `Image`. |
| Memory reclaim extras | `mi_async_reclaim`, `mi_mempool`, `mi_memory` | Core `mm/vmscan.c` (`vm_swappiness`, `page-cluster=0`, MGLRU). |
| Undervolting | CPUCP firmware via SCMI | No voltage tables in the kernel. |

Fixed ABI constraints (changing these breaks vendor module loading):
- **HZ = 250** — prebuilt modules inline `msecs_to_jiffies()` for `HZ=250`.
- **KCFI / Shadow Call Stack / `DEBUG_LIST`** — vendor modules expect matching KCFI type hashes, `x18` preservation, and `__list_add_valid` imports.
- **Exported struct layouts** — validated against all 38,942 HyperOS 3 imports in `gate/stock-hyperos3/imports.tsv` (`tools/kmi_gate.sh`) and all 8,888 GKI symbols in `common/android/abi_gki_aarch64.stg` (`tools/stg_abi_gate.py`), plus resolved `.config` checks (`tools/verify_config.py`).

> **Historical note on sublevel:** Early v1.1 notes assumed anything newer than 6.1.138 would cause HyperOS display flicker. The root cause was later identified by chkndrp as ACK commit `ffb55ddf2685` ("drm: Add valid clones check", introduced in 6.1.141). Reverting it (`patches/revert-drm-valid-clones-check.patch`) allows Linux **6.1.176** to run cleanly on HyperOS 3 without flicker.

## 2. Active kernel-side wins in Sina Kernel v1.1

Every item below is **100% KMI-safe** (zero exported struct layout or CRC breakage):

1. **Lazy RCU genuinely enabled (`CONFIG_RCU_LAZY_DEFAULT_OFF=n`)**
   - Upstream GKI `gki_defconfig` shipped **both** `CONFIG_RCU_LAZY=y` and `CONFIG_RCU_LAZY_DEFAULT_OFF=y`. Because `kernel/rcu/tree.c` initializes `enable_rcu_lazy = !IS_ENABLED(CONFIG_RCU_LAZY_DEFAULT_OFF)`, having `rcu_nocbs=0-7` from the bootloader was **not** enough — Lazy RCU was previously inactive unless `rcutree.enable_rcu_lazy=1` was passed on cmdline.
   - Disabling `CONFIG_RCU_LAZY_DEFAULT_OFF` activates lazy callback batching from boot (~5–10% reduction in idle/light-load RCU wakeups).

2. **LZ4 v1.10.0 + ARM64 NEON (`lz4armv8`) including safe EROFS dispatch**
   - `patches/lz4-1.10.0-arm64-neon-6.1.patch` wired `crypto/lz4{,hc}.c`, `fs/f2fs/compress.c`, and `fs/incfs/data_mgmt.c`, but left `fs/erofs/decompressor.c` calling the scalar C path.
   - Sina Kernel v1.1 wires `fs/erofs/decompressor.c` to `LZ4_arm64_decompress_safe[_partial]` **strictly when `maptype != 3` (`dip = false`)**.
   - **Why `maptype != 3` is required:** `lib/lz4/lz4armv8/lz4armv8.S` executes two `stp q0, q1` stores per loop and can overshoot `dst` by up to **62 bytes** (`offset=31`), whereas EROFS in-place decompression (`maptype == 3`) only guarantees a **48-byte** output margin (`(inputsize >> 8) + 32`) on 4 KiB pclusters. Keeping `maptype == 3` on the bounds-checked C decoder prevents overwriting unread compressed input while accelerating non-in-place reads across `/system`, `/vendor`, and `/product`.
   - Note: `lib/lz4/Makefile` retains local `ccflags-y += -O3` for tight compression loops even though global kernel `-O3` was dropped.
   - `lib/lz4/lz4.h` keeps `LZ4LIB_VISIBILITY` empty (dropping upstream's userspace `__attribute__((visibility("default")))`) so `genksyms` emits the exact stock GKI `.stg` CRCs for `LZ4_compress_default` (`0x4f4d78c5`) and `LZ4_decompress_safe` (`0xc7c1107a`), passing all 8,888 symbols in `tools/stg_abi_gate.py`.

3. **ARM64 CE/NEON crypto drivers**
   - Enabled `CONFIG_CRYPTO_CHACHA20_NEON=y`, `CONFIG_CRYPTO_POLY1305_NEON=y`, and `CONFIG_CRYPTO_AES_ARM64_CE_CCM=y` (accelerates WireGuard tunnels and Wi-Fi WPA2/WPA3 CCMP).
   - `POLY1305_NEON` generates assembly via `$(PERL)` perlasm (`poly1305-armv8.pl void`), which is supported inside Kleaf's hermetic toolchain (`perl` is exposed in `hermetic_tools`). Zero crypto symbols appear in `imports.tsv`.

4. **Default qdisc `fq` for BBRv3**
   - Switched `CONFIG_DEFAULT_FQ_CODEL=y` → `CONFIG_DEFAULT_FQ=y` (keeping `CONFIG_NET_SCH_FQ_CODEL=y` built in for optional runtime selection).
   - `fq` gives TCP **BBRv3** native per-flow Earliest Departure Time (EDT) pacing instead of falling back to TCP internal hrtimer pacing.

5. **SUSFS logging compiled out (`CONFIG_KSU_SUSFS_ENABLE_LOG=n`) & `-Werror` cleanups**
   - Added the missing `SUSFS_LOGI_RL` and `SUSFS_LOGE_RL` no-op macros to `fs/susfs.c` (`do { (void)no_printk(...); } while (0)`, required so `# CONFIG_KSU_SUSFS_ENABLE_LOG is not set` compiles cleanly under `CONFIG_WERROR=y`) and disabled build-time SUSFS logging, cutting 122 active hot-path VFS/proc log sites (69 `LOGI`, 51 `LOGE`, 2 `LOGI_RL`) and `dmesg` noise without affecting any hiding features.
   - Fixed latent `-Werror` traps in SUSFS v2.4.0: matched `fanotify_fdinfo()` arity in `fs/notify/fdinfo.c` under `CONFIG_KSU_SUSFS_SUS_MOUNT || CONFIG_KSU_SUSFS_SUS_KSTAT`, and marked `susfs_switch_to_ksu_domain()` / `susfs_restore_creds()` in `fs/susfs.c` as `static __maybe_unused`.

6. **AOSP Clang 20 (`r547379`), `-mtune=cortex-a720`, `-O2`, full LTO**
   - AOSP Clang 17 (`r487747c`, pinned by the base manifest) lacked a Cortex-A720 scheduling model. Clang 20 provides full A720 scheduling while preserving genksyms CRCs and KCFI type hashes.
   - Global `-O3` was dropped (see section 6 below).

7. **26-commit scheduler / mm / power series (`patches/v1.5-sched-mm-power.patch`) + bug fixes**
   - Active wins on HyperOS 3: stack-buffer allocation eliminations (`selinux`, `kernfs`, `prctl`, DRM bridge), `uid_sys_stats` `rt_mutex`, `idle.c` / `ttwu` / `rcu` lean paths, swap `page-cluster=0`, `CONFIG_WQ_POWER_EFFICIENT_DEFAULT=y`, and early-boot low-battery cpufreq guard (fixed to call `get_governor("walt")` directly without triggering bogus `request_module("cpufreq_walt")`).
   - Fixed `__CPU_PM_CPU_IDLE_ENTER()` in `include/linux/cpuidle.h` so `need_resched()` returning `-1` is not overwritten back to `0` by `cpu_pm_enter()`.
   - Note: `mm/list_lru.c` fast-path patch in that series is compiled out under `CONFIG_MEMCG=y` (benign no-op), and CFS load-balancer hunks are mostly bypassed by `sched-walt.ko`.

8. **Intentional `vm_swappiness = 100` & HyperOS 3 `task_is_booster()`**
   - Upstream commit `702cbcdfa` changed default `vm_swappiness` in `mm/vmscan.c` from `60` to `100` and returned `-EPERM` to blocked writers.
   - Sina Kernel v1.1 **intentionally keeps `vm_swappiness = 100`**, which favors reclaiming anonymous pages into 12 GB NEON-LZ4 ZRAM over dropping clean file cache (keeping app/UI pages warmer on UFS 2.2 storage). Users who prefer stock Linux bias can set `vm.swappiness=60` from root after boot.
   - `task_is_booster()` now matches HyperOS 3 comm names (`init.kernel.pos`, `system_perf_ini` alongside `init`, `NodeLooperThrea`, `init.qcom.post_`), and `swappiness_sysctl_handler()` returns `0` instead of `-EPERM` so init `.rc` scripts do not spam permission errors.

9. **Curated WildKernels perf patch set (harmful patches reverted/skipped)**
   - Added to `DEFAULT_PERF_SKIP` and reverted/replaced on kernel branches:
     - `optimise_memcmp`: its `L(loop_align)`/`L(loop64)` path (`>= 160` B) executed raw ASIMD/NEON instructions (`ldr q0..q5`, `eor v0..v2`, `umaxp`, `fmov d0`) with zero `kernel_neon_begin()`/`kernel_neon_end()` guard, risking userspace/kernel FPSIMD corruption across exceptions and IRQs. Replaced by `patches/arm64-memcmp-scalar-only.patch` (pure GPR for all lengths `0..SIZE_MAX`, retaining small/medium speedups and KMI CRC `0x449ad0a7`).
     - `int_sqrt`: correctness bug returning wrong answers for `x >= 2^62` (`do { place >>= 2; } while (place > x)`), slow loop replacing hardware `CLZ` `__fls(x)`, and `inline` on `EXPORT_SYMBOL(int_sqrt)`.
     - `mem_opt_prefetch`: unconditional `prfm pldl1strm, [src, #64]` before size checks on tiny copies.
     - `silence_system_logspam`: silently drops `/dev/kmsg` writes containing `healthd`, `logd`, or `dashd`.
     - `reduce_gc_thread_sleep_time`: 10× more aggressive urgent F2FS GC (500 ms → 50 ms) on UFS 2.2 flash.
     - `increase_ext4_default_commit_age`: bumps `JBD2_DEFAULT_MAX_COMMIT_AGE` 5 s → 30 s (6× metadata loss window).
     - `optimized_mem_operations` & `file_struct_8bytes_align`: complete no-ops on 64-bit arm64 (`__HAVE_ARCH_MEM*` defined; `struct file` already 8-byte aligned).
     - `add_timeout_wakelocks_globally` & `reduce_freeze_timeout`: retained in skip list (500 ms wakelock expiry and 1 s freeze timeout conflict with slow-suspending `icnss`).

10. **Built-in NoMount (`CONFIG_NOMOUNT=y`)**
    - Vendored `maxsteeel/nomount` v2.3.1 (`6849f00a34`, including virtual backing paths fix #129) directly under `fs/nomount/` (without symlinks outside the tree, keeping Kleaf builds hermetic).
    - Exports `0` symbols, modifies `0` exported kernel structs, and uses existing `CONFIG_KEYS=y` + `CONFIG_OVERLAY_FS=y` → **100% KMI-safe**.

11. **11-commit Sultan v1.1 performance series (`patches/v1.1-sultan-perf.patch`)**
    - **MM**: disables `watermark_boost_factor` (`0`) and `sysctl_compaction_proactiveness` (`0`), and stops `kswapd` early when no allocators are waiting via a global `atomic_long_t kswapd_waiters` (adapted from `tensynos` `e0adb7f63d` + `41d2838014` so ABI-frozen `struct pglist_data` is untouched).
    - **Sched**: iterates idle CPUs in ascending order during `_nohz_idle_balance()`, disables `TTWU_QUEUE` (`NO_TTWU_QUEUE` while keeping `sysctl_sched_features` exports intact), and skips RT overload push attempts when `!has_pushable_tasks()`.
    - **ARM64 / Hot-path**: removes runtime LL/SC fallback in `arch/arm64/include/asm/{lse,cmpxchg,percpu,processor}.h` and `nvhe/spinlock.h` (keeping 2-arg `ARM64_LSE_ATOMIC_INSN(llsc, lse)` for `BUILD_FIPS140_KO`), drops `ARM64_HAS_CRC32` fallback branches in `arch/arm64/lib/crc32.S`, uses stack buffers for small BPF map lookups/updates (`kernel/bpf/syscall.c`), compiles out `binder_debug()`/`binder_user_error()` prints when `DEBUG` is unset, and speeds up `fs/mbcache.c` entry creation while fixing Sultan's upstream `MBE_REUSABLE_B` enum-vs-`BIT(MBE_REUSABLE_B)` bitmask bug.

## 3. ZRAM compressor (`tools/zram_lz4.sh`)

HyperOS disables Qualcomm's low-RAM `lz4` path (`vendor.zram.disable=1`) and configures `zram0` via `system_ext/xbin/system_perf_init` (12 GB disksize + 4–6 GB flash writeback) without writing `comp_algorithm`, leaving stock `zram.ko` on **`lzo-rle`**.

Because `zram.ko` is a prebuilt `system_dlkm` module, the kernel image cannot change its compiled-in default. Installing `tools/zram_lz4.sh` into `/data/adb/post-fs-data.d/` switches `zram0` to `lz4` before `system_perf_init` initializes `disksize`, enabling NEON-accelerated LZ4 decompression for swap-in while preserving Xiaomi's writeback setup. If `zram0` is already initialized (`disksize != 0`), the script logs a warning (`SinaZram`) and exits without resetting an active swap device.

## 4. Droidspaces KMI matrix

| Config | Status | Reason / KMI verification |
|---|---|---|
| `CONFIG_SYSVIPC=y` | **Enabled** (with KABI 6–8 patch) | `patches/droidspaces-sysvipc-kabi-6-7-8.patch` moves `sysvsem` (8 B) + `sysvshm` (16 B) into free `task_struct` `ANDROID_KABI_RESERVE` slots 6–8 (slots 1–3 are used). Preserves 4800 B size and genksyms CRCs. |
| `CONFIG_PID_NS=y` | **Enabled** | Replaces `# CONFIG_PID_NS is not set` in place; `pid_namespace` / `nsproxy` layouts unchanged. |
| `CONFIG_DEVTMPFS=y` | **Enabled** (`DEVTMPFS_MOUNT` OFF) | Required for `--hw-access`; only guards declarations. Zero imports affected. |
| `CONFIG_USER_NS=y` | **Enabled** (guarded) | Enables `--allow-sandboxing` / Docker / Podman / Flatpak; `user_namespace`/`cred`/`ucounts` layouts unconditional. `create_user_ns()` and `unshare_userns()` require `ns_capable(current_user_ns(), CAP_SYS_ADMIN)` so untrusted Android apps cannot exploit unprivileged user namespaces. |
| `CONFIG_MACVLAN=y` | **Enabled** | Enables `--net=macvlan`; self-contained driver, zero imports. |
| `CONFIG_CFS_BANDWIDTH` | **Omitted (KMI-RISK)** | Resizes `struct cfs_bandwidth` (in `task_group`) and `struct cfs_rq` → breaks `root_task_group` (`sched-walt`) & 45 `sched_*` symbols. |
| `CONFIG_CGROUP_PIDS` | **Omitted (KMI-RISK)** | Increments `CGROUP_SUBSYS_COUNT` → resizes `css_set`/`cgroup` arrays, breaking 10 `cgroup` imports. |
| `CONFIG_CGROUP_DEVICE` | **Omitted (KMI-RISK)** | Same `CGROUP_SUBSYS_COUNT` ABI break (cgroup v2 uses `CGROUP_BPF=y` instead). |
| `CONFIG_BRIDGE_NETFILTER` | **Omitted (KMI-RISK)** | Inserts `SKB_EXT_BRIDGE_NF` at index 0 of `enum skb_ext_id` → breaks `__alloc_skb` (45 mods) & 54 `skb_*` imports. |
| `CONFIG_NF_TABLES` | **Omitted (KMI-RISK)** | Inserts `struct netns_nftables` into `struct net` → breaks `init_net` (36 mods), `nf_register_net_hooks`, `register_netdevice`. |
| `CONFIG_IPV6_SUBTREES` | **Omitted (KMI-RISK)** | Grows `struct netns_ipv6` and `struct fib6_node` → breaks `init_net` (36 mods). Use `sourcefilter='0'` on OpenWrt. |

## 5. Device-verified bootloader parameters (HyperOS 3.0.306)

| Check | Observed on `amethyst` | Notes |
|---|---|---|
| `/sys/block/zram0/comp_algorithm` | `lzo [lzo-rle] lz4 zstd` (default) | Use `tools/zram_lz4.sh` to switch to `[lz4]`. |
| `rcu_nocbs` | `rcu_nocbs=0-7` | Set by bootloader; Lazy RCU now active out of the box with `CONFIG_RCU_LAZY_DEFAULT_OFF=n`. |
| KASAN (MTE HW tags) | `kasan=off`, no `mte` in `/proc/cpuinfo` | Already disabled by bootloader. |
| `rcupdate.rcu_expedited` | `1` (set by bootloader) | Lower `synchronize_rcu()` latency, minor idle power trade-off. Optional test: `echo 0 > /sys/kernel/rcu_expedited`. |
| Other notable cmdline flags | `irqaffinity=0-3`, `kpti=0`, `cgroup.memory=nokmem,nosocket`, `ufshcd-core.use_mcq_mode=n` | UFS 2.2 has no MCQ. |

## 6. Tried, checked, and dropped / rejected

| Idea | Outcome / Reason |
|---|---|
| **AutoFDO** | **Removed** in Sina Kernel v1.0. `amethyst` lacks ETM/SPE branch tracing hardware; the old `simpleperf` sample profile was stale (v1.3 / LZO ZRAM biased) and the recorder module/WebUI were unnecessary attack surface & maintenance burden. |
| **Global `-O3`** | **Dropped** in favor of `-O2` (`CONFIG_CC_OPTIMIZE_FOR_PERFORMANCE`). Rejected upstream, showed no measurable kernel gain in Phoronix benchmarks, and bloated branchy `-mgeneral-regs-only` code (only `lib/lz4/Makefile` retains local `-O3`). |
| **`-march=armv9.2-a+nopauth`** | **Dropped.** Tested with Clang 20: produced byte-identical instruction count (7,023,196 instructions) and opcode histogram because the kernel builds with `-mgeneral-regs-only` and patches LSE/RCpc/CRC32 via runtime alternatives. |
| **Opt-in `lean` hardening drop** | Kept opt-in only (`stage_lean`: disables `init_on_alloc`, kstack offset randomisation, KFENCE). Default builds preserve Android CDD hardening. |
| **`mitigations=off`** | Rejected. Cortex-A520 is Spectre-BHB safe; A720's BHB loop costs ~1–2% on syscall-heavy loads and protects kernel memory. |
| **f2fs-stable backport** | Rejected. 6.1 branch stopped at 6.9-rc1 and ACK already carries newer Android f2fs fixes; userdata risk outweighs benefit. |
| **mTHP / CONTPTE backports** | Rejected. Alters KMI structs (`mm_struct`, `vm_area_struct`, `zone`). Per-VMA locks are already present. |
| **Polly / MLGO** | Low priority / skipped (`-mgeneral-regs-only` limits Polly; MLGO models target x86 datacenter workloads). |
| **`f2fs_match_ci_name()` stack buffer (`d7102f2756`)** | **Rejected / reverted.** `fscrypt_fname_disk_to_usr()` passes the destination buffer to `sg_init_one()` (`virt_to_page()`), which panics on vmapped kernel stacks (`CONFIG_VMAP_STACK=y` on GKI arm64) on the first encrypted casefolded lookup after FBE unlock. |

## 7. Userspace tuning notes (reference)

Vendor init scripts (`init.kernel.post_boot-volcano_default_4_3_1.sh`) configure WALT (`/proc/sys/walt/*`), memory (`swappiness`, MGLRU `min_ttl_ms`), and UFS read-ahead. Note that `sched_fmax_cap` (`1708800 2208000 2147483647`) only caps silver/gold clusters when load is *not* detected; lifting it mostly increases idle/light-load power draw. HyperOS daemons (Joyose, `mi_thermal_interface`, QTI perf HAL) can also overwrite sysctl values at runtime.

Always validate candidate builds with consistent battery/temperature across 3 runs each of Geekbench 6, PCMark Work 3.0, 3DMark Wild Life Extreme stress, app-switching latency (ZRAM path), screen-off drain, and zero `dmesg` module errors.
