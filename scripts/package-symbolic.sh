#!/usr/bin/env bash
# Build and verify a relocatable local bundle for examples/symbolic.
#
# This is deliberately a directory publisher, not a package manager: it uses no
# registry or network access, never edits the maintained tree, and never replaces
# an existing output path.
set -euo pipefail
export LC_ALL=C

readonly SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
readonly REPO_ROOT="$(CDPATH= cd -- "${SCRIPT_DIR}/.." && pwd -P)"
readonly EXPECTED_AOT_CONTAINER_VERSION="6.0"
readonly EXPECTED_DELTA_SCHEMA_VERSION="6.0"
readonly EXPECTED_HOST_ABI_VERSION="3.0"

# The maintained application surface. Native modes reuse the same files.
readonly SYMBOLIC_MITOS=(
  collections.mitos
  core.mitos
  division_error.mitos
  main.mitos
  missing_dispatch.mitos
  native.mitos
  native_main.mitos
  native_min_error.mitos
  neg.mitos
)
readonly AOT_GRAPH_MITOS=(collections.mitos core.mitos main.mitos neg.mitos)

out_dir=""
native_mode="binary"
mitos_bin="${MITOS_BIN:-${REPO_ROOT}/build/mitos}"
c3c_bin="${MITOS_C3C:-c3c}"
python_bin="${MITOS_PYTHON:-python3}"
stage=""
candidate=""

usage() {
  cat <<'USAGE'
usage: package-symbolic.sh --output-dir DIR [--native binary|sources|none]

  --output-dir DIR   new bundle path to publish; it must not already exist,
                     including as a symlink
  --native MODE      binary (default): build and include symbolic-embedding
                     sources: include its minimal preserved-layout source tree
                     none:    pure Mitos sources and AOT only

environment:
  MITOS_BIN                  Mitos CLI used to create and verify the pure bundle
  MITOS_C3C                  C3 compiler used only when a native mode is built
  MITOS_PYTHON              Python 3 used only by the sources-mode publisher
                             to parse project.json (default python3)
  MITOS_VULKAN_SHADER        optional trusted SPIR-V path; when set, Vulkan is
                             required to pass rather than silently skipped

The command verifies the relocated candidate before publishing it. Consumers can
rerun: MITOS_BIN=/path/to/mitos bash DIR/check-all.sh
Source mode also accepts MITOS_C3C=/path/to/c3c; binary mode needs no C3 compiler
at consumer check time.
USAGE
}

die() { printf 'package-symbolic: %s\n' "$*" >&2; exit 1; }

require_executable() {
  local command_name="$1"
  if [[ "$command_name" == */* ]]; then
    [[ -x "$command_name" ]] || die "required executable not found: $command_name"
  else
    command -v "$command_name" >/dev/null 2>&1 || die "required command not found: $command_name"
  fi
}

executable_identity() {
  local command_name="$1"
  if [[ "$command_name" == */* ]]; then
    printf '%s/%s\n' \
      "$(CDPATH= cd -- "$(dirname -- "$command_name")" && pwd -P)" \
      "$(basename -- "$command_name")"
  else
    command -v "$command_name"
  fi
}

copy_file() {
  local source="$1"
  local destination="$2"
  [[ -f "$source" ]] || die "required file missing: $source"
  mkdir -p -- "$(dirname -- "$destination")"
  cp -p -- "$source" "$destination"
}

