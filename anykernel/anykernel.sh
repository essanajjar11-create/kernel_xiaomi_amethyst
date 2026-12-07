### AnyKernel3 Ramdisk Mod Script - Sina Kernel @VER@ for Redmi Note 14 Pro+ 5G (amethyst)
### kernel: @REL@
## osm0sis @ xda-developers; arm64 tools from WildKernels/AnyKernel3 (gki-2.0):
## SM7635 cores (Cortex-A720/A520) are AArch64-only, so upstream's 32-bit busybox cannot run.

### AnyKernel setup
properties() { '
kernel.string=Sina Kernel @VER@ (amethyst, android14-6.1 GKI, @VARIANT@ + SUSFS)
do.devicecheck=0
do.modules=0
do.systemless=0
do.cleanup=1
do.cleanuponabort=0
do.check_boot_version=0
device.name1=
supported.versions=
supported.patchlevels=
supported.vendorpatchlevels=
'; } # end properties

### AnyKernel install
## GKI: kernel lives in boot, ramdisk in init_boot -> only swap the kernel
block=boot
is_slot_device=auto
ramdisk_compression=auto
patch_vbmeta_flag=auto
no_magisk_check=1

. tools/ak3-core.sh

# device check. In a KSU-manager flash AnyKernel3 runs this under its own busybox with a changed PATH,
# so call Android's getprop by full path and also read the prop files / bootconfig directly.
# HyperOS system props can say miproduct/mivendor/missi, so require an explicit 'amethyst' match from
# boot props, ODM/vendor build.prop, or bootconfig/cmdline instead of blindly matching all SM7635 devices.
gp() { /system/bin/getprop "$1" 2>/dev/null || getprop "$1" 2>/dev/null; }
seen=""
for p in ro.boot.hwname ro.product.device ro.product.odm.device ro.product.mod_device ro.build.product \
         ro.product.vendor.device ro.board.platform ro.soc.model ro.boot.hardware.sku ro.boot.product.hardware.sku; do
  val=$(gp "$p")
  [ -n "$val" ] && seen="$seen $p=$val"
done
for f in /odm/etc/build.prop /vendor/odm/etc/build.prop /vendor/build.prop /product/etc/build.prop; do
  [ -f "$f" ] && seen="$seen $(grep -hE '^ro\.(product\.(odm\.|vendor\.|mod_)?device|build\.product|board\.platform|boot\.hwname)=' "$f" 2>/dev/null | tr '\t\r\n' '   ')"
done
bc=$(cat /proc/bootconfig /proc/cmdline 2>/dev/null | tr '\t\r\n' '   ' | grep -oE '(hwname|product\.hardware\.sku) *= *"?[A-Za-z0-9_.-]+"?' | tr '\n' ' ')
[ -n "$bc" ] && seen="$seen $bc"
seen=$(printf '%s' "$seen" | tr '\t\r\n' '   ')
if printf '%s\n' "$seen" | grep -qiE '(^|[ =:"/])amethyst($|[ "_,;:-])'; then
  ui_print "Device: amethyst"
else
  ui_print "Detected:$seen"
  case "$seen" in
    *volcano*|*SM7635*)
      abort "Detected SM7635 (volcano) but could not confirm codename 'amethyst'. Refusing to flash on an unverified device."
      ;;
    *)
      abort "This kernel is only for the Redmi Note 14 Pro+ 5G (amethyst). Aborting..."
      ;;
  esac
fi

# GKI 6.1 check (running kernel)
krel=$(uname -r 2>/dev/null || cat /proc/sys/kernel/osrelease 2>/dev/null || echo "unknown")
case "$krel" in
  6.1.*) ;;
  *) abort "Running kernel '$krel' is not android14-6.1 GKI. Aborting...";;
esac

case "@REL@" in
  *-SukiSU*|*-sukisu*) variant_label="SukiSU + SUSFS" ;;
  *) variant_label="KernelSU-Next + SUSFS" ;;
esac
ui_print " " "Installing Sina Kernel @VER@ ($variant_label)"
ui_print "  @REL@"

split_boot
if [ -f "$SPLITIMG/ramdisk.cpio" ]; then
  unpack_ramdisk
  write_boot
else
  flash_boot
fi

ui_print " " "Done. Keep your boot backup for rollback (fastboot flash boot boot_backup.img)."
