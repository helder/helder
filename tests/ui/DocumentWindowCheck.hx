import haxe.Timer;
import helder.os.*;
import helder.ui.*;

// A long document in a real window (Page, the open world's cascade with the
// page's own sheets), each step's frame timed whole: the step, the update, the
// paint and the GPU's work (the frame waited on). Load to the first frame,
// scroll 100 px, links hovered, the window resized a step a frame (1024 →
// 688 → 1024), against tests/bench/results/document.md's budgets. A
// watchdog thread tells a stall: no frame for STALL s; it prints the step and
// keeps the process a while (sample it), then fails.
//   DocumentWindowCheck <page.html> [sheets.json]   (HELDER_BACKGROUND=1)
class DocumentWindowCheck {
	static inline var STALL = 3.0;
	static var last = Timer.stamp();
	static var stepName = "load";

	static function main() {
		var a = Sys.args();
		var html = sys.io.File.getContent(a[0]);
		var files:haxe.DynamicAccess<String> = a.length > 1 ? haxe.Json.parse(sys.io.File.getContent(a[1])) : {};
		HtmlOpen.use();
		var w = new UiWindow({title: "DocumentWindowCheck", width: 1024, height: 768});
		w.onFrame = () -> {};
		@:privateAccess {
			var o = w.page.options;
			o.url = files["#page"] ?? "file://" + a[0];
			o.load = u -> files.exists(u) ? sys.io.File.getContent(files[u]) : null;
		}
		sys.thread.Thread.create(() -> while (true) {
			Sys.sleep(0.5);
			var since = Timer.stamp() - last;
			if (since > STALL) {
				Sys.println('DocumentWindowCheck: STALL: no frame for ${Math.round(since * 10) / 10} s at "$stepName"; sample it');
				Sys.sleep(30);
				Sys.exit(2);
			}
		});
		var page = w.page, stats = page.stats, t0 = Timer.stamp();
		page.document.documentElement.innerHTML = helder.dom.Dom.parse(html).documentElement.innerHTML;
		var inserted = Timer.stamp() - t0;
		w.frame();
		var load = Timer.stamp() - t0;
		Sys.println('DocumentWindowCheck: load to the first frame ${ms(load)} ms (insert ${ms(inserted)}, style ${Math.round(stats.restyleMs)}, layout ${Math.round(stats.layoutMs)}, paint ${Math.round(stats.paintMs)}), height ${Math.round(@:privateAccess page.docHeight)} px');
		// (main's "after load": laid out whole, a frame drawn, before any step)
		if (Sys.getEnv("DOCUMENT_MEMORY") != null) {
			page.view.finish();
			@:privateAccess page.stale = true;
			w.frame();
			memory("after load");
		}
		var steps:Array<{kind:String, run:Void->Void}> = [];
		for (i in 0...30) steps.push({kind: "scroll 100 px", run: () -> page.scrollTo(0, page.scrollY + 100)});
		var links:Array<Array<Float>> = [];
		steps.push({kind: "", run: () -> links = visible(page)});
		for (i in 0...30) steps.push({kind: "hover links", run: () -> {
			var r = links.length == 0 ? [400.0, 300, 1, 1] : links[i % links.length];
			page.pointerMove(r[0] + r[2] / 2, r[1] + r[3] / 2);
		}});
		steps.push({kind: "", run: () -> page.scrollTo(0, 400000)});
		for (i in 0...25) {
			var width = 1024 - (i < 12 ? i : 24 - i) * 28;
			steps.push({kind: "resize", run: () -> w.window.resize(width, 768)});
		}
		var times = new Map<String, Array<Float>>(), engine = new Map<String, Array<Float>>(), k = 0, first = new Map<String, Float>();
		var idle = -1.0;
		App.run(() -> {
			last = Timer.stamp();
			// (no frames drawn after the steps: laid out to its end all the same, between the loop's turns)
			if (k == steps.length) {
				if (idle < 0) idle = last;
				if (page.view.partial && last - idle < 30) return;
				Sys.println('DocumentWindowCheck: ${page.view.partial ? "not laid out whole in 30 s without frames" : "laid out whole without frames in " + ms(last - idle) + " ms"}, height ${Math.round(@:privateAccess page.docHeight)} px');
				memory("laid out whole");
				report(times, engine, first, page.view.partial);
				return;
			}
			var s = steps[k++], t = Timer.stamp(), st = page.stats;
			var r0 = st.restyleMs, l0 = st.layoutMs, p0 = st.paintMs, g0 = hxmc.GcStats.totalPause();
			stepName = s.kind;
			s.run();
			w.frame();
			var t = (Timer.stamp() - t) * 1000;
			if (s.kind == "") return;
			if (t > 100)
				Sys.println('DocumentWindowCheck: slow: ${s.kind} ${k}: ${Math.round(t)} ms (style ${Math.round(st.restyleMs - r0)}, layout ${Math.round(st.layoutMs - l0)}, paint ${Math.round(st.paintMs - p0)}, GC ${Math.round((hxmc.GcStats.totalPause() - g0) * 1000)}, redo ${st.lastRedo})');
			if (!times.exists(s.kind)) {
				times.set(s.kind, []);
				engine.set(s.kind, []);
				first.set(s.kind, t);
			} else {
				times[s.kind].push(t);
				engine[s.kind].push(st.restyleMs - r0 + st.layoutMs - l0 + st.paintMs - p0);
			}
		}, e -> if (e.window == w.window) w.handle(e));
	}

