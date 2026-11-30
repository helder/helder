import haxe.Timer;
import helder.css.CssModule;
import helder.ui.*;
import helder.ui.box.DocumentNode;
import helder.view.Render;
import helder.view.graph.Graph.*;
import helder.view.graph.Signal;
import helder.view.Flow.*;

// A document of plain divs styled by a CSS module, in a window's document
// (Ui.document: helder.ui nodes, HtmlNodes; built with -D divs.open, the
// cascade's, HtmlOpen), drawn offscreen by the GPU and read back
// (DrawFrame): the speed bar's bench (ENGINE.md item 3), each operation a
// JSON line:
//
//   DivBench [rows (1000)]
//
// load to the first frame, one row's text changed, rows hovered, 1,000
// rows added, scrolled, resized; per frame its update and draw, the
// engine's restyle, layout and paint recording, what the paint recorded
// against what it kept (PaintSpans; the cascade's only), GC bytes; the live
// heap.
class DivBench implements helder.view.Markup {
	static final s = CssModule.load("rows.module.css");
	static var frame:Null<DrawFrame> = null;

	static function main() {
		#if divs.open
		HtmlOpen.use();
		#end
		var n = Std.parseInt(Sys.args()[0] ?? "1000") ?? 1000;
		Clock.tick(0);
		// (LOADS=k: k loads alone, each its own window: what a profiler samples)
		var loads = Std.parseInt(Sys.getEnv("LOADS") ?? "") ?? 0;
		if (loads > 0) {
			for (_ in 0...loads) {
				var ui = new Ui(new EngineText(), 800, 600);
				Render.render(view(signal([for (i in 0...n) new Row(i)])), (cast ui.document.body : helder.dom.Element));
				ui.update();
			}
			return;
		}
		var rows:Signal<Array<Row>> = signal([for (i in 0...n) new Row(i)]);
		var h0 = live(), t0 = Timer.stamp(), m0 = allocated();
		var ui = new Ui(new EngineText(), 800, 600);
		Render.render(view(rows), (cast ui.document.body : helder.dom.Element));
		var a = (Timer.stamp() - t0) * 1000, m1 = allocated();
		var f = step(ui);
		var node = engine(ui);
		report("load to the first frame", [a + f.update + f.draw], [f], {heap: Math.round(live() - h0), mountKB: Math.round((m1 - m0) / 1024),
			layoutKB: node == null ? 0 : Math.round(node.stats.layoutBytes / 1024)});
		run("a row's text changed", ui, 60, i -> rows.peek()[i % n].label(i % 2 == 0 ? 'Changed $i' : 'Task $i'));
		check("a row's text shown", ui.document.body.textContent.indexOf("Changed 58") >= 0);
		run("rows hovered", ui, 60, i -> ui.pointerMove(200, 20 + (i % 20) * 30));
		run("a row's class toggled", ui, 60, i -> rows.peek()[i % 20].done(c -> !c));
		run("scroll, 100 px a frame", ui, 120, i -> ui.wheel(400, 300, 0, 100));
		run("resize 800 ↔ 700 wide", ui, 20, i -> ui.resize(i % 2 == 0 ? 700 : 800, 600));
		if (node != null) Sys.println(haxe.Json.stringify({layouts: node.stats.layouts, restyles: node.stats.restyles, paints: node.stats.paints}));
		var t1 = Timer.stamp();
		rows(r -> r.concat([for (i in n...n + 1000) new Row(i)]));
		var add = (Timer.stamp() - t1) * 1000;
		var g = step(ui);
		report("1,000 rows added", [add + g.update + g.draw], [g], {});
		if (node == null) {
			Sys.println(haxe.Json.stringify({heapAfter: Math.round(live()), nodes: count(@:privateAccess ui.page)}));
			return;
		}
		// (the boxes by kind, anonymous ones apart: BOXES=1)
		if (Sys.getEnv("BOXES") != null) {
			var kinds = new Map<String, Int>();
			function walk(b:helder.ui.box.Box) {
				var k = b.kind.toString() + (b.anonymous ? " anonymous" : "");
				kinds.set(k, (kinds.get(k) ?? 0) + 1);
				var c = b.first;
				while (c != null) {
					walk(c);
					c = c.next;
				}
			}
			walk(node.view.tree.root);
			Sys.println(haxe.Json.stringify(kinds));
		}
		var st = node.view.styles;
		Sys.println(haxe.Json.stringify({heapAfter: Math.round(live()), boxes: node.view.tree.count, fragments: node.view.fragments.count,
			shared: st.shares, distinct: st.distinct}));
	}

