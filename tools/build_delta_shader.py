#!/usr/bin/env python3
"""Build and validate the complete persistent device reducer module."""
import argparse
from pathlib import Path
import re
import subprocess
import tempfile


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("-o", "--output", type=Path, default=Path("build/delta_net.spv"))
    parser.add_argument("--glslang", default="glslangValidator")
    parser.add_argument("--validator", default="spirv-val")
    args = parser.parse_args()
    root = Path(__file__).resolve().parent.parent
    layout = (root / "csource/mitos_vulkan_layout.h").read_text()
    version = int(re.search(r"^#define MV_VERSION (\d+)u$", layout, re.MULTILINE).group(1))
    scheduler = (root / "shaders/delta_net_kernels.h").read_text()
    scheduler_version = int(re.search(
        r"^#define MV_SCHEDULER_VERSION (\d+)u$", scheduler, re.MULTILINE).group(1))
    args.output.parent.mkdir(parents=True, exist_ok=True)
    # Build outside the destination: a failed compiler or validator must not
    # publish a partial shader through the public uint[] loader.
    with tempfile.TemporaryDirectory(prefix="mitos-shader-", dir=args.output.parent) as directory:
        temporary = Path(directory)
        module = temporary / "delta_net.spv"
        subprocess.run([
            args.glslang, "-V", "--target-env", "vulkan1.2",
            f"-I{root / 'csource'}", f"-I{root / 'shaders'}",
            "--source-entrypoint", "main", "-e", f"mv_v{version}_persistent_s{scheduler_version}",
            str(root / "shaders/delta_net.comp"), "-o", str(module),
        ], check=True)
        subprocess.run([args.validator, "--target-env", "vulkan1.2", str(module)], check=True)
        module.replace(args.output)


if __name__ == "__main__":
    main()
