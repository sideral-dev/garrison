#!/bin/sh
# Runs the backend benchmarks, or compares them with a base commit.
#
#   bench.sh run      runs them BENCH_COUNT times and writes backend/reports/bench.txt
#   bench.sh compare  answers "did this change make it slower?": runs the benchmarks of
#                     BASE (in a temporary git worktree), then those of the working
#                     tree, on this machine, and compares the two with benchstat. Fails
#                     when a benchmark that exists on both sides is slower, or allocates
#                     more, by over BENCH_MAX_REGRESSION percent and benchstat calls the
#                     difference significant. New and removed benchmarks are listed.
#                     Without a base it says so and does what `run` does.
#
# Settings (environment; backend/Makefile holds the defaults):
#   BENCHSTAT             path of the benchstat binary
#   BENCH_COUNT           how many times each benchmark runs
#   BENCH                 which benchmarks run (a `go test -bench` pattern)
#   BENCH_FLAGS           extra `go test` flags, for example -short
#   BENCH_MAX_REGRESSION  percent a benchmark may lose against BASE
#   BENCH_GATE            what fails the comparison: "time", "allocations" or both
#   BASE                  commit to compare with; empty means the merge base with origin/main
# Usage (from backend/Makefile): scripts/bench.sh <run|compare>
set -eu

mode="${1:?usage: bench.sh <run|compare>}"
root="$(cd "$(dirname "$0")/.." && pwd)"
benchstat="${BENCHSTAT:?BENCHSTAT: path of the benchstat binary}"
count="${BENCH_COUNT:-10}"
pattern="${BENCH:-.}"
flags="${BENCH_FLAGS:-}"
max="${BENCH_MAX_REGRESSION:-10}"
gate="${BENCH_GATE:-time allocations}"
module="github.com/sideral-dev/garrison/backend"
reports="$root/backend/reports"
mkdir -p "$reports"

for word in $gate; do
  case "$word" in
    time | allocations) ;;
    *)
      echo "bench: BENCH_GATE=\"$gate\": use time, allocations or both"
      exit 1
      ;;
  esac
done

# run_benchmarks <backend folder> <output file> <whose benchmarks, for the error>
# Packages run one after the other (-p 1): two benchmarks at once measure each other.
run_benchmarks() {
  # shellcheck disable=SC2086 # BENCH_FLAGS holds several flags
  if ! (cd "$1" && go test -p 1 -run '^$' -bench "$pattern" -benchmem -count "$count" $flags ./...) >"$2" 2>&1; then
    grep -vE '^(Benchmark|goos:|goarch:|pkg:|cpu:|PASS$|ok  |\?   )' "$2" | head -60
    echo "bench: the benchmarks of $3 failed (full output: $2)"
    exit 1
  fi
  if ! grep -q '^Benchmark' "$2" && [ "$3" != "the base" ]; then
    echo "bench: no benchmark matches BENCH=\"$pattern\" with BENCH_FLAGS=\"$flags\""
    exit 1
  fi
}

run_only() {
  run_benchmarks "$root/backend" "$reports/bench.txt" "the working tree"
  (cd "$reports" && "$benchstat" bench.txt)
  echo "bench: results in backend/reports/bench.txt"
}

if [ "$mode" = run ]; then
  run_only
  exit 0
fi
if [ "$mode" != compare ]; then
  echo "usage: bench.sh <run|compare>"
  exit 1
fi

base="${BASE:-}"
if [ -n "$base" ]; then
  commit=$(git -C "$root" rev-parse --verify --quiet "$base^{commit}") || {
    echo "bench-compare: BASE=$base is not a commit of this repository"
    exit 1
  }
elif git -C "$root" rev-parse --verify --quiet 'origin/main^{commit}' >/dev/null \
  && commit=$(git -C "$root" merge-base HEAD origin/main 2>/dev/null); then
  base="the merge base with origin/main"
else
  echo "bench-compare: no base to compare with: there is no origin/main yet (or no commit"
  echo "it shares with HEAD). Running the benchmarks only; BASE=<commit> names a base."
  run_only
  exit 0
fi
short=$(git -C "$root" rev-parse --short "$commit")

