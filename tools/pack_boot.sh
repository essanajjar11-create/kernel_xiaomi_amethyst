#!/bin/bash
# Sina Kernel boot.img packer (no stock image needed).
# Builds a GKI boot.img the way amethyst expects it: boot header v4, raw arm64 Image, empty ramdisk,
# empty cmdline, 100663296-byte partition with an AVB hash footer.
#
# usage: pack_boot.sh <Image> <out boot.img> [template boot.img]
#   template: if given, os_version / os_patch_level, AVB props, rollback index and algorithm are taken
#             from it (e.g. the boot.img of the ROM you run), so the new image matches it exactly.
# env:
#   MKBOOTIMG_DIR  dir with mkbootimg.py + unpack_bootimg.py   (default: $TOP/tools/mkbootimg)
#   AVBTOOL        avbtool                                      (default: $TOP/prebuilts/kernel-build-tools/linux-x86/bin/avbtool)
#   AVB_KEY        key to sign the footer with. "testkey" = AOSP external/avb test key, which is what
#                  LineageOS/EvolutionX-style amethyst ROMs sign boot with. Empty = unsigned footer
#                  (like stock-style TechAmethyst images; fine on an unlocked bootloader).
#   AVB_ALGORITHM  optional avbtool --algorithm override for custom AVB_KEY (e.g. SHA256_RSA2048,
#                  SHA256_RSA4096, SHA512_RSA4096). Auto-detected via openssl key size when unset.
#   OS_VERSION / OS_PATCH_LEVEL   header fields if no template (default 14.0.0 / 2026-06)
#   PART_SIZE      boot partition size (default 100663296)
#   SALT           auto = sha256 of the image (byte-reproducible), even-length <hex>, or unset (random)
set -euo pipefail

die(){ echo "ERROR: $*" >&2; exit 1; }
[ $# -ge 2 ] && [ $# -le 3 ] || { echo "usage: $0 <Image> <out boot.img> [template boot.img]" >&2; exit 2; }

IMG=$1; OUTIMG=$2; TPL=${3:-}
TOP=${TOP:-$HOME/SinaKernel/ws}
MKB=${MKBOOTIMG_DIR:-$TOP/tools/mkbootimg}
AVB=${AVBTOOL:-$TOP/prebuilts/kernel-build-tools/linux-x86/bin/avbtool}
PART_SIZE=${PART_SIZE:-100663296}

[ -f "$IMG" ] || die "kernel Image not found: $IMG"
[ -z "$TPL" ] || [ -f "$TPL" ] || die "template boot.img not found: $TPL"
[ -f "$MKB/mkbootimg.py" ] && [ -f "$MKB/unpack_bootimg.py" ] || die "mkbootimg scripts not found in $MKB"
[ -x "$AVB" ] || die "avbtool not executable: $AVB"
[[ "$PART_SIZE" =~ ^[0-9]+$ ]] && [ "$PART_SIZE" -gt 0 ] || die "invalid PART_SIZE: $PART_SIZE"

W=$(mktemp -d); trap 'rm -rf "$W"' EXIT

file -b "$IMG" | grep -q 'ARM64 boot executable' || die "not a raw arm64 Image: $IMG"
osv=${OS_VERSION:-14.0.0}; ospl=${OS_PATCH_LEVEL:-2026-06}
avbargs=()
tpl_alg=""
if [ -n "$TPL" ]; then
  python3 "$MKB/unpack_bootimg.py" --boot_img "$TPL" --out "$W/tpl" --format=mkbootimg > "$W/args.txt"
  grep -q -- '--header_version 4' "$W/args.txt" || die "template is not boot header v4"
  [ ! -s "$W/tpl/ramdisk" ] || echo "note: template has a non-empty ramdisk; Sina Kernel boot.img keeps it empty (ramdisk is in init_boot)"
  tpl_osv=$(sed -n 's/.*--os_version \([^ ]*\).*/\1/p' "$W/args.txt" | head -n 1)
  tpl_ospl=$(sed -n 's/.*--os_patch_level \([^ ]*\).*/\1/p' "$W/args.txt" | head -n 1)
  osv=${tpl_osv:-${OS_VERSION:-}}
  ospl=${tpl_ospl:-${OS_PATCH_LEVEL:-}}
  PART_SIZE=$(stat -c%s "$TPL")
  if "$AVB" info_image --image "$TPL" > "$W/tpl_avb.txt" 2>/dev/null; then
    while IFS= read -r l; do avbargs+=(--prop "$l"); done < <(sed -n "s/^ *Prop: \(.*\) -> '\(.*\)'[[:space:]]*$/\1:\2/p" "$W/tpl_avb.txt")
    ri=$(sed -n 's/^Rollback Index: *//p' "$W/tpl_avb.txt" | tr -d ' \r' | head -n 1)
    [ -n "$ri" ] && [ "$ri" != 0 ] && avbargs+=(--rollback_index "$ri")
    tpl_alg=$(sed -n 's/^Algorithm: *//p' "$W/tpl_avb.txt" | tr -d ' \r' | head -n 1)
    if [ -z "${AVB_KEY+x}" ] && [ "$tpl_alg" = "SHA256_RSA2048" ]; then
      AVB_KEY=testkey
      echo "template is signed (SHA256_RSA2048) -> signing with the AOSP test key; set AVB_KEY= to disable"
    elif [ -z "${AVB_KEY+x}" ] && [ -n "$tpl_alg" ] && [ "$tpl_alg" != "NONE" ]; then
      echo "note: template is signed ($tpl_alg) -> leaving footer unsigned; set AVB_KEY (and AVB_ALGORITHM if needed) to sign"
    fi
  else
    echo "note: template has no AVB footer; adding a fresh AVB hash footer"
  fi
fi

detect_avb_alg(){
  local key=$1 bits=""
  if [ -n "${AVB_ALGORITHM:-}" ]; then
    printf '%s\n' "$AVB_ALGORITHM"
    return
  fi
  if command -v openssl >/dev/null 2>&1; then
    bits=$(openssl pkey -in "$key" -text -noout 2>/dev/null | sed -n 's/.*(\([0-9]*\) bit).*/\1/p' | head -n 1 || true)
    case "$bits" in
      2048) echo "SHA256_RSA2048"; return;;
      4096)
        if [ "$tpl_alg" = "SHA512_RSA4096" ]; then echo "SHA512_RSA4096"; else echo "SHA256_RSA4096"; fi
        return;;
      8192)
        if [ "$tpl_alg" = "SHA512_RSA8192" ]; then echo "SHA512_RSA8192"; else echo "SHA256_RSA8192"; fi
        return;;
      "") ;;
      *) die "unsupported RSA key size ($bits bits) for $key; set AVB_ALGORITHM explicitly";;
    esac
  fi
  if [ -n "$tpl_alg" ] && [ "$tpl_alg" != "NONE" ]; then
    echo "note: could not inspect $key; reusing template algorithm $tpl_alg (override with AVB_ALGORITHM)" >&2
    printf '%s\n' "$tpl_alg"
    return
  fi
  echo "note: could not inspect $key; defaulting to SHA256_RSA2048 (override with AVB_ALGORITHM)" >&2
  echo "SHA256_RSA2048"
}

