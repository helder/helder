import haxe.Timer;
import helder.app.os.*;
import helder.engine.ui.*;
import helder.app.ui.*;
import sys.FileSystem;
import sys.io.File;

using StringTools;

// A page of tests/pages in a real window, through the same input path as the
// system's (each event routed to the compositor first, then the window's):
// load to the first frame, laid out whole, then each phase of
// tests/perf/script.json a frame a step; per phase each frame's time (the
// step, the update, the paint, the GPU's: the frame waited on) with its
// style, layout and paint, collections and their longest pause, bytes
// allocated, RSS, and the flash check: frames that showed what has content
// as nothing (the compositor past its tiles, the page past its layout) or
// went back against a scroll's direction. One line `PERF {json}` at the end.
//   PerfWindow <tests/pages/name>   (HELDER_BACKGROUND=1; PERF_PHASES=wheel,resize: those alone)
class PerfWindow {
	static inline var STALL = 30.0;
	// (between phases: the program idle, as between a person's interactions, long enough for a glide to end and
	// the idle program's full collection, helder.app.os.App's)
	static inline var IDLE = 2.0;
	static var last = Timer.stamp();
	static var phaseName = "load";

	static function main() {
		var dir = FileSystem.absolutePath(Sys.args()[0]);
		var script:PerfScript.ScriptData = haxe.Json.parse(File.getContent(Sys.getEnv("PERF_SCRIPT") ?? "tests/perf/script.json"));
		var html = File.getContent('$dir/index.html');
		HtmlOpen.use();
		var w = new UiWindow({title: "PerfWindow", width: script.width, height: script.height});
		w.onFrame = () -> {};
		var o:Dynamic = @:privateAccess w.page.view.options;
		o.url = 'file://$dir/index.html';
		o.load = (u:String) -> {
			var f = local(u);
			f == null ? null : File.getContent(f);
		};
		o.image = (u:String) -> {
			var f = local(u);
			f == null ? null : try helder.web.image.Image.decode(File.getBytes(f)).toBitmap() catch (_:Dynamic) null;
		};
		// (the files decoded off the loop's thread, as a browser's are: ImageDecodes)
		o.imageLater = (u:String, done:Null<helder.core.Bitmap>->Void) -> {
			var f = local(u);
			f == null ? null : helder.engine.ui.box.ImageDecodes.start(File.getBytes(f), done);
		};
		o.font = (u:String) -> {
			var f = local(u);
			f == null ? null : File.getBytes(f);
		};
		sys.thread.Thread.create(() -> while (true) {
			Sys.sleep(0.5);
			if (Timer.stamp() - last > STALL) {
				Sys.println('PerfWindow: STALL: no frame for $STALL s in "$phaseName"');
				Sys.exit(2);
			}
		});
		var page = w.page, out:Dynamic = {page: haxe.io.Path.withoutDirectory(dir), scale: w.scale, phases: {}};
		var t0 = Timer.stamp(), gc0 = hxmc.GcStats.collections(), records0 = recordCount(), alloc0 = hxmc.GcStats.bytesAllocated();
		// (parsed once, its tree taken in whole, as a browser's parser builds the document it shows)
		var doc = page.document, parsed = helder.engine.dom.Dom.parse(html);
		// (its mode the parser's: quirks where it has no doctype)
		@:privateAccess doc.mode = parsed.mode;
		doc.documentElement.replaceWith(doc.adoptNode(parsed.documentElement));
		w.frame();
		out.load = ms(Timer.stamp() - t0);
		// (PERF_EARLY=1: the wheel and the trackpad at once, while it is laid out in part, then done)
		var early = Sys.getEnv("PERF_EARLY") == "1";
		// (laid out whole, as a browser's load is, by the slices a window's loop lays it out in, a frame drawn)
		last = Timer.stamp();
		if (!early) while (page.view.partial) {
			@:privateAccess page.slice();
			last = Timer.stamp();
		}
		// (its images decoded too, as a browser's load waits for them: ImageDecodes' posts taken)
		var loop = helder.core.async.Loop.current();
		if (!early) {
			loop.settle();
			loop.turn(0);
			page.update();
			@:privateAccess page.stale = true;
			w.frame();
		}
		out.loadWhole = ms(Timer.stamp() - t0);
		out.loadCollections = hxmc.GcStats.collections() - gc0;
		out.loadLongestPause = longest(records0);
		out.loadAllocatedMB = mb(hxmc.GcStats.bytesAllocated() - alloc0);
		out.height = Math.round(@:privateAccess page.docHeight);
		last = Timer.stamp();
		out.afterLoad = early ? {rssMB: rss()} : memory();
		last = Timer.stamp();
		var compositor:Dynamic = #if helder.soft null #else @:privateAccess w.compositor #end;
		var only = Sys.getEnv("PERF_PHASES"), phases = [for (p in (early ? PerfScript.early(script, w) : PerfScript.phases(script, w))) if (only == null || only.split(",").contains(p.name)) p], p = 0, k = -1, rssPeak = out.afterLoad.rssMB;
		var cur:Null<Phase> = null, idleUntil = 0.0, rastered = 0;
		App.run(() -> {
			last = Timer.stamp();
			if (k < 0) {
				// (between phases, untimed: the last one's end, a second's idle (a person's pause: what the program
				// does when idle, its full collection, not in a phase), the next one's setup)
				if (cur != null) {
					var r = rss();
					if (r > rssPeak) rssPeak = r;
					var res:Dynamic = cur.result(r, compositor);
					// (the tiles the renderer keeps, MB, and those it drew in the phase: what a layer's tiles cost)
					#if !helder.soft
					res.tileMB = mb(@:privateAccess w.renderer.tileBytes);
					res.tilesDrawn = @:privateAccess w.renderer.rastered - rastered;
					#end
					Reflect.setField(out.phases, cur.name, res);
					cur = null;
					idleUntil = Timer.stamp() + (early ? 0 : IDLE);
				}
				if (Timer.stamp() < idleUntil) return;
				if (p == phases.length) {
					out.rssPeakMB = rssPeak;
					out.afterInteraction = memory();
					Sys.println("PERF " + haxe.Json.stringify(out));
					Sys.exit(0);
				}
				cur = phases[p++];
				phaseName = cur.name;
				if (!cur.setup()) {
					cur = null;
					return;
				}
				cur.begin(compositor);
				#if !helder.soft rastered = @:privateAccess w.renderer.rastered; #end
				k = 0;
				return;
			}
			cur.start(Timer.stamp());
			if (page.view.partial) cur.partial++;
			var st = page.stats, r0 = st.restyleMs, l0 = st.layoutMs, p0 = st.paintMs, y0 = page.scrollY, t = Timer.stamp(), c0 = Cpu.ms();
			cur.steps[k](k);
			if (cur.busy > 0) Sys.sleep(cur.busy / 1000);
			w.frame();
			var dt = (Timer.stamp() - t) * 1000;
			cur.frame(dt, Cpu.ms() - c0, st.restyleMs - r0, st.layoutMs - l0, st.paintMs - p0);
			// (the flash check, the page's side: an offset back against the phase's direction, what is seen not laid out)
			// (not at an edge: a trackpad's stretch there comes back, as it should)
			var max = @:privateAccess page.docHeight - page.height;
			if (cur.down && page.scrollY < y0 - 0.5 && y0 < max - 1 && page.scrollY > 0) cur.back++;
			if (page.view.unlaid(page.scrollY, page.scrollY + page.height)) cur.unlaid++;
			if (++k == cur.steps.length) k = -1;
		}, e -> if (e.window == w.window) w.handle(e));
	}

