package lanes;

import lanes.Tools.*;

class Perf {
	// (on demand and nightly, not in the per-push gate: PERF_PAGES, PERF_RUNS, PERF_LOW=1, PERF_CHROME=0; tests/perf/README.md)
	public static final LANES:Array<Lane> = [
		{name: "perf", about: "tests/pages in a real window, helder against Chromium: load, scroll, thumb, hover, resize, typing; frames, pauses, memory, blank frames against tests/perf/budgets.json", run: perf}
	];

	static function perf() {
		var b = 'bin/perf/$GFX_TARGET/PerfWindow';
		native(b, cps(["src", "tests/perf"]).concat(["-main", "PerfWindow"]), GFX_TARGET);
		run(NODE, ["tests/perf/perf.mjs", exePath(b, GFX_TARGET)]);
	}
}