: > "$W/ramdisk"
mkb_args=(--header_version 4 --kernel "$IMG" --ramdisk "$W/ramdisk" --cmdline '' --output "$W/boot.img")
[ -n "$osv" ] && mkb_args+=(--os_version "$osv")
[ -n "$ospl" ] && mkb_args+=(--os_patch_level "$ospl")
python3 "$MKB/mkbootimg.py" "${mkb_args[@]}"
python3 "$MKB/unpack_bootimg.py" --boot_img "$W/boot.img" --out "$W/verify" >/dev/null
cmp -s "$W/verify/kernel" "$IMG" || die "kernel in boot.img != Image"

case "${AVB_KEY:-}" in
  "") ;;
  testkey)
    search_dirs=()
    [ -d "$TOP/external/avb" ] && search_dirs+=("$TOP/external/avb")
    [ -d "$MKB" ] && search_dirs+=("$MKB")
    k=""
    [ ${#search_dirs[@]} -gt 0 ] && k=$(find -L "${search_dirs[@]}" -name testkey_rsa2048.pem -print -quit 2>/dev/null || true)
    [ -n "$k" ] || die "testkey_rsa2048.pem not found"
    avbargs+=(--algorithm "${AVB_ALGORITHM:-SHA256_RSA2048}" --key "$k")
    ;;
  *)
    [ -f "$AVB_KEY" ] || die "AVB_KEY file not found: $AVB_KEY"
    alg=$(detect_avb_alg "$AVB_KEY")
    avbargs+=(--algorithm "$alg" --key "$AVB_KEY")
    ;;
esac

case "${SALT:-}" in
  "") ;;
  auto) avbargs+=(--salt "$(sha256sum "$W/boot.img" | cut -d' ' -f1)");;
  *)
    [[ "$SALT" =~ ^[0-9a-fA-F]+$ ]] && [ $(( ${#SALT} % 2 )) -eq 0 ] \
      || die "SALT must be 'auto' or an even-length hexadecimal string (got: '$SALT')"
    avbargs+=(--salt "$SALT")
    ;;
esac

"$AVB" add_hash_footer --image "$W/boot.img" --partition_name boot --partition_size "$PART_SIZE" \
  --hash_algorithm sha256 "${avbargs[@]}"
[ "$(stat -c%s "$W/boot.img")" = "$PART_SIZE" ] || die "footer size mismatch"
"$AVB" info_image --image "$W/boot.img" | grep -E 'Algorithm|Rollback Index:|Partition Name|Prop' || true
mkdir -p "$(dirname "$OUTIMG")"
cp "$W/boot.img" "$OUTIMG"
echo "boot.img: $OUTIMG (header v4, os ${osv:-none} / ${ospl:-none}, ${PART_SIZE} bytes)"
