import haxe.Timer;
import haxe.io.Bytes;
import helder.dom.Dom;
import helder.dom.Document;
import helder.ui.*;
import helder.ui.box.DocumentNode;

using StringTools;

// helder's CSS engine live in a helder.ui window (DocumentNode) on long
// documents, natively, each frame drawn by the GPU renderer offscreen and
// read back (DrawFrame: the GPU waited for), the least and the median of
// runs (bench document):
//
//   DocumentBench doc <page.html> [sheets.json] [name]
//                                            a page in a scroller: loaded to its first frame,
//                                            scrolled through, its links hovered, resized
//
// Each frame: its update (what the engine's restyle, layout run in) and
// its draw (Ui.paint: what the engine paints recorded, the renderer's work,
// the GPU's, read back); the engine's own work apart (DocumentNode.stats:
// restyle, layout, paint recording); GC bytes a frame; the live heap the
// page holds. JSON lines on stdout, tests/bench/document.mjs makes the tables.
class DocumentBench {
	static final RUNS = Std.parseInt(Sys.getEnv("RUNS") ?? "3") ?? 3;
	static var frame:Null<DrawFrame> = null;
	static var pixels:Null<Bytes> = null;
	static var screen = "";
	static var variant = "";

	static function main() {
		var args = Sys.args();
		Clock.tick(0);
		if (args[0] != "doc" || args.length < 2) {
			Sys.println("DocumentBench doc <page.html> [sheets.json] [name]");
			Sys.exit(2);
		}
		document(args[1], args.length > 2 ? args[2] : null, args.length > 3 ? args[3] : haxe.io.Path.withoutExtension(haxe.io.Path.withoutDirectory(args[1])));
	}

	// ---- the frame

	static function draw(ui:Ui) {
		// (one target as large as the largest window: a resize draws into it as a window's swap chain keeps its size)
		if (frame == null || frame.width < Std.int(ui.width) || frame.height < Std.int(ui.height)) {
			if (frame != null) frame.dispose();
			frame = new DrawFrame(Std.int(Math.max(ui.width, 1024)), Std.int(Math.max(ui.height, 768)));
			pixels = Bytes.alloc(frame.width * frame.height * 4);
		}
		frame.draw(ui, pixels);
	}

	// (a frame: the clock on, the update, the draw; its times and the engine's)
	static function step(ui:Ui, doc:Null<DocumentNode>):Array<Float> {
		Clock.tick(Clock.now + 1 / 60);
		var e0 = engine(doc);
		var t0 = Timer.stamp();
		ui.update();
		var t1 = Timer.stamp();
		draw(ui);
		var t2 = Timer.stamp();
		var e1 = engine(doc);
		return [(t1 - t0) * 1000, (t2 - t1) * 1000, e1[0] - e0[0], e1[1] - e0[1], e1[2] - e0[2]];
	}

	static function engine(doc:Null<DocumentNode>):Array<Float>
		return doc != null ? [doc.stats.restyleMs, doc.stats.layoutMs, doc.stats.paintMs] : [0, 0, 0];

	// (n frames, each after act(i): their times, GC bytes; a JSON line)
	static function run(op:String, ui:Ui, doc:Null<DocumentNode>, n:Int, act:Int->Void, ?extra:Dynamic) {
		var totals = [], updates = [], draws = [], styles = [], layouts = [], paints = [], bytes = [];
		var gc0 = GcStats.collections();
		for (i in 0...n) {
			var b0 = GcStats.bytes(), t0 = Timer.stamp();
			act(i);
			var a = (Timer.stamp() - t0) * 1000;
			var s = step(ui, doc);
			bytes.push(GcStats.bytes() - b0);
			totals.push(a + s[0] + s[1]);
			updates.push(a + s[0]);
			draws.push(s[1]);
			styles.push(s[2]);
			layouts.push(s[3]);
			paints.push(s[4]);
		}
		report(op, totals, updates, draws, styles, layouts, paints, bytes, GcStats.collections() - gc0, extra);
	}

