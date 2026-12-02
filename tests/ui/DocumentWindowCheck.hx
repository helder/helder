import haxe.Timer;
import helder.app.os.*;
import helder.engine.ui.*;
import helder.app.ui.*;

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
	static var loaded = 1.0;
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
		window = w;
		var page = w.page, stats = page.stats, t0 = Timer.stamp(), gc0 = hxmc.GcStats.collections(), major0 = hxmc.GcStats.majorCollections();
		page.document.documentElement.innerHTML = helder.engine.dom.Dom.parse(html).documentElement.innerHTML;
		var inserted = Timer.stamp() - t0;
		w.frame();
		var load = Timer.stamp() - t0;
		Sys.println('DocumentWindowCheck: load to the first frame ${ms(load)} ms (insert ${ms(inserted)}, style ${Math.round(stats.restyleMs)}, layout ${Math.round(stats.layoutMs)}, paint ${Math.round(stats.paintMs)}), height ${Math.round(@:privateAccess page.docHeight)} px');
		// (main's "after load": laid out whole, here by the slices a window's loop lays it out in, a frame drawn,
		// before any step)
		if (Sys.getEnv("DOCUMENT_MEMORY") != null) {
			while (page.view.partial) @:privateAccess page.slice();
			if (Sys.getEnv("DOCUMENT_TRACE") != null) memory("laid out whole, no frame drawn");
			@:privateAccess page.stale = true;
			w.frame();
			Sys.println('DocumentWindowCheck: collections loading: ${hxmc.GcStats.collections() - gc0} (${hxmc.GcStats.majorCollections() - major0} major), ${Math.round(hxmc.GcStats.totalPause() * 1000)} ms paused, the longest ${Math.round(hxmc.GcStats.maxPause() * 1000)} ms');
			loaded = memory("after load");
		}
		var steps:Array<{kind:String, run:Void->Void}> = [];
		// (scrolled through the whole of it, a frame each, as the loop runs a window's: as a thumb dragged down the
		// track, then jumps; RSS sampled)
		if (Sys.getEnv("DOCUMENT_SCROLL") != null) {
			var most = 0.0, gc1 = 0, major1 = 0, pause1 = 0.0, allocAt = 0.0, layoutAt = 0.0, paintAt = 0.0, paintsAt = 0;
			steps.push({kind: "", run: () -> {
				gc1 = hxmc.GcStats.collections();
				major1 = hxmc.GcStats.majorCollections();
				pause1 = hxmc.GcStats.totalPause();
			}});
			for (k in 0...600) steps.push({kind: "", run: () -> {
				var h = @:privateAccess page.docHeight - 768;
				page.scrollTo(0, k < 300 ? h * k / 300 : (k * 104729.0) % h);
				if (k % 30 == 29) {
					var r = rss();
					most = Math.max(most, r);
					if (Sys.getEnv("DOCUMENT_TRACE") != null) Sys.println('DocumentWindowCheck: scroll $k: RSS ${Math.round(r)} MB, heap ${Math.round(hxmc.GcStats.liveBytes() / 1048576)} MB uncollected, ${hxmc.GcStats.collections()} collections (${hxmc.GcStats.majorCollections()} major), allocated ${Math.round((hxmc.GcStats.bytesAllocated() - allocAt) / 1048576)} MB in 30 frames, layout ${Math.round((page.stats.layoutBytes - layoutAt) / 1048576)}, paint ${Math.round((page.stats.paintBytes - paintAt) / 1048576)}, paints ${page.stats.paints - paintsAt}');
					allocAt = hxmc.GcStats.bytesAllocated();
					layoutAt = page.stats.layoutBytes;
					paintAt = page.stats.paintBytes;
					paintsAt = page.stats.paints;
				}
			}});
			steps.push({kind: "", run: () -> {
				Sys.println('DocumentWindowCheck: scrolled through it, 600 frames: RSS ${Math.round(most)} MB the most, ${Math.round(most / loaded * 100) / 100} times RSS after load, ${hxmc.GcStats.collections() - gc1} collections (${hxmc.GcStats.majorCollections() - major1} major, ${Math.round((hxmc.GcStats.totalPause() - pause1) * 1000)} ms paused, the longest pause yet ${Math.round(hxmc.GcStats.maxPause() * 1000)} ms)');
				memory("after the scroll");
			}});
		}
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
	static function memory(when:String):Float {
		var before = rss();
		hxmc.NativeGc.collect(true);
		var heap = hxmc.GcStats.liveBytes() / 1048576;
		Sys.println('DocumentWindowCheck: memory $when: RSS ${Math.round(before)} MB before a full collection, live heap ${Math.round(heap)} MB after it, RSS ${Math.round(rss())} MB after (SVG images ${Math.round(@:privateAccess helder.engine.ui.box.SvgImages.bytes / 1048576)} MB, ${@:privateAccess helder.engine.ui.box.SvgImages.kept.length} kept; compositor frames ${frames()})');
		return before;
	}

	// (the compositor's two frames: their quads, the bytes they hold)
	static var window:Null<UiWindow> = null;

	static function frames():String {
		#if helder.soft
		return "none: drawn on the CPU";
		#else
		var c:Dynamic = window == null ? null : @:privateAccess window.compositor;
		if (c == null) return "none";
		var fs:Array<helder.engine.ui.layers.CompositeFrame> = @:privateAccess c.frames;
		var at = window.renderer.atlas;
		return [for (f in fs) @:privateAccess '${f.batch.count} quads, ${Math.round(f.batch.bytes.length / 1048576)} MB'].join("; ")
			+ @:privateAccess '; glyph atlas ${at.width}x${at.height}, ${Math.round((at.pixels.length + at.back.length + at.sharp.length) / 1048576)} MB';
		#end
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
