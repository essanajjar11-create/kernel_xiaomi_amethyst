#!/usr/bin/env bash
# sina_features.sh - Sina Kernel for amethyst: one atomic git commit per feature on top of android14-6.1 (6.1.176)
#
# Base: android14-6.1-2026-09_r10 (Linux 6.1.176) + patches/base-6.1.176-techamethyst-susfs.patch
#       (TechAmethyst changes + susfs4ksu v2.4.0) + patches/revert-drm-valid-clones-check.patch
#       (fixes HyperOS display flicker on sublevels > 6.1.138).
#
# Default stages ("all", in order):
#   brand           -Sina-<ver> version string, /sys/kernel/sina/{version,features} (kernel/sina.c)
#   misc            tmpfs xattr + POSIX ACL
#   net             IP sets, xt_set/addrtype/recent/LOG, REJECT/MASQUERADE v6, CAKE, TTL/HL, connmark,
#                   BIC/Westwood/HTCP built in (WildKernels networking set; WireGuard already =y in GKI)
#   cifs            SMB/CIFS client
#   ntsync          /dev/ntsync (Wine/Proton sync primitives)
#   bbg             Baseband Guard LSM (blocks writes to critical partitions; bbg_mark_cred_untrusted helper)
#   bbrv3           TCP BBRv3 (default congestion control)
#   perf            WildKernels performance patch set (filtered via PERF_SKIP) + scalar-only arm64 memcmp.S
#   opt             -mtune=cortex-a720 (fallback cortex-a710) + kernel default -O2 (no -O3)
#   lz4             LZ4 v1.10.0 + arm64 NEON decompressor (zram/f2fs/incfs)
#   clang20         build with AOSP clang r547379 (clang 20.0.0, Android 16 release compiler)
#   ksun            KernelSU-Next v3.4.2 + SUSFS v2.4.0 config + BBG untrusted-cred hook
#   fq              default qdisc fq (optimal EDT pacing for BBRv3; keeps fq_codel built in)
#   sched_mm_power  patches/v1.5-sched-mm-power.patch (26 commits: Sultan Alsawaf tweaks, booster lock,
#                   WQ_POWER_EFFICIENT_DEFAULT, page-cluster=0, low-battery cpufreq workaround)
#   cpuidle_fix     fix __CPU_PM_CPU_IDLE_ENTER() overwriting need_resched() -1 return
#   booster_fix     expand task_is_booster() for HyperOS 3 comms and return 0 instead of -EPERM
#   cpufreq_fix     use get_governor("walt") to avoid spurious request_module("cpufreq_walt")
#   lazy_rcu        disable CONFIG_RCU_LAZY_DEFAULT_OFF so CONFIG_RCU_LAZY=y is active at boot
#   erofs_lz4_neon  wire EROFS non-in-place pclusters (maptype != 3) to ARM64 NEON LZ4 safely
#   crypto_ce_neon  enable ARM64 CE/NEON crypto (ChaCha20, Poly1305, AES-CCM)
#   susfs_nolog     SUSFS_LOG{I,E}_RL stubs, latent -Werror cleanups, and disable CONFIG_KSU_SUSFS_ENABLE_LOG
#   droidspaces     GKI 6.1 task_struct KABI 6-8 patch + CAP_SYS_ADMIN userns guard + 5 KMI-safe configs
#   nomount         NoMount v2.3.1 (maxsteeel/nomount) VFS redirection subsystem (CONFIG_NOMOUNT=y)
#   sultan_v11      patches/v1.1-sultan-perf.patch (11 Sultan Alsawaf mm/sched/bpf/arm64/binder/mbcache commits)
#
# Opt-in stages (not in "all"):
#   base            apply base-6.1.176-techamethyst-susfs.patch + revert-drm-valid-clones-check.patch
#   sukisu          variant: SukiSU Nova (builtin-new, official cert only, BBG untrusted-cred hook, SUSFS v2.4.0)
#   lean            drop runtime hardening defaults (init_on_alloc, kstack offset randomisation, KFENCE)
#   version         update existing Sina Kernel version string to $SINA_VER (preserves -SukiSU/-lean)
#   clang18         legacy AOSP clang r522817 (clang 18.0.1) + -mtune=cortex-a720
#   o2              strip legacy -O3 line from arch/arm64/Makefile
#   fqcodel         set default qdisc back to fq_codel
#
# usage: sina_features.sh <stage>...   ("all" expands in place; extra args after "all" are preserved,
#                                       e.g. "sina_features.sh all sukisu")
# env:   TOP (default ~/SinaKernel/ws)  SINA_VER (default v1.1)  BRAND (default Sina)
#        BRAND_NAME (default "Sina Kernel")  KP (WildKernels/kernel_patches checkout)
#        KP_REF (optional commit/tag pin for KP)  BBG_REF (Baseband-guard commit, pinned)
set -euo pipefail

