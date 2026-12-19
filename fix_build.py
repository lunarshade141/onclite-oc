#!/usr/bin/env python3
"""
Build fixes for the lineage-24.0 onclite kernel (4.9 + newer BPF backports).

  python3 fix_build.py backports <kernel_dir>
      Source fixes for the two link errors seen in build-j1.log:
        undefined reference to `barrier_nospec`
        undefined reference to `bpf_jit_blinding_enabled`
      Both come from backported BPF code calling things this tree does not
      provide (the compiler only warned: "implicit declaration of function").

  python3 fix_build.py prune <kernel_dir> <dtbs.log>
      Remove boards whose .dtb fails to compile from arch/arm64/boot/dts/qcom/Makefile.
      Prints the names removed; exit 0 = something was removed, 3 = nothing to do.
      Never removes sdm632* boards: an error there is a real onclite problem.
"""
import re
import sys
from pathlib import Path

PROTECTED = re.compile(r"sdm632")


def backports(root: Path) -> None:
    # 1) barrier_nospec(): upstream only calls it under CONFIG_X86. On arm64 the
    #    mitigation is done by firmware (ssbd), so nothing is needed here.
    core = root / "kernel/bpf/core.c"
    text = core.read_text()
    if "#ifdef CONFIG_X86\n\t\tbarrier_nospec();" in text:
        print("core.c: already patched")
    elif "\t\tbarrier_nospec();\n" in text:
        text = text.replace(
            "\t\tbarrier_nospec();\n",
            "#ifdef CONFIG_X86\n\t\tbarrier_nospec();\n#endif\n",
            1,
        )
        core.write_text(text)
        print("core.c: barrier_nospec() limited to CONFIG_X86 (as upstream)")
    else:
        print("core.c: barrier_nospec() call not found (nothing to do)")

    # 2) bpf_jit_blinding_enabled(): only defined under CONFIG_BPF_JIT in
    #    filter.h, but verifier.c calls it unconditionally. Without a JIT there
    #    is nothing to blind, so false is the correct answer.
    flt = root / "include/linux/filter.h"
    text = flt.read_text()
    marker = "bpf_jit_blinding_enabled stub (no CONFIG_BPF_JIT)"
    if marker in text:
        print("filter.h: already patched")
        return
    idx = text.rfind("#endif")
    if idx < 0:
        sys.exit("filter.h: include guard #endif not found")
    stub = (
        f"/* {marker} */\n"
        "#ifndef CONFIG_BPF_JIT\n"
        "static inline bool bpf_jit_blinding_enabled(struct bpf_prog *prog)\n"
        "{\n"
        "\treturn false;\n"
        "}\n"
        "#endif\n\n"
    )
    flt.write_text(text[:idx] + stub + text[idx:])
    print("filter.h: added bpf_jit_blinding_enabled() stub for !CONFIG_BPF_JIT")


def prune(root: Path, log: Path) -> int:
    failed = sorted(set(re.findall(
        r"\*\*\* \[[^\]]*: (arch/arm64/boot/dts/qcom/[^\]\s]+\.dtb)\] Error", log.read_text()
    )))
    if not failed:
        return 3
    makefile = root / "arch/arm64/boot/dts/qcom/Makefile"
    text = makefile.read_text()
    removed = []
    for path in failed:
        name = path.rsplit("/", 1)[-1]
        if PROTECTED.search(name):
            print(f"NOT pruning {name}: sdm632 board failed, this is a real error", file=sys.stderr)
            continue
        pattern = re.compile(r"(?<![\w.+-])" + re.escape(name) + r"(?![\w.+-])")
        text, n = pattern.subn("", text)
        if n:
            removed.append(name)
    if not removed:
        return 3
    makefile.write_text(text)
    print("pruned unrelated boards: " + " ".join(removed))
    return 0


if __name__ == "__main__":
    if len(sys.argv) >= 3 and sys.argv[1] == "backports":
        backports(Path(sys.argv[2]))
    elif len(sys.argv) == 4 and sys.argv[1] == "prune":
        sys.exit(prune(Path(sys.argv[2]), Path(sys.argv[3])))
    else:
        sys.exit(__doc__)
