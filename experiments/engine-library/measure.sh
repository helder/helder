#!/usr/bin/env bash
# Reproduces the numbers of docs/engine-library.md on this machine.
#   experiments/engine-library/measure.sh [baseline|jit|hxmc|onedef|all]
# Needs: hxmc built (make -C hxmc hxmc), bin/helder-js and bin/helder-js-sym
# (node apps/js/build.mjs; node apps/js/build.mjs --symbols), the V8-v7 sources
# (node apps/js/v8v7.mjs clones them), valgrind, python3.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
HERE=$ROOT/experiments/engine-library
H=$ROOT/hxmc
OUT=${OUT:-$ROOT/bin/engine-library}
V8=${V8V7_DIR:-$ROOT/bin/js-engine-benchmark/v8-v7}
export HAXE_STD_PATH=$H/haxe/upstream/std HXMC_RT_DIR=$H/bin/hxmc/rt HXMC_STD=$H/bin/hxmc/std
mkdir -p "$OUT"
what=${1:-all}

drivers() {
	local pre='function BenchmarkSuite(){} function Benchmark(){}'
	{ echo "$pre"; cat "$V8/richards.js"; echo 'for (var i=0;i<200;i++) runRichards(); console.log("ok");'; } > "$OUT/richards200.js"
	{ echo "$pre"; cat "$V8/deltablue.js"; echo 'for (var i=0;i<100;i++) deltaBlue(); console.log("ok");'; } > "$OUT/deltablue100.js"
	{ echo "$pre"; cat "$V8/crypto.js"; echo 'for (var i=0;i<3;i++){ encrypt(); decrypt(); } console.log("ok");'; } > "$OUT/crypto3.js"
}

# wall, peak RSS and --stats of one run
run() { python3 -I -c '
import sys,subprocess,resource,time
t=time.time();p=subprocess.run(sys.argv[1:],capture_output=True,text=True);w=time.time()-t
r=resource.getrusage(resource.RUSAGE_CHILDREN)
print("wall %.3fs rss %.1fMB %s" % (w, r.ru_maxrss/1024, (p.stderr.strip().splitlines() or [""])[-1]))' "$@"; }

baseline() {
	echo "== baseline: --stats per program (wall, peak RSS, compileMs, totalMs)"
	echo "" > "$OUT/empty.js"
	for f in "$ROOT"/apps/js/bench/programs/*.js "$OUT/empty.js"; do echo "$(basename "$f") $(run "$ROOT/bin/helder-js" --stats "$f")"; done
}

jit() {
	drivers
	for d in richards200 deltablue100 crypto3; do
		echo "== jit3 Tier 2 on $d"
		valgrind --tool=callgrind --callgrind-out-file="$OUT/cg.$d" "$ROOT/bin/helder-js-sym" "$OUT/$d.js" > /dev/null 2> "$OUT/cg.$d.log"
		grep "I   refs" "$OUT/cg.$d.log"
		callgrind_annotate --tree=calling --inclusive=yes "$OUT/cg.$d" | grep -A4 '\*  ???:F_helder_js_jit_SsaX64_compileAt \[' | grep -v '^--' || true
		callgrind_annotate --inclusive=yes "$OUT/cg.$d" | grep -E 'x64_Asm_finish \[|hx_apush_slow \[|hxmc_zero \[' || true
		"$ROOT/bin/helder-js" --dump-ssa "$OUT/$d.js" 2>&1 | grep -c '^    v\|^    TERM' | sed 's/^/SSA instructions after optimization: /'
		rm -f /tmp/perf-jit3-*.map
		"$ROOT/bin/helder-js" --jit-map "$OUT/$d.js" > /dev/null 2>&1
		python3 -I -c '
import sys,glob,collections
c=collections.Counter(); n=collections.Counter()
for l in open(glob.glob("/tmp/perf-jit3-*.map")[0]):
    a,s,name=l.split(None,2); t="T2" if "[T2]" in name else "T1"; c[t]+=int(s,16); n[t]+=1
print("code bytes: T2 %d in %d bodies, T1 %d in %d" % (c["T2"], n["T2"], c["T1"], n["T1"]))'
	done
}

hxmc() {
	echo "== hxmc native tier on Richards.hx (wall)"
	(cd "$HERE/richards" && HXMC_RUN=mir HXMC_MIR_TIER=native HXMC_MACRO_STATS=1 "$H/bin/hxmc/hxmc" -cp . --run Richards 20 2>&1 | grep 'native tier')
	echo "== hxmc Driver.compileFunc under callgrind (AOT of Richards.hx, optimizer on and off)"
	local sym=$OUT/hxmc-sym
	[ -x "$sym" ] || (cd "$H" && HXMC_SYMBOLS=1 bin/hxmc/hxmc "$sym" -cp haxe/src -cp hxmc/src -main hxmc.Main -D disable-parallelism -D hih_no_generators -cp bin/hxmc/std -D hxmc.gc-prefault --custom-target hxmc -D hxmc.target=linux-x86_64 > /dev/null 2>&1)
	for o in 1 0; do
		rm -rf "$OUT/hxcache$o" "$OUT"/cgh.$o.*; mkdir -p "$OUT/hxcache$o"
		(cd "$HERE/richards" && HXMC_CACHE=$OUT/hxcache$o HXMC_MODULE_CACHE=0 valgrind --tool=callgrind --fair-sched=yes --trace-children=yes --callgrind-out-file="$OUT/cgh.$o.%p" "$sym" "$OUT/rich-aot$o" -cp . -main Richards -cp "$H/bin/hxmc/std" --custom-target hxmc -D hxmc.target=linux-x86_64 -D hxmc.stats -D hxmc.opt=$o > "$OUT/cgh.$o.log" 2>&1)
		local big; big=$(ls -S "$OUT"/cgh.$o.[0-9]* | head -1)
		echo "-- opt=$o"; grep -E 'regalloc:|MIR value' "$OUT/cgh.$o.log"
		callgrind_annotate --tree=calling --inclusive=yes "$big" | grep -A12 '\*  ???:F_hxmc_Driver_compileFunc \[' | grep -v '^--' || true
	done
}

onedef() {
	echo "== one definition, two stages"
	(cd "$HERE/onedef" && "$H/bin/hxmc/hxmc" "$OUT/onedef" build.hxml -cp "$H/bin/hxmc/std" --custom-target hxmc -D hxmc.target=linux-x86_64 > /dev/null 2>&1)
	"$OUT/onedef"
}

case $what in
	baseline) baseline ;; jit) jit ;; hxmc) hxmc ;; onedef) onedef ;;
	all) baseline; jit; hxmc; onedef ;;
esac
