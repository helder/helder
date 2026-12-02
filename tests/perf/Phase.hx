// (a phase: its steps, a frame each; its setup (false: not on this page); whether it only scrolls down)
class Phase {
	public final name:String;
	public final steps:Array<Int->Void>;
	public final setup:Void->Bool;
	public final down:Bool;
	public var back = 0;
	// (ms the program sleeps a frame, after the step, before it draws: busy)
	public var busy = 0.0;
	public var unlaid = 0;
	// (frames drawn while the page was laid out in part: a long one's idle steps not done)
	public var partial = 0;
	final times:Array<Float> = [];
	// (each frame's start: the time between two, what the loop did between them too, its idle steps)
	final starts:Array<Float> = [];
	final cpu:Array<Float> = [];
	var style = 0.0;
	var layout = 0.0;
	var paint = 0.0;
	var gc0 = 0;
	var major0 = 0;
	var pause0 = 0.0;
	var records0 = 0;
	var alloc0 = 0.0;
	var main0 = 0.0;
	var composited0 = 0;
	var uncovered0 = 0;

	public function new(name, steps, setup, down) {
		this.name = name;
		this.steps = steps;
		this.setup = setup;
		this.down = down;
	}

	public function begin(c:Dynamic) {
		gc0 = hxmc.GcStats.collections();
		major0 = hxmc.GcStats.majorCollections();
		pause0 = hxmc.GcStats.totalPause();
		records0 = PerfWindow.recordCount();
		alloc0 = hxmc.GcStats.bytesAllocated();
		main0 = hxmc.GcStats.threadBytesAllocated();
		if (c != null) {
			composited0 = c.count;
			uncovered0 = c.uncovered;
		}
	}

	public function start(t:Float)
		starts.push(t);

	public function frame(ms:Float, c:Float, s:Float, l:Float, p:Float) {
		times.push(ms);
		cpu.push(c);
		style += s;
		layout += l;
		paint += p;
	}

	public function result(rss:Float, c:Dynamic):Dynamic {
		var t = times.copy(), u = cpu.copy(), n = times.length;
		t.sort(Reflect.compare);
		u.sort(Reflect.compare);
		inline function at(a:Array<Float>, q:Float) return r1(a[Std.int(Math.min(n - 1, Math.floor(q * n)))]);
		var total = Lambda.fold(cpu, (a, b) -> a + b, 0.0);
		var gaps = [for (i in 1...starts.length) (starts[i] - starts[i - 1]) * 1000];
		gaps.sort(Reflect.compare);
		inline function gap(q:Float) return gaps.length == 0 ? 0 : r1(gaps[Std.int(Math.min(gaps.length - 1, Math.floor(q * gaps.length)))]);
		return {
			frames: n,
			p50: at(t, 0.5),
			p95: at(t, 0.95),
			max: r1(t[n - 1]),
			// (frames past a 60 Hz display's period and a half: a frame missed)
			dropped: Lambda.count(times, v -> v > 25),
			cpu: r2(total / n),
			cpu50: at(u, 0.5),
			cpu95: at(u, 0.95),
			cpuMax: r1(u[n - 1]),
			style: r2(style / n),
			layout: r2(layout / n),
			paint: r2(paint / n),
			rest: r2((total - style - layout - paint) / n),
			collections: hxmc.GcStats.collections() - gc0,
			major: hxmc.GcStats.majorCollections() - major0,
			paused: PerfWindow.ms(hxmc.GcStats.totalPause() - pause0),
			longestPause: PerfWindow.longest(records0),
			allocatedMB: PerfWindow.mb(hxmc.GcStats.bytesAllocated() - alloc0),
			// (the program's own thread's: the others' count their buffers whole in allocatedMB, the compositor's)
			mainMB: PerfWindow.mb(hxmc.GcStats.threadBytesAllocated() - main0),
			rssMB: rss,
			composited: c == null ? 0 : c.count - composited0,
			blank: c == null ? 0 : c.uncovered - uncovered0,
			unlaid: unlaid,
			back: back,
			gap95: gap(0.95),
			gapMax: gap(1),
			partial: partial
		};
	}

	static function r1(v:Float):Float
		return Math.round(v * 10) / 10;

	static function r2(v:Float):Float
		return Math.round(v * 100) / 100;
}