	// (budgets, ms: main's frames for the HTML Standard (document.md), a frame's slack added)
	static final BUDGETS = ["scroll 100 px" => 16.0, "hover links" => 33.0, "resize" => 60.0];

	static function report(times:Map<String, Array<Float>>, engine:Map<String, Array<Float>>, first:Map<String, Float>, partial:Bool) {
		var failed = partial;
		for (kind in ["scroll 100 px", "hover links", "resize"]) {
			var t = times[kind], e = engine[kind];
			t.sort(Reflect.compare);
			e.sort(Reflect.compare);
			var median = t[t.length >> 1], over = median > BUDGETS[kind];
			if (over) failed = true;
			Sys.println('DocumentWindowCheck: $kind: median ${ms(median / 1000)} ms (the engine ${ms(e[e.length >> 1] / 1000)}), worst ${ms(t[t.length - 1] / 1000)}, first ${ms(first[kind] / 1000)}' + (over ? ' OVER ${BUDGETS[kind]}' : ""));
		}
		Sys.exit(failed ? 1 : 0);
	}

	// (points over links in the viewport, as the page hits them)
	static function visible(page:Page):Array<Array<Float>> {
		var out = [], y = 4.0;
		while (y < page.height && out.length < 60) {
			var x = 4.0;
			while (x < page.width) {
				var h = page.view.hit(x + page.scrollX, y + page.scrollY);
				var n = h == null ? null : h.node;
				while (n != null && n.nodeName != "A") n = n.parentNode;
				if (n != null) {
					out.push([x, y, 0, 0]);
					break;
				}
				x += 24;
			}
			y += 12;
		}
		return out;
	}

	// (main's: the process's RSS before a full collection, the live heap after it, the RSS after)
	static function memory(when:String) {
		var before = rss();
		hxmc.NativeGc.collect(true);
		var heap = hxmc.GcStats.liveBytes() / 1048576;
		Sys.println('DocumentWindowCheck: memory $when: RSS ${Math.round(before)} MB before a full collection, live heap ${Math.round(heap)} MB after it, RSS ${Math.round(rss())} MB after');
	}

	static function rss():Float {
		var p = new sys.io.Process("ps", ["-o", "rss=", "-p", Std.string(Pid.getpid())]);
		var v = Std.parseFloat(StringTools.trim(p.stdout.readAll().toString()));
		p.close();
		return v / 1024;
	}

	static function ms(s:Float):Float
		return Math.round(s * 10000) / 10;
}

@:hxmc.c @:hxmc.lib("/usr/lib/libSystem.B.dylib") private extern class Pid {
	static function getpid():Int;
}
