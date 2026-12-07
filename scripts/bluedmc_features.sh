#!/usr/bin/env bash
# bluedmc_features.sh - BluedMC kernel for amethyst: one git commit per feature on top of TechAmethyst v1.2
#
# Base: TechAmethyst v1.2 = android14-6.1-2025-06_r17 (6.1.138, stock sublevel; 6.1.172/v1.3 flickers on HyperOS) + KernelSU-Next + SUSFS + BBR + NTFS3
#       + wakelock blocker + -mtune=cortex-a720.  https://github.com/TheTechGuy69/techamethyst-kernel (tag v1.2)
# BluedMC adds (each its own commit, each KMI-gated against the stock .ko files before it is kept):
#   brand    -BluedMC-<ver> version string, /sys/kernel/bluedmc/{version,features}
#   misc     tmpfs xattr + POSIX ACL
#   net      IP sets, xt_set/addrtype/recent/LOG, REJECT/MASQUERADE v6, CAKE, TTL/HL, connmark,
#            BIC/Westwood/HTCP built in (WildKernels networking set; WireGuard already =y in GKI)
#   cifs     SMB/CIFS client
#   ntsync   /dev/ntsync (Wine/Proton sync primitives)
#   bbg      Baseband Guard LSM (blocks writes to critical partitions)
#   bbrv3    TCP BBRv3 (default congestion control)
#   perf     WildKernels performance patch set
#   opt      -mtune=cortex-a710 (+ full LTO at build time), see stage_opt. -O2 (kernel default) since v1.5
#   o2       remove the -O3 that older trees (v1.0-v1.4) got from the opt stage
#   lz4      LZ4 v1.10.0 + arm64 NEON decompressor (zram/f2fs/erofs), patches/lz4-1.10.0-arm64-neon-6.1.patch
#   clang18  build with AOSP clang r522817 (clang 18.0.1) and -mtune=cortex-a720 (device-tested 2026-11-27)
#   fqcodel  fq_codel as the default qdisc from boot (Wi-Fi otherwise keeps pfifo_fast)
#   ksun     KernelSU-Next v3.4.2 + SUSFS v2.4.0 (replaces TechAmethyst's v3.4.1 + SUSFS v2.3.0)
#   clang20  build with AOSP clang r547379 (clang 20.0.0, Android 16 release compiler)
#   sukisu   variant: SukiSU Nova (builtin-new, SUSFS v2.4.0) instead of KernelSU-Next; on top of ksun.
#            Adds -SukiSU to the version. Use the SukiSU Nova manager v3.0.0+. (not in "all")
#   autofdo  AutoFDO with profiles/bluedmc.afdo (amethyst recordings; AFDO_PROFILE=<file> overrides,
#            AFDO_SUFFIX=1 adds -afdo to the version for test builds), see docs/AUTOFDO.md
# opt-in (not in "all"):
#   lean     drop some runtime hardening defaults for speed (init_on_alloc, kstack offset randomisation, KFENCE)
#   version  re-brand an existing BluedMC tree to $BMC_VER
#
# usage: bluedmc_features.sh <stage>...      stages run in the order given; "all" = every stage in order
# env:   TOP (Kleaf workspace, default ~/AmethystGKI/ws)  BMC_VER (default v1.0)
#        KP  (WildKernels/kernel_patches checkout)  BBG_REF (Baseband-guard commit, default pinned)
set -euo pipefail