	static function report(op:String, totals:Array<Float>, updates:Array<Float>, draws:Array<Float>, styles:Array<Float>, layouts:Array<Float>,
			paints:Array<Float>, bytes:Array<Float>, gcs:Int, ?extra:Dynamic) {
		var o:Dynamic = {
			screen: screen,
			variant: variant,
			op: op,
			frames: totals.length,
			median: med(totals),
			min: min(totals),
			p95: pct(totals, 0.95),
			max: pct(totals, 1),
			update: med(updates),
			draw: med(draws),
			style: med(styles),
			layout: med(layouts),
			paint: med(paints),
			engine: med([for (k in 0...styles.length) styles[k] + layouts[k] + paints[k]]),
			gcBytes: med(bytes),
			gcs: gcs
		};
		if (extra != null) for (f in Reflect.fields(extra)) Reflect.setField(o, f, Reflect.field(extra, f));
		Sys.println(haxe.Json.stringify(o));
	}

	static function med(a:Array<Float>):Float
		return pct(a, 0.5);

	static function min(a:Array<Float>):Float {
		var m = Math.POSITIVE_INFINITY;
		for (v in a) if (v < m) m = v;
		return round(m);
	}

	static function pct(a:Array<Float>, p:Float):Float {
		if (a.length == 0) return 0;
		var s = a.copy();
		s.sort(Reflect.compare);
		return round(s[Std.int(Math.min(s.length - 1, Math.floor(p * (s.length - 1) + 0.5)))]);
	}

	static inline function round(v:Float):Float
		return Math.round(v * 1000) / 1000;

	// (the heap's live bytes after a full collection)
	static function live():Float {
		#if (target.name == "hxmc")
		hxmc.NativeGc.collect(true);
		return hxmc.GcStats.liveBytes();
		#else
		return 0;
		#end
	}

	// (a first frame, made RUNS times: the least and the median, the heap it holds; the last kept)
	static function first<T>(op:String, make:Void->{ui:Ui, doc:Null<DocumentNode>, keep:T}):{ui:Ui, doc:Null<DocumentNode>, keep:T} {
		var times = [], updates = [], draws = [], styles = [], layouts = [], paints = [], bytes = [];
		var made = null, heap = 0.0;
		for (_ in 0...RUNS) {
			made = null;
			var h0 = live();
			var b0 = GcStats.bytes(), t0 = Timer.stamp();
			made = make();
			var a = (Timer.stamp() - t0) * 1000;
			var s = step(made.ui, made.doc);
			bytes.push(GcStats.bytes() - b0);
			times.push(a + s[0] + s[1]);
			updates.push(a + s[0]);
			draws.push(s[1]);
			var e = engine(made.doc);
			styles.push(e[0]);
			layouts.push(e[1]);
			paints.push(e[2]);
			heap = live() - h0;
		}
		report(op, times, updates, draws, styles, layouts, paints, bytes, 0, {heap: Math.round(heap)});
		return made;
	}

	static function next(n:helder.dom.Node):Null<helder.dom.Node> {
		if (n.firstChild != null) return n.firstChild;
		while (n != null) {
			if (n.nextSibling != null) return n.nextSibling;
			n = n.parentNode;
		}
		return null;
	}

	// ---- documents

