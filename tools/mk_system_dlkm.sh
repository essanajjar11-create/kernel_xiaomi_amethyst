#!/bin/bash
# Build a Sina Kernel system_dlkm.img with the same layout as stock system_dlkm_a.img:
# stock etc/ + new GKI modules (lib/modules/<rel> and flatten/), EROFS lz4hc, fixed time, stock UUID,
# single selinux label, AVB hashtree footer (FEC 2 roots) with the stock props.
# usage: mk_system_dlkm.sh <kleaf dist dir> <out img>
# env:   STOCKIMG=<stock system_dlkm_a.img>      (default $TOP/out/stock_mods/img/system_dlkm_a.img)
#        STOCKTREE=<that image extracted>         (default $TOP/out/stock_mods/system_dlkm;
#                                                  make it with: fsck.erofs --extract=DIR STOCKIMG)
#        AVBTOOL=<path to avbtool>                (optional; auto-detected in $TOP or PATH)
#        SALT=auto|<hex>   reproducible hashtree salt (unset = random; even-length hex)
#        TOP=...           workspace (default ~/SinaKernel/ws)
set -euo pipefail

die(){ echo "ERROR: $*" >&2; exit 1; }
[ $# -eq 2 ] || { echo "usage: $0 <kleaf dist dir> <out img>" >&2; exit 2; }

DIST=$1; OUTIMG=$2
TOP=${TOP:-$HOME/SinaKernel/ws}
STOCKIMG=${STOCKIMG:-$TOP/out/stock_mods/img/system_dlkm_a.img}
STOCKTREE=${STOCKTREE:-$TOP/out/stock_mods/system_dlkm}
W=${WORK:-$TOP/out/system_dlkm_build}
BIN=$TOP/prebuilts/kernel-build-tools/linux-x86/bin
[ -d "$BIN" ] && export PATH="$BIN:$PATH"

find_avbtool(){
  if [ -n "${AVBTOOL:-}" ]; then
    [ -x "$AVBTOOL" ] || die "AVBTOOL not executable: $AVBTOOL"
    printf '%s\n' "$AVBTOOL"
    return
  fi
  if [ -x "$BIN/avbtool" ]; then
    printf '%s\n' "$BIN/avbtool"
    return
  fi
  local dirs=() d found=""
  for d in "$TOP/prebuilts" "$TOP/build" "$TOP/tools"; do
    [ -d "$d" ] && dirs+=("$d")
  done
  if [ ${#dirs[@]} -gt 0 ]; then
    found=$(find -L "${dirs[@]}" -name avbtool -type f -perm -u+x -print -quit 2>/dev/null || true)
  fi
  [ -n "$found" ] || found=$(command -v avbtool 2>/dev/null || true)
  [ -n "$found" ] && [ -x "$found" ] || die "avbtool not found (set AVBTOOL or check $TOP)"
  printf '%s\n' "$found"
}

[ -f "$DIST/system_dlkm_staging_archive.tar.gz" ] || die "missing $DIST/system_dlkm_staging_archive.tar.gz"
[ -f "$STOCKIMG" ] || die "missing stock image: $STOCKIMG"
[ -d "$STOCKTREE/etc" ] || die "missing extracted stock tree: $STOCKTREE"
for tool in dump.erofs mkfs.erofs fsck.erofs; do
  command -v "$tool" >/dev/null 2>&1 || die "$tool not found in PATH ($PATH)"
done
AVB=$(find_avbtool)

rm -rf "$W"; mkdir -p "$W/tree"
cp -a "$STOCKTREE/etc" "$W/tree/etc"
tar xzf "$DIST/system_dlkm_staging_archive.tar.gz" -C "$W/tree"
rel=$(ls "$W/tree/lib/modules")
[ -n "$rel" ] && [ "$(printf '%s\n' "$rel" | wc -l)" = 1 ] || die "expected one release dir, got: $rel"
echo "release dir: $rel"

# same module set as stock (by file name), in both trees
oldrel=$(ls "$STOCKTREE/lib/modules")
[ -n "$oldrel" ] && [ "$(printf '%s\n' "$oldrel" | wc -l)" = 1 ] || die "expected one stock release dir, got: $oldrel"
diff <(cd "$STOCKTREE/lib/modules/$oldrel" && find . -name '*.ko' -printf '%f\n' | sort) \
     <(cd "$W/tree/lib/modules/$rel" && find . -name '*.ko' -printf '%f\n' | sort) > "$W/modset.diff" \
  && echo "lib/modules: same .ko set as stock ($(find "$W/tree/lib/modules" -name '*.ko' | wc -l))" \
  || { echo "lib/modules .ko set differs from stock:"; cat "$W/modset.diff"; exit 1; }
diff <(ls "$STOCKTREE/flatten/lib/modules" | sort) <(ls "$W/tree/flatten/lib/modules" | sort) > "$W/flat.diff" \
  && echo "flatten: same file set as stock" || { echo "flatten differs:"; cat "$W/flat.diff"; exit 1; }
diff <(ls "$STOCKTREE/lib/modules/$oldrel" | grep -v '\.ko$' | sort) <(ls "$W/tree/lib/modules/$rel" | grep -v '\.ko$' | sort) \
  && echo "modules.* metadata: same file set as stock" || die "modules.* metadata set differs"
diff "$STOCKTREE/flatten/lib/modules/modules.load" "$W/tree/flatten/lib/modules/modules.load" >/dev/null \
  && echo "modules.load order: identical to stock" || echo "NOTE: modules.load order differs from stock"

# normalise modes like stock (dirs 0755, files 0644)
find "$W/tree" -type d -exec chmod 0755 {} +; find "$W/tree" -type f -exec chmod 0644 {} +
printf '/system_dlkm(/.*)?\tu:object_r:system_dlkm_file:s0\n' > "$W/file_contexts"
uuid=$(dump.erofs -s "$STOCKIMG" | sed -n 's/^Filesystem UUID: *//p' | tr -d '\r ' | head -n 1)
[ -n "$uuid" ] || die "could not read Filesystem UUID from $STOCKIMG"
mkfs.erofs -zlz4hc -T1230768000 -U "$uuid" --all-root --mount-point=/system_dlkm \
  --file-contexts="$W/file_contexts" "$W/fs.img" "$W/tree" > "$W/mkfs.log" 2>&1 || { cat "$W/mkfs.log"; exit 1; }
fsck.erofs "$W/fs.img" > /dev/null && echo "fsck.erofs: OK"

# AVB hashtree footer like stock (unsigned, FEC 2 roots, same props)
"$AVB" info_image --image "$STOCKIMG" > "$W/stock_avb.txt"
props=()
while IFS= read -r l; do props+=(--prop "$l"); done < <(sed -n "s/^ *Prop: \(.*\) -> '\(.*\)'[[:space:]]*$/\1:\2/p" "$W/stock_avb.txt")
mkdir -p "$(dirname "$OUTIMG")"
cp "$W/fs.img" "$OUTIMG"

# Smallest 4 KiB-aligned partition size whose max image size fits fs.img (exponential + binary search)
calc_max(){
  "$AVB" add_hashtree_footer --partition_size "$1" --hash_algorithm sha256 --fec_num_roots 2 --calc_max_image_size
}
fs=$(stat -c%s "$OUTIMG")
lo=$(( (fs + 4095) / 4096 + 1 ))
step=16
hi=$lo
while [ "$(calc_max $((hi * 4096)))" -lt "$fs" ]; do
  lo=$((hi + 1))
  hi=$((lo + step))
  step=$((step * 2))
done
while [ "$lo" -lt "$hi" ]; do
  mid=$(( (lo + hi) / 2 ))
  if [ "$(calc_max $((mid * 4096)))" -ge "$fs" ]; then
    hi=$mid
  else
    lo=$((mid + 1))
  fi
done
psz=$((lo * 4096))
echo "avb partition size: $psz (fs $fs)"

salt=()
case "${SALT:-}" in
  "")   ;;
  auto) salt=(--salt "$(sha256sum "$OUTIMG" | cut -d' ' -f1)");;
  *)
    [[ "$SALT" =~ ^[0-9a-fA-F]+$ ]] && [ $(( ${#SALT} % 2 )) -eq 0 ] \
      || die "SALT must be 'auto' or an even-length hexadecimal string (got: '$SALT')"
    salt=(--salt "$SALT")
    ;;
esac
[ ${#salt[@]} -gt 0 ] && echo "avb salt: ${salt[1]}"
"$AVB" add_hashtree_footer --image "$OUTIMG" --partition_name system_dlkm \
  --partition_size "$psz" --hash_algorithm sha256 --fec_num_roots 2 "${salt[@]}" "${props[@]}"
"$AVB" info_image --image "$OUTIMG" > "$W/new_avb.txt"
diff <(grep -E 'Algorithm|Partition Name|Hash Algorithm|FEC num|Data Block|Hash Block|Prop' "$W/stock_avb.txt") \
     <(grep -E 'Algorithm|Partition Name|Hash Algorithm|FEC num|Data Block|Hash Block|Prop' "$W/new_avb.txt") \
  && echo "AVB footer: same settings + props as stock"
diff <(dump.erofs -s "$STOCKIMG" | grep -vE 'blocks|inode count|created|root nid|metadata start') \
     <(dump.erofs -s "$OUTIMG"   | grep -vE 'blocks|inode count|created|root nid|metadata start') \
  && echo "EROFS superblock features/UUID: same as stock"
ls -l "$STOCKIMG" "$OUTIMG" | awk '{print $5, $9}'
