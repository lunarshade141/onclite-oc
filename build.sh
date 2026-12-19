#!/usr/bin/env bash
# Build an overclocked onclite (Redmi 7 / Y3, SDM632) kernel with Clang 14
# (r450784e) + GNU binutils and package it as an AnyKernel3 zip.
# Run inside WSL2/Ubuntu or a Linux VM.
#
#   LEVEL=safe ./build.sh      LEVEL=max ./build.sh
#
# Env:
#   LEVEL     safe | high | max            (default: safe)
#   GPU       725 | 800 | 825              optional override
#   CPU       2016 | 2208                  optional override
#   BRANCH    kernel branch                (default: lineage-24.0)
#   REPO      kernel repo                  (default: lunarshade141 fork)
#   WORK      build directory              (default: ./work)
#   JOBS      parallel jobs                (default: nproc)
#   CLANG_DIR path to an existing clang-r450784e (its bin/ is added to PATH)
#   CLANG_URL tarball URL for clang-r450784e (used if CLANG_DIR is unset)
#   BOOT_IMG  stock boot.img or ROM zip -> also repacks boot-onclite-oc-<level>.img
set -euo pipefail

LEVEL="${LEVEL:-safe}"
BRANCH="${BRANCH:-lineage-24.0}"
REPO="${REPO:-https://github.com/lunarshade141/android_kernel_xiaomi_onclite.git}"
WORK="${WORK:-$PWD/work}"
JOBS="${JOBS:-$(nproc)}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
say() { printf '\n==> %s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

[ "$(uname -s)" = Linux ] || die "run this in WSL2 or a Linux VM"

for tool in git make python3 bc bison flex zip curl dtc aarch64-linux-gnu-gcc; do
    command -v "$tool" >/dev/null 2>&1 || die "missing tool: $tool
  sudo apt install build-essential bc bison flex libssl-dev libelf-dev zip curl \\
       device-tree-compiler gcc-aarch64-linux-gnu gcc-arm-linux-gnueabi"
done

mkdir -p "$WORK"
WORK="$(cd "$WORK" && pwd)"

# ---- kernel source ---------------------------------------------------------
if [ ! -d "$WORK/kernel/.git" ]; then
    say "cloning $REPO ($BRANCH)"
    git clone --depth 1 --single-branch -b "$BRANCH" "$REPO" "$WORK/kernel"
else
    say "reusing $WORK/kernel"
fi

# ---- overclock patches -----------------------------------------------------
say "applying overclock patches: $LEVEL"
PATCH_ARGS=(--level "$LEVEL")
[ -n "${GPU:-}" ] && PATCH_ARGS+=(--gpu "$GPU")
[ -n "${CPU:-}" ] && PATCH_ARGS+=(--cpu "$CPU")
python3 "$SCRIPT_DIR/apply_oc.py" "$WORK/kernel" "${PATCH_ARGS[@]}"

say "fixing backported BPF code"
python3 "$SCRIPT_DIR/fix_build.py" backports "$WORK/kernel"

# ---- toolchain: Clang r450784e (Clang 14) -----------------------------------
if [ -n "${CLANG_DIR:-}" ]; then
    export PATH="$CLANG_DIR/bin:$PATH"
elif [ -n "${CLANG_URL:-}" ]; then
    if [ ! -x "$WORK/clang/bin/clang" ]; then
        say "fetching clang from $CLANG_URL"
        mkdir -p "$WORK/clang"
        curl -fL --retry 3 -o "$WORK/clang.tar.gz" "$CLANG_URL"
        tar -xzf "$WORK/clang.tar.gz" -C "$WORK/clang"
    fi
    export PATH="$WORK/clang/bin:$PATH"
fi
command -v clang >/dev/null || die "clang not found. Set CLANG_DIR or CLANG_URL (clang-r450784e)"
clang --version | head -1
clang --version | grep -q 'clang version 14' || printf 'warning: clang is not 14.x\n' >&2

# ---- build ------------------------------------------------------------------
# No LLVM_IAS=1. LLVM=1 is kept as requested; 4.9 Makefiles ignore it, so
# CC=clang is also passed explicitly (otherwise gcc would be used!).
MAKE_ARGS=(
    O=out
    ARCH=arm64
    SUBARCH=arm64
    LLVM=1
    LLVM_IAS=0
    CC=clang
    LD=aarch64-linux-gnu-ld
    AR=aarch64-linux-gnu-ar
    NM=aarch64-linux-gnu-nm
    OBJCOPY=aarch64-linux-gnu-objcopy
    OBJDUMP=aarch64-linux-gnu-objdump
    STRIP=aarch64-linux-gnu-strip
    READELF=aarch64-linux-gnu-readelf
    CLANG_TRIPLE=aarch64-linux-gnu-
    CROSS_COMPILE=aarch64-linux-gnu-
    CROSS_COMPILE_ARM32=arm-linux-gnueabi-
    DTC_EXT=dtc
    KCFLAGS="-gdwarf-4 -Wno-error -Wno-unknown-warning-option -Wno-error=unused-command-line-argument -Wno-error=incompatible-function-pointer-types -Wno-error=int-conversion -Wno-error=strict-prototypes -Wno-error=unused-but-set-variable -Wno-error=unused-variable -Wno-error=array-bounds -Wno-error=return-type"
)

cd "$WORK/kernel"

say "defconfig"
make "${MAKE_ARGS[@]}" onclite-perf_defconfig 2>&1 | tee "$WORK/config.log"

# 4.9 + Clang LTO/CFI/SCS does not build
scripts/config --file out/.config \
    --disable LTO_CLANG --disable CFI_CLANG --disable SHADOW_CALL_STACK

say "olddefconfig (resolve symbols from the 5.4 backports)"
make "${MAKE_ARGS[@]}" olddefconfig 2>&1 | tee -a "$WORK/config.log"

say "building Image.gz-dtb"
ok=0
for _ in 1 2 3 4 5 6; do
    if make -k -j"$JOBS" Image.gz-dtb "${MAKE_ARGS[@]}" 2>&1 | tee "$WORK/build.log"; then ok=1; break; fi
    # drop unrelated boards that cannot compile (never sdm632*) and retry
    python3 "$SCRIPT_DIR/fix_build.py" prune "$WORK/kernel" "$WORK/build.log" && continue
    break
done
[ "$ok" = 1 ] || die "build failed, see $WORK/build.log"

IMAGE="$WORK/kernel/out/arch/arm64/boot/Image.gz-dtb"
[ -f "$IMAGE" ] || die "build finished but $IMAGE is missing (see $WORK/build.log)"

# ---- package ----------------------------------------------------------------
if [ -n "${BOOT_IMG:-}" ]; then
    say "repacking boot image"
    OUT_IMG="$WORK/boot-onclite-oc-${LEVEL}.img"
    python3 "$SCRIPT_DIR/repack_boot.py" "$BOOT_IMG" "$IMAGE" "$OUT_IMG"
    say "done"
    printf 'image: %s\n' "$OUT_IMG"
    printf 'rollback: reflash the stock boot.img you backed up before testing\n'
else
    say "BOOT_IMG not set, packaging AnyKernel3 zip"
    [ -d "$WORK/AnyKernel3/.git" ] || \
        git clone --depth 1 https://github.com/osm0sis/AnyKernel3.git "$WORK/AnyKernel3"
    cp "$SCRIPT_DIR/anykernel.sh" "$WORK/AnyKernel3/anykernel.sh"
    cp "$IMAGE" "$WORK/AnyKernel3/Image.gz-dtb"
    OUT="$WORK/onclite-oc-${LEVEL}.zip"
    rm -f "$OUT"
    ( cd "$WORK/AnyKernel3" && zip -r9 "$OUT" . -x ".git/*" "README.md" "*.zip" )
    say "done"
    printf 'zip: %s\n' "$OUT"
fi