	static function document(path:String, sheetsPath:Null<String>, name:String) {
		screen = name;
		variant = "engine";
		var html = sys.io.File.getContent(path);
		var files:haxe.DynamicAccess<String> = sheetsPath == null ? {} : haxe.Json.parse(sys.io.File.getContent(sheetsPath));
		var canonical = ~/<link[^>]*rel="?canonical"?[^>]*href="([^"]+)"/;
		var url = canonical.match(html) ? canonical.matched(1) : 'file://$path';
		var load = (u:String) -> files.exists(u) ? sys.io.File.getContent(files[u]) : null;
		var w = 1024, h = 768;
		page(html, url, load, w, h, null);
	}

	static function page(html:String, url:String, load:String->Null<String>, w:Int, h:Int, image:Null<String->Null<helder.canvas.Bitmap>>) {
		var parse = 0.0;
		function make():{ui:Ui, doc:Null<DocumentNode>, keep:Node} {
			var ui = new Ui(new EngineText(), w, h);
			var t0 = Timer.stamp();
			var d = Dom.parse(html);
			parse = (Timer.stamp() - t0) * 1000;
			var node = DocumentNode.html(d, {url: url, load: load, image: image});
			var sc = new Node("scroll");
			sc.style = Style.of({overflow: Scroll, flexGrow: 1, minHeight: 0});
			sc.append(node);
			ui.root.append(sc);
			return {ui: ui, doc: node, keep: sc};
		}
		var made = first("load to the first frame", make);
		var ui = made.ui, doc = made.doc, sc = made.keep;
		var v = doc.view;
		Sys.println(haxe.Json.stringify({
			screen: screen,
			parse: round(parse),
			elements: count(v.document),
			boxes: v.tree.count,
			fragments: v.fragments.count,
			height: Math.round(doc.height)
		}));
		// (down 100 px a frame for 300 frames, then back and forth over what was recorded)
		// (the pointer over the page as it scrolls, as a person's is: what is under it changes)
		ui.pointerMove(500, 400);
		step(ui, doc);
		var p0 = doc.stats.paints, pm0 = doc.stats.paintMs;
		run("scroll, 100 px a frame", ui, doc, Std.parseInt(Sys.getEnv("SCROLLS") ?? "300"), i -> ui.wheel(500, 400, 0, 100));
		Sys.println(haxe.Json.stringify({screen: screen, scrollPaints: doc.stats.paints - p0, scrollPaintMs: round(doc.stats.paintMs - pm0), restyles: doc.stats.restyles}));
		if (Sys.getEnv("ONLY_SCROLL") != null) return;
		run("scroll back and forth 40 px", ui, doc, 120, i -> ui.wheel(500, 400, 0, i % 20 < 10 ? 40 : -40));
		run("jump 20,000 px", ui, doc, 30, i -> ui.scrollTo(sc, 0, (sc.scrollY + 20000) % Math.max(1, doc.height - h)));
		ui.scrollTo(sc, 0, 0);
		step(ui, doc);
		// (the links in view hovered in turn: each a restyle and a repaint)
		var links = [];
		var f = v.fragments;
		for (id in 0...f.count) {
			var n = helder.ui.box.BoxTree.nodeOf(f.box(id));
			if (n == null || n.nodeType != helder.dom.Node.TEXT_NODE || n.parentNode == null || n.parentNode.nodeName != "A") continue;
			var p = f.absolute(id);
			if (p.y > 20 && p.y < h - 40 && f.width(id) > 4) links.push([p.x + 2, p.y + f.height(id) / 2]);
			if (links.length >= 12) break;
		}
		var r0 = doc.stats.rasters;
		if (links.length > 0) run("hover links", ui, doc, Std.parseInt(Sys.getEnv("HOVERS") ?? "120"), i -> ui.pointerMove(links[i % links.length][0], links[i % links.length][1]), {links: links.length});
		Sys.println(haxe.Json.stringify({screen: screen, rastersPerHover: (doc.stats.rasters - r0) / 120}));
		ui.pointerMove(w - 5, h - 5);
		step(ui, doc);
		run("resize 1024 ↔ 900 wide", ui, doc, 20, i -> ui.resize(i % 2 == 0 ? 900 : 1024, h));
		ui.resize(w, h);
		step(ui, doc);
		Sys.println(haxe.Json.stringify({screen: screen, heapAfter: Math.round(live()), fragmentsAfter: v.fragments.count}));
	}

	static function count(d:Document):Int {
		var n:Null<helder.dom.Node> = d.documentElement, k = 0;
		while (n != null) {
			if (n.nodeType == helder.dom.Node.ELEMENT_NODE) k++;
			n = next(n);
		}
		return k;
	}
}

