#!/usr/bin/env bash
# Times the reduction alone of a few terms, with the general rules and with the
# rules compiled at run time. Build first: scripts/capped.sh c3c build -O3
#
# Every run is capped via scripts/capped.sh (1 GiB memory, 1 core, 30s timeout).
set -euo pipefail
cd "$(dirname "$0")/.."

machine=./build/mito
if [[ ! -x "$machine" ]]; then
	echo "bench.sh: $machine not found; build first with: scripts/capped.sh c3c build -O3" >&2
	exit 1
fi

SAMPLES="${MITO_BENCH_SAMPLES:-3}"
limited() { MITO_MEMORY=1G MITO_CORES=1 MITO_TIMEOUT=30 ./scripts/capped.sh "$@"; }

numeral() {
	local body=x
	for ((i = 0; i < $1; i++)); do body="f ($body)"; done
	echo "(λf.λx.$body)"
}
two=$(numeral 2)
predecessor='(λn.λf.λx.n (λg.λh.h (g f)) (λu.x) (λu.u))'

names=("2^15 as Church numerals" "predecessor applied 128 times to 128" "predecessor applied 256 times to 256")
terms=("$(numeral 15) $two" "($(numeral 7) $two) $predecessor ($(numeral 7) $two)" "($(numeral 8) $two) $predecessor ($(numeral 8) $two)")

report() { limited "$machine" "$@" 2>&1 >/dev/null; }
interactions() { awk '/^[A-Z_]+ +[0-9]+$/ { total += $2 } END { print total }'; }
milliseconds() { awk '/^normalize/ { print $2 }'; }
median_of() {
	printf '%s\n' "$@" | sort -n | awk -v n="$#" 'NR == int((n + 1) / 2) { print }'
}

echo "| term | interactions | general rules ms (median of $SAMPLES) | compiled rules ms (median of $SAMPLES) |"
echo "|---|---|---|---|"
for index in "${!names[@]}"; do
	gen_times=()
	comp_times=()
	gen_count=""
	for ((s = 0; s < SAMPLES; s++)); do
		general=$(report "${terms[$index]}" --generic)
		compiled=$(report "${terms[$index]}")
		gc=$(interactions <<<"$general")
		cc=$(interactions <<<"$compiled")
		gm=$(milliseconds <<<"$general")
		cm=$(milliseconds <<<"$compiled")
		if [[ -z "$gc" || -z "$cc" || -z "$gm" || -z "$cm" ]]; then
			echo "${names[$index]}: run did not report normal-form stats" >&2
			exit 1
		fi
		if [[ "$gc" != "$cc" ]]; then
			echo "${names[$index]}: the two runs disagree on the number of interactions ($gc vs $cc)" >&2
			exit 1
		fi
		gen_count="$gc"
		gen_times+=("$gm")
		comp_times+=("$cm")
	done
	echo "| ${names[$index]} | $gen_count | $(median_of "${gen_times[@]}") | $(median_of "${comp_times[@]}") |"
done