	// (a file:// URL in the page's folder: its path; others are not loaded, offline)
	static function local(u:String):Null<String> {
		if (!u.startsWith("file://")) return null;
		var f = StringTools.urlDecode(u.substr(7).split("?")[0].split("#")[0]);
		return FileSystem.exists(f) && !FileSystem.isDirectory(f) ? f : null;
	}

	public static function recordCount():Int {
		var r = hxmc.GcStats.records();
		return r.length == 0 ? 0 : r[r.length - 1].index + 1;
	}

	// (the longest pause since record `since`, ms)
	public static function longest(since:Int):Float {
		var m = 0.0;
		for (r in hxmc.GcStats.records(since)) m = Math.max(m, r.end - r.start);
		return ms(m);
	}

	// (the RSS before a full collection, the live heap after it, the RSS after, MB)
	static function memory():Dynamic {
		var before = rss();
		hxmc.NativeGc.collect(true);
		return {rssMB: before, liveMB: mb(hxmc.GcStats.liveBytes()), rssCollectedMB: rss()};
	}

	public static function rss():Float {
		var p = new sys.io.Process("ps", ["-o", "rss=", "-p", Std.string(Pid.getpid())]);
		var v = Std.parseFloat(StringTools.trim(p.stdout.readAll().toString()));
		p.close();
		return Math.round(v / 1024);
	}

	public static function ms(s:Float):Float
		return Math.round(s * 10000) / 10;

	public static function mb(b:Float):Float
		return Math.round(b / 104857.6) / 10;
}

@:hxmc.c @:hxmc.lib("/usr/lib/libSystem.B.dylib") private extern class Pid {
	static function getpid():Int;
	static function clock_gettime_nsec_np(clock:Int):haxe.Int64;
}

// (the calling thread's CPU time, ms: CLOCK_THREAD_CPUTIME_ID, 16 on macOS)
class Cpu {
	public static function ms():Float
		return haxe.Int64.toInt(Pid.clock_gettime_nsec_np(16) / 1000) / 1000;
}
