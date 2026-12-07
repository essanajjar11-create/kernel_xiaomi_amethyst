#!/system/bin/sh
# Sina Kernel: switch zram0 compressor to lz4 (NEON-accelerated via lib/lz4armv8).
# Runs at post-fs-data, before HyperOS's system_perf_init sizes zram0 (12 GB + flash writeback),
# so Xiaomi's normal zram size and writeback backing_dev stay untouched and only the compressor changes.
#
# Install (KernelSU-Next / SukiSU / Magisk):
#   adb push tools/zram_lz4.sh /data/local/tmp/zram_lz4.sh
#   adb shell 'su -c "cp /data/local/tmp/zram_lz4.sh /data/adb/post-fs-data.d/zram_lz4.sh \
#     && chmod 0755 /data/adb/post-fs-data.d/zram_lz4.sh \
#     && rm -f /data/local/tmp/zram_lz4.sh"'
#
# Verify after reboot:
#   adb shell cat /sys/block/zram0/comp_algorithm    # expect [lz4]
#   adb shell "su -c 'dmesg | grep SinaZram'"

TAG="SinaZram"
ZRAM_DIR="/sys/block/zram0"
COMP="$ZRAM_DIR/comp_algorithm"
DISK="$ZRAM_DIR/disksize"

log_msg() {
  lvl=$1; shift
  msg="$*"
  if command -v log >/dev/null 2>&1; then
    log -t "$TAG" -p "$lvl" "$msg" 2>/dev/null || true
  fi
  if [ -w /dev/kmsg ]; then
    printf '%s: %s\n' "$TAG" "$msg" > /dev/kmsg 2>/dev/null || true
  fi
}

# Brief bounded wait (<= 1.5s) so post-fs-data is never blocked for long if zram0 is absent
i=0
while [ ! -e "$COMP" ] && [ "$i" -lt 15 ]; do
  sleep 0.1 2>/dev/null || { sleep 1; i=$((i + 10)); continue; }
  i=$((i + 1))
done

if [ ! -r "$COMP" ]; then
  log_msg w "$COMP not present after wait; skipping"
  exit 0
fi

algos=$(cat "$COMP" 2>/dev/null || true)
case " $algos " in
  *" [lz4] "*)
    log_msg i "zram0 already using lz4 ($algos)"
    exit 0
    ;;
  *" lz4 "*)
    ;;
  *)
    log_msg w "lz4 not supported by zram0 (available: ${algos:-none}); skipping"
    exit 0
    ;;
esac

ds=$(cat "$DISK" 2>/dev/null || true)
if [ "$ds" != "0" ]; then
  # Never forcefully swapoff/reset an active zram0 here: HyperOS system_perf_init may already
  # have initialized swap + flash writeback backing_dev, and resetting risks dropping writeback
  # or causing OOM during boot.
  log_msg w "zram0 already initialized by HyperOS/init (disksize=${ds:-unknown}, comp_algorithm=$algos); skipping safe switch to preserve swap/writeback"
  exit 0
fi

if echo lz4 > "$COMP" 2>/dev/null; then
  after=$(cat "$COMP" 2>/dev/null || true)
  case " $after " in
    *" [lz4] "*) log_msg i "switched zram0 comp_algorithm to lz4 ($after)" ;;
    *) log_msg w "wrote lz4 to $COMP but current value is: $after" ;;
  esac
else
  log_msg e "failed to write lz4 to $COMP (disksize=$ds)"
fi

exit 0