TOP=${TOP:-$HOME/AmethystGKI/ws}
C=$TOP/common
BMC_VER=${BMC_VER:-v1.0}
BRAND=BluedMC
KP=${KP:-$TOP/../kernel_patches}
REPO=$(cd "$(dirname "$0")/.." && pwd)
KP_REPO=${KP_REPO:-https://github.com/WildKernels/kernel_patches}
BBG_REPO=${BBG_REPO:-https://github.com/vc-teahouse/Baseband-guard}
BBG_REF=${BBG_REF:-48d9fde}
KSUN_REPO=${KSUN_REPO:-https://github.com/pershoot/KernelSU-Next}
KSUN_REF=${KSUN_REF:-4776e7cd67663a532ca49ec9523cc6e9739d6cf2}   # dev-susfs 2026-11-14 = WildKernels r23
KSUN_VERSION=${KSUN_VERSION:-33554}; KSUN_TAG=${KSUN_TAG:-v3.4.2}
SUKI_REPO=${SUKI_REPO:-https://github.com/SukiSU-Nova/SukiSU-Nova}
SUKI_REF=${SUKI_REF:-5a3ec4145059ed2c4f22c70a16a28a616e104c33}   # builtin-new 2026-11-16 (UAPI 6 = manager v3.0.0)
SUKI_VERSION=${SUKI_VERSION:-30007}; SUKI_TAG=${SUKI_TAG:-v3.0.0}  # upstream formula: 30000 + main commits (4008) - 4001
DEFC=$C/arch/arm64/configs/gki_defconfig
ALL_STAGES=(brand misc net cifs ntsync bbg bbrv3 perf opt lz4 clang18 clang20 ksun fqcodel autofdo)   # + opt-in: lean, version

say(){ printf '\n\033[1;36m[BluedMC] %s\033[0m\n' "$*"; }
die(){ printf '\n\033[1;31m[ERROR] %s\033[0m\n' "$*"; exit 1; }
[ -e "$C/.git" ] || die "no kernel git at $C"

setcfg(){   # setcfg CONFIG_X y|n|"value"
  local k=$1 v=$2 line
  if [ "$v" = n ]; then line="# $k is not set"; else line="$k=$v"; fi
  sed -i "/^$k=/d; /^# $k is not set/d" "$DEFC"
  echo "$line" >> "$DEFC"
}
commit(){ git -C "$C" add -A; git -C "$C" -c user.name="${GIT_AUTHOR_NAME:-BluedMC}" -c user.email="${GIT_AUTHOR_EMAIL:-bluedmc@users.noreply.github.com}" commit -qm "$1"; say "committed: $(git -C "$C" log -1 --format='%h %s')"; }
kp(){ [ -d "$KP/.git" ] || git clone -q --depth 1 "$KP_REPO" "$KP"; }
apply(){    # apply <patch> : must apply cleanly (no fuzz > default, no rejects)
  ( cd "$C" && patch -p1 --forward --no-backup-if-mismatch < "$1" ) || die "patch failed: $1"
  [ -z "$(cd "$C" && find . -name '*.rej' -print -quit)" ] || die "rejects after $1"
}


# ------------------------------------------------------------------------------------------------ brand
stage_brand(){
  say "brand: -$BRAND-$BMC_VER"
  grep -qE '^echo "\$res-TechAmethyst-v[0-9.]+"$' "$C/scripts/setlocalversion" || die "setlocalversion: TechAmethyst suffix not found"
  sed -i -E "s/^echo \"\\\$res-TechAmethyst-v[0-9.]+\"\$/echo \"\$res-$BRAND-$BMC_VER\"/" "$C/scripts/setlocalversion"
  git -C "$C" mv kernel/techamethyst.c kernel/bluedmc.c
  sed -i 's/^obj-y += techamethyst.o$/obj-y += bluedmc.o/' "$C/kernel/Makefile"
  python3 - "$C/kernel/bluedmc.c" "$BRAND $BMC_VER" <<'PY'
import sys, re
p, ver = sys.argv[1], sys.argv[2]
s = open(p).read()
s = s.replace("/* TechAmethyst status node: /sys/kernel/techamethyst/{version,features} */",
              "/* BluedMC status node: /sys/kernel/bluedmc/{version,features} (based on TechAmethyst) */")
s = re.sub(r'"TechAmethyst v[0-9.]+"', '"%s"' % ver, s)
# features string is regenerated by update_features(); keep a placeholder marker
s = re.sub(r'return sysfs_emit\(buf, "%s\\n", "ksu=[^"]*"\);', lambda m: r'return sysfs_emit(buf, "%s\n", BLUEDMC_FEATURES);', s)
s = s.replace('kobject_create_and_add("techamethyst", kernel_kobj)', 'kobject_create_and_add("bluedmc", kernel_kobj)')
s = s.replace("techamethyst_init", "bluedmc_init")
s = s.replace("#include <linux/sysfs.h>\n", '#include <linux/sysfs.h>\n\n#define BLUEDMC_FEATURES "ksu susfs bbr ntfs3 wlblock tune"\n', 1)
open(p, "w").write(s)
PY
  grep -q 'BLUEDMC_FEATURES);' "$C/kernel/bluedmc.c" || die "status node rewrite failed"
  commit "$BRAND: brand -$BRAND-$BMC_VER, /sys/kernel/bluedmc status node"
}
add_feature(){ sed -i "s/^#define BLUEDMC_FEATURES \"\(.*\)\"$/#define BLUEDMC_FEATURES \"\1 $1\"/" "$C/kernel/bluedmc.c"; }

# ------------------------------------------------------------------------------------------------ misc
stage_misc(){
  say "misc: tmpfs xattr/ACL"
  setcfg CONFIG_TMPFS_XATTR y
  setcfg CONFIG_TMPFS_POSIX_ACL y
  add_feature tmpfs_xattr
  commit "$BRAND: misc tmpfs xattr + POSIX ACL"
}

# ------------------------------------------------------------------------------------------------ net
stage_net(){
  say "net: ipset / netfilter / qdisc / congestion control (WildKernels networking-config)"
  local k
  for k in IP_SET IP_SET_BITMAP_IP IP_SET_BITMAP_IPMAC IP_SET_BITMAP_PORT IP_SET_HASH_IP IP_SET_HASH_IPMARK \
           IP_SET_HASH_IPPORT IP_SET_HASH_IPPORTIP IP_SET_HASH_IPPORTNET IP_SET_HASH_IPMAC IP_SET_HASH_MAC \
           IP_SET_HASH_NETPORTNET IP_SET_HASH_NET IP_SET_HASH_NETNET IP_SET_HASH_NETPORT IP_SET_HASH_NETIFACE \
           IP_SET_LIST_SET NETFILTER_XT_MATCH_ADDRTYPE NETFILTER_XT_SET NETFILTER_XT_TARGET_LOG \
           NETFILTER_XT_MATCH_RECENT IP_NF_TARGET_REJECT IP6_NF_TARGET_REJECT IP6_NF_NAT IP6_NF_TARGET_MASQUERADE \
           TCP_CONG_BIC TCP_CONG_WESTWOOD TCP_CONG_HTCP NET_SCH_CAKE NET_ACT_CONNMARK \
           IP_NF_TARGET_TTL IP6_NF_TARGET_HL IP6_NF_MATCH_HL WIREGUARD; do
    setcfg "CONFIG_$k" y
  done
  setcfg CONFIG_IP_SET_MAX 65534
  add_feature net
  commit "$BRAND: net ipset, netfilter targets, CAKE, extra TCP CC built in"
}

# ------------------------------------------------------------------------------------------------ cifs
stage_cifs(){
  say "cifs"
  setcfg CONFIG_NETWORK_FILESYSTEMS y
  setcfg CONFIG_CIFS y
  setcfg CONFIG_CIFS_XATTR y
  setcfg CONFIG_CIFS_POSIX y
  add_feature cifs
  commit "$BRAND: cifs SMB client"
}

# ------------------------------------------------------------------------------------------------ ntsync
stage_ntsync(){
  say "ntsync"
  kp
  apply "$KP/common/ntsync/ntsync_compat_android14-6.1.patch"
  apply "$KP/common/ntsync/ntsync_base.patch"
  setcfg CONFIG_NTSYNC y
  add_feature ntsync
  commit "$BRAND: ntsync /dev/ntsync (WildKernels kernel_patches)"
}

# ------------------------------------------------------------------------------------------------ bbg
stage_bbg(){
  say "bbg: Baseband Guard @ $BBG_REF"
  local B; B=$(mktemp -d)
  git clone -q "$BBG_REPO" "$B/bbg"; git -C "$B/bbg" checkout -q "$BBG_REF"
  local rev; rev=$(git -C "$B/bbg" rev-parse --short HEAD)
  # copy (not symlink like setup.sh) so the tree is self-contained in git and in Bazel's sandbox
  rm -rf "$C/security/baseband-guard"; mkdir -p "$C/security/baseband-guard"
  ( cd "$B/bbg" && cp -r Kconfig Makefile LICENSE *.c *.h tracing "$C/security/baseband-guard/" )
  rm -rf "$B"
  grep -q 'baseband-guard/' "$C/security/Makefile" || printf '\nobj-$(CONFIG_BBG) += baseband-guard/\n' >> "$C/security/Makefile"
  if ! grep -q 'security/baseband-guard/Kconfig' "$C/security/Kconfig"; then
    awk '{a[NR]=$0} END{last=0; for(i=1;i<=NR;i++) if(a[i] ~ /^endmenu[[:space:]]*$/) last=i;
         for(i=1;i<=NR;i++){ if(i==last) print "source \"security/baseband-guard/Kconfig\""; print a[i] }}' \
      "$C/security/Kconfig" > "$C/security/Kconfig.tmp" && mv "$C/security/Kconfig.tmp" "$C/security/Kconfig"
  fi
  grep -q "#define DEFINE_LSM(lsm)" "$C/include/linux/lsm_hooks.h" || die "no DEFINE_LSM: BBG would need SELinux struct edits"
  # add baseband_guard to the default LSM order (same edit as the WildKernels action)
  sed -i '/^config LSM$/,/^help$/{ /^[[:space:]]*default/ { /baseband_guard/! s/selinux/selinux,baseband_guard/ } }' "$C/security/Kconfig"
  grep -q 'selinux,baseband_guard' "$C/security/Kconfig" || die "LSM default not updated"
  # gki_defconfig may pin CONFIG_LSM; keep it in sync
  if grep -q '^CONFIG_LSM=' "$DEFC"; then sed -i '/^CONFIG_LSM=/{/baseband_guard/! s/selinux/selinux,baseband_guard/}' "$DEFC"; fi
  setcfg CONFIG_BBG y
  add_feature bbg
  commit "$BRAND: bbg Baseband Guard LSM ($rev)"
}

# ------------------------------------------------------------------------------------------------ bbrv3
stage_bbrv3(){
  say "bbrv3"
  kp
  apply "$KP/common/bbrv3/0001-net-tcp-backport-BBRv3-to-android14-6.1.patch"
  setcfg CONFIG_TCP_CONG_BBR3 y
  setcfg CONFIG_DEFAULT_BBR n
  setcfg CONFIG_DEFAULT_BBR3 y
  setcfg CONFIG_DEFAULT_TCP_CONG '"bbr3"'      # BBR v1 stays available as "bbr"
  add_feature bbrv3
  commit "$BRAND: bbrv3 TCP BBRv3, default congestion control (WildKernels kernel_patches)"
}

# ------------------------------------------------------------------------------------------------ perf
# WildKernels "Perf" set, minus patches that would change exported struct layouts. Each candidate is
# applied; KMI is then gated as a whole. PERF_SKIP="a.patch b.patch" drops patches after a gate failure.
PERF_PATCHES=(optimized_mem_operations reduce_cache_pressure mem_opt_prefetch optimise_memcmp
  minimise_wakeup_time int_sqrt reduce_gc_thread_sleep_time add_timeout_wakelocks_globally
  f2fs_reduce_congestion reduce_freeze_timeout clear_page_16bytes_align avoid_extra_s2idle_wake_attempts
  disable_cache_hot_buddy f2fs_enlarge_min_fsync_blocks increase_ext4_default_commit_age
  increase_sk_mem_packets reduce_pci_pme_wakeups silence_irq_cpu_logspam silence_system_logspam
  file_struct_8bytes_align)
# Skipped by default (behaviour, not KMI):
#   add_timeout_wakelocks_globally  every userspace /sys/power/wake_lock expires after 500 ms
#   reduce_freeze_timeout           1 s freeze timeout, Android override ignored; amethyst vendor
#                                   drivers (icnss) are already slow to suspend
PERF_SKIP=${PERF_SKIP-add_timeout_wakelocks_globally reduce_freeze_timeout}
stage_perf(){
  say "perf: WildKernels performance patches"
  kp
  local p applied=()
  for p in "${PERF_PATCHES[@]}"; do
    [[ " ${PERF_SKIP:-} " == *" $p "* ]] && { echo "  - skip $p"; continue; }
    if [ "$p" = avoid_extra_s2idle_wake_attempts ]; then   # same pre-step as the WildKernels action
      sed -i '/^void pm_system_wakeup(void)/,/^}/{ /suspend_abort_fs_sync();/d }' "$C/drivers/base/power/wakeup.c"
    fi
    if ( cd "$C" && patch -p1 --forward --dry-run -F3 < "$KP/common/$p.patch" >/dev/null 2>&1 ); then
      ( cd "$C" && patch -p1 --forward -F3 --no-backup-if-mismatch -s < "$KP/common/$p.patch" ); applied+=("$p"); echo "  + $p"
    else
      echo "  ~ $p does not apply on 6.1.172, skipped"
    fi
  done
  [ -z "$(cd "$C" && find . -name '*.rej' -print -quit)" ] || die "rejects in perf set"
  add_feature perf
  commit "$BRAND: perf WildKernels performance patches

Applied: ${applied[*]}"
}

# ------------------------------------------------------------------------------------------------ opt
# Compiler tuning for SM7635 (4x Cortex-A520 + 4x Cortex-A720, Armv9.2-A):
# - The AOSP clang pinned by the manifest (r487747c, clang 17.0.2) has no cortex-a720 model, so
#   TechAmethyst's $(call cc-option,-mtune=cortex-a720) was silently dropped. Use -mtune=cortex-a710,
#   the A720's predecessor and the closest scheduling model available. -mtune changes scheduling only.
# - No -mcpu/-march: Armv8.3+ would let clang emit non-hint PAC instructions (retaa, ...), which is an
#   early-boot hazard for the kernel; not worth a bootloop.
# - (-O3 was used up to v1.4; the kernel default -O2 since.) Full LTO (instead of thin) is chosen at build time (LTO=full).
# None of this changes genksyms input, so symbol CRCs are unaffected (checked by the gate).
stage_opt(){
  say "opt: -mtune=cortex-a710 (kernel default -O2; -O3 dropped after v1.4)"
  local M=$C/arch/arm64/Makefile
  python3 - "$M" <<'PY'
import sys
p = sys.argv[1]; s = open(p).read()
old = "# TechAmethyst: tune instruction scheduling for SM7635 (Cortex-A720 + A520); ISA unchanged\nKBUILD_CFLAGS += $(call cc-option,-mtune=cortex-a720)\n"
if old not in s: sys.exit("TechAmethyst tune block not found")
new = ("# BluedMC: SM7635 (Cortex-A720 + A520). clang 17 has no cortex-a720 model -> tune for cortex-a710.\n"
       "# Scheduling only; ISA unchanged.\n"
       "KBUILD_CFLAGS += -mtune=cortex-a710\n")
open(p, "w").write(s.replace(old, new))
PY
  add_feature opt
  commit "$BRAND: opt -mtune=cortex-a710 for SM7635

clang r487747c has no cortex-a720 model, so the inherited cc-option
-mtune=cortex-a720 was a no-op."
}

# ------------------------------------------------------------------------------------------------ lz4
# LZ4 v1.10.0 (lib/lz4) + the arm64 NEON "lz4armv8" decompressor, ported to android14-6.1 by yuhangle
# (github.com/yuhangle/Action_OneplusAce3v_SukiSU, 276937a6). HyperOS uses lz4 for zram, and this
# code is built into the kernel. No stock vendor/system_dlkm module imports any LZ4 symbol (KMI-safe).
# The NEON path only runs when may_use_simd(), stays 128 bytes away from both buffer ends, and
# finishes with the bounds-checked C decoder.
stage_lz4(){
  say "lz4: v1.10.0 + arm64 NEON decompression"
  apply "$REPO/patches/lz4-1.10.0-arm64-neon-6.1.patch"
  add_feature lz4
  commit "$BRAND: lz4 LZ4 v1.10.0 + arm64 NEON decompressor

Port by yuhangle (Action_OneplusAce3v_SukiSU 276937a6) of upstream LZ4
v1.10.0 and the lz4armv8 NEON decompressor. Used by zram (HyperOS: lz4),
f2fs compression and incfs. No stock module imports LZ4 symbols."
}

# ------------------------------------------------------------------------------------------------ lean
# Opt-in. Turns off runtime hardening *defaults* (no struct/ABI change; all are static keys or
# boot defaults). Expected gain: <1% typical, up to ~3% in syscall/allocation-heavy loads.
# Cost: no zero-on-alloc (uninitialised-memory leaks possible again), no per-syscall kernel stack
# offset randomisation, no KFENCE sampling.
stage_lean(){
  say "lean: init_on_alloc off, kstack offset randomisation off, KFENCE off"
  setcfg CONFIG_INIT_ON_ALLOC_DEFAULT_ON n
  setcfg CONFIG_RANDOMIZE_KSTACK_OFFSET_DEFAULT n
  setcfg CONFIG_KFENCE_SAMPLE_INTERVAL 0
  add_feature lean
  sed -i -E "s/^(echo \"\\\$res-$BRAND-v[0-9.]+)\"\$/\1-lean\"/" "$C/scripts/setlocalversion"
  grep -q -- '-lean"$' "$C/scripts/setlocalversion" || die "could not add -lean suffix"
  commit "$BRAND: lean drop init_on_alloc / kstack-offset / KFENCE defaults (opt-in)"
}

# ------------------------------------------------------------------------------------------------ version
stage_version(){
  say "version: -> $BMC_VER"
  sed -i -E "s/^echo \"\\\$res-$BRAND-v[0-9.]+\"\$/echo \"\$res-$BRAND-$BMC_VER\"/" "$C/scripts/setlocalversion"
  grep -q "^echo \"\\\$res-$BRAND-$BMC_VER\"\$" "$C/scripts/setlocalversion" || die "setlocalversion not updated"
  sed -i -E "s/\"$BRAND v[0-9.]+\"/\"$BRAND $BMC_VER\"/" "$C/kernel/bluedmc.c"
  grep -q "\"$BRAND $BMC_VER\"" "$C/kernel/bluedmc.c" || die "status node version not updated"
  commit "$BRAND: version $BMC_VER"
}

# ------------------------------------------------------------------------------------------------ clang18
# AOSP clang r522817 (clang 18.0.1, the android15-6.6 GKI compiler) instead of r487747c
# (17.0.2). Gains a real Cortex-A720 scheduling model. Symbol CRCs come from genksyms (source level) and
# KCFI type hashes are stable across clang versions, so prebuilt vendor modules still match; the KMI gate
# checks the CRCs. Needs prebuilts/clang/host/linux-x86/clang-r522817 + "r522817" in kleaf/versions.bzl
# (scripts/build.sh setup_clang18 does both).
stage_clang18(){
  say "clang18: CLANG_VERSION=r522817, -mtune=cortex-a720"
  grep -q '^CLANG_VERSION=r487747c$' "$C/build.config.constants" || die "unexpected CLANG_VERSION"
  sed -i 's/^CLANG_VERSION=r487747c$/CLANG_VERSION=r522817/' "$C/build.config.constants"
  sed -i 's/^KBUILD_CFLAGS += -mtune=cortex-a710$/KBUILD_CFLAGS += $(call cc-option,-mtune=cortex-a720,-mtune=cortex-a710)/' "$C/arch/arm64/Makefile"
  grep -q 'mtune=cortex-a720,-mtune=cortex-a710' "$C/arch/arm64/Makefile" || die "tune line not updated"
  add_feature clang18
  commit "$BRAND: clang18 build with AOSP clang r522817, -mtune=cortex-a720"
}

# ------------------------------------------------------------------------------------------------ o2
# v1.0-v1.4 were built with -O3 on top of the kernel's -O2 (CC_OPTIMIZE_FOR_PERFORMANCE). This removes
# it from such a tree; new trees from stage_opt no longer get it.
stage_o2(){
  say "o2: drop -O3 (back to the kernel default -O2)"
  grep -q '^KBUILD_CFLAGS += -O3$' "$C/arch/arm64/Makefile" || die "no -O3 line in arch/arm64/Makefile"
  sed -i '/^KBUILD_CFLAGS += -O3$/d' "$C/arch/arm64/Makefile"
  commit "$BRAND: o2 drop -O3, build with the kernel default -O2"
}

# ------------------------------------------------------------------------------------------------ fqcodel
# The kernel default is pfifo_fast; HyperOS/manager apps set net.core.default_qdisc only after wlan0
# already has its queues, so Wi-Fi stays on a plain FIFO. Setting the default at build time fixes that.
stage_fqcodel(){
  say "fqcodel: default qdisc fq_codel"
  setcfg CONFIG_NET_SCH_FQ_CODEL y
  setcfg CONFIG_NET_SCH_DEFAULT y
  setcfg CONFIG_DEFAULT_FQ_CODEL y
  add_feature fqcodel
  commit "$BRAND: fqcodel default qdisc fq_codel"
}

# ------------------------------------------------------------------------------------------------ sukisu
# Replaces drivers/kernelsu (KernelSU-Next) with SukiSU Nova's in-kernel "builtin-new" line, which builds on
# the same SUSFS v2.4.0 kernel hooks the ksun stage installs. Its Makefile asks the GitHub API and git for
# the version at build time; that is replaced by fixed values so builds are offline and reproducible.
stage_sukisu(){
  say "sukisu: SukiSU Nova $SUKI_TAG (${SUKI_REF:0:8}, $SUKI_VERSION)"
  grep -q 'SUSFS_VERSION "v2.4.0"' "$C/include/linux/susfs.h" || die "sukisu needs the ksun stage (SUSFS v2.4.0) first"
  local k; k=$(mktemp -d)
  git -C "$k" init -q && git -C "$k" fetch -q --depth 1 "$SUKI_REPO" "$SUKI_REF" || die "fetch $SUKI_REPO $SUKI_REF"
  rm -rf "$C/drivers/kernelsu" && mkdir "$C/drivers/kernelsu"
  git -C "$k" archive FETCH_HEAD kernel | tar -x -C "$C/drivers/kernelsu" --strip-components=1
  rm -rf "$k"
  python3 - "$C/drivers/kernelsu/Makefile" "$SUKI_VERSION" "$SUKI_TAG-${SUKI_REF:0:8}@builtin-new" <<'PY'
import re, sys
p, ver, full = sys.argv[1:]
s = open(p).read()
a = s.index("git_short_sha    =")
b = s.index("KSU_VERSION_FULL :=")
b = s.index("\n", b) + 1
s = s[:a] + "# BluedMC: fixed version (no git/GitHub API calls at build time)\nKSU_VERSION     := %s\nKSU_VERSION_FULL := %s\n" % (ver, full) + s[b:]
assert "curl" not in s.split("$(info -- $(REPO_NAME) version")[0].split("BluedMC: fixed")[1]
open(p, "w").write(s)
PY
  grep -q "^KSU_VERSION     := $SUKI_VERSION$" "$C/drivers/kernelsu/Makefile" || die "version not pinned"
  for o in KDP RKP DEFEX NO_PATCH_TEXT; do sed -i "/CONFIG_KSU_SAMSUNG_$o/d" "$DEFC"; done   # KernelSU-Next only
  setcfg CONFIG_KSU_SUSFS_INLINE_HOOK y
  setcfg CONFIG_KPM n           # KPM needs a post-build Image patcher; not used
  sed -i -E "s/^(echo \"\\\$res-$BRAND-v[0-9.]+)\"\$/\1-SukiSU\"/" "$C/scripts/setlocalversion"
  grep -q -- "-SukiSU\"$" "$C/scripts/setlocalversion" || die "setlocalversion not updated"
  sed -i 's/^#define BLUEDMC_FEATURES "ksu /#define BLUEDMC_FEATURES "sukisu /' "$C/kernel/bluedmc.c"
  commit "$BRAND: sukisu SukiSU Nova $SUKI_TAG (${SUKI_REF:0:8}) instead of KernelSU-Next"
}

# ------------------------------------------------------------------------------------------------ clang20
# Needs prebuilts/clang/host/linux-x86/clang-r547379 registered with Kleaf (scripts/build.sh setup_clang20).
stage_clang20(){
  say "clang20: CLANG_VERSION=r547379"
  grep -q '^CLANG_VERSION=r522817$' "$C/build.config.constants" || die "clang20 goes on top of clang18 (CLANG_VERSION=r522817)"
  sed -i 's/^CLANG_VERSION=r522817$/CLANG_VERSION=r547379/' "$C/build.config.constants"
  add_feature clang20
  commit "$BRAND: clang20 build with AOSP clang r547379 (clang 20.0.0)"
}

# ------------------------------------------------------------------------------------------------ autofdo
# Experimental. Same flags as upstream scripts/Makefile.autofdo (Linux 6.13), minus
# -fsplit-machine-functions (6.1's linker script has no .text.split.* placement).
stage_autofdo(){
  AFDO_PROFILE=${AFDO_PROFILE:-$REPO/profiles/bluedmc.afdo}
  [ -f "$AFDO_PROFILE" ] || die "no AutoFDO profile at $AFDO_PROFILE (see docs/AUTOFDO.md)"
  say "autofdo: $AFDO_PROFILE"
  cp "$AFDO_PROFILE" "$C/bluedmc.afdo"
  cat >> "$C/arch/arm64/Makefile" <<'MK'

# BluedMC AutoFDO (sample profile from amethyst, see docs/AUTOFDO.md in the BluedMC repo)
ifneq ($(wildcard $(srctree)/bluedmc.afdo),)
KBUILD_CFLAGS += -fdebug-info-for-profiling -fprofile-sample-use=$(srctree)/bluedmc.afdo -ffunction-sections
KBUILD_LDFLAGS += --lto-sample-profile=$(srctree)/bluedmc.afdo
endif
MK
  add_feature autofdo
  [ "${AFDO_SUFFIX:-0}" = 1 ] && \
    sed -i -E "s/^(echo \"\\\$res-$BRAND-v[0-9.]+[a-z0-9-]*)\"\$/\1-afdo\"/" "$C/scripts/setlocalversion"
  commit "$BRAND: autofdo build with amethyst sample profile ($(sha256sum "$AFDO_PROFILE" | cut -c1-12))"
}

# ------------------------------------------------------------------------------------------------ ksun
# KernelSU-Next + SUSFS update. The kernel-side SUSFS v2.4.0 hooks (susfs4ksu gki-android14-6.1 f76b81f,
# rebased onto 6.1.138) are a diff against TechAmethyst v1.2's SUSFS v2.3.0 files; drivers/kernelsu is
# replaced by the pinned pershoot dev-susfs commit, the same pair WildKernels r23 ships its manager for.
stage_ksun(){
  say "ksun: KernelSU-Next $KSUN_TAG ($KSUN_VERSION, ${KSUN_REF:0:7}) + SUSFS v2.4.0"
  if grep -q 'SUSFS_VERSION "v2.4.0"' "$C/include/linux/susfs.h"; then
    say "ksun: SUSFS v2.4.0 kernel hooks already present (newer base), only replacing drivers/kernelsu"
  else
    grep -q 'SUSFS_VERSION "v2.3.0"' "$C/include/linux/susfs.h" || die "expected TechAmethyst's SUSFS v2.3.0"
    apply "$REPO/patches/susfs-v2.4.0-f76b81f-6.1.138.patch"
  fi
  local k; k=$(mktemp -d)
  git -C "$k" init -q && git -C "$k" fetch -q --depth 1 "$KSUN_REPO" "$KSUN_REF" || die "fetch $KSUN_REPO $KSUN_REF"
  rm -rf "$C/drivers/kernelsu" && mkdir "$C/drivers/kernelsu"
  git -C "$k" archive FETCH_HEAD kernel | tar -x -C "$C/drivers/kernelsu" --strip-components=1
  rm -f "$C/drivers/kernelsu/include/uapi" && mkdir "$C/drivers/kernelsu/include/uapi"   # symlink to ../../uapi upstream
  git -C "$k" archive FETCH_HEAD uapi | tar -x -C "$C/drivers/kernelsu/include/uapi" --strip-components=1
  rm -rf "$k" "$C/drivers/kernelsu/.clangd.example"
  sed -i "s/^KSU_VERSION_FALLBACK := .*/KSU_VERSION_FALLBACK := $KSUN_VERSION/; s/^KSU_VERSION_TAG_FALLBACK := .*/KSU_VERSION_TAG_FALLBACK := $KSUN_TAG/" "$C/drivers/kernelsu/Kbuild"
  setcfg CONFIG_KSU_SUSFS_PRIORITY_UID_FILTER y
  for o in KDP RKP DEFEX NO_PATCH_TEXT; do setcfg CONFIG_KSU_SAMSUNG_$o n; done   # Xiaomi device
  commit "$BRAND: ksun KernelSU-Next $KSUN_TAG (${KSUN_REF:0:7}) + SUSFS v2.4.0"
}

stages=("$@"); [ ${#stages[@]} -eq 0 ] && die "usage: $0 <stage>... | all   (stages: ${ALL_STAGES[*]})"
[ "${stages[0]}" = all ] && stages=("${ALL_STAGES[@]}")
for s in "${stages[@]}"; do
  declare -F "stage_$s" >/dev/null || die "unknown stage $s"
  [ -z "$(git -C "$C" status --porcelain)" ] || die "kernel tree not clean before stage $s"
  "stage_$s"
done
say "features now: $(sed -n 's/^#define BLUEDMC_FEATURES "\(.*\)"$/\1/p' "$C/kernel/bluedmc.c")"
