#!/bin/bash
# KMI gate (from TechAmethyst tools_ta/kmi_gate.sh): every symbol imported by the stock prebuilt .ko files
# must exist in the new kernel (vmlinux + GKI modules, from Module.symvers) with the CRC recorded in the
# module's __versions table, or be exported by another module in the checked sets.
#
# usage: kmi_gate.sh <new Module.symvers> <workdir> <label>=<dir-of-.ko> ...     scan .ko files
#        kmi_gate.sh <new Module.symvers> <workdir> @<dir>                         use a saved import list
#        kmi_gate.sh --save <dir> <label>=<dir-of-.ko> ...                         write imports.tsv + mod_exports.txt
# The saved list holds only symbol names, CRCs and module names (no vendor code), so CI can gate without
# the stock images. gate/stock-hyperos3/ in this repo was made from the HyperOS 3.0 amethyst modules.
set -euo pipefail

die(){ echo "ERROR: $*" >&2; exit 1; }
usage(){
  echo "usage: $0 <Module.symvers> <workdir> <@saved-dir | label=dir ...>" >&2
  echo "       $0 --save <out-dir> <label=dir ...>" >&2
  exit 2
}

prep_workdir(){
  local d=$1
  [ -n "$d" ] && [ "$d" != "/" ] || die "unsafe workdir: '$d'"
  mkdir -p "$d"
  rm -f "$d/imports.tsv" "$d/mod_exports.txt" "$d/modules.txt" "$d/mismatch.txt"
}

scan(){   # scan <W> <label>=<dir> ...
  local W=$1; shift
  [ $# -gt 0 ] || usage
  command -v modprobe >/dev/null 2>&1 || die "modprobe not found in PATH"
  command -v nm >/dev/null 2>&1 || die "nm not found in PATH"
  prep_workdir "$W"
  : > "$W/imports.tsv"; : > "$W/mod_exports.txt"; : > "$W/modules.txt"
  local ko_count=0 set label dir ko m
  for set in "$@"; do
    [[ "$set" == *=* ]] || die "expected <label>=<dir>, got: $set"
    label=${set%%=*}; dir=${set#*=}
    [ -n "$label" ] || die "empty label in: $set"
    [ -d "$dir" ] || die "module directory not found: $dir"
    while IFS= read -r ko; do
      ko_count=$((ko_count + 1))
      m=$(basename "$ko" .ko)
      printf '%s\t%s\n' "$label" "$m" >> "$W/modules.txt"
      modprobe --dump-modversions "$ko" \
        | awk -v l="$label" -v m="$m" 'NF>=2 {print l"\t"m"\t"$2"\t"$1}' >> "$W/imports.tsv" \
        || die "modprobe --dump-modversions failed on $ko"
      (nm "$ko" 2>/dev/null || true) \
        | awk -v l="$label" -v m="$m" '$3 ~ /^__ksymtab_/ {s=$3; sub(/^__ksymtab_/,"",s); print s"\t"l":"m}' >> "$W/mod_exports.txt"
    done < <(find "$dir" -name '*.ko' | sort)
  done
  [ "$ko_count" -gt 0 ] || die "no .ko files found in provided directories"
  [ -s "$W/imports.tsv" ] || die "scanned $ko_count modules but extracted 0 symbol imports"
  LC_ALL=C sort -o "$W/imports.tsv" "$W/imports.tsv"
  LC_ALL=C sort -o "$W/mod_exports.txt" "$W/mod_exports.txt"
}

if [ "${1:-}" = --save ]; then
  [ $# -ge 3 ] || usage
  D=$2; shift 2
  scan "$D" "$@"
  cut -f1 "$D/modules.txt" | sort | uniq -c
  wc -l "$D/imports.tsv"
  exit 0
fi

[ $# -ge 3 ] || usage
SYMVERS=$1; W=$2; shift 2
[ -s "$SYMVERS" ] || die "Module.symvers missing or empty: $SYMVERS"

if [ $# -eq 1 ] && [ "${1:0:1}" = @ ]; then
  src=${1:1}
  [ -d "$src" ] || die "saved import directory not found: $src"
  [ -s "$src/imports.tsv" ] || die "saved imports.tsv missing or empty: $src/imports.tsv"
  [ -f "$src/mod_exports.txt" ] || die "saved mod_exports.txt missing: $src/mod_exports.txt"
  prep_workdir "$W"
  cp -- "$src/imports.tsv" "$src/mod_exports.txt" "$W/"
  if [ -f "$src/modules.txt" ]; then
    cp -- "$src/modules.txt" "$W/"
  else
    : > "$W/modules.txt"
  fi
else
  scan "$W" "$@"
fi

: > "$W/mismatch.txt"
rc=0
awk -F'\t' -v W="$W" '
  { sub(/\r$/, "") }
  NF == 0 { next }
  FILENAME==ARGV[1] { crc[$2]=$1; next }               # Module.symvers: crc sym owner type
  FILENAME==ARGV[2] { prov[$1]=$2; next }              # module exports
  {
    lab=$1; mod=$2; sym=$3; want=$4; n[lab]++; total++
    if (sym in crc) {
      if (tolower(crc[sym]) != tolower(want)) {
        bad[lab]++
        print lab"\t"mod"\t"sym"\twant "want"\thave "crc[sym] > W"/mismatch.txt"
      } else {
        ok[lab]++
      }
    } else if (sym in prov) {
      viamod[lab]++
    } else {
      miss[lab]++
      print lab"\t"mod"\t"sym"\twant "want"\tMISSING" > W"/mismatch.txt"
    }
  }
  END {
    if (total == 0) {
      print "ERROR: 0 symbol imports checked (imports.tsv is empty)" > "/dev/stderr"
      exit 2
    }
    # kernel column counts CRC-matching kernel symbols only (excludes CRC-bad and missing)
    printf "%-12s %8s %8s %10s %8s %8s\n", "set", "imports", "kernel", "via-module", "CRC-bad", "missing"
    for (l in n) {
      printf "%-12s %8d %8d %10d %8d %8d\n", l, n[l], ok[l]+0, viamod[l]+0, bad[l]+0, miss[l]+0
      tb += bad[l]; tm += miss[l]
    }
    exit (tb + tm) > 0
  }' "$SYMVERS" "$W/mod_exports.txt" "$W/imports.tsv" || rc=$?

if [ -s "$W/modules.txt" ]; then
  cut -f1 "$W/modules.txt" | tr -d '\r' | sort | uniq -c | awk '{print "modules["$2"]="$1}'
fi
echo "mismatch lines: $(wc -l < "$W/mismatch.txt")"
[ "$rc" -eq 0 ] || head -30 "$W/mismatch.txt"
exit "$rc"
