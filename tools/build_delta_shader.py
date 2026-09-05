#!/usr/bin/env python3
"""Build the complete linked device reducer module, with isolated rule entries."""
import argparse
from pathlib import Path
import re
import subprocess
import tempfile


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("-o", "--output", type=Path, default=Path("build/delta_net.spv"))
    parser.add_argument("--glslang", default="glslangValidator")
    parser.add_argument("--linker", default="spirv-link")
    parser.add_argument("--validator", default="spirv-val")
    args = parser.parse_args()
    root = Path(__file__).resolve().parent.parent
    header = (root / "shaders/delta_net_kernels.h").read_text()
    count = int(re.search(r"^#define MV_KERNEL_COUNT (\d+)$", header, re.MULTILINE).group(1))
    layout = (root / "csource/mitos_vulkan_layout.h").read_text()
    version = int(re.search(r"^#define MV_VERSION (\d+)u$", layout, re.MULTILINE).group(1))
    args.output.parent.mkdir(parents=True, exist_ok=True)
    # Build outside the destination: a failed compiler/linker never publishes a
    # partial shader that the public uint[] loader could mistake for a reducer.
    with tempfile.TemporaryDirectory(prefix="mitos-shader-", dir=args.output.parent) as directory:
        temporary = Path(directory)
        modules = []
        for kernel in range(count):
            module = temporary / f"kernel_{kernel}.spv"
            subprocess.run([
                args.glslang, "-V", "--target-env", "vulkan1.2",
                f"-I{root / 'csource'}", f"-I{root / 'shaders'}",
                f"-DMV_KERNEL={kernel}", "--source-entrypoint", "main",
                "-e", f"mv_v{version}_kernel_{kernel}", str(root / "shaders/delta_net.comp"),
                "-o", str(module),
            ], check=True)
            modules.append(str(module))
        linked = temporary / "delta_net.spv"
        subprocess.run([args.linker, "--target-env", "vulkan1.2", *modules, "-o", str(linked)], check=True)
        subprocess.run([args.validator, "--target-env", "vulkan1.2", str(linked)], check=True)
        linked.replace(args.output)


if __name__ == "__main__":
    main()
