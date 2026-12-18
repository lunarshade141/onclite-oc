### AnyKernel3 Ramdisk Mod Script
## onclite-oc - Xiaomi Redmi 7 / Y3 (SDM632)

## AnyKernel setup
# begin properties
properties() { '
kernel.string=onclite-oc
do.devicecheck=1
do.modules=0
do.systemless=1
do.cleanup=1
do.cleanuponabort=0
device.name1=onc
device.name2=onclite
device.name3=
device.name4=
device.name5=
supported.versions=
supported.patchlevels=
supported.vendorpatchlevels=
'; } # end properties

### AnyKernel install
## boot files attributes
boot_attributes() {
set_perm_recursive 0 0 755 644 $RAMDISK/*;
set_perm_recursive 0 0 750 750 $RAMDISK/init* $RAMDISK/sbin;
} # end attributes

# boot shell variables
BLOCK=auto;
IS_SLOT_DEVICE=0;
RAMDISK_COMPRESSION=auto;
PATCH_VBMETA_FLAG=auto;

# import functions/variables and setup patching - see for reference (DO NOT REMOVE)
. tools/ak3-core.sh;

## Magisk retention: the ramdisk is never edited, only the kernel image is
## swapped, so an existing Magisk/Kitsune install in boot is kept as-is.
## (Re-flash Magisk afterwards only if your ROM's boot gets replaced.)

# boot install
dump_boot; # unpack boot, keep ramdisk untouched
write_boot; # repack with the new Image.gz-dtb
## end boot install