cleanup() {
  # Both paths, when set, are unpredictable names created from the owned
  # mktemp stage. Requested output paths are never cleanup targets.
  if [[ -n "$candidate" && -d "$candidate" ]]; then rm -rf -- "$candidate"; fi
  if [[ -n "$stage" && -d "$stage" ]]; then rm -rf -- "$stage"; fi
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

while [[ $# -gt 0 ]]; do
  case "$1" in
    --output-dir)
      [[ $# -ge 2 ]] || die "missing value for --output-dir"
      out_dir="$2"
      shift 2
      ;;
    --native)
      [[ $# -ge 2 ]] || die "missing value for --native"
      native_mode="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *) die "unexpected argument '$1'" ;;
  esac
done

[[ -n "$out_dir" ]] || die "--output-dir is required"
case "$native_mode" in
  binary|sources|none) ;;
  *) die "--native must be binary, sources, or none" ;;
esac

# Resolve only the parent. The final component must remain absent for no-clobber
# publication, and an existing symlink is rejected even when dangling.
out_parent="$(dirname -- "$out_dir")"
out_name="$(basename -- "$out_dir")"
[[ "$out_name" != "." && "$out_name" != ".." && -n "$out_name" ]] \
  || die "--output-dir must name a new child path"
[[ -d "$out_parent" ]] || die "output parent is not an existing directory: $out_parent"
[[ ! -L "$out_parent" ]] || die "refusing symlink output parent: $out_parent"
out_parent="$(CDPATH= cd -- "$out_parent" && pwd -P)"
out_dir="${out_parent}/${out_name}"
[[ ! -e "$out_dir" && ! -L "$out_dir" ]] \
  || die "refusing existing output path: $out_dir"

require_executable "$mitos_bin"
for command_name in cp mkdir mktemp mv rm rmdir sha256sum sort find xargs date uname; do
  require_executable "$command_name"
done
if [[ "$native_mode" != "none" ]]; then
  require_executable "$c3c_bin"
fi
if [[ "$native_mode" == "sources" ]]; then
  require_executable "$python_bin"
fi
mitos_producer="$(executable_identity "$mitos_bin")"
mitos_producer_hash="$(sha256sum "$mitos_producer")"
mitos_producer_hash="${mitos_producer_hash%% *}"
c3c_producer="not used for --native none"
c3c_producer_hash="not used for --native none"
if [[ "$native_mode" != "none" ]]; then
  c3c_producer="$(executable_identity "$c3c_bin")"
  c3c_producer_hash="$(sha256sum "$c3c_producer")"
  c3c_producer_hash="${c3c_producer_hash%% *}"
fi

# Staging in the destination parent keeps publication on one filesystem.
stage="$(mktemp -d "${out_parent}/.mitos-symbolic-stage.XXXXXX")"
readonly bundle="$stage/bundle"
mkdir -p -- "$bundle/pure" "$bundle/LICENSES"
copy_file "$REPO_ROOT/LICENSE" "$bundle/LICENSES/Mitos.LICENSE"
if [[ "$native_mode" != "none" ]]; then
  # Both dependencies are linked into the native executable. MIR's MIT terms
  # require its notice in substantial copies; MPC's BSD terms require the
  # notice in binary redistribution materials.
  copy_file "$REPO_ROOT/lib/mir/LICENSE" "$bundle/LICENSES/MIR.LICENSE"
  copy_file "$REPO_ROOT/lib/mpc.c3l/LICENSE.md" "$bundle/LICENSES/MPC.LICENSE.md"
fi

# Pure bundle: verbatim maintained sources.
for name in "${SYMBOLIC_MITOS[@]}"; do
  copy_file "$REPO_ROOT/examples/symbolic/$name" "$bundle/pure/$name"
done

# Build the artifact from a disposable copy of its exact four-file source graph.
# The compiler source paths are retired before any source-free consumer check.
artifact_source="$stage/aot-source"
mkdir -p -- "$artifact_source"
for name in "${AOT_GRAPH_MITOS[@]}"; do
  copy_file "$REPO_ROOT/examples/symbolic/$name" "$artifact_source/$name"
done
"$mitos_bin" aot "$artifact_source/main.mitos" "$bundle/pure/main.aot"
rm -rf -- "$artifact_source"

cat > "$bundle/pure/check-pure.sh" <<'CHECK_PURE'
#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C

dir="$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
bin="${MITOS_BIN:-}"
expected='SymbolicResult(1, \x40mitos\x3asource\x3asymbolic_core\x3aLit(9), \x40mitos\x3asource\x3asymbolic_core\x3aLit(3), 14, [5, 6, 5, 5, -6], 4)'

fail() { printf 'check-pure: %s\n' "$*" >&2; exit 1; }
require_executable() {
  local command_name="$1"
  if [[ "$command_name" == */* ]]; then
    [[ -x "$command_name" ]] || fail "Mitos runtime not executable: $command_name"
  else
    command -v "$command_name" >/dev/null 2>&1 || fail "Mitos runtime not found: $command_name"
  fi
}
expect_output() {
  local label="$1" expected_output="$2" actual status
  shift 2
  set +e
  actual="$("$@" 2>&1)"
  status=$?
  set -e
  if [[ $status -ne 0 || "$actual" != "$expected_output" ]]; then
    printf 'check-pure: %s failed (exit %d)\n%s\n' "$label" "$status" "$actual" >&2
    exit 1
  fi
}
expect_failure() {
  local label="$1" family="$2" actual status
  shift 2
  set +e
  actual="$("$@" 2>&1)"
  status=$?
  set -e
  if [[ $status -ne 1 || "$actual" != *"$family"* ]]; then
    printf 'check-pure: %s expected exit 1 containing %q; got exit %d\n%s\n' \
      "$label" "$family" "$status" "$actual" >&2
    exit 1
  fi
}

[[ -n "$bin" ]] || fail "MITOS_BIN is required; this source bundle does not include the Mitos runtime"
require_executable "$bin"
for command_name in cp mktemp rm; do command -v "$command_name" >/dev/null 2>&1 || fail "required command not found: $command_name"; done

expect_output "serial symbolic" "$expected" "$bin" run "$dir/main.mitos" --threads 1
expect_output "CPU4 symbolic" "$expected" "$bin" run "$dir/main.mitos" --threads 4
expect_output "JIT symbolic" "$expected" "$bin" jit "$dir/main.mitos"

expect_failure "serial missing dispatch" "MethodError" "$bin" run "$dir/missing_dispatch.mitos" --threads 1
expect_failure "CPU4 missing dispatch" "MethodError" "$bin" run "$dir/missing_dispatch.mitos" --threads 4
expect_failure "JIT missing dispatch" "MethodError" "$bin" jit "$dir/missing_dispatch.mitos"
expect_failure "serial division" "division by zero" "$bin" run "$dir/division_error.mitos" --threads 1
expect_failure "CPU4 division" "division by zero" "$bin" run "$dir/division_error.mitos" --threads 4
expect_failure "JIT division" "division by zero" "$bin" jit "$dir/division_error.mitos"

source_free="$(mktemp -d "${TMPDIR:-/tmp}/mitos-symbolic-aot-check.XXXXXX")"
cleanup_source_free() { rm -rf -- "$source_free"; }
trap cleanup_source_free EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
cp -p -- "$dir/main.aot" "$source_free/main.aot"
[[ -f "$source_free/main.aot" ]] || fail "source-free artifact copy failed"
expect_output "source-free AOT" "$expected" "$bin" aot-run "$source_free/main.aot"

shader="${MITOS_VULKAN_SHADER:-}"
if [[ -n "$shader" ]]; then
  [[ -f "$shader" && -r "$shader" ]] || fail "requested trusted Vulkan shader is unavailable: $shader"
  expect_output "Vulkan symbolic" "$expected" "$bin" vulkan "$dir/main.mitos" "$shader"
  expect_failure "Vulkan missing dispatch" "MethodError" "$bin" vulkan "$dir/missing_dispatch.mitos" "$shader"
  expect_failure "Vulkan division" "division by zero" "$bin" vulkan "$dir/division_error.mitos" "$shader"
  printf 'check-pure: trusted Vulkan route passed\n'
else
  printf 'check-pure: Vulkan not requested (set MITOS_VULKAN_SHADER to a trusted SPIR-V path)\n'
fi
printf 'check-pure: serial, CPU4, JIT, negative, and source-free AOT checks passed\n'
CHECK_PURE
chmod +x -- "$bundle/pure/check-pure.sh"

write_native_check() {
  local destination="$1"
  cat > "$destination" <<'CHECK_NATIVE'
#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C

dir="$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
bin="${EMBEDDING_BIN:-$dir/symbolic-embedding}"
app="${EMBEDDING_APP_DIR:-$dir/app}"

fail() { printf 'check-native: %s\n' "$*" >&2; exit 1; }
expect_output() {
  local label="$1" expected="$2" actual status
  shift 2
  set +e
  actual="$("$@" 2>&1)"
  status=$?
  set -e
  if [[ $status -ne 0 || "$actual" != "$expected" ]]; then
    printf 'check-native: %s failed (exit %d)\n%s\n' "$label" "$status" "$actual" >&2
    exit 1
  fi
}
expect_failure() {
  local label="$1" family="$2" actual status
  shift 2
  set +e
  actual="$("$@" 2>&1)"
  status=$?
  set -e
  if [[ $status -ne 1 || "$actual" != *"$family"* ]]; then
    printf 'check-native: %s expected exit 1 containing %q; got exit %d\n%s\n' \
      "$label" "$family" "$status" "$actual" >&2
    exit 1
  fi
}

[[ -x "$bin" ]] || fail "embedding binary not executable: $bin"
[[ -f "$app/native_main.mitos" && -f "$app/native_min_error.mitos" ]] \
  || fail "native application sources unavailable under: $app"

for backend in serial cpu jit; do
  expect_output "$backend native_main" "5" "$bin" "$app/native_main.mitos" "$backend"
  expect_failure "$backend native_min_error" "IO.abs rejects I64 minimum before libc llabs" \
    "$bin" "$app/native_min_error.mitos" "$backend"
done

shader="${MITOS_VULKAN_SHADER:-}"
if [[ -n "$shader" ]]; then
  [[ -f "$shader" && -r "$shader" ]] || fail "requested trusted Vulkan shader is unavailable: $shader"
  expect_output "Vulkan native_main" "5" "$bin" "$app/native_main.mitos" vulkan "$shader"
  expect_failure "Vulkan native_min_error" "IO.abs rejects I64 minimum before libc llabs" \
    "$bin" "$app/native_min_error.mitos" vulkan "$shader"
  printf 'check-native: trusted Vulkan route passed\n'
else
  printf 'check-native: Vulkan not requested (set MITOS_VULKAN_SHADER to a trusted SPIR-V path)\n'
fi
printf 'check-native: native_main and native_min_error passed on serial, CPU4, and JIT\n'
CHECK_NATIVE
  chmod +x -- "$destination"
}

if [[ "$native_mode" == "binary" ]]; then
  mkdir -p -- "$bundle/native/app" "$bundle/native"
  for name in "${SYMBOLIC_MITOS[@]}"; do
    copy_file "$REPO_ROOT/examples/symbolic/$name" "$bundle/native/app/$name"
  done

  native_build="$stage/native-build"
  mkdir -p -- "$native_build"
  "$c3c_bin" --path "$REPO_ROOT/examples/symbolic" \
    --build-dir "$native_build/build" \
    --output-dir "$native_build/out" \
    build symbolic-embedding
  copy_file "$native_build/out/symbolic-embedding" "$bundle/native/symbolic-embedding"
  chmod +x -- "$bundle/native/symbolic-embedding"
  rm -rf -- "$native_build"

  write_native_check "$bundle/native/check-native.sh"
  cat > "$bundle/native/BUILD-RECIPE.txt" <<'BINARY_RECIPE'
This bundle contains the already-built symbolic-embedding executable and its
relocated application sources. A C3 toolchain is not needed to run it:

  EMBEDDING_BIN=<bundle>/native/symbolic-embedding \
    bash <bundle>/native/check-native.sh

The executable is platform-specific. Use --native sources to publish the
preserved-layout source form and rebuild it with C3.
BINARY_RECIPE
elif [[ "$native_mode" == "sources" ]]; then
  full="$bundle/full"
  mkdir -p -- "$full/examples/symbolic" "$full/src" "$full/csource" \
    "$full/shaders" "$full/lib/mir" "$full/lib/mpc.c3l/src"

  # project.json is authoritative. A producer-only Python standard-library
  # parser accounts for every sources-override and c-sources entry; partial
  # regex matches are not accepted.
  project_entries="$stage/project-entries"
  if ! "$python_bin" - "$REPO_ROOT/examples/symbolic/project.json" \
    > "$project_entries" <<'PYTHON_PROJECT'
import json
import pathlib
import sys

path = pathlib.Path(sys.argv[1])
with path.open("r", encoding="utf-8") as stream:
    project = json.load(stream)
target = project.get("targets", {}).get("symbolic-embedding")
if not isinstance(target, dict):
    raise SystemExit("missing symbolic-embedding target")
groups = (
    ("S", target.get("sources-override")),
    ("C", project.get("c-sources")),
)
for kind, values in groups:
    if not isinstance(values, list) or not values:
        raise SystemExit(f"missing nonempty {kind} source list")
    for value in values:
        if not isinstance(value, str) or not value or any(mark in value for mark in "\r\n\t"):
            raise SystemExit(f"invalid {kind} source path")
        print(kind, value, sep="\t")
PYTHON_PROJECT
  then
    die "unable to parse complete symbolic project source lists"
  fi

  declared_count=0
  saw_aot=0
  saw_local_embedding=0
  declared_c_sources=()
  while IFS=$'\t' read -r kind relative; do
    case "$kind" in
      S)
        if [[ "$relative" == "native_embedding.c3" ]]; then
          saw_local_embedding=1
        elif [[ "$relative" == ../../src/*.c3 ]]; then
          repo_relative="${relative#../../}"
          copy_file "$REPO_ROOT/$repo_relative" "$full/$repo_relative"
          declared_count=$((declared_count + 1))
          if [[ "$repo_relative" == "src/mitos_aot.c3" ]]; then saw_aot=1; fi
        else
          die "unsupported sources-override entry: $relative"
        fi
        ;;
      C)
        case "$relative" in
          ../../csource/*.c|../../lib/mir/*.c)
            declared_c_sources+=("${relative#../../}")
            ;;
          *) die "unsupported c-sources entry: $relative" ;;
        esac
        ;;
      *) die "unknown project source group: $kind" ;;
    esac
  done < "$project_entries"
  rm -- "$project_entries"
  [[ $declared_count -gt 0 && $saw_aot -eq 1 && $saw_local_embedding -eq 1 \
      && ${#declared_c_sources[@]} -gt 0 ]] \
    || die "project.json source accounting omitted a required embedding input"

  # Copy the declared C source directory's complete local include closure and
  # the one shader-layout header reached through ../shaders.
  for source in "$REPO_ROOT"/csource/*.c "$REPO_ROOT"/csource/*.h "$REPO_ROOT"/csource/*.inc; do
    [[ -f "$source" ]] || continue
    copy_file "$source" "$full/csource/$(basename -- "$source")"
  done
  copy_file "$REPO_ROOT/shaders/delta_net_kernels.h" "$full/shaders/delta_net_kernels.h"

  # MIR is a flat include graph; keep its C/header closure and license, not its
  # documentation. MPC is a C3 library: manifest, implementation, and license.
  for source in "$REPO_ROOT"/lib/mir/*.c "$REPO_ROOT"/lib/mir/*.h; do
    [[ -f "$source" ]] || continue
    copy_file "$source" "$full/lib/mir/$(basename -- "$source")"
  done
  for repo_relative in "${declared_c_sources[@]}"; do
    [[ -f "$full/$repo_relative" ]] \
      || die "declared C source was not included: $repo_relative"
  done
  copy_file "$REPO_ROOT/lib/mir/LICENSE" "$full/lib/mir/LICENSE"
  copy_file "$REPO_ROOT/lib/mpc.c3l/manifest.json" "$full/lib/mpc.c3l/manifest.json"
  copy_file "$REPO_ROOT/lib/mpc.c3l/LICENSE.md" "$full/lib/mpc.c3l/LICENSE.md"
  for source in "$REPO_ROOT"/lib/mpc.c3l/src/*.c3; do
    [[ -f "$source" ]] || continue
    copy_file "$source" "$full/lib/mpc.c3l/src/$(basename -- "$source")"
  done

  for name in "${SYMBOLIC_MITOS[@]}"; do
    copy_file "$REPO_ROOT/examples/symbolic/$name" "$full/examples/symbolic/$name"
  done
  copy_file "$REPO_ROOT/examples/symbolic/native_embedding.c3" \
    "$full/examples/symbolic/native_embedding.c3"
  copy_file "$REPO_ROOT/examples/symbolic/project.json" \
    "$full/examples/symbolic/project.json"
  copy_file "$REPO_ROOT/LICENSE" "$full/LICENSE"
  write_native_check "$full/check-native.sh"

  cat > "$full/BUILD-RECIPE.txt" <<'SOURCE_RECIPE'
Preserved-layout native source bundle. project.json remains authoritative for
sources-override, and its ../../ paths resolve inside full/.
Prerequisites: C3, its ordinary platform C toolchain, the system headers used
by project.json (including Vulkan headers on Linux), and the system dl library.

From the bundle root:

  c3c --path full/examples/symbolic \
    --build-dir <empty-temp>/build --output-dir <empty-temp>/out \
    build symbolic-embedding
  EMBEDDING_BIN=<empty-temp>/out/symbolic-embedding \
    EMBEDDING_APP_DIR=full/examples/symbolic \
    bash full/check-native.sh

The source bundle includes the project source files declared by project.json,
the C bridge include closure, the required shader layout header, MIR C/header
closure and license, and the MPC manifest/source/license. It intentionally
excludes repository metadata, tests, histories, editor state, and unrelated
project files.
SOURCE_RECIPE
fi

cat > "$bundle/check-all.sh" <<'CHECK_ALL'
#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C

dir="$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
[[ -n "${MITOS_BIN:-}" ]] || { printf 'check-all: MITOS_BIN is required for the pure bundle\n' >&2; exit 1; }
MITOS_BIN="$MITOS_BIN" MITOS_VULKAN_SHADER="${MITOS_VULKAN_SHADER:-}" \
  bash "$dir/pure/check-pure.sh"

if [[ -x "$dir/native/check-native.sh" ]]; then
  MITOS_VULKAN_SHADER="${MITOS_VULKAN_SHADER:-}" bash "$dir/native/check-native.sh"
elif [[ -x "$dir/full/check-native.sh" ]]; then
  c3c_bin="${MITOS_C3C:-c3c}"
  if [[ "$c3c_bin" == */* ]]; then
    [[ -x "$c3c_bin" ]] || { printf 'check-all: C3 compiler not executable: %s\n' "$c3c_bin" >&2; exit 1; }
  else
    command -v "$c3c_bin" >/dev/null 2>&1 || { printf 'check-all: C3 compiler not found: %s\n' "$c3c_bin" >&2; exit 1; }
  fi
  native_build="$(mktemp -d "${TMPDIR:-/tmp}/mitos-symbolic-source-build.XXXXXX")"
  cleanup_native_build() { rm -rf -- "$native_build"; }
  trap cleanup_native_build EXIT
  trap 'exit 129' HUP
  trap 'exit 130' INT
  trap 'exit 143' TERM
  "$c3c_bin" --path "$dir/full/examples/symbolic" \
    --build-dir "$native_build/build" \
    --output-dir "$native_build/out" \
    build symbolic-embedding
  EMBEDDING_BIN="$native_build/out/symbolic-embedding" \
    EMBEDDING_APP_DIR="$dir/full/examples/symbolic" \
    MITOS_VULKAN_SHADER="${MITOS_VULKAN_SHADER:-}" \
    bash "$dir/full/check-native.sh"
fi
printf 'check-all: relocated bundle passed\n'
CHECK_ALL
chmod +x -- "$bundle/check-all.sh"

# Inventory is byte-identifying metadata, not a bit-reproducible-build claim.
c3_version="not required for --native none"
if [[ "$native_mode" != "none" ]]; then
  c3_version="$("$c3c_bin" --version 2>&1)"
  c3_version="${c3_version%%$'\n'*}"
fi
aot_hash="$(sha256sum "$bundle/pure/main.aot")"
aot_hash="${aot_hash%% *}"
{
  printf 'symbolic local bundle\n'
  printf 'expected_aot_container=%s\n' "$EXPECTED_AOT_CONTAINER_VERSION"
  printf 'expected_delta_schema=%s\n' "$EXPECTED_DELTA_SCHEMA_VERSION"
  printf 'expected_host_abi=%s\n' "$EXPECTED_HOST_ABI_VERSION"
  printf 'aot_validation=publication requires exact source-free aot-run by the recorded producer\n'
  printf 'aot_producer=%s\n' "$mitos_producer"
  printf 'aot_producer_sha256=%s\n' "$mitos_producer_hash"
  printf 'main_aot_sha256=%s\n' "$aot_hash"
  printf 'native_mode=%s\n' "$native_mode"
  printf 'packaged_utc=%s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
  printf 'platform=%s\n' "$(uname -srm)"
  printf 'c3c=%s\n' "$c3_version"
  printf 'c3c_producer=%s\n' "$c3c_producer"
  printf 'c3c_producer_sha256=%s\n' "$c3c_producer_hash"
  printf 'reproducibility=semantic checks below; inventory identifies these bytes, not a bit-reproducible build\n'
  printf 'consumer_commands:\n'
  printf '  MITOS_BIN=/path/to/mitos bash <bundle>/check-all.sh\n'
  printf '  MITOS_BIN=/path/to/mitos MITOS_C3C=/path/to/c3c bash <bundle>/check-all.sh  # sources mode\n'
  printf '  MITOS_BIN=/path/to/mitos MITOS_VULKAN_SHADER=/trusted/delta_net.spv bash <bundle>/check-all.sh\n'
  printf 'inventory_sha256:\n'
  (CDPATH= cd -- "$bundle" && find . -type f ! -name MANIFEST.txt -print0 \
    | sort -z | xargs -0 sha256sum)
} > "$bundle/MANIFEST.txt"

# Move the complete bundle into a second mktemp-owned directory, then retire the
# publisher stage before the final consumer check. The AOT compiler source
# directory was already removed, so none of its original source paths remains.
candidate="$(mktemp -d "${out_parent}/.mitos-symbolic-relocated.XXXXXX")"
mv -T -- "$bundle" "$candidate/bundle"
rmdir -- "$stage"
stage=""
MITOS_BIN="$mitos_bin" MITOS_C3C="$c3c_bin" \
  MITOS_VULKAN_SHADER="${MITOS_VULKAN_SHADER:-}" bash "$candidate/bundle/check-all.sh"

# Recheck immediately before the no-clobber move. mv -nT leaves the bundle in
# place if a competing path appeared; that is detected and reported as failure.
[[ ! -e "$out_dir" && ! -L "$out_dir" ]] \
  || die "output path appeared before publish; refusing to clobber: $out_dir"
mv -nT -- "$candidate/bundle" "$out_dir"
[[ ! -e "$candidate/bundle" && -d "$out_dir" && ! -L "$out_dir" ]] \
  || die "no-clobber publish failed: $out_dir"
rmdir -- "$candidate"
candidate=""
printf 'package-symbolic: verified bundle ready at %s\n' "$out_dir"
