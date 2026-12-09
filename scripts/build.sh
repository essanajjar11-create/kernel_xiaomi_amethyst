#!/usr/bin/env bash
# build.sh - build, KMI-gate and package Sina Kernel (local WSL/Linux and GitHub Actions)
#
#   scripts/build.sh setup           repo init/sync the Kleaf workspace + clone Sina Kernel source as common/
#   scripts/build.sh setup_clang     auto-detect CLANG_VERSION from common/build.config.constants + register with Kleaf
#   scripts/build.sh setup_clang20   fetch AOSP clang r547379 (clang 20) + register with Kleaf
#   scripts/build.sh setup_clang18   fetch AOSP clang r522817 (clang 18, legacy) + register with Kleaf
#   scripts/build.sh build           bazel build //common:kernel_aarch64_dist
#   scripts/build.sh gate            KMI gate: every stock module import vs new Module.symvers (bootloop gate)
#   scripts/build.sh pack            AnyKernel3 zip + SHA256SUMS (BOOT_IMG=1 also makes a fastboot boot.img)
#   scripts/build.sh all             build gate pack (setup and setup_clang are separate)
#
# env: TOP=~/SinaKernel/ws  OUT=$TOP/out/sina  DIST=$REPO/dist  JOBS=$(nproc)  SYNC_NET_JOBS=4  LTO=full|thin|default
#      BAZEL_STARTUP_FLAGS / BAZEL_BUILD_FLAGS  (optional extra tools/bazel startup & build flags)
#      BRAND=Sina  ZIP_PREFIX=SinaKernel  (match localversion suffix -<BRAND>-v<ver>)
#      CLANG_VERSION=<rNNNNNN>  (optional override for setup_clang; default read from build.config.constants)
#      KERNEL_REPO / KERNEL_REF  (source for setup; branch, tag, or commit SHA; default `kernel`)
#      GATE=@gate/stock-hyperos3  (or "vendor_boot=<dir> vendor_dlkm=<dir> system_dlkm=<dir>")
#      BOOT_TEMPLATE=<boot.img of your ROM> (optional; copies its AVB props / patch level / signing)
#      AVB_KEY=testkey|<pem>|""   (see tools/pack_boot.sh)
set -euo pipefail
REPO=$(cd "$(dirname "$0")/.." && pwd)
BRAND=${BRAND:-Sina}
ZIP_PREFIX=${ZIP_PREFIX:-SinaKernel}
TOP=${TOP:-$HOME/SinaKernel/ws}
OUT=${OUT:-$TOP/out/sina}
DIST=${DIST:-$REPO/dist}
JOBS=${JOBS:-$(nproc)}
SYNC_NET_JOBS=${SYNC_NET_JOBS:-4}
LTO=${LTO:-full}
MANIFEST_BRANCH=${MANIFEST_BRANCH:-common-android14-6.1-2025-06}   # Kleaf build manifest (common/ comes from KERNEL_REPO)
KERNEL_REPO=${KERNEL_REPO:-https://github.com/essanajjar11-create/kernel_xiaomi_amethyst}
KERNEL_REF=${KERNEL_REF:-kernel}
GATE=${GATE:-@$REPO/gate/stock-hyperos3}
AK3_REF=${AK3_REF:-e1e9dce}   # WildKernels/AnyKernel3 gki-2.0

TMP_PATHS=()
cleanup_tmp(){
  [ ${#TMP_PATHS[@]} -gt 0 ] || return 0
  local p
  for p in "${TMP_PATHS[@]}"; do
    [ -n "$p" ] && rm -rf "$p"
  done
}
trap cleanup_tmp EXIT INT TERM

say(){ printf '\n\033[1;36m[%s] %s\033[0m\n' "$BRAND" "$*"; }
die(){ printf '\n\033[1;31m[ERROR] %s\033[0m\n' "$*"; exit 1; }

stage_setup(){
  say "setup Kleaf workspace $TOP ($MANIFEST_BRANCH)"
  mkdir -p "$TOP"; cd "$TOP"
  [ -d .repo ] || repo init -u https://android.googlesource.com/kernel/manifest -b "$MANIFEST_BRANCH" --depth=1 --no-clone-bundle
  # common/ is replaced by the Sina Kernel tree; drop it from the sync to save ~2 GB
  mkdir -p .repo/local_manifests
  rm -f .repo/local_manifests/bluedmc.xml
  cat > .repo/local_manifests/sina.xml <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<manifest><remove-project name="kernel/common" /></manifest>
EOF
  # Restore tracked Kleaf files modified by previous setup/setup_clang runs so repo sync stays idempotent
  if [ -e build/kernel/.git ]; then
    git -C build/kernel checkout -- kleaf/impl/stamp.bzl 2>/dev/null || true
  fi
  if [ -e prebuilts/clang/host/linux-x86/.git ]; then
    git -C prebuilts/clang/host/linux-x86 checkout -- kleaf/versions.bzl 2>/dev/null || true
  fi
  [[ "$SYNC_NET_JOBS" =~ ^[1-9][0-9]*$ ]] || die "invalid SYNC_NET_JOBS='$SYNC_NET_JOBS'"
  local attempt=1 max_attempts=4 sync_ok=0 delay=0
  while [ "$attempt" -le "$max_attempts" ]; do
    if GIT_CONFIG_COUNT=2 \
       GIT_CONFIG_KEY_0=http.lowSpeedLimit GIT_CONFIG_VALUE_0=1024 \
       GIT_CONFIG_KEY_1=http.lowSpeedTime GIT_CONFIG_VALUE_1=60 \
       repo sync -c --no-tags --no-clone-bundle \
         --jobs-network="$SYNC_NET_JOBS" --jobs-checkout="$JOBS"; then
      sync_ok=1
      break
    fi
    if [ "$attempt" -lt "$max_attempts" ]; then
      delay=$((attempt * 15))
      say "repo sync attempt $attempt/$max_attempts failed; retrying in ${delay}s..."
      sleep "$delay"
    fi
    attempt=$((attempt + 1))
  done
  [ "$sync_ok" -eq 1 ] || die "repo sync failed after $max_attempts attempts"

  if [ ! -e common/.git ]; then
    rm -rf common && mkdir -p common
    git -C common init -q
    git -C common remote add origin "$KERNEL_REPO"
  else
    if git -C common remote get-url origin >/dev/null 2>&1; then
      git -C common remote set-url origin "$KERNEL_REPO"
    else
      git -C common remote add origin "$KERNEL_REPO"
    fi
  fi
  if git -C common fetch --depth 1 origin "$KERNEL_REF" 2>/dev/null; then
    git -C common checkout -q -f FETCH_HEAD
  else
    say "shallow fetch of '$KERNEL_REF' failed; fetching full history (needed for short SHAs)"
    git -C common fetch origin || die "failed to fetch $KERNEL_REPO ($KERNEL_REF)"
    git -C common checkout -q -f "$KERNEL_REF" || die "failed to checkout $KERNEL_REF"
  fi
  git -C common clean -fdq

  # Kleaf stamp: no "-maybe-dirty" in uname -r (same one-line edit TechAmethyst uses)
  if [ -f build/kernel/kleaf/impl/stamp.bzl ]; then
    sed -i "/stable_scmversion_cmd/s/-maybe-dirty//g" build/kernel/kleaf/impl/stamp.bzl
  fi
  say "source: $(git -C common log -1 --format='%h %s')"
}

detect_clang_version(){
  if [ -n "${CLANG_VERSION:-}" ]; then
    printf '%s\n' "$CLANG_VERSION"
    return
  fi
  local cfg="$TOP/common/build.config.constants"
  [ -f "$cfg" ] || die "missing $cfg (run setup first or set CLANG_VERSION)"
  local v
  v=$(sed -n 's/^CLANG_VERSION=//p' "$cfg" | tr -d '\r"'\'' ' | head -n 1)
  [ -n "$v" ] || die "CLANG_VERSION not found in $cfg"
  printf '%s\n' "$v"
}

register_clang_version(){
  local vf=$1 v=$2
  [ -f "$vf" ] || die "missing Kleaf clang registry: $vf"
  python3 - "$vf" "$v" <<'PY'
import re, sys

path, ver = sys.argv[1], sys.argv[2]
with open(path, "r", encoding="utf-8") as f:
    src = f.read()

if re.search(r'"' + re.escape(ver) + r'"', src):
    sys.exit(0)

m = re.search(r'(VERSIONS\s*=\s*\[)(.*?)(\n\])', src, re.S)
if m:
    body = m.group(2)
    stripped = body.rstrip()
    if stripped and not stripped.endswith(","):
        body = stripped + ","
    else:
        body = stripped
    updated = src[:m.start(1)] + m.group(1) + body + f'\n    "{ver}",' + m.group(3) + src[m.end(3):]
else:
    m2 = re.search(r'^([ \t]*"r[0-9]+[a-z]?",)\s*$', src, re.M)
    if not m2:
        sys.exit(f"could not locate clang version list in {path}")
    updated = src[:m2.end(1)] + f'\n    "{ver}",' + src[m2.end(1):]

with open(path, "w", encoding="utf-8") as f:
    f.write(updated)
PY
  grep -q "\"$v\"" "$vf" || die "could not register clang $v in $vf"
}

setup_clang(){   # setup_clang <rNNNNNN>: download an AOSP clang prebuilt and register it with Kleaf
  local P=$TOP/prebuilts/clang/host/linux-x86 v=$1
  [ -n "$v" ] || die "setup_clang: empty clang version"
  [[ "$v" =~ ^r[0-9]+[a-z]?$ ]] || die "setup_clang: unexpected clang version '$v'"
  mkdir -p "$P"
  if [ ! -x "$P/clang-$v/bin/clang" ]; then
    say "download clang-$v"
    local tmp url
    tmp=$(mktemp -d "$P/.clang-$v.XXXXXX")
    TMP_PATHS+=("$tmp")
    url="https://android.googlesource.com/platform/prebuilts/clang/host/linux-x86/+archive/refs/heads/main/clang-$v.tar.gz"
    curl -sSfL "$url" | tar xzf - -C "$tmp" || die "failed to download/extract clang-$v"
    [ -x "$tmp/bin/clang" ] || die "downloaded clang-$v archive missing bin/clang"
    rm -rf "$P/clang-$v"
    mv "$tmp" "$P/clang-$v"
  else
    say "clang-$v already present"
  fi
  register_clang_version "$P/kleaf/versions.bzl" "$v"
  "$P/clang-$v/bin/clang" --version | head -1
}
stage_setup_clang(){
  local v; v=$(detect_clang_version)
  say "auto-detected CLANG_VERSION=$v"
  setup_clang "$v"
}
stage_setup_clang18(){ setup_clang r522817; }   # AOSP clang 18.0.1 (legacy)
stage_setup_clang20(){ setup_clang r547379; }   # AOSP clang 20.0.0 (Android 16 release compiler)

check_image_sanity(){
  local img=$1
  [ -f "$img" ] || die "missing $img (run build first)"
  local size_bytes min_bytes=$((6 * 1024 * 1024))
  size_bytes=$(stat -c '%s' "$img" 2>/dev/null || wc -c < "$img")
  [ "${size_bytes:-0}" -ge "$min_bytes" ] \
    || die "Image too small ($size_bytes bytes < $min_bytes bytes): $img"
  local fdesc
  fdesc=$(file -b "$img")
  case "${fdesc,,}" in
    *"linux kernel arm64"*"image"*|*"arm64 boot executable"*) ;;
    *) die "Image is not an ARM64 Linux kernel Image ($fdesc): $img" ;;
  esac
}

stage_build(){
  say "build (lto=$LTO, jobs=$JOBS) -> $OUT"
  cd "$TOP"
  local lto=() startup=() build_flags=() epoch_flags=()
  [ "$LTO" = default ] || lto=(--lto="$LTO")
  if [ -n "${BAZEL_STARTUP_FLAGS:-}" ]; then
    read -r -a startup <<< "$BAZEL_STARTUP_FLAGS" || true
  fi
  if [ -n "${BAZEL_BUILD_FLAGS:-}" ]; then
    read -r -a build_flags <<< "$BAZEL_BUILD_FLAGS" || true
  fi
  # common/ is dropped from the Kleaf repo manifest (sina.xml), so stamp.bzl omits it from
  # STABLE_SOURCE_DATE_EPOCHS and _setup_env.sh falls back to 0 (1970). Pass the kernel
  # commit timestamp explicitly via --action_env so uname -v carries a reproducible date.
  local src_epoch="${SOURCE_DATE_EPOCH:-$(git -C "$TOP/common" log -1 --format=%ct 2>/dev/null || true)}"
  if [[ "$src_epoch" =~ ^[0-9]+$ ]]; then
    epoch_flags=("--action_env=SOURCE_DATE_EPOCH=$src_epoch")
    say "SOURCE_DATE_EPOCH=$src_epoch"
  elif [ -n "$src_epoch" ]; then
    die "invalid non-numeric SOURCE_DATE_EPOCH='$src_epoch'"
  fi
  env -u BUILD_NUMBER tools/bazel "${startup[@]}" run --config=stamp "${lto[@]}" --jobs="$JOBS" \
      "${epoch_flags[@]}" "${build_flags[@]}" \
      //common:kernel_aarch64_dist -- --dist_dir="$OUT"
  check_image_sanity "$OUT/Image"
  strings "$OUT/Image" | grep '^Linux version [0-9]' | head -1 || true
}

resolve_config_file(){
  local dst=$1
  local kleaf_cfg="$TOP/bazel-bin/common/kernel_aarch64_config/out_dir/.config"
  if [ -s "$kleaf_cfg" ]; then
    cp "$kleaf_cfg" "$dst"
    printf '%s\n' "$kleaf_cfg"
    return 0
  fi
  if [ -s "$OUT/.config" ]; then
    cp "$OUT/.config" "$dst"
    printf '%s\n' "$OUT/.config"
    return 0
  fi
  if [ -f "$OUT/Image" ] && [ -f "$TOP/common/scripts/extract-ikconfig" ]; then
    if sh "$TOP/common/scripts/extract-ikconfig" "$OUT/Image" > "$dst" 2>/dev/null && [ -s "$dst" ]; then
      printf '%s\n' "extract-ikconfig:$OUT/Image"
      return 0
    fi
    rm -f "$dst"
  fi
  return 1
}

stage_gate(){
  say "KMI gate vs stock modules ($GATE)"
  [ -f "$OUT/kernel_aarch64_Module.symvers" ] || die "missing $OUT/kernel_aarch64_Module.symvers (run build first)"
  local gate_args=()
  if [[ "$GATE" == @* ]]; then
    gate_args=("$GATE")
  else
    read -r -a gate_args <<< "$GATE"
  fi
  [ ${#gate_args[@]} -gt 0 ] || die "GATE is empty"
  bash "$REPO/tools/kmi_gate.sh" "$OUT/kernel_aarch64_Module.symvers" "$OUT/gate" "${gate_args[@]}" \
    || die "KMI gate FAILED - vendor modules would not load. Do NOT flash. See $OUT/gate/mismatch.txt"
  say "KMI gate passed"

  local stg="$TOP/common/android/abi_gki_aarch64.stg"
  [ -f "$stg" ] || die "missing $stg (cannot run full-GKI .stg ABI gate)"
  say "Full-GKI .stg ABI gate ($stg)"
  local stg_args=()
  if [ -d "$TOP/bazel-bin" ]; then
    stg_args=(--kmi-marker "$TOP/bazel-bin/common/kernel_aarch64_kmi_symbol_list_violations/kernel_aarch64_kmi_symbol_list_violations_checked")
  fi
  python3 "$REPO/tools/stg_abi_gate.py" "$stg" "$OUT/kernel_aarch64_Module.symvers" "$OUT/gate/stg_mismatch.txt" "${stg_args[@]}" \
    || die "Full-GKI .stg ABI gate FAILED - see $OUT/gate/stg_mismatch.txt"
  say "Full-GKI .stg ABI gate passed"

  local cfg_tmp="$OUT/gate/resolved.config" cfg_src=""
  cfg_src=$(resolve_config_file "$cfg_tmp") \
    || die "missing resolved .config (checked bazel-bin, \$OUT/.config, and extract-ikconfig)"
  local cfg_variant=auto rel_hint=""
  if [ -f "$OUT/Image" ]; then
    rel_hint=$(strings "$OUT/Image" | sed -n '/^Linux version [0-9]/{s/^Linux version \([^ ]*\) .*/\1/p;q}' || true)
  fi
  case "${KERNEL_REF,,}:${rel_hint,,}" in
    *sukisu*) cfg_variant=sukisu ;;
  esac
  say "Resolved .config verification gate ($cfg_src, variant=$cfg_variant)"
  python3 "$REPO/tools/verify_config.py" "$cfg_tmp" --variant "$cfg_variant" \
    || die "Resolved .config verification gate FAILED"
  say "Resolved .config verification gate passed"
}

stage_pack(){
  check_image_sanity "$OUT/Image"
  local rel; rel=$(strings "$OUT/Image" | sed -n '/^Linux version [0-9]/{s/^Linux version \([^ ]*\) .*/\1/p;q}' || true)
  [ -n "$rel" ] || die "could not extract Linux version string from $OUT/Image"
  local ver=dev
  if [[ "$rel" == *"-${BRAND}-v"* ]]; then
    local tail="${rel##*-${BRAND}-}"
    if [[ "$tail" =~ ^(v[0-9.]+[A-Za-z0-9._-]*)$ ]]; then
      ver="${BASH_REMATCH[1]}"
    fi
  fi
  local variant=KernelSU-Next
  case "$rel" in *-SukiSU*|*-sukisu*) variant=SukiSU;; esac
  say "pack $rel (ver=$ver, variant=$variant)"
  rm -rf "$DIST"; mkdir -p "$DIST"
  if [ "${BOOT_IMG:-0}" = 1 ]; then
    local tpl_args=()
    [ -n "${BOOT_TEMPLATE:-}" ] && tpl_args=("$BOOT_TEMPLATE")
    TOP="$TOP" bash "$REPO/tools/pack_boot.sh" "$OUT/Image" "$DIST/boot.img" "${tpl_args[@]}"
  fi

  # WildKernels' AnyKernel3 fork: arm64 busybox/magiskboot. SM7635 has no AArch32 userspace, so
  # upstream osm0sis AnyKernel3 (32-bit ARM tools) aborts with "Busybox setup failed".
  local A=$TOP/out/AnyKernel3-wild Z=$TOP/out/ak3
  if [ ! -e "$A/.git" ]; then
    git clone -q -b gki-2.0 https://github.com/WildKernels/AnyKernel3.git "$A"
  fi
  if ! git -C "$A" rev-parse --verify -q "${AK3_REF}^{commit}" >/dev/null; then
    git -C "$A" fetch -q origin || die "failed to fetch AnyKernel3 updates for $AK3_REF"
  elif git -C "$A" show-ref --verify -q "refs/heads/$AK3_REF" || git -C "$A" show-ref --verify -q "refs/remotes/origin/$AK3_REF"; then
    git -C "$A" fetch -q origin "$AK3_REF" || true
  fi
  if git -C "$A" rev-parse --verify -q "origin/${AK3_REF}^{commit}" >/dev/null 2>&1; then
    git -C "$A" checkout -q -f "origin/$AK3_REF"
  else
    git -C "$A" checkout -q -f "$AK3_REF"
  fi
  rm -rf "$Z"; mkdir -p "$Z"; cp -r "$A"/. "$Z"/
  rm -rf "$Z/.git" "$Z/.github" "$Z/README.md" "$Z/ramdisk" "$Z/patch" "$Z/modules" "$Z/banner"
  file -b "$Z/tools/busybox" | grep -q 'aarch64' || die "AnyKernel3 busybox is not arm64"
  python3 - "$REPO/anykernel/anykernel.sh" "$Z/anykernel.sh" "$ver" "$rel" "$variant" <<'PY'
import sys
src, dst, ver, rel, variant = sys.argv[1:]
with open(src, "r", encoding="utf-8") as f:
    s = f.read()
s = s.replace("@VER@", ver).replace("@REL@", rel).replace("@VARIANT@", variant)
with open(dst, "w", encoding="utf-8", newline="\n") as f:
    f.write(s)
PY
  cp "$OUT/Image" "$Z/Image"
  local zip="${ZIP_PREFIX}-$ver-amethyst-$(date -u +%Y%m%d).zip"
  ( cd "$Z" && zip -qr9 "$DIST/$zip" . -x '.git*' )
  resolve_config_file "$DIST/config.txt" >/dev/null || true
  echo "$rel" > "$DIST/uname.txt"
  (
    cd "$DIST"
    sums=("$zip")
    [ -f boot.img ] && sums+=(boot.img)
    sha256sum "${sums[@]}" > SHA256SUMS
  )
  ls -la "$DIST"; cat "$DIST/SHA256SUMS"
}

[ $# -gt 0 ] || set -- all
for s in "$@"; do
  case $s in
    setup|setup_clang|setup_clang18|setup_clang20|build|gate|pack) "stage_$s";;
    all) stage_build; stage_gate; stage_pack;;
    *) die "usage: $0 [setup|setup_clang|setup_clang18|setup_clang20|build|gate|pack|all]";;
  esac
done