work=$(mktemp -d)
cleanup() {
  git -C "$root" worktree remove --force "$work/base" >/dev/null 2>&1 || true
  rm -rf "$work"
  git -C "$root" worktree prune >/dev/null 2>&1 || true
}
trap cleanup EXIT
trap 'exit 130' INT TERM

git -C "$root" worktree add --detach "$work/base" "$commit" >/dev/null 2>&1 || {
  echo "bench-compare: could not check out $short in a temporary worktree"
  exit 1
}

echo "bench-compare: benchmarks of $base ($short), $count runs each"
if [ -f "$work/base/backend/go.mod" ]; then
  run_benchmarks "$work/base/backend" "$reports/bench-base.txt" "the base"
else
  : >"$reports/bench-base.txt"
fi
echo "bench-compare: benchmarks of the working tree, $count runs each"
run_benchmarks "$root/backend" "$reports/bench.txt" "the working tree"

if ! grep -q '^Benchmark' "$reports/bench-base.txt"; then
  (cd "$reports" && "$benchstat" bench.txt)
  echo "bench-compare: $short has no benchmark that matches; nothing to compare. Every benchmark is new."
  exit 0
fi

"$benchstat" base="$reports/bench-base.txt" head="$reports/bench.txt" >"$reports/bench-compare.txt"
cat "$reports/bench-compare.txt"

# The same comparison as CSV, one table per package and unit:
#   pkg: <import path>
#   ,base,,head,,,
#   ,<unit>,CI,<unit>,CI,vs base,P
#   <name>-<procs>,<base>,<CI>,<head>,<CI>,<change or ~>,p=<p> n=<n>
# A benchmark that one side lacks has that side's fields empty. `~` means benchstat does
# not call the difference significant. The change is recomputed here from the two
# medians, so a base of zero (no allocation) is judged too.
# (Its warnings on stderr are the footnotes of the table above.)
"$benchstat" -format csv base="$reports/bench-base.txt" head="$reports/bench.txt" >"$work/compare.csv" 2>/dev/null
awk -F, -v max="$max" -v gate="$gate" -v module="$module/" -v base="$short" '
    function gated(unit) {
      if (unit == "sec/op") return index(gate, "time") > 0
      if (unit == "B/op" || unit == "allocs/op") return index(gate, "allocations") > 0
      return 0
    }
    /^pkg: / { pkg = substr($0, 6); sub(module, "", pkg); next }
    /^[a-z]+: / { next }
    NF == 0 { next }
    $1 == "" && $2 == "base" { next }
    $1 == "" { unit = $2; next }
    $1 == "geomean" { next }
    {
      name = $1
      sub(/-[0-9]+$/, "", name)
      key = pkg " " name
      if ($2 == "" && $4 != "") { if (!(key in added)) { added[key]; addedList = addedList "  " key "\n" } next }
      if ($4 == "") { if (!(key in removed)) { removed[key]; removedList = removedList "  " key "\n" } next }
      compared[key]
      if ($6 == "" || $6 == "~" || !gated(unit)) next
      before = $2 + 0; after = $4 + 0
      if (after <= before * (1 + max / 100)) next
      change = before > 0 ? sprintf("%+.1f%%", (after / before - 1) * 100) : "from zero"
      worse = worse sprintf("  %s  %s  %s (%s)\n", key, unit, change, $7)
    }
    END {
      if (addedList != "") printf "bench-compare: new benchmarks (not judged):\n%s", addedList
      if (removedList != "") printf "bench-compare: benchmarks that %s has and the working tree has not (not judged):\n%s", base, removedList
      count = 0
      for (key in compared) count++
      if (count == 0 && addedList == "" && removedList == "") {
        print "bench-compare: benchstat printed no comparison"
        exit 1
      }
      if (worse != "") {
        printf "bench-compare: worse than %s by over %s%% (%s), with statistical significance:\n%s", base, max, gate, worse
        print "The table above has the numbers; backend/reports/bench-compare.txt keeps it. Make the"
        print "code as fast and as lean as it was, or explain the cost to the operator."
        exit 1
      }
      printf "bench-compare: %d benchmarks compared with %s; none is worse by over %s%% (%s)\n", count, base, max, gate
    }' "$work/compare.csv"