TOP=${TOP:-$HOME/SinaKernel/ws}
C=$TOP/common
SINA_VER=${SINA_VER:-v1.1}
BRAND=${BRAND:-Sina}
BRAND_NAME=${BRAND_NAME:-Sina Kernel}
KP=${KP:-$TOP/../kernel_patches}
KP_REF=${KP_REF:-}
REPO=$(cd "$(dirname "$0")/.." && pwd)
KP_REPO=${KP_REPO:-https://github.com/WildKernels/kernel_patches}
BBG_REPO=${BBG_REPO:-https://github.com/vc-teahouse/Baseband-guard}
BBG_REF=${BBG_REF:-48d9fde}
KSUN_REPO=${KSUN_REPO:-https://github.com/pershoot/KernelSU-Next}
KSUN_REF=${KSUN_REF:-4776e7cd67663a532ca49ec9523cc6e9739d6cf2}   # dev-susfs 2026-11-14 = WildKernels r23
KSUN_VERSION=${KSUN_VERSION:-33554}; KSUN_TAG=${KSUN_TAG:-v3.4.2}
SUKI_REPO=${SUKI_REPO:-https://github.com/SukiSU-Nova/SukiSU-Nova}
SUKI_REF=${SUKI_REF:-5a3ec4145059ed2c4f22c70a16a28a616e104c33}   # builtin-new 2026-11-16 (UAPI 6 = manager v3.0.0)
SUKI_VERSION=${SUKI_VERSION:-30007}; SUKI_TAG=${SUKI_TAG:-v3.0.0}
NOMOUNT_REPO=${NOMOUNT_REPO:-https://github.com/maxsteeel/nomount}
NOMOUNT_REF=${NOMOUNT_REF:-6849f00a342b80338fb4398765f75f014dbcd557}   # v2.3.1 + virtual backing paths fix (#129)
DEFC=$C/arch/arm64/configs/gki_defconfig

ALL_STAGES=(
  brand misc net cifs ntsync bbg bbrv3 perf opt lz4 fq clang20 ksun
  sched_mm_power cpuidle_fix booster_fix cpufreq_fix
  lazy_rcu erofs_lz4_neon crypto_ce_neon susfs_nolog droidspaces nomount sultan_v11
)

TMP_PATHS=()
cleanup_tmp(){
  [ ${#TMP_PATHS[@]} -gt 0 ] || return 0
  local p
  for p in "${TMP_PATHS[@]}"; do
    [ -n "$p" ] && rm -rf "$p"
  done
}
trap cleanup_tmp EXIT INT TERM

mktemp_dir(){
  local d; d=$(mktemp -d)
  TMP_PATHS+=("$d")
  printf '%s\n' "$d"
}

say(){ printf '\n\033[1;36m[%s] %s\033[0m\n' "$BRAND" "$*"; }
die(){ printf '\n\033[1;31m[ERROR] %s\033[0m\n' "$*"; exit 1; }
[ -e "$C/.git" ] || die "no kernel git at $C"

setcfg(){   # setcfg CONFIG_X y|n|"value"  (replaces existing line in place, else appends)
  local k=$1 v=$2 line
  if [ "$v" = n ]; then line="# $k is not set"; else line="$k=$v"; fi
  python3 - "$DEFC" "$k" "$line" <<'PY'
import re, sys
path, key, line = sys.argv[1:]
with open(path, "r", encoding="utf-8") as f:
    lines = f.read().splitlines()
pat = re.compile(rf"^(?:{re.escape(key)}=.*|# {re.escape(key)} is not set)$")
out, replaced = [], False
for ln in lines:
    if pat.match(ln):
        if not replaced:
            out.append(line)
            replaced = True
    else:
        out.append(ln)
if not replaced:
    out.append(line)
with open(path, "w", encoding="utf-8", newline="\n") as f:
    f.write("\n".join(out) + "\n")
PY
}

commit(){
  git -C "$C" add -A
  if git -C "$C" diff --cached --quiet; then
    say "no changes to commit for: $1"
    return 0
  fi
  git -C "$C" commit -qm "$1"
  say "committed: $(git -C "$C" log -1 --format='%h %s')"
}

kp(){
  if [ ! -e "$KP/.git" ]; then
    git clone -q --depth 1 "$KP_REPO" "$KP"
  fi
  if [ -n "$KP_REF" ]; then
    git -C "$KP" fetch -q --depth 1 origin "$KP_REF" 2>/dev/null || git -C "$KP" fetch -q origin
    git -C "$KP" checkout -q -f "$KP_REF"
  fi
}

apply(){    # apply <patch> : must apply cleanly (no fuzz > default, no rejects)
  ( cd "$C" && patch -p1 --forward --no-backup-if-mismatch < "$1" ) || die "patch failed: $1"
  [ -z "$(cd "$C" && find . -name '*.rej' -print -quit)" ] || die "rejects after $1"
}

add_feature(){   # idempotently append token to SINA_FEATURES in kernel/sina.c
  local tok=$1 f="$C/kernel/sina.c"
  [ -f "$f" ] || die "missing $f (run brand stage first)"
  python3 - "$f" "$tok" <<'PY'
import re, sys
path, tok = sys.argv[1:]
with open(path, "r", encoding="utf-8") as f:
    src = f.read()
m = re.search(r'^(#define SINA_FEATURES ")([^"]*)(")$', src, re.M)
if not m:
    sys.exit(f"SINA_FEATURES not found in {path}")
tokens = m.group(2).split()
if tok not in tokens:
    tokens.append(tok)
updated = src[:m.start()] + m.group(1) + " ".join(tokens) + m.group(3) + src[m.end():]
with open(path, "w", encoding="utf-8", newline="\n") as f:
    f.write(updated)
PY
}

del_feature(){   # remove token from SINA_FEATURES if present
  local tok=$1 f="$C/kernel/sina.c"
  [ -f "$f" ] || return 0
  python3 - "$f" "$tok" <<'PY'
import re, sys
path, tok = sys.argv[1:]
with open(path, "r", encoding="utf-8") as f:
    src = f.read()
m = re.search(r'^(#define SINA_FEATURES ")([^"]*)(")$', src, re.M)
if not m:
    sys.exit(0)
tokens = [t for t in m.group(2).split() if t != tok]
updated = src[:m.start()] + m.group(1) + " ".join(tokens) + m.group(3) + src[m.end():]
with open(path, "w", encoding="utf-8", newline="\n") as f:
    f.write(updated)
PY
}

replace_feature(){   # replace old token with new token in place (or append new if old absent, idempotently)
  local old=$1 new=$2 f="$C/kernel/sina.c"
  [ -f "$f" ] || die "missing $f (run brand stage first)"
  python3 - "$f" "$old" "$new" <<'PY'
import re, sys
path, old, new = sys.argv[1:]
with open(path, "r", encoding="utf-8") as f:
    src = f.read()
m = re.search(r'^(#define SINA_FEATURES ")([^"]*)(")$', src, re.M)
if not m:
    sys.exit(f"SINA_FEATURES not found in {path}")
tokens = m.group(2).split()
out = []
placed = False
for t in tokens:
    if t == old:
        if not placed and new not in out:
            out.append(new)
            placed = True
    elif t == new:
        if not placed:
            out.append(new)
            placed = True
    else:
        out.append(t)
if not placed:
    out.append(new)
updated = src[:m.start()] + m.group(1) + " ".join(out) + m.group(3) + src[m.end():]
with open(path, "w", encoding="utf-8", newline="\n") as f:
    f.write(updated)
PY
}

append_localversion_suffix(){   # idempotently append -<suffix> to echo "$res-<BRAND>-v..." line
  local suffix=$1 f="$C/scripts/setlocalversion"
  python3 - "$f" "$BRAND" "$suffix" <<'PY'
import re, sys
path, brand, suffix = sys.argv[1:]
with open(path, "r", encoding="utf-8") as f:
    src = f.read()
pat = re.compile(rf'^(echo "\$res-{re.escape(brand)}-v[0-9.]+(?:-[A-Za-z0-9._]+)*)"$', re.M)
m = pat.search(src)
if not m:
    sys.exit(f"could not find -$brand-v... echo line in {path}")
head = m.group(1)
parts = head.split("-")
if suffix in parts[2:]:
    sys.exit(0)
updated = src[:m.start()] + f'{head}-{suffix}"' + src[m.end():]
with open(path, "w", encoding="utf-8", newline="\n") as f:
    f.write(updated)
PY
}

# ------------------------------------------------------------------------------------------------ base (opt-in)
stage_base(){
  say "base: apply 6.1.176 TechAmethyst+SUSFS v2.4.0 base and DRM flicker revert"
  git -C "$C" am "$REPO/patches/base-6.1.176-techamethyst-susfs.patch" \
                 "$REPO/patches/revert-drm-valid-clones-check.patch" \
    || die "git am failed for base patches"
  say "base applied: $(git -C "$C" log -1 --format='%h %s')"
}

# ------------------------------------------------------------------------------------------------ brand
stage_brand(){
  say "brand: -$BRAND-$SINA_VER (/sys/kernel/sina)"
  python3 - "$C/scripts/setlocalversion" "$BRAND" "$SINA_VER" <<'PY'
import re, sys
path, brand, ver = sys.argv[1:]
with open(path, "r", encoding="utf-8") as f:
    src = f.read()
pat = re.compile(r'^echo "\$res-(?:TechAmethyst|BluedMC|' + re.escape(brand) + r')-v[0-9.]+((?:-[A-Za-z0-9._]+)*)"$', re.M)
m = pat.search(src)
if not m:
    sys.exit(f"setlocalversion: known brand suffix not found in {path}")
suffix = m.group(1)
updated = src[:m.start()] + f'echo "$res-{brand}-{ver}{suffix}"' + src[m.end():]
with open(path, "w", encoding="utf-8", newline="\n") as f:
    f.write(updated)
PY
  if [ -f "$C/kernel/techamethyst.c" ]; then
    git -C "$C" mv kernel/techamethyst.c kernel/sina.c
    sed -i 's/^obj-y += techamethyst\.o$/obj-y += sina.o/' "$C/kernel/Makefile"
  elif [ -f "$C/kernel/bluedmc.c" ]; then
    git -C "$C" mv kernel/bluedmc.c kernel/sina.c
    sed -i 's/^obj-y += bluedmc\.o$/obj-y += sina.o/' "$C/kernel/Makefile"
  elif [ ! -f "$C/kernel/sina.c" ]; then
    die "expected kernel/techamethyst.c, kernel/bluedmc.c, or kernel/sina.c"
  fi
  python3 - "$C/kernel/sina.c" "$BRAND_NAME $SINA_VER" <<'PY'
import re, sys
p, ver = sys.argv[1], sys.argv[2]
with open(p, "r", encoding="utf-8") as f:
    s = f.read()

# Preserve existing feature list when rebranding an existing BluedMC/Sina file
existing = None
m_feat = re.search(r'^#define (?:BLUEDMC|SINA)_FEATURES "([^"]*)"$', s, re.M)
if m_feat:
    tokens = [t for t in m_feat.group(1).split() if t not in ("autofdo", "clang18")]
    existing = " ".join(tokens)

features = existing if existing else "ksu susfs bbr ntfs3 wlblock tune"
out = f'''// SPDX-License-Identifier: GPL-2.0
/* {ver.rsplit(" ", 1)[0]} status node: /sys/kernel/sina/{{version,features}} */
#include <linux/init.h>
#include <linux/kobject.h>
#include <linux/sysfs.h>

#define SINA_FEATURES "{features}"

static ssize_t version_show(struct kobject *k, struct kobj_attribute *a, char *buf)
{{
\treturn sysfs_emit(buf, "%s\\n", "{ver}");
}}

static ssize_t features_show(struct kobject *k, struct kobj_attribute *a, char *buf)
{{
\treturn sysfs_emit(buf, "%s\\n", SINA_FEATURES);
}}

static struct kobj_attribute sina_version_attr = __ATTR_RO(version);
static struct kobj_attribute sina_features_attr = __ATTR_RO(features);

static struct attribute *sina_attrs[] = {{
\t&sina_version_attr.attr,
\t&sina_features_attr.attr,
\tNULL,
}};

static const struct attribute_group sina_group = {{
\t.attrs = sina_attrs,
}};

static int __init sina_init(void)
{{
\tstruct kobject *kobj;
\tint ret;

\tkobj = kobject_create_and_add("sina", kernel_kobj);
\tif (!kobj)
\t\treturn -ENOMEM;
\tret = sysfs_create_group(kobj, &sina_group);
\tif (ret)
\t\tkobject_put(kobj);
\treturn ret;
}}
late_initcall(sina_init);
'''
with open(p, "w", encoding="utf-8", newline="\n") as f:
    f.write(out)
PY
  grep -q '^obj-y += sina\.o$' "$C/kernel/Makefile" || die "kernel/Makefile missing sina.o"
  grep -q 'SINA_FEATURES);' "$C/kernel/sina.c" || die "status node rewrite failed"
  commit "$BRAND: brand -$BRAND-$SINA_VER, /sys/kernel/sina status node"
}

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
  local B; B=$(mktemp_dir)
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
  sed -i '/^config LSM$/,/^help$/{ /^[[:space:]]*default/ { /baseband_guard/! s/selinux/selinux,baseband_guard/ } }' "$C/security/Kconfig"
  grep -q 'selinux,baseband_guard' "$C/security/Kconfig" || die "LSM default not updated"
  if grep -q '^CONFIG_LSM=' "$DEFC"; then sed -i '/^CONFIG_LSM=/{/baseband_guard/! s/selinux/selinux,baseband_guard/}' "$DEFC"; fi
  cat > "$C/include/linux/bbg_untrusted.h" <<'EOF'
/* SPDX-License-Identifier: GPL-2.0 */
#ifndef _LINUX_BBG_UNTRUSTED_H
#define _LINUX_BBG_UNTRUSTED_H

struct cred;

#ifdef CONFIG_BBG
void bbg_mark_cred_untrusted(struct cred *cred);
#else
static inline void bbg_mark_cred_untrusted(struct cred *cred)
{
}
#endif

#endif /* _LINUX_BBG_UNTRUSTED_H */
EOF
  python3 - "$C/security/baseband-guard/tracing/tracing.c" <<'PY'
import sys
p = sys.argv[1]
with open(p, "r", encoding="utf-8") as f:
    s = f.read()
inc = '#include <linux/bbg_untrusted.h>\n'
if inc not in s:
    anchor = '#include "kernel_compat.h"\n'
    if anchor not in s:
        sys.exit(f"expected include anchor not found in {p}")
    s = s.replace(anchor, anchor + inc, 1)
if "void bbg_mark_cred_untrusted(struct cred *cred)" not in s:
    if not s.endswith("\n"):
        s += "\n"
    s += (
        "\nvoid bbg_mark_cred_untrusted(struct cred *cred)\n"
        "{\n"
        "\tstruct bbg_cred_security_struct *tsec;\n"
        "\n"
        "\tif (!cred || !cred->security)\n"
        "\t\treturn;\n"
        "\n"
        "\ttsec = bbg_cred(cred);\n"
        "\tif (tsec)\n"
        "\t\ttsec->is_untrusted_process = 1;\n"
        "}\n"
    )
with open(p, "w", encoding="utf-8", newline="\n") as f:
    f.write(s)
PY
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
# WildKernels "Perf" set, minus patches that are buggy, harmful, no-ops on arm64, or change KMI structs.
PERF_PATCHES=(optimized_mem_operations reduce_cache_pressure mem_opt_prefetch optimise_memcmp
  minimise_wakeup_time int_sqrt reduce_gc_thread_sleep_time add_timeout_wakelocks_globally
  f2fs_reduce_congestion reduce_freeze_timeout clear_page_16bytes_align avoid_extra_s2idle_wake_attempts
  disable_cache_hot_buddy f2fs_enlarge_min_fsync_blocks increase_ext4_default_commit_age
  increase_sk_mem_packets reduce_pci_pme_wakeups silence_irq_cpu_logspam silence_system_logspam
  file_struct_8bytes_align)
# Skipped by default:
#   add_timeout_wakelocks_globally  expires every userspace /sys/power/wake_lock after 500 ms
#   reduce_freeze_timeout           1 s freeze timeout; amethyst vendor drivers (icnss) suspend slowly
#   int_sqrt                        correctness bug for x >= 2^62 + slow loop replacing CLZ + inline EXPORT_SYMBOL
#   mem_opt_prefetch                unconditional prfm pldl1strm before size check on tiny copies
#   silence_system_logspam          silently drops /dev/kmsg lines mentioning healthd/logd/dashd
#   reduce_gc_thread_sleep_time     10x more aggressive urgent F2FS GC (500ms -> 50ms) on UFS 2.2
#   increase_ext4_default_commit_age increases ext4 metadata data-loss window 6x (5s -> 30s)
#   optimized_mem_operations        100% compiled out on arm64 (__HAVE_ARCH_MEM{CPY,MOVE,SET})
#   file_struct_8bytes_align        no-op on 64-bit struct file; touches KMI header unnecessarily
#   optimise_memcmp                 executes unguarded kernel-mode NEON (q0..q5) for >= 160 B; replaced below
#                                   by patches/arm64-memcmp-scalar-only.patch (pure GPR, KMI CRC 0x449ad0a7)
DEFAULT_PERF_SKIP="add_timeout_wakelocks_globally reduce_freeze_timeout int_sqrt mem_opt_prefetch silence_system_logspam reduce_gc_thread_sleep_time increase_ext4_default_commit_age optimized_mem_operations file_struct_8bytes_align optimise_memcmp"
PERF_SKIP=${PERF_SKIP-$DEFAULT_PERF_SKIP}
stage_perf(){
  say "perf: WildKernels performance patches (filtered) + scalar-only arm64 memcmp.S"
  kp
  local p applied=() tmpdir wakeup_bak
  tmpdir=$(mktemp_dir)
  for p in "${PERF_PATCHES[@]}"; do
    [[ " ${PERF_SKIP:-} " == *" $p "* ]] && { echo "  - skip $p"; continue; }
    wakeup_bak=""
    if [ "$p" = avoid_extra_s2idle_wake_attempts ]; then
      # Save wakeup.c before pre-step so a failed dry-run never leaks edits into the tree
      wakeup_bak="$tmpdir/wakeup.c.orig"
      cp "$C/drivers/base/power/wakeup.c" "$wakeup_bak"
      sed -i '/^void pm_system_wakeup(void)/,/^}/{ /suspend_abort_fs_sync();/d }' "$C/drivers/base/power/wakeup.c"
    fi
    if ( cd "$C" && patch -p1 --forward --dry-run -F3 < "$KP/common/$p.patch" >/dev/null 2>&1 ); then
      ( cd "$C" && patch -p1 --forward -F3 --no-backup-if-mismatch -s < "$KP/common/$p.patch" )
      applied+=("$p"); echo "  + $p"
      [ -n "$wakeup_bak" ] && rm -f "$wakeup_bak"
    else
      if [ -n "$wakeup_bak" ] && [ -f "$wakeup_bak" ]; then
        mv "$wakeup_bak" "$C/drivers/base/power/wakeup.c"
      fi
      echo "  ~ $p does not apply on current kernel base, skipped"
    fi
  done
  rm -rf "$tmpdir"
  if ! grep -q 'optimized-routines/blob/7a9fd1603e' "$C/arch/arm64/lib/memcmp.S"; then
    apply "$REPO/patches/arm64-memcmp-scalar-only.patch"
    applied+=(arm64-memcmp-scalar-only); echo "  + arm64-memcmp-scalar-only"
  fi
  [ -z "$(cd "$C" && find . -name '*.rej' -print -quit)" ] || die "rejects in perf set"
  add_feature perf
  commit "$BRAND: perf WildKernels performance patches (filtered)

Applied: ${applied[*]}"
}

# ------------------------------------------------------------------------------------------------ opt
# Compiler tuning for SM7635 (4x Cortex-A520 + 4x Cortex-A720, Armv9.2-A):
# - Use cc-option cortex-a720 with cortex-a710 fallback so clang 18/20 gets the A720 scheduling model
#   while older clang 17 still falls back cleanly. Scheduling only; ISA unchanged.
# - Keep the kernel default -O2 (no -O3). Full LTO is chosen at build time (LTO=full).
stage_opt(){
  say "opt: -mtune=cortex-a720 (fallback cortex-a710), kernel default -O2"
  local M=$C/arch/arm64/Makefile
  python3 - "$M" "$BRAND_NAME" <<'PY'
import sys
p, brand_name = sys.argv[1:]
with open(p, "r", encoding="utf-8") as f:
    s = f.read()
old = "# TechAmethyst: tune instruction scheduling for SM7635 (Cortex-A720 + A520); ISA unchanged\nKBUILD_CFLAGS += $(call cc-option,-mtune=cortex-a720)\n"
new = (f"# {brand_name}: SM7635 (Cortex-A720 + A520) instruction scheduling; ISA unchanged (-O2 default).\n"
       "KBUILD_CFLAGS += $(call cc-option,-mtune=cortex-a720,-mtune=cortex-a710)\n")
if old in s:
    s = s.replace(old, new, 1)
elif "mtune=cortex-a720,-mtune=cortex-a710" not in s:
    sys.exit("TechAmethyst tune block not found in arch/arm64/Makefile")
with open(p, "w", encoding="utf-8", newline="\n") as f:
    f.write(s)
PY
  add_feature opt
  add_feature o2
  commit "$BRAND: opt -mtune=cortex-a720 (fallback a710) with -O2 for SM7635"
}

# ------------------------------------------------------------------------------------------------ lz4
# LZ4 v1.10.0 (lib/lz4) + arm64 NEON "lz4armv8" decompressor (zram/f2fs/incfs).
# EROFS wiring is done separately in stage_erofs_lz4_neon (with maptype != 3 safety guard).
stage_lz4(){
  say "lz4: v1.10.0 + arm64 NEON decompression"
  apply "$REPO/patches/lz4-1.10.0-arm64-neon-6.1.patch"
  python3 - "$C/lib/lz4/lz4.h" <<'PY'
import sys
p = sys.argv[1]
s = open(p, "r", encoding="utf-8").read()
old = """#ifndef LZ4LIB_VISIBILITY
#if defined(__GNUC__) && (__GNUC__ >= 4)
#define LZ4LIB_VISIBILITY __attribute__((visibility("default")))
#else
#define LZ4LIB_VISIBILITY
#endif
#endif"""
new = """/*
 * Keep LZ4LIB_VISIBILITY empty in kernel builds: __attribute__((visibility("default")))
 * alters genksyms CRCs for LZ4_compress_default (0x4f4d78c5) and LZ4_decompress_safe
 * (0xc7c1107a) against android/abi_gki_aarch64.stg while kernel exports use EXPORT_SYMBOL().
 */
#ifndef LZ4LIB_VISIBILITY
#define LZ4LIB_VISIBILITY
#endif"""
if old in s:
    with open(p, "w", encoding="utf-8", newline="\n") as f:
        f.write(s.replace(old, new, 1))
PY
  add_feature lz4
  commit "$BRAND: lz4 LZ4 v1.10.0 + arm64 NEON decompressor

Port by yuhangle (Action_OneplusAce3v_SukiSU 276937a6) of upstream LZ4
v1.10.0 and the lz4armv8 NEON decompressor (with LZ4LIB_VISIBILITY kept empty
to preserve exact GKI .stg CRCs for LZ4_compress_default/LZ4_decompress_safe).
Used by zram (with tools/zram_lz4.sh), f2fs compression and incfs."
}

# ------------------------------------------------------------------------------------------------ clang18 (opt-in legacy)
stage_clang18(){
  say "clang18: CLANG_VERSION=r522817, -mtune=cortex-a720"
  grep -q '^CLANG_VERSION=r487747c$' "$C/build.config.constants" || die "unexpected CLANG_VERSION"
  sed -i 's/^CLANG_VERSION=r487747c$/CLANG_VERSION=r522817/' "$C/build.config.constants"
  sed -i 's/^KBUILD_CFLAGS += -mtune=cortex-a710$/KBUILD_CFLAGS += $(call cc-option,-mtune=cortex-a720,-mtune=cortex-a710)/' "$C/arch/arm64/Makefile"
  grep -q 'mtune=cortex-a720,-mtune=cortex-a710' "$C/arch/arm64/Makefile" || die "tune line not updated"
  add_feature clang18
  commit "$BRAND: clang18 build with AOSP clang r522817, -mtune=cortex-a720"
}

# ------------------------------------------------------------------------------------------------ clang20
# Needs prebuilts/clang/host/linux-x86/clang-r547379 registered with Kleaf (scripts/build.sh setup_clang).
stage_clang20(){
  say "clang20: CLANG_VERSION=r547379"
  grep -qE '^CLANG_VERSION=r(487747c|522817|547379)$' "$C/build.config.constants" \
    || die "unexpected CLANG_VERSION in build.config.constants"
  sed -i -E 's/^CLANG_VERSION=r[0-9]+[a-z]?$/CLANG_VERSION=r547379/' "$C/build.config.constants"
  sed -i 's/^KBUILD_CFLAGS += -mtune=cortex-a710$/KBUILD_CFLAGS += $(call cc-option,-mtune=cortex-a720,-mtune=cortex-a710)/' "$C/arch/arm64/Makefile"
  replace_feature clang18 clang20
  commit "$BRAND: clang20 build with AOSP clang r547379 (clang 20.0.0)"
}

# ------------------------------------------------------------------------------------------------ o2 (opt-in)
stage_o2(){
  say "o2: drop legacy -O3 (back to kernel default -O2)"
  sed -i '/^KBUILD_CFLAGS += -O3$/d' "$C/arch/arm64/Makefile"
  add_feature o2
  commit "$BRAND: o2 drop -O3, build with kernel default -O2"
}

# ------------------------------------------------------------------------------------------------ fq
# Pairs with DEFAULT_BBR3=y for per-flow EDT pacing without TCP internal hrtimer fallback.
# Keeps CONFIG_NET_SCH_FQ_CODEL=y built in for optional runtime selection.
# CONFIG_DEFAULT_FQ and CONFIG_DEFAULT_FQ_CODEL live in a Kconfig choice block, so swapping
# the line directly avoids adding a redundant "# CONFIG_DEFAULT_FQ_CODEL is not set".
stage_fq(){
  say "fq: default qdisc fq (BBRv3 EDT pacing; fq_codel remains built in)"
  setcfg CONFIG_NET_SCH_FQ y
  setcfg CONFIG_NET_SCH_FQ_CODEL y
  setcfg CONFIG_NET_SCH_DEFAULT y
  if grep -q '^CONFIG_DEFAULT_FQ_CODEL=' "$DEFC" && ! grep -q '^CONFIG_DEFAULT_FQ=' "$DEFC"; then
    sed -i 's/^CONFIG_DEFAULT_FQ_CODEL=.*/CONFIG_DEFAULT_FQ=y/' "$DEFC"
  else
    sed -i '/^CONFIG_DEFAULT_FQ_CODEL=/d' "$DEFC"
    setcfg CONFIG_DEFAULT_FQ y
  fi
  replace_feature fqcodel fq
  commit "$BRAND: net set default qdisc to fq for BBRv3"
}

# ------------------------------------------------------------------------------------------------ fqcodel (opt-in)
stage_fqcodel(){
  say "fqcodel: default qdisc fq_codel"
  setcfg CONFIG_NET_SCH_FQ_CODEL y
  setcfg CONFIG_NET_SCH_DEFAULT y
  if grep -q '^CONFIG_DEFAULT_FQ=' "$DEFC" && ! grep -q '^CONFIG_DEFAULT_FQ_CODEL=' "$DEFC"; then
    sed -i 's/^CONFIG_DEFAULT_FQ=.*/CONFIG_DEFAULT_FQ_CODEL=y/' "$DEFC"
  else
    sed -i '/^CONFIG_DEFAULT_FQ=/d' "$DEFC"
    setcfg CONFIG_DEFAULT_FQ_CODEL y
  fi
  replace_feature fq fqcodel
  commit "$BRAND: fqcodel default qdisc fq_codel"
}

# ------------------------------------------------------------------------------------------------ ksun
# KernelSU-Next v3.4.2 on top of the 6.1.176 base (SUSFS v2.4.0 hooks are already in
# patches/base-6.1.176-techamethyst-susfs.patch).
stage_ksun(){
  say "ksun: KernelSU-Next $KSUN_TAG ($KSUN_VERSION, ${KSUN_REF:0:7}) + SUSFS v2.4.0"
  grep -q 'SUSFS_VERSION "v2.4.0"' "$C/include/linux/susfs.h" \
    || die "SUSFS v2.4.0 kernel hooks not found (apply patches/base-6.1.176-techamethyst-susfs.patch first)"
  local k; k=$(mktemp_dir)
  git -C "$k" init -q && git -C "$k" fetch -q --depth 1 "$KSUN_REPO" "$KSUN_REF" || die "fetch $KSUN_REPO $KSUN_REF"
  rm -rf "$C/drivers/kernelsu" && mkdir "$C/drivers/kernelsu"
  git -C "$k" archive FETCH_HEAD kernel | tar -x -C "$C/drivers/kernelsu" --strip-components=1
  rm -f "$C/drivers/kernelsu/include/uapi" && mkdir "$C/drivers/kernelsu/include/uapi"
  git -C "$k" archive FETCH_HEAD uapi | tar -x -C "$C/drivers/kernelsu/include/uapi" --strip-components=1
  rm -rf "$k" "$C/drivers/kernelsu/.clangd.example"
  sed -i "s/^KSU_VERSION_FALLBACK := .*/KSU_VERSION_FALLBACK := $KSUN_VERSION/; s/^KSU_VERSION_TAG_FALLBACK := .*/KSU_VERSION_TAG_FALLBACK := $KSUN_TAG/" "$C/drivers/kernelsu/Kbuild"
  python3 - "$C/drivers/kernelsu/policy/app_profile.c" <<'PY'
import sys
p = sys.argv[1]
with open(p, "r", encoding="utf-8") as f:
    s = f.read()
inc = "#include <linux/bbg_untrusted.h>\n"
if inc not in s:
    anchor = '#include "linux/kallsyms.h"\n'
    if anchor not in s:
        sys.exit(f"expected include anchor not found in {p}")
    s = s.replace(anchor, anchor + inc, 1)
call = "    bbg_mark_cred_untrusted(cred);\n"
if call not in s:
    anchor = "    setup_selinux(profile->selinux_domain, cred);\n"
    if anchor not in s:
        sys.exit(f"expected setup_selinux anchor not found in {p}")
    s = s.replace(anchor, anchor + call, 1)
with open(p, "w", encoding="utf-8", newline="\n") as f:
    f.write(s)
PY
  setcfg CONFIG_KSU_SUSFS_PRIORITY_UID_FILTER y
  for o in KDP RKP DEFEX NO_PATCH_TEXT; do setcfg CONFIG_KSU_SAMSUNG_$o n; done   # Xiaomi device
  commit "$BRAND: ksun KernelSU-Next $KSUN_TAG (${KSUN_REF:0:7}) + SUSFS v2.4.0"
}

# ------------------------------------------------------------------------------------------------ sched_mm_power
# Applies the 26-commit scheduler/mm/power patch series (Sultan Alsawaf tweaks, booster lock,
# page-cluster=0, low-battery cpufreq workaround, WQ_POWER_EFFICIENT_DEFAULT).
# Patch 26/26 only appends CONFIG_WQ_POWER_EFFICIENT_DEFAULT=y with stale fq_codel trailing
# context, so apply patches 1-25 via git am and set CONFIG_WQ_POWER_EFFICIENT_DEFAULT via setcfg.
stage_sched_mm_power(){
  say "sched_mm_power: apply patches/v1.5-sched-mm-power.patch (1-25 via git am + WQ_POWER_EFFICIENT_DEFAULT)"
  local d; d=$(mktemp_dir)
  git mailsplit -o"$d" "$REPO/patches/v1.5-sched-mm-power.patch" >/dev/null \
    || die "git mailsplit failed for v1.5-sched-mm-power.patch"
  local patches=() f
  for f in "$d"/*; do
    if grep -q 'CONFIG_WQ_POWER_EFFICIENT_DEFAULT' "$f" && grep -q '^diff --git a/arch/arm64/configs/gki_defconfig' "$f"; then
      continue
    fi
    patches+=("$f")
  done
  [ ${#patches[@]} -eq 25 ] || die "expected 25 source patches in v1.5-sched-mm-power.patch, found ${#patches[@]}"
  git -C "$C" am "${patches[@]}" || die "git am failed for v1.5-sched-mm-power.patch (1-25)"
  rm -rf "$d"
  setcfg CONFIG_WQ_POWER_EFFICIENT_DEFAULT y
  add_feature wq_power_efficient
  commit "$BRAND: power-efficient workqueues by default (CONFIG_WQ_POWER_EFFICIENT_DEFAULT)"
}

# ------------------------------------------------------------------------------------------------ cpuidle_fix
# Guard cpu_pm_enter() with !__ret so __ret = -1 from need_resched() is not overwritten back to 0.
stage_cpuidle_fix(){
  say "cpuidle_fix: preserve need_resched() -1 return in __CPU_PM_CPU_IDLE_ENTER()"
  python3 - "$C/include/linux/cpuidle.h" <<'PY'
import sys
p = sys.argv[1]
with open(p, "r", encoding="utf-8") as f:
    s = f.read()
old = "\tif (!is_retention)\t\t\t\t\t\t\\\n\t\t__ret =  cpu_pm_enter();\t\t\t\t\\\n"
new = "\tif (!__ret && !is_retention)\t\t\t\t\t\\\n\t\t__ret =  cpu_pm_enter();\t\t\t\t\\\n"
if new in s:
    sys.exit(0)
if old not in s:
    sys.exit(f"expected __CPU_PM_CPU_IDLE_ENTER block not found in {p}")
with open(p, "w", encoding="utf-8", newline="\n") as f:
    f.write(s.replace(old, new, 1))
PY
  commit "cpuidle: fix __CPU_PM_CPU_IDLE_ENTER() need_resched() overwrite"
}

# ------------------------------------------------------------------------------------------------ booster_fix
# Cover HyperOS 3 boot/perf writers (init.kernel.pos, system_perf_ini) and parse booster writes
# into a stack-local ctl_table copy via proc_dointvec_minmax() so *ppos advances and [0, 200]
# validation still runs while returning 0 instead of -EPERM. Keeps vm_swappiness = 100.
stage_booster_fix(){
  say "booster_fix: HyperOS 3 task_is_booster() comms + stack-local sysctl handler (avoid -EPERM)"
  python3 - "$C/include/linux/sched/task.h" "$C/mm/vmscan.c" <<'PY'
import re, sys
task_h, vmscan_c = sys.argv[1:]

with open(task_h, "r", encoding="utf-8") as f:
    s = f.read()
if '"init.kernel.pos"' not in s:
    pat = re.compile(
        r'return !strcmp\(comm, "init"\) \|\|[ \t]*\n'
        r'[ \t]*!strcmp\(comm, "NodeLooperThrea"\) \|\|[ \t]*\n'
        r'[ \t]*!strcmp\(comm, "init\.qcom\.post_"\);'
    )
    repl = (
        'return !strcmp(comm, "init") ||\n'
        '\t       !strcmp(comm, "NodeLooperThrea") ||\n'
        '\t       !strcmp(comm, "init.qcom.post_") ||\n'
        '\t       !strcmp(comm, "init.kernel.pos") ||\n'
        '\t       !strcmp(comm, "system_perf_ini");'
    )
    s, n = pat.subn(repl, s, count=1)
    if n != 1:
        sys.exit(f"task_is_booster() pattern not found in {task_h}")
    with open(task_h, "w", encoding="utf-8", newline="\n") as f:
        f.write(s)

with open(vmscan_c, "r", encoding="utf-8") as f:
    v = f.read()
new_fn = (
    "int swappiness_sysctl_handler(struct ctl_table *table, int write,\n"
    "\t\t\t      void *buffer, size_t *length, loff_t *ppos)\n"
    "{\n"
    "\tif (write && task_is_booster(current)) {\n"
    "\t\tstruct ctl_table t = *table;\n"
    "\t\tint val = vm_swappiness;\n"
    "\n"
    "\t\tt.data = &val;\n"
    "\t\treturn proc_dointvec_minmax(&t, write, buffer, length, ppos);\n"
    "\t}\n"
    "\n"
    "\treturn proc_dointvec_minmax(table, write, buffer, length, ppos);\n"
    "}\n"
)
if new_fn not in v:
    pat_fn = re.compile(
        r'int swappiness_sysctl_handler\(struct ctl_table \*table, int write,\n'
        r'[ \t]*void \*buffer, size_t \*length, loff_t \*ppos\)\n'
        r'\{\n'
        r'\tif \(write && task_is_booster\(current\)\)\n'
        r'\t\treturn (?:-EPERM|0);\n'
        r'\n'
        r'\treturn proc_dointvec_minmax\(table, write, buffer, length, ppos\);\n'
        r'\}\n'
    )
    v, n = pat_fn.subn(new_fn, v, count=1)
    if n != 1:
        sys.exit(f"swappiness_sysctl_handler() block not found in {vmscan_c}")
    with open(vmscan_c, "w", encoding="utf-8", newline="\n") as f:
        f.write(v)
PY
  commit "sched/mm: refine task_is_booster() for HyperOS 3 and avoid -EPERM"
}

# ------------------------------------------------------------------------------------------------ cpufreq_fix
stage_cpufreq_fix(){
  say "cpufreq_fix: use get_governor(\"walt\") directly and reuse reference"
  python3 - "$C/drivers/cpufreq/cpufreq.c" <<'PY'
import sys
p = sys.argv[1]
with open(p, "r", encoding="utf-8") as f:
    s = f.read()

target_check = """\tif (!cpufreq_driver->setpolicy &&
\t    sysfs_streq(str_governor, "powersave") &&
\t    ktime_get_boottime_seconds() < 60) {
\t\tnew_gov = get_governor("walt");
\t\tif (!new_gov)
\t\t\tstrscpy(str_governor, "schedutil", sizeof(str_governor));
\t}"""
if target_check in s:
    sys.exit(0)

old_decl = "\tstruct cpufreq_governor *walt_available;\n"
new_decl = "\tstruct cpufreq_governor *new_gov = NULL;\n"
old_body_a = """\tif (sysfs_streq(str_governor, "powersave") && ktime_get_boottime_seconds() < 60) {
\t\twalt_available = cpufreq_parse_governor("walt");
\t\tif (walt_available) {
\t\t\tmodule_put(walt_available->owner);
\t\t\tstrscpy(str_governor, "walt", sizeof(str_governor));
\t\t} else {
\t\t\tstrscpy(str_governor, "schedutil", sizeof(str_governor));
\t\t}
\t}"""
old_body_b = old_body_a.replace('cpufreq_parse_governor("walt")', 'get_governor("walt")')
old_else = """\t} else {
\t\tstruct cpufreq_governor *new_gov;

\t\tnew_gov = cpufreq_parse_governor(str_governor);"""
new_else = """\t} else {
\t\tif (!new_gov)
\t\t\tnew_gov = cpufreq_parse_governor(str_governor);"""

if old_decl not in s or old_else not in s:
    sys.exit(f"expected store_scaling_governor() context not found in {p}")
if old_body_a in s:
    s = s.replace(old_body_a, target_check, 1)
elif old_body_b in s:
    s = s.replace(old_body_b, target_check, 1)
else:
    sys.exit(f"expected low-battery powersave block not found in {p}")
s = s.replace(old_decl, new_decl, 1).replace(old_else, new_else, 1)
with open(p, "w", encoding="utf-8", newline="\n") as f:
    f.write(s)
PY
  commit "cpufreq: use get_governor(\"walt\") to avoid spurious request_module"
}

# ------------------------------------------------------------------------------------------------ lazy_rcu
# gki_defconfig ships both CONFIG_RCU_LAZY=y and CONFIG_RCU_LAZY_DEFAULT_OFF=y, leaving Lazy RCU
# inactive at boot despite rcu_nocbs=0-7. Disabling DEFAULT_OFF activates it with zero KMI impact.
stage_lazy_rcu(){
  say "lazy_rcu: enable Lazy RCU by default (CONFIG_RCU_LAZY_DEFAULT_OFF=n)"
  setcfg CONFIG_RCU_LAZY y
  setcfg CONFIG_RCU_LAZY_DEFAULT_OFF n
  add_feature lazy_rcu
  commit "rcu: enable Lazy RCU by default"
}

# ------------------------------------------------------------------------------------------------ erofs_lz4_neon
# Wire EROFS decompression to ARM64 NEON LZ4 for non-in-place pclusters ONLY (maptype != 3, dip=false).
# lz4armv8.S stp q0, q1 can overshoot dst by up to 62 bytes whereas EROFS in-place decompression
# (maptype == 3) guarantees only a 48-byte margin for 4 KiB pclusters.
stage_erofs_lz4_neon(){
  say "erofs_lz4_neon: dispatch non-in-place EROFS pclusters (maptype != 3) to ARM64 NEON LZ4"
  python3 - "$C/fs/erofs/decompressor.c" <<'PY'
import sys
p = sys.argv[1]
with open(p, "r", encoding="utf-8") as f:
    s = f.read()
if "LZ4_arm64_decompress_safe" in s:
    sys.exit(0)
old = """\tif (rq->partial_decoding || !support_0padding)
\t\tret = LZ4_decompress_safe_partial(src + inputmargin, out,
\t\t\t\trq->inputsize, rq->outputsize, rq->outputsize);
\telse
\t\tret = LZ4_decompress_safe(src + inputmargin, out,
\t\t\t\t\t  rq->inputsize, rq->outputsize);
"""
new = """#if defined(CONFIG_ARM64) && defined(CONFIG_KERNEL_MODE_NEON)
\t/*
\t * Use the ARM64 NEON fast path only when src and dst are disjoint
\t * (maptype != 3). In-place pclusters (maptype == 3) only guarantee
\t * LZ4_DECOMPRESS_INPLACE_MARGIN (48 B for 4 KB), while
\t * _lz4_decompress_asm's paired stp q0, q1 can overshoot dst by up
\t * to 62 bytes and clobber unread compressed input.
\t */
\tif (maptype != 3) {
\t\tif (rq->partial_decoding || !support_0padding)
\t\t\tret = LZ4_arm64_decompress_safe_partial(
\t\t\t\t\tsrc + inputmargin, out,
\t\t\t\t\trq->inputsize, rq->outputsize, false);
\t\telse
\t\t\tret = LZ4_arm64_decompress_safe(src + inputmargin, out,
\t\t\t\t\trq->inputsize, rq->outputsize, false);
\t} else {
\t\tif (rq->partial_decoding || !support_0padding)
\t\t\tret = LZ4_decompress_safe_partial(src + inputmargin,
\t\t\t\t\tout, rq->inputsize, rq->outputsize,
\t\t\t\t\trq->outputsize);
\t\telse
\t\t\tret = LZ4_decompress_safe(src + inputmargin, out,
\t\t\t\t\t\t  rq->inputsize,
\t\t\t\t\t\t  rq->outputsize);
\t}
#else
\tif (rq->partial_decoding || !support_0padding)
\t\tret = LZ4_decompress_safe_partial(src + inputmargin, out,
\t\t\t\trq->inputsize, rq->outputsize, rq->outputsize);
\telse
\t\tret = LZ4_decompress_safe(src + inputmargin, out,
\t\t\t\t\t  rq->inputsize, rq->outputsize);
#endif
"""
if old not in s:
    sys.exit(f"expected LZ4_decompress_safe block not found in {p}")
with open(p, "w", encoding="utf-8", newline="\n") as f:
    f.write(s.replace(old, new, 1))
PY
  add_feature erofs_lz4_neon
  commit "erofs: wire ARM64 NEON LZ4 decompression for non-in-place pclusters"
}

# ------------------------------------------------------------------------------------------------ crypto_ce_neon
# All 3 drivers are KMI-safe; POLY1305_NEON invokes perlasm with $(PERL) exposed by Kleaf hermetic_tools.
stage_crypto_ce_neon(){
  say "crypto_ce_neon: enable ARM64 CE/NEON ChaCha20, Poly1305, and AES-CCM"
  setcfg CONFIG_CRYPTO_CHACHA20_NEON y
  setcfg CONFIG_CRYPTO_POLY1305_NEON y
  setcfg CONFIG_CRYPTO_AES_ARM64_CE_CCM y
  add_feature crypto_ce_neon
  commit "arm64: configs: enable CE/NEON crypto drivers (ChaCha20, Poly1305, AES-CCM)"
}

# ------------------------------------------------------------------------------------------------ susfs_nolog
# fs/susfs.c omits SUSFS_LOGI_RL / SUSFS_LOGE_RL in the #else branch of CONFIG_KSU_SUSFS_ENABLE_LOG.
# Use do { (void)no_printk(...); } while (0) for all 4 disabled macros so CONFIG_WERROR=y does not
# fail on -Wempty-body (unbraced if-statements) or -Wunused-variable while compiling out all logs.
stage_susfs_nolog(){
  say "susfs_nolog: add no_printk SUSFS_LOG{I,E}{,_RL} stubs and disable CONFIG_KSU_SUSFS_ENABLE_LOG"
  python3 - "$C/fs/susfs.c" <<'PY'
import re, sys
p = sys.argv[1]
with open(p, "r", encoding="utf-8") as f:
    s = f.read()
target = (
    "#else\n"
    "#define SUSFS_LOGI(fmt, ...) do { (void)no_printk(fmt, ##__VA_ARGS__); } while (0)\n"
    "#define SUSFS_LOGE(fmt, ...) do { (void)no_printk(fmt, ##__VA_ARGS__); } while (0)\n"
    "#define SUSFS_LOGI_RL(fmt, ...) do { (void)no_printk(fmt, ##__VA_ARGS__); } while (0)\n"
    "#define SUSFS_LOGE_RL(fmt, ...) do { (void)no_printk(fmt, ##__VA_ARGS__); } while (0)\n"
    "#endif"
)
if target in s:
    sys.exit(0)
pat = re.compile(
    r'#else\n'
    r'#define SUSFS_LOGI\(fmt, \.\.\.\)[ \t]*\n'
    r'#define SUSFS_LOGE\(fmt, \.\.\.\)[ \t]*\n'
    r'(?:#define SUSFS_LOGI_RL\(fmt, \.\.\.\)[ \t]*\n)?'
    r'(?:#define SUSFS_LOGE_RL\(fmt, \.\.\.\)[ \t]*\n)?'
    r'#endif'
)
s, n = pat.subn(target, s, count=1)
if n != 1:
    sys.exit(f"could not locate SUSFS_LOG #else block in {p}")
with open(p, "w", encoding="utf-8", newline="\n") as f:
    f.write(s)
PY
  commit "susfs: add missing SUSFS_LOG{I,E}_RL no-op stubs"
  python3 - "$C/fs/notify/fdinfo.c" "$C/fs/susfs.c" <<'PY'
import sys
fdinfo_c, susfs_c = sys.argv[1:]

with open(fdinfo_c, "r", encoding="utf-8") as f:
    s = f.read()
new_sig = (
    "#if defined(CONFIG_KSU_SUSFS_SUS_MOUNT) || defined(CONFIG_KSU_SUSFS_SUS_KSTAT)\n"
    "static void fanotify_fdinfo(struct seq_file *m, struct fsnotify_mark *mark, struct file *file)\n"
    "#else\n"
    "static void fanotify_fdinfo(struct seq_file *m, struct fsnotify_mark *mark)\n"
    "#endif // #if defined(CONFIG_KSU_SUSFS_SUS_MOUNT) || defined(CONFIG_KSU_SUSFS_SUS_KSTAT)\n"
)
if new_sig not in s:
    old_sig = "static void fanotify_fdinfo(struct seq_file *m, struct fsnotify_mark *mark)\n"
    if old_sig not in s:
        sys.exit(f"expected fanotify_fdinfo signature not found in {fdinfo_c}")
    s = s.replace(old_sig, new_sig, 1)
    with open(fdinfo_c, "w", encoding="utf-8", newline="\n") as f:
        f.write(s)

with open(susfs_c, "r", encoding="utf-8") as f:
    sf = f.read()
for old, new in (
    (
        "static struct cred *susfs_switch_to_ksu_domain(void) {",
        "static __maybe_unused struct cred *susfs_switch_to_ksu_domain(void) {",
    ),
    (
        "static void susfs_restore_creds(struct cred *orig_cred) {",
        "static __maybe_unused void susfs_restore_creds(struct cred *orig_cred) {",
    ),
):
    if new not in sf:
        if old not in sf:
            sys.exit(f"expected helper signature not found in {susfs_c}: {old}")
        sf = sf.replace(old, new, 1)
with open(susfs_c, "w", encoding="utf-8", newline="\n") as f:
    f.write(sf)
PY
  commit "susfs: fix latent fanotify_fdinfo arity and unused helper warnings"
  setcfg CONFIG_KSU_SUSFS_ENABLE_LOG n
  commit "arm64: configs: disable CONFIG_KSU_SUSFS_ENABLE_LOG"
}

# ------------------------------------------------------------------------------------------------ droidspaces
# Droidspaces (ravindu644/Droidspaces-OSS) container support — 100% KMI-safe subset for GKI 6.1:
#   1. Relocate task_struct::{sysvsem,sysvshm} into free ANDROID_KABI_RESERVE slots 6-8
#      (slots 1-3 are already used on android14-6.1).
#   2. Enable the 5 KMI-safe configs: SYSVIPC, PID_NS (in place), DEVTMPFS (without DEVTMPFS_MOUNT),
#      USER_NS, and MACVLAN.
# Intentionally OMITTED (KMI-RISK — break HyperOS 3 vendor module CRCs):
#   CONFIG_CFS_BANDWIDTH, CONFIG_CGROUP_PIDS, CONFIG_CGROUP_DEVICE,
#   CONFIG_BRIDGE_NETFILTER, CONFIG_NF_TABLES, CONFIG_IPV6_SUBTREES.
stage_droidspaces(){
  say "droidspaces: apply task_struct KABI 6-8 patch + CAP_SYS_ADMIN userns guard + 5 KMI-safe configs"
  if ! grep -q 'ANDROID_KABI_USE(6, struct sysv_sem sysvsem);' "$C/include/linux/sched.h"; then
    apply "$REPO/patches/droidspaces-sysvipc-kabi-6-7-8.patch"
    commit "sched: relocate sysvsem/sysvshm to ANDROID_KABI slots 6-8 for Droidspaces"
  fi
  python3 - "$C/kernel/user_namespace.c" <<'PY'
import sys
p = sys.argv[1]
with open(p, "r", encoding="utf-8") as f:
    s = f.read()
guard = "\tif (!ns_capable(current_user_ns(), CAP_SYS_ADMIN))\n\t\treturn -EPERM;\n\n"
old_create = "\tstruct ucounts *ucounts;\n\tint ret, i;\n\n\tret = -ENOSPC;\n"
new_create = "\tstruct ucounts *ucounts;\n\tint ret, i;\n\n" + guard + "\tret = -ENOSPC;\n"
if new_create not in s:
    if old_create not in s:
        sys.exit(f"expected create_user_ns() anchor not found in {p}")
    s = s.replace(old_create, new_create, 1)
old_unshare = "\tif (!(unshare_flags & CLONE_NEWUSER))\n\t\treturn 0;\n\n\tcred = prepare_creds();\n"
new_unshare = "\tif (!(unshare_flags & CLONE_NEWUSER))\n\t\treturn 0;\n\n" + guard + "\tcred = prepare_creds();\n"
if new_unshare not in s:
    if old_unshare not in s:
        sys.exit(f"expected unshare_userns() anchor not found in {p}")
    s = s.replace(old_unshare, new_unshare, 1)
with open(p, "w", encoding="utf-8", newline="\n") as f:
    f.write(s)
PY
  commit "userns: require CAP_SYS_ADMIN to create or unshare user namespaces"
  setcfg CONFIG_SYSVIPC y
  setcfg CONFIG_PID_NS y
  setcfg CONFIG_DEVTMPFS y
  setcfg CONFIG_DEVTMPFS_MOUNT n
  setcfg CONFIG_USER_NS y
  setcfg CONFIG_MACVLAN y
  add_feature droidspaces
  commit "arm64: configs: enable KMI-safe Droidspaces container options"
}

# ------------------------------------------------------------------------------------------------ nomount
# Built-in NoMount VFS path redirection subsystem (maxsteeel/nomount v2.3.1 / 6849f00a34).
# Vendored directly under fs/nomount/ (no external symlink that would break Kleaf sandboxes).
# Modifies 0 exported kernel structs and exports 0 symbols -> 100% KMI-safe.
stage_nomount(){
  say "nomount: integrate NoMount (${NOMOUNT_REF:0:10}) and enable CONFIG_NOMOUNT=y"
  if [ "${NOMOUNT_UPDATE:-0}" = 1 ] \
     || [ ! -f "$C/fs/nomount/nomount.c" ] \
     || ! grep -q 'source "fs/nomount/Kconfig"' "$C/fs/Kconfig" \
     || ! grep -q 'nomount/' "$C/fs/Makefile"; then
    local nm; nm=$(mktemp_dir)
    git -C "$nm" init -q
    git -C "$nm" remote add origin "$NOMOUNT_REPO"
    git -C "$nm" fetch -q --depth 1 origin "$NOMOUNT_REF" 2>/dev/null \
      || git -C "$nm" fetch -q origin \
      || die "fetch $NOMOUNT_REPO $NOMOUNT_REF"
    git -C "$nm" checkout -q -f "$NOMOUNT_REF" || die "checkout $NOMOUNT_REF"
    mkdir -p "$C/fs/nomount"
    git -C "$nm" archive HEAD kernel/src | tar -x -C "$C/fs/nomount" --strip-components=2
    python3 - "$C/fs/nomount" "$C/fs/Kconfig" "$C/fs/Makefile" <<'PY'
import os, sys
nm_dir, fs_kconfig, fs_makefile = sys.argv[1:]
for fn in os.listdir(nm_dir):
    p = os.path.join(nm_dir, fn)
    if os.path.isfile(p):
        with open(p, "rb") as f:
            raw = f.read().replace(b"\r\n", b"\n")
        with open(p, "wb") as f:
            f.write(raw)
        os.chmod(p, 0o644)

with open(fs_kconfig, "r", encoding="utf-8") as f:
    kc = f.read()
src_line = 'source "fs/nomount/Kconfig"'
if src_line not in kc:
    idx = kc.rfind("\nendmenu")
    if idx == -1:
        sys.exit(f"could not locate endmenu in {fs_kconfig}")
    kc = kc[:idx] + f"\n{src_line}\n" + kc[idx:]
    with open(fs_kconfig, "w", encoding="utf-8", newline="\n") as f:
        f.write(kc)

with open(fs_makefile, "r", encoding="utf-8") as f:
    mk = f.read()
mk_line = "obj-$(CONFIG_NOMOUNT)\t\t+= nomount/"
if "nomount/" not in mk:
    if not mk.endswith("\n"):
        mk += "\n"
    mk += mk_line + "\n"
    with open(fs_makefile, "w", encoding="utf-8", newline="\n") as f:
        f.write(mk)
PY
    rm -rf "$nm"
    commit "fs/nomount: integrate NoMount v2.3.1 (${NOMOUNT_REF:0:10}) VFS redirection subsystem"
  fi
  setcfg CONFIG_NOMOUNT y
  add_feature nomount
  commit "arm64: configs: enable CONFIG_NOMOUNT=y and record nomount feature"
}

# ------------------------------------------------------------------------------------------------ sultan_v11
# Applies patches/v1.1-sultan-perf.patch (11 KMI-safe Sultan Alsawaf commits: watermark boost=0,
# proactive compaction=0, ascending idle balance, NO_TTWU_QUEUE, BPF stack buffers, LSE atomics,
# arm64 crc32 no fallback, global kswapd_waiters, RT push check, binder debug stubs, and mbcache
# fast entry creation with BIT(MBE_REUSABLE_B) fix; excludes f2fs_match_ci_name stack buffer which
# panics under CONFIG_VMAP_STACK=y via sg_init_one()).
stage_sultan_v11(){
  say "sultan_v11: apply patches/v1.1-sultan-perf.patch (11 Sultan commits via git am)"
  if grep -q 'atomic_long_t kswapd_waiters' "$C/mm/page_alloc.c"; then
    say "sultan_v11: already applied"
    return 0
  fi
  git -C "$C" am "$REPO/patches/v1.1-sultan-perf.patch" || die "git am failed for v1.1-sultan-perf.patch"
}

# ------------------------------------------------------------------------------------------------ sukisu (opt-in)
stage_sukisu(){
  say "sukisu: SukiSU Nova $SUKI_TAG (${SUKI_REF:0:8}, $SUKI_VERSION)"
  grep -q 'SUSFS_VERSION "v2.4.0"' "$C/include/linux/susfs.h" || die "sukisu needs SUSFS v2.4.0 kernel hooks first"
  local k; k=$(mktemp_dir)
  git -C "$k" init -q && git -C "$k" fetch -q --depth 1 "$SUKI_REPO" "$SUKI_REF" || die "fetch $SUKI_REPO $SUKI_REF"
  rm -rf "$C/drivers/kernelsu" && mkdir "$C/drivers/kernelsu"
  git -C "$k" archive FETCH_HEAD kernel | tar -x -C "$C/drivers/kernelsu" --strip-components=1
  rm -rf "$k"
  python3 - "$C/drivers/kernelsu/Makefile" "$SUKI_VERSION" "$SUKI_TAG-${SUKI_REF:0:8}@builtin-new" "$BRAND_NAME" <<'PY'
import sys
p, ver, full, brand_name = sys.argv[1:]
with open(p, "r", encoding="utf-8") as f:
    s = f.read()
a = s.index("git_short_sha    =")
b = s.index("KSU_VERSION_FULL :=")
b = s.index("\n", b) + 1
marker = f"# {brand_name}: fixed version (no git/GitHub API calls at build time)"
s = s[:a] + f"{marker}\nKSU_VERSION     := {ver}\nKSU_VERSION_FULL := {full}\n" + s[b:]
assert "curl" not in s.split("$(info -- $(REPO_NAME) version")[0].split(marker)[1]
with open(p, "w", encoding="utf-8", newline="\n") as f:
    f.write(s)
PY
  grep -q "^KSU_VERSION     := $SUKI_VERSION$" "$C/drivers/kernelsu/Makefile" || die "version not pinned"
  python3 - "$C/drivers/kernelsu/manager/apk_sign.c" "$C/drivers/kernelsu/policy/app_profile.c" <<'PY'
import re, sys
apk_sign_c, app_profile_c = sys.argv[1:]

with open(apk_sign_c, "r", encoding="utf-8") as f:
    s = f.read()
target_fn = (
    "bool is_manager_apk(char *path)\n"
    "{\n"
    "\treturn check_v2_signature(path, EXPECTED_SIZE, EXPECTED_HASH);\n"
    "}\n"
)
if target_fn not in s:
    pat = re.compile(r"bool is_manager_apk\(char \*path\)\n\{\n.*?\n\}\n", re.S)
    s, n = pat.subn(target_fn, s, count=1)
    if n != 1:
        sys.exit(f"could not locate is_manager_apk() in {apk_sign_c}")
    with open(apk_sign_c, "w", encoding="utf-8", newline="\n") as f:
        f.write(s)

with open(app_profile_c, "r", encoding="utf-8") as f:
    ap = f.read()
inc = "#include <linux/bbg_untrusted.h>\n"
if inc not in ap:
    ap = inc + "\n" + ap
call = "\tif (!is_forced)\n\t\tbbg_mark_cred_untrusted(cred);\n"
if call not in ap:
    anchor = "\tsetup_selinux(profile->selinux_domain, cred);\n"
    if anchor not in ap:
        sys.exit(f"expected setup_selinux anchor not found in {app_profile_c}")
    ap = ap.replace(anchor, anchor + call, 1)
with open(app_profile_c, "w", encoding="utf-8", newline="\n") as f:
    f.write(ap)
PY
  for o in KDP RKP DEFEX NO_PATCH_TEXT; do sed -i "/CONFIG_KSU_SAMSUNG_$o/d" "$DEFC"; done
  setcfg CONFIG_KSU_SUSFS_INLINE_HOOK y
  setcfg CONFIG_KPM n
  append_localversion_suffix SukiSU
  replace_feature ksu sukisu
  commit "$BRAND: sukisu SukiSU Nova $SUKI_TAG (${SUKI_REF:0:8}) instead of KernelSU-Next"
}

# ------------------------------------------------------------------------------------------------ lean (opt-in)
stage_lean(){
  say "lean: init_on_alloc off, kstack offset randomisation off, KFENCE off"
  setcfg CONFIG_INIT_ON_ALLOC_DEFAULT_ON n
  setcfg CONFIG_RANDOMIZE_KSTACK_OFFSET_DEFAULT n
  setcfg CONFIG_KFENCE_SAMPLE_INTERVAL 0
  add_feature lean
  append_localversion_suffix lean
  commit "$BRAND: lean drop init_on_alloc / kstack-offset / KFENCE defaults (opt-in)"
}

# ------------------------------------------------------------------------------------------------ version (opt-in)
stage_version(){
  say "version: -> $SINA_VER (preserving variant suffixes)"
  python3 - "$C/scripts/setlocalversion" "$C/kernel/sina.c" "$BRAND" "$BRAND_NAME" "$SINA_VER" <<'PY'
import re, sys
slv, sina_c, brand, brand_name, ver = sys.argv[1:]

with open(slv, "r", encoding="utf-8") as f:
    s = f.read()
pat = re.compile(rf'^echo "\$res-{re.escape(brand)}-v[0-9.]+((?:-[A-Za-z0-9._]+)*)"$', re.M)
m = pat.search(s)
if not m:
    sys.exit(f"setlocalversion: -$brand-v... line not found in {slv}")
suffix = m.group(1)
with open(slv, "w", encoding="utf-8", newline="\n") as f:
    f.write(s[:m.start()] + f'echo "$res-{brand}-{ver}{suffix}"' + s[m.end():])

with open(sina_c, "r", encoding="utf-8") as f:
    c = f.read()
c_pat = re.compile(rf'"{re.escape(brand_name)} v[0-9.]+"')
c_new, n = c_pat.subn(f'"{brand_name} {ver}"', c, count=1)
if n != 1:
    sys.exit(f"status node version not found in {sina_c}")
with open(sina_c, "w", encoding="utf-8", newline="\n") as f:
    f.write(c_new)
PY
  commit "$BRAND: version $SINA_VER"
}

# Expand "all" in place while preserving any extra stages before or after it
[ $# -gt 0 ] || die "usage: $0 <stage>... | all   (stages: ${ALL_STAGES[*]})"
stages=()
for arg in "$@"; do
  if [ "$arg" = all ]; then
    stages+=("${ALL_STAGES[@]}")
  else
    stages+=("$arg")
  fi
done

for s in "${stages[@]}"; do
  declare -F "stage_$s" >/dev/null || die "unknown stage: $s"
  [ -z "$(git -C "$C" status --porcelain)" ] || die "kernel tree not clean before stage $s"
  "stage_$s"
done
[ -f "$C/kernel/sina.c" ] && say "features now: $(sed -n 's/^#define SINA_FEATURES "\(.*\)"$/\1/p' "$C/kernel/sina.c")"