	static function view(rows:Signal<Array<Row>>)
		return <div class={s.list}>
			<For each={rows}>{r -> <div class={() -> r().done() ? s.row + " " + s.done : s.row}>
				<span class={s.check}></span>
				<span class={s.label}>{r().label}</span>
				<span class={s.meta}>{"#" + r().id}</span>
			</div>}</For>
		</div>;

	// (the cascade's node showing the document; null: helder.ui nodes, HtmlNodes')
	static function engine(ui:Ui):Null<DocumentNode>
		return #if divs.open cast @:privateAccess ui.page #else null #end;

	static function count(n:Node):Int
		return 1 + Lambda.fold(n.children, (c, t) -> t + count(c), 0);

	// (a frame: the clock on, the update, the draw; its times and the engine's)
	static function step(ui:Ui):Frame {
		Clock.tick(Clock.now + 1 / 60);
		flush();
		var node = engine(ui);
		var st = node?.stats, r0 = st?.restyleMs ?? 0, l0 = st?.layoutMs ?? 0, p0 = st?.paintMs ?? 0;
		var spans = node == null ? null : @:privateAccess node.view.spans, c0 = spans?.copied ?? 0, rec0 = spans?.recorded ?? 0;
		var b0 = allocated(), t0 = Timer.stamp();
		ui.update();
		var t1 = Timer.stamp();
		if (frame == null) frame = new DrawFrame(1024, 768);
		frame.draw(ui);
		var t2 = Timer.stamp();
		if (st == null) return {update: (t1 - t0) * 1000, draw: (t2 - t1) * 1000, restyle: 0, layout: 0, paint: 0, copied: 0, recorded: 0, bytes: allocated() - b0};
		return {update: (t1 - t0) * 1000, draw: (t2 - t1) * 1000, restyle: st.restyleMs - r0, layout: st.layoutMs - l0, paint: st.paintMs - p0,
			copied: spans.copied - c0, recorded: spans.recorded - rec0, bytes: allocated() - b0};
	}

	static function run(op:String, ui:Ui, n:Int, act:Int->Void) {
		var totals = [], frames = [];
		for (i in 0...n) {
			var t0 = Timer.stamp();
			act(i);
			var a = (Timer.stamp() - t0) * 1000;
			var f = step(ui);
			totals.push(a + f.update + f.draw);
			frames.push(f);
		}
		report(op, totals, frames, {});
	}

	static function report(op:String, totals:Array<Float>, frames:Array<Frame>, extra:Dynamic) {
		var o:Dynamic = {
			op: op,
			frames: totals.length,
			median: med(totals),
			min: med([Math.POSITIVE_INFINITY].concat(totals).slice(0, 0).concat([Lambda.fold(totals, Math.min, Math.POSITIVE_INFINITY)])),
			update: med([for (f in frames) f.update]),
			draw: med([for (f in frames) f.draw]),
			restyle: med([for (f in frames) f.restyle]),
			layout: med([for (f in frames) f.layout]),
			paint: med([for (f in frames) f.paint]),
			recorded: med([for (f in frames) f.recorded]),
			copied: med([for (f in frames) f.copied]),
			gcBytes: med([for (f in frames) f.bytes])
		};
		for (k in Reflect.fields(extra)) Reflect.setField(o, k, Reflect.field(extra, k));
		Sys.println(haxe.Json.stringify(o));
	}

	static function check(what:String, ok:Bool)
		if (!ok) Sys.println('DivBench: FAIL: $what');

	static function med(a:Array<Float>):Float {
		var b = a.copy();
		b.sort(Reflect.compare);
		return b.length == 0 ? 0 : Math.round(b[b.length >> 1] * 1000) / 1000;
	}

	static function allocated():Float
		return #if (target.name == "hxmc") hxmc.GcStats.threadBytesAllocated() #else 0 #end;

	static function live():Float {
		#if (target.name == "hxmc")
		hxmc.NativeGc.collect(true);
		return hxmc.GcStats.liveBytes();
		#else
		return 0;
		#end
	}
}

typedef Frame = {update:Float, draw:Float, restyle:Float, layout:Float, paint:Float, copied:Float, recorded:Float, bytes:Float};

class Row {
	public final id:Int;
	public final label:Signal<String>;
	public final done:Signal<Bool>;

	public function new(id:Int) {
		this.id = id;
		label = signal('Task $id');
		done = signal(id % 3 == 0);
	}
}
