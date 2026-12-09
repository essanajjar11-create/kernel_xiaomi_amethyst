# Sina Kernel for amethyst

GKI kernel for the **Redmi Note 14 Pro+ 5G (`amethyst`)**, SM7635 "volcano" (Snapdragon 7s Gen 3), forked from [BluedMC](https://github.com/BluedMC-Amethyst/kernel_xiaomi_amethyst) and built on Google's **android14-6.1-2026-09_r10** (Linux **6.1.176**).

It combines the [TechAmethyst](https://github.com/TheTechGuy69/techamethyst-kernel) base, the HyperOS display-flicker fix, curated [WildKernels](https://github.com/WildKernels/GKI_KernelSU_SUSFS) features, built-in [NoMount](https://github.com/maxsteeel/nomount) VFS path redirection, ARM64 NEON/CE accelerations, KMI-safe [Droidspaces](https://github.com/ravindu644/Droidspaces-OSS) container support, and SM7635 Clang 20 tuning — in both **KernelSU-Next** and **SukiSU Nova** variants.

The Android GKI KMI stays intact so Xiaomi's prebuilt HyperOS 3 vendor modules keep loading. Every build is gated against all 38,942 stock HyperOS 3 module imports (`tools/kmi_gate.sh`), all 8,888 full-GKI `.stg` symbols + Kleaf KMI violation checks (`tools/stg_abi_gate.py`), and post-build resolved `.config` verification (`tools/verify_config.py`).

**Personal use:** This repository and its releases are maintained **strictly for personal use** and are provided as-is without support, feature request, or compatibility guarantees.

> ⚠️ **Experimental.** A broken kernel can cause a boot loop. Keep a backup of your working `boot.img` and an unlocked bootloader before flashing.

## Device

| | |
|---|---|
| Phone | Redmi Note 14 Pro+ 5G (`amethyst`) |
| SoC | SM7635 "volcano": 4× Cortex-A520 + 3× A720 + 1× prime A720 (Armv9.2-A), Adreno 810 |
| Stock kernel | `6.1.138-android14-11-g0c3d559bcd85` (HyperOS 3.0 vendor) |
| Sina Kernel | `v1.1` — android14-6.1 GKI, Linux **6.1.176** (`android14-6.1-2026-09_r10`), KMI generation 11 |
| Compiler | AOSP Clang 20 (`r547379`), `-mtune=cortex-a720`, `-O2`, full LTO |

## Variants

| Branch | Root solution | Localversion suffix | Zip prefix | Manager |
|---|---|---|---|---|
| `kernel` | **KernelSU-Next v3.4.2** + **SUSFS v2.4.0** | `-Sina-v1.1` | `SinaKernel-v1.1-amethyst-*.zip` | KernelSU-Next v3.4.2+ |
| `kernel-sukisu` | **SukiSU Nova v3.0.0** (`builtin-new`, no KPM) + **SUSFS v2.4.0** | `-Sina-v1.1-SukiSU` | `SinaKernel-v1.1-SukiSU-amethyst-*.zip` | SukiSU Nova v3.0.0+ |

> Both variants have root built into the kernel image. Use the **stock `init_boot`**, not a Magisk or KSU-LKM-patched one.

## Features

Inherited from TechAmethyst & upstream 6.1.176 base:
- **SUSFS v2.4.0** (susfs4ksu `f76b81f`, priority-UID filter) — kernel logging disabled at build time (`CONFIG_KSU_SUSFS_ENABLE_LOG=n`) with missing `SUSFS_LOG{I,E}_RL` no-op stubs and latent `-Werror` cleanups (`fanotify_fdinfo` arity & `__maybe_unused` helpers)
- HyperOS display-flicker fix (`patches/revert-drm-valid-clones-check.patch`)
- NTFS3, wakelock blocker (`/sys/module/wakeup/parameters/ta_ws_block`), MGLRU

Sina Kernel v1.1 feature set (reproducible stage-by-stage via `scripts/sina_features.sh`):

| Stage / Feature | What |
|---|---|
| `brand` | `uname -r` ends in `-Sina-v1.1` (or `-Sina-v1.1-SukiSU`); read-only status node `/sys/kernel/sina/{version,features}` (`kernel/sina.c`) |
| `clang20` / `opt` | AOSP Clang 20 (`r547379`), `-mtune=cortex-a720` (fallback `cortex-a710`), kernel default `-O2` (no global `-O3`), full LTO |
| `bbrv3` / `fq` | TCP **BBRv3** as default congestion control (BBR v1 remains available) + **`fq`** default qdisc for per-flow EDT pacing (`fq_codel` remains built in) |
| `lazy_rcu` | **Lazy RCU** actually active at boot (`CONFIG_RCU_LAZY=y` with `CONFIG_RCU_LAZY_DEFAULT_OFF=n`, matching bootloader `rcu_nocbs=0-7`) |
| `lz4` / `erofs_lz4_neon` | LZ4 v1.10.0 + ARM64 NEON decompressor (`lz4armv8`) for ZRAM/F2FS/incfs, plus **safe EROFS wiring** restricted to non-in-place pclusters (`maptype != 3`, avoiding the 62 B `stp q0, q1` overshoot on 48 B in-place margins) |
| `crypto_ce_neon` | ARM64 CE/NEON crypto enabled: `CONFIG_CRYPTO_CHACHA20_NEON=y`, `CONFIG_CRYPTO_POLY1305_NEON=y`, `CONFIG_CRYPTO_AES_ARM64_CE_CCM=y` (WireGuard & WPA2/3) |
| `droidspaces` | KMI-safe **[Droidspaces](https://github.com/ravindu644/Droidspaces-OSS)** Linux container support (details below) |
| `nomount` | Built-in **[NoMount](https://github.com/maxsteeel/nomount)** v2.3.1 (`6849f00a34`, `CONFIG_NOMOUNT=y`) VFS path redirection framework |
| `sultan_v11` | 11-commit Sultan Alsawaf series (`patches/v1.1-sultan-perf.patch`): watermark boost & proactive compaction off, ascending idle balance, `NO_TTWU_QUEUE`, BPF stack buffers, LSE atomics & CRC32 fast paths, global `kswapd_waiters`, RT push skip, binder debug stubs, and fixed `mbcache` fast entry creation |
| `sched_mm_power` | Curated 26-commit scheduler/mm/power series (`patches/v1.5-sched-mm-power.patch`): stack-buffer alloc reductions, `WQ_POWER_EFFICIENT_DEFAULT`, swap `page-cluster=0`, `vm_swappiness=100` (for 12 GB ZRAM+LZ4), low-battery cpufreq fix, booster lock |
| `cpuidle_fix` | Fixes `__CPU_PM_CPU_IDLE_ENTER()` overwriting `need_resched()` `-1` return via `cpu_pm_enter()` |
| `booster_fix` | Expands `task_is_booster()` to cover HyperOS 3 `init.kernel.pos` and `system_perf_ini`, returning `0` instead of `-EPERM` so init `.rc` logs stay clean |
| `cpufreq_fix` | Uses `get_governor("walt")` directly during early boot instead of `cpufreq_parse_governor("walt")` (avoids spurious `request_module("cpufreq_walt")`) |
| `perf` | Filtered WildKernels performance patches (skips/reverts buggy `int_sqrt`, `mem_opt_prefetch`, `silence_system_logspam`, `reduce_gc_thread_sleep_time`, `increase_ext4_default_commit_age`, arm64 no-ops `optimized_mem_operations` / `file_struct_8bytes_align`, and unguarded-NEON `optimise_memcmp`, replaced by scalar-only `patches/arm64-memcmp-scalar-only.patch`) |
| `net` | IP sets (`ipset`), `xt_set` / `addrtype` / `recent` / `LOG`, IPv6 NAT + MASQUERADE, REJECT, CAKE, TTL/HL, connmark, BIC/Westwood/HTCP, WireGuard |
| `misc` / `cifs` | tmpfs xattr + POSIX ACL; SMB/CIFS client |
| `ntsync` | `/dev/ntsync` (Wine/Proton synchronization primitives) |
| `bbg` | [Baseband Guard](https://github.com/vc-teahouse/Baseband-guard) LSM (blocks writes to critical modem/bootloader partitions; marks root-escaped KSU creds untrusted via `bbg_mark_cred_untrusted()` to close in-process supercall bypasses) |
| `ksun` / `sukisu` | KernelSU-Next v3.4.2 (`kernel`) or SukiSU Nova v3.0.0 (`kernel-sukisu`, manager cert allowlist trimmed to official `EXPECTED_SIZE`/`EXPECTED_HASH` only), both with SUSFS v2.4.0 |

Opt-in build stage (not enabled in default builds):
- `lean` — disables `CONFIG_INIT_ON_ALLOC_DEFAULT_ON`, `CONFIG_RANDOMIZE_KSTACK_OFFSET_DEFAULT`, and `CONFIG_KFENCE_SAMPLE_INTERVAL` (slightly faster syscalls/allocs, weaker hardening).

> **AutoFDO removed:** The upstream AutoFDO profiler, sample profile (`bluedmc.afdo`), recorder KSU module/WebUI (`tools/afdo/`), and docs have been completely removed in Sina Kernel v1.0.

### Droidspaces Container Support (KMI-Safe Subset)

Sina Kernel v1.1 includes the KMI-safe Droidspaces patch and config set verified against HyperOS 3 vendor modules (`gate/stock-hyperos3/imports.tsv`):

- **Source patch (`patches/droidspaces-sysvipc-kabi-6-7-8.patch`)**: relocates `task_struct::sysvsem` (8 B) and `task_struct::sysvshm` (16 B) into free `ANDROID_KABI_RESERVE` slots 6–8 (slots 1–3 are already occupied on `android14-6.1`), preserving the 4800-byte `task_struct` layout and genksyms CRCs.
- **Enabled KMI-safe configs** (in addition to `POSIX_MQUEUE`, `IPC_NS`, `UTS_NS`, `NET_NS`, `OVERLAY_FS`, `VETH`, `BRIDGE`, `TUN`, `SECCOMP`, netfilter/ipset, tmpfs xattr/ACL already built in):
  - `CONFIG_SYSVIPC=y`
  - `CONFIG_PID_NS=y`
  - `CONFIG_DEVTMPFS=y` (`CONFIG_DEVTMPFS_MOUNT` stays **off** for Android `/dev`)
  - `CONFIG_USER_NS=y` (enables `--allow-sandboxing` / Docker / Podman / Flatpak; `create_user_ns()` and `unshare_userns()` are guarded by `ns_capable(current_user_ns(), CAP_SYS_ADMIN)` so untrusted Android apps cannot create unprivileged user namespaces)
  - `CONFIG_MACVLAN=y` (enables `--net=macvlan`)
- **Intentionally omitted (KMI-RISK — would break prebuilt HyperOS 3 vendor modules):**
  - `CONFIG_CFS_BANDWIDTH` (`--cpus`) — resizes `task_group`/`cfs_rq`, breaking `sched-walt` & 45 `sched_*` symbols
  - `CONFIG_CGROUP_PIDS` (`--pids-limit`) & `CONFIG_CGROUP_DEVICE` — increment `CGROUP_SUBSYS_COUNT`, resizing `cgroup`/`css_set` arrays (note: cgroup v2 uses `CGROUP_BPF=y`)
  - `CONFIG_BRIDGE_NETFILTER` — shifts `enum skb_ext_id` in `skbuff.h`, breaking `__alloc_skb` and 54 `skb_*` imports
  - `CONFIG_NF_TABLES` — inserts `struct netns_nftables` into `struct net`, breaking `init_net` (36 modules)
  - `CONFIG_IPV6_SUBTREES` — grows `struct netns_ipv6` and `struct fib6_node`, breaking `init_net` (OpenWrt containers can use `sourcefilter='0'`)

## Changelog

### Sina Kernel v1.1
- Bumped kernel version to **Sina Kernel v1.1** (`-Sina-v1.1` / `-Sina-v1.1-SukiSU`, `/sys/kernel/sina/version`)
- Added 11 KMI-safe Sultan Alsawaf (`tensynos`) commits (`patches/v1.1-sultan-perf.patch`, `sultan_v11` stage):
  - **MM**: disabled default watermark boosting (`watermark_boost_factor = 0`) and proactive compaction (`sysctl_compaction_proactiveness = 0`); stopped `kswapd` early when no allocators are waiting using global `atomic_long_t kswapd_waiters` (preserving `struct pglist_data` ABI)
  - **Sched**: iterated idle CPUs in ascending order during `_nohz_idle_balance()`, disabled `TTWU_QUEUE` (`NO_TTWU_QUEUE`, keeping exported symbols intact), and skipped RT push IPIs when `!has_pushable_tasks()`
  - **Hot paths & ARM64**: stack-buffer fast paths for small BPF map keys/values (`kernel/bpf/syscall.c`); unconditionally used LSE atomics (preserving `BUILD_FIPS140_KO` signature) and hardware CRC32 without alternative fallbacks; stubbed out `binder_debug()`/`binder_user_error()` when `DEBUG` is off
  - **mbcache bugfix**: applied `mbcache: Speed up cache entry creation` (`8fc32a19e2`) with a fix for Sultan's bitmask bug (`BIT(MBE_REUSABLE_B)` instead of raw enum index `MBE_REUSABLE_B`)
- **Preserved 8,888/8,888 full-GKI `.stg` ABI CRCs**: cleared `LZ4LIB_VISIBILITY` (`__attribute__((visibility("default")))`) in `lib/lz4/lz4.h` so `LZ4_compress_default` (`0x4f4d78c5`) and `LZ4_decompress_safe` (`0xc7c1107a`) match `android/abi_gki_aarch64.stg` bit-for-bit

### Sina Kernel v1.0
- Rebranded fork to **Sina Kernel v1.0** (`-Sina-v1.0` / `-Sina-v1.0-SukiSU`, `/sys/kernel/sina/{version,features}`, `SinaKernel-*.zip`)
- **Removed AutoFDO** completely (profile binary, `tools/afdo/` recorder module & WebUI, `docs/AUTOFDO.md`, Makefile profile hooks)
- **Added Droidspaces support** (`patches/droidspaces-sysvipc-kabi-6-7-8.patch` + 5 KMI-safe configs)
- **Integrated NoMount v2.3.1** (`maxsteeel/nomount` `6849f00a34`, built-in `CONFIG_NOMOUNT=y`) under `fs/nomount/`
- **Enabled Lazy RCU** by default (`CONFIG_RCU_LAZY_DEFAULT_OFF=n`)
- **Wired EROFS to ARM64 NEON LZ4** safely for non-in-place pclusters (`maptype != 3`)
- **Enabled ARM64 CE/NEON crypto** (`CHACHA20_NEON`, `POLY1305_NEON`, `AES_ARM64_CE_CCM`)
- **Switched default qdisc to `fq`** for BBRv3 per-flow EDT pacing (`fq_codel` kept built in)
- **Disabled SUSFS kernel logging** (`CONFIG_KSU_SUSFS_ENABLE_LOG=n`) after adding missing `SUSFS_LOG{I,E}_RL` no-op stubs
- **Fixed kernel bugs inherited from upstream v1.5**:
  - Fixed `__CPU_PM_CPU_IDLE_ENTER()` clobbering `need_resched()` `-1` return
  - Stripped raw unguarded kernel-mode NEON (`L(loop_align)`/`L(loop64)`) from `arch/arm64/lib/memcmp.S` (`patches/arm64-memcmp-scalar-only.patch`), retaining pure-GPR speedups and KMI CRC `0x449ad0a7`
  - Reverted WildKernels `int_sqrt` (wrong results for `x >= 2^62` and slower than hardware CLZ), `mem_opt_prefetch`, `silence_system_logspam`, `reduce_gc_thread_sleep_time`, `increase_ext4_default_commit_age`, `optimized_mem_operations`, and `file_struct_8bytes_align`
  - Refined `task_is_booster()` for HyperOS 3 (`init.kernel.pos`, `system_perf_ini`) and returned `0` instead of `-EPERM` (documented `vm_swappiness=100`)
  - Replaced `cpufreq_parse_governor("walt")` with `get_governor("walt")` in low-battery boot workaround
  - Fixed latent SUSFS v2.4.0 `-Werror` issues (`fanotify_fdinfo` arity under `SUS_MOUNT`/`SUS_KSTAT`, `__maybe_unused` on `susfs_switch_to_ksu_domain`/`susfs_restore_creds`)
- **Security hardening**:
  - Trimmed SukiSU Nova `is_manager_apk()` allowlist to official `EXPECTED_SIZE`/`EXPECTED_HASH` only (dropped public `dummy.keystore` and third-party fork certs)
  - Guarded `create_user_ns()` and `unshare_userns()` with `ns_capable(current_user_ns(), CAP_SYS_ADMIN)` so untrusted apps cannot exploit `CONFIG_USER_NS=y`
  - Added built-in `bbg_mark_cred_untrusted()` helper (`include/linux/bbg_untrusted.h`) called on KSU root escalation (gated `!is_forced` on SukiSU) to close BBG in-process supercall bypasses
- **Fixed & hardened tooling/CI**: LF `.gitattributes`, companion full-GKI `.stg` ABI gate + Kleaf KMI violation check (`tools/stg_abi_gate.py`), post-build resolved `.config` verification gate (`tools/verify_config.py`) + Kleaf `bazel-bin/.../.config` lookup fix, reproducible `SOURCE_DATE_EPOCH` passed to Kleaf (`--action_env`), `repo sync` stall-protection (`http.lowSpeedLimit`/`http.lowSpeedTime`, `SYNC_NET_JOBS`, 4× retries), fast `push`/`pull_request` lint workflow (`.github/workflows/validate.yml`), ARM64 `Image` sanity check (`>= 6 MiB`), `$GITHUB_STEP_SUMMARY` build table, auto-detected Clang 20 (`setup_clang`) + cache in GitHub Actions, multi-variant CI matrix (`kernel` / `kernel-sukisu` / `both`), strict `amethyst` device check + dynamic banner in AnyKernel3, hardened `kmi_gate.sh` / `pack_boot.sh` / `mk_system_dlkm.sh` / `zram_lz4.sh`

*(Upstream history before fork: BluedMC v1.5 moved to `-O2` and added the 26-commit `patches/v1.5-sched-mm-power.patch` series; v1.4 rebased to 6.1.176 with the DRM flicker revert, Clang 20, `fq_codel`, and SukiSU Nova; v1.3 updated KSUN v3.4.2 + SUSFS v2.4.0; v1.2 added LZ4 1.10 NEON.)*

## HyperOS Display Flicker Fix

On HyperOS, Xiaomi's prebuilt display driver (`msm_drm` / `mi_disp`) flickers on GKI sublevels newer than 6.1.138 due to ACK commit [`ffb55ddf2685` ("drm: Add valid clones check")](https://android.googlesource.com/kernel/common/+/ffb55ddf26850a8af666d9c04086ad9b34b6a8a4%5E%21/), which rejects atomic commits when encoders don't populate `possible_clones`. Sina Kernel includes `patches/revert-drm-valid-clones-check.patch` (discovered by chkndrp) so Linux 6.1.176 runs flicker-free on HyperOS 3.

## Installing (HyperOS 3)

Releases ship AnyKernel3 zips for each variant along with per-variant checksums and kernel configs:
- `SinaKernel-v1.1-amethyst-YYYYMMDD.zip` + `SHA256SUMS-kernel.txt` + `config-kernel.txt`
- `SinaKernel-v1.1-SukiSU-amethyst-YYYYMMDD.zip` + `SHA256SUMS-kernel-sukisu.txt` + `config-kernel-sukisu.txt`

The zip only replaces the kernel `Image` inside your current `boot` partition — ramdisk, `init_boot`, `vendor_boot`, `dtbo`, and `system_dlkm` are untouched.

**Requirements:**
- Unlocked bootloader
- HyperOS 3 (`amethyst`, stock 6.1.138 vendor modules)
- **Stock `init_boot`** (no Magisk or KSU-LKM patch)
- Backup of your current `boot` partition (should be `100,663,296` bytes):
  ```bash
  adb shell 'su -c "dd if=/dev/block/by-name/boot$(getprop ro.boot.slot_suffix) of=/sdcard/boot_backup.img"'
  adb pull /sdcard/boot_backup.img
  ```
  Without root, extract `boot.img` from the fastboot ROM matching your exact HyperOS version.

**Flash** via KernelSU-Next / SukiSU Nova manager, [Kernel Flasher](https://github.com/capntrips/KernelFlasher), or an `amethyst`-compatible custom recovery, then reboot.

**Verify after boot:**
```bash
adb shell uname -r                                   # ...-Sina-v1.1 (or ...-Sina-v1.1-SukiSU)
adb shell cat /sys/kernel/sina/version               # Sina Kernel v1.1
adb shell cat /sys/kernel/sina/features
adb shell "su -c 'dmesg | grep -ciE \"disagrees about version|Unknown symbol|module verification failed\"'"   # expect 0
adb shell "su -c 'lsmod | wc -l'"                    # ~494
```

**Optional — switch ZRAM from `lzo-rle` to NEON-accelerated `lz4`:**
HyperOS's stock `zram.ko` defaults to `lzo-rle`. Install `tools/zram_lz4.sh` as a `post-fs-data.d` script so it switches `zram0` to `lz4` before `system_perf_init` configures the 12 GB disksize and flash writeback:
```bash
adb push tools/zram_lz4.sh /data/local/tmp/zram_lz4.sh
adb shell 'su -c "cp /data/local/tmp/zram_lz4.sh /data/adb/post-fs-data.d/zram_lz4.sh && chmod 0755 /data/adb/post-fs-data.d/zram_lz4.sh && rm -f /data/local/tmp/zram_lz4.sh"'
```
Reboot and verify `adb shell cat /sys/block/zram0/comp_algorithm` shows `[lz4]` (check `dmesg | grep SinaZram` for status; if HyperOS already initialized `zram0`, the script skips safely to preserve swap/writeback).

**Rollback:** enter fastboot (Power + Volume Down) and run:
```bash
fastboot flash boot boot_backup.img && fastboot reboot
```

## Building

### Local (Linux / WSL2 on ext4)
Requires ~60 GB free disk and 16 GB+ RAM (full LTO recommends ~24 GB RAM + swap):
```bash
git clone https://github.com/essanajjar11-create/kernel_xiaomi_amethyst sina-kernel
cd sina-kernel
scripts/build.sh setup         # Kleaf workspace in ~/SinaKernel/ws + kernel branch in common/
scripts/build.sh setup_clang   # auto-detects CLANG_VERSION (r547379 / Clang 20) from common/build.config.constants
scripts/build.sh all           # build -> KMI gate -> AnyKernel3 zip in dist/
```

Useful environment variables:
- `KERNEL_REF=kernel-sukisu` (or any branch, tag, or commit SHA)
- `TOP=~/SinaKernel/ws` / `OUT=$TOP/out/sina` / `DIST=$PWD/dist` / `SYNC_NET_JOBS=4`
- `LTO=thin` (faster builds) or `LTO=full` (default)
- `BOOT_IMG=1` (also packs a fastboot `boot.img`; optional `BOOT_TEMPLATE=<rom_boot.img>`, `AVB_KEY=testkey|<pem>|""`)

### GitHub Actions
Open **Actions → Build Sina Kernel → Run workflow**:
- Pick `variant`: `kernel`, `kernel-sukisu`, or `both` (or pass a custom `kernel_ref` branch/tag/SHA)
- Pick `lto`: `full`, `thin`, or `default`
- Optionally pass `release_tag` to create or update (via `--clobber`) a GitHub pre-release with all selected variants

Clang downloads are cached via `actions/cache@v4` keyed on the auto-detected `CLANG_VERSION`. Each build emits a `$GITHUB_STEP_SUMMARY` Markdown table (variant, `uname -r`, duration, gate statuses, `Image` & zip SHA256). If the KMI or `.stg` gate fails, `mismatch.txt` and `stg_mismatch.txt` are uploaded as artifacts automatically. Every `push` and `pull_request` also runs `.github/workflows/validate.yml` (`bash -n`, `sh -n`, `py_compile`, workflow YAML + inline bash lint, and pure LF checks).

### Reproducing / Adding Feature Commits
`scripts/sina_features.sh` builds each feature as its own atomic commit:
```bash
git -C "$TOP/common" fetch --depth 1 https://android.googlesource.com/kernel/common refs/tags/android14-6.1-2026-09_r10
git -C "$TOP/common" checkout -B kernel FETCH_HEAD
SINA_VER=v1.1 scripts/sina_features.sh base all          # KernelSU-Next tree
SINA_VER=v1.1 scripts/sina_features.sh base all sukisu   # SukiSU Nova variant
```

### KMI, `.stg` ABI & `.config` Gates
`scripts/build.sh gate` runs three consecutive verification gates before packaging:
1. **`tools/kmi_gate.sh`** — checks every symbol imported by the stock HyperOS 3 `.ko` modules (`gate/stock-hyperos3/`: `vendor_boot` 344, `vendor_dlkm` 311, `system_dlkm` 60 — 38,942 imports total) against the newly built `Module.symvers`. The saved TSV contains only symbol names, CRCs, and module names (no vendor code). To regenerate from extracted images:
   ```bash
   tools/kmi_gate.sh --save gate/stock-hyperos3 vendor_boot=<dir> vendor_dlkm=<dir> system_dlkm=<dir>
   ```
2. **`tools/stg_abi_gate.py`** — parses all 8,888 defined `elf_symbol` entries in `common/android/abi_gki_aarch64.stg`, verifies every CRC numerically (`0x%08x`) against `Module.symvers`, and checks Kleaf's `kernel_aarch64_kmi_symbol_list_violations_checked` marker when `bazel-bin` is present.
3. **`tools/verify_config.py`** — inspects the resolved Kleaf `.config` (`bazel-bin/common/kernel_aarch64_config/out_dir/.config`) to confirm every required Sina Kernel feature (and variant-specific SukiSU options) survived `olddefconfig` with exact expected values.

## Repository Layout

| Branch | Content |
|---|---|
| `main` | Build/feature scripts (`scripts/`), packaging/gate/ZRAM helpers (`tools/`), AnyKernel3 template (`anykernel/`), patches (`patches/`), stock KMI gate data (`gate/`), GitHub Actions CI, docs |
| `kernel` | Full Linux 6.1.176 kernel source — **KernelSU-Next v3.4.2 + SUSFS v2.4.0** (`-Sina-v1.1`) |
| `kernel-sukisu` | Full Linux 6.1.176 kernel source — **SukiSU Nova v3.0.0 + SUSFS v2.4.0** (`-Sina-v1.1-SukiSU`) |

## Credits

[BluedMC-Amethyst](https://github.com/BluedMC-Amethyst/kernel_xiaomi_amethyst) · [TechAmethyst](https://github.com/TheTechGuy69/techamethyst-kernel) (TheTechGuy69) · [WildKernels](https://github.com/WildKernels/GKI_KernelSU_SUSFS) · [KernelSU-Next](https://github.com/KernelSU-Next/KernelSU-Next) (rifsxd & pershoot fork) · [SukiSU-Nova](https://github.com/SukiSU-Nova/SukiSU-Nova) · [susfs4ksu](https://gitlab.com/simonpunk/susfs4ksu) (simonpunk) · [NoMount](https://github.com/maxsteeel/nomount) (maxsteeel) · [Baseband-guard](https://github.com/vc-teahouse/Baseband-guard) (vc-teahouse) · [Droidspaces-OSS](https://github.com/ravindu644/Droidspaces-OSS) (ravindu644) · Sultan Alsawaf & chkndrp · yuhangle (LZ4 1.10 ARM64 NEON port) · AnyKernel3 (osm0sis & WildKernels arm64 tools) · Google Android Common Kernel & Kleaf.

## License

GPL-2.0. The complete kernel source for each variant lives on the `kernel` and `kernel-sukisu` branches.

No warranty — flash at your own risk.
