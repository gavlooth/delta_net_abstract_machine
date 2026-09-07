#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C

repo=/home/heefoo/Documents/code/c3-experiments/mito
workspace=/tmp/mitos-cms2-run.C1YHM4
package="$repo/scripts/package-symbolic.sh"
runtime="$repo/build/mitos"
c3c=/home/heefoo/.c3/c3c
shader=/tmp/mitos-cms5/delta_net.spv
safety="$workspace/safety"
mkdir -p -- "$safety"

expect_refusal() {
  local label="$1" output="$2" actual status
  set +e
  actual="$(env MITOS_BIN="$runtime" bash "$package" --output-dir "$output" --native none 2>&1)"
  status=$?
  set -e
  printf '%s status=%d diagnostic=%s\n' "$label" "$status" "$actual"
  [[ $status -eq 1 ]]
  [[ "$actual" == "package-symbolic: refusing existing output path: $output" ]]
}

regular="$safety/existing-file"
printf 'regular-sentinel\n' > "$regular"
regular_before="$(sha256sum "$regular")"
expect_refusal regular-file "$regular"
[[ "$(sha256sum "$regular")" == "$regular_before" ]]

empty="$safety/existing-empty-dir"
mkdir -- "$empty"
expect_refusal empty-directory "$empty"
[[ -d "$empty" ]]

nonempty="$safety/existing-nonempty-dir"
mkdir -- "$nonempty"
printf 'directory-sentinel\n' > "$nonempty/sentinel"
nonempty_before="$(sha256sum "$nonempty/sentinel")"
expect_refusal nonempty-directory "$nonempty"
[[ "$(sha256sum "$nonempty/sentinel")" == "$nonempty_before" ]]

dangling="$safety/existing-dangling-symlink"
ln -s -- "$safety/no-such-target" "$dangling"
expect_refusal dangling-symlink "$dangling"
[[ -L "$dangling" && "$(readlink "$dangling")" == "$safety/no-such-target" ]]

live_target="$safety/live-target"
mkdir -- "$live_target"
printf 'live-sentinel\n' > "$live_target/sentinel"
live_before="$(sha256sum "$live_target/sentinel")"
live_link="$safety/existing-live-symlink"
ln -s -- "$live_target" "$live_link"
expect_refusal live-symlink "$live_link"
[[ -L "$live_link" && "$(sha256sum "$live_target/sentinel")" == "$live_before" ]]

if compgen -G "$safety/.mitos-symbolic-stage.*" >/dev/null \
  || compgen -G "$safety/.mitos-symbolic-relocated.*" >/dev/null; then
  printf 'unexpected owned staging residue after preflight refusals\n' >&2
  exit 1
fi
printf 'existing-output safety and sentinel preservation passed\n'

printf 'preflight-only safety harness complete\n'
