import helder.app.os.*;
import helder.core.input.EventKind;
import helder.core.input.Mods;
import helder.core.input.ScrollPhase;
import helder.engine.ui.*;
import helder.app.ui.*;

// tests/perf/script.json's phases as a window's input, a step a frame (chrome.mjs
// plays the same in Chromium): each event made as the system's are, routed to
// the compositor first (Window.routed), then the window's (UiWindow.handle).
typedef ScriptData = {
	width:Int,
	height:Int,
	wheel:{notches:Int, every:Int, delta:Float, settle:Int},
	trackpad:{frames:Int, delta:Float, momentum:Int, decay:Float, settle:Int},
	thumb:{frames:Int, drag:Float, jumps:Array<Float>, between:Int},
	hover:{frames:Int, cols:Int, rows:Int, at:Float},
	resize:{from:Int, to:Int, frames:Int, at:Float},
	type:{text:String},
	busy:{ms:Float}
}

class PerfScript {
	public static function phases(s:ScriptData, w:UiWindow):Array<Phase> {
		var page = w.page, k = w.scale, out = [];
		var cx = s.width / 2, cy = s.height / 2;
		function top() {
			page.scrollTo(0, 0);
			return true;
		}
		function event(kind:EventKind, f:Event->Void) {
			var e = new Event();
			e.kind = kind;
			e.window = w.window;
			f(e);
			Window.routed(e);
			w.handle(e);
		}
		function wheel(dy:Float, eased:Bool, phase = 0, momentum = 0) event(Scroll, e -> {
			e.x = Math.round(cx * k);
			e.y = Math.round(cy * k);
			e.deltaY = dy * k;
			e.eased = eased;
			e.phase = phase;
			e.momentum = momentum;
			e.time = haxe.Timer.stamp() * 1000;
		});
		function mouse(kind:EventKind, x:Float, y:Float, mods = 0) event(kind, e -> {
			e.x = Math.round(x * k);
			e.y = Math.round(y * k);
			e.button = 1;
			e.mods = mods;
		});

		// (a mouse's wheel: notches glided, down)
		var wh = s.wheel, steps = [];
		for (i in 0...wh.notches * wh.every) steps.push(i % wh.every == 0 ? _ -> wheel(wh.delta, true) : _ -> {});
		for (i in 0...wh.settle) steps.push(_ -> {});
		out.push(new Phase("wheel", steps, top, true));
		var wheelSteps = steps;

		// (a trackpad's swipe down, then its momentum, as macOS sends them)
		var tp = s.trackpad, steps = [];
		steps.push(_ -> wheel(0, false, ScrollPhase.Began));
		for (i in 0...tp.frames) steps.push(_ -> wheel(tp.delta, false, ScrollPhase.Changed));
		steps.push(_ -> wheel(0, false, ScrollPhase.Ended));
		steps.push(_ -> wheel(tp.delta * tp.decay, false, 0, ScrollPhase.Began));
		for (i in 0...tp.momentum) steps.push(_ -> wheel(tp.delta * Math.pow(tp.decay, i + 2), false, 0, ScrollPhase.Changed));
		steps.push(_ -> wheel(0, false, 0, ScrollPhase.Ended));
		for (i in 0...tp.settle) steps.push(_ -> {});
		out.push(new Phase("trackpad", steps, () -> true, true));
		// (the same while the program is busy, busy.ms a frame before it draws: the compositor's frames between)
		for (b in [new Phase("wheel-busy", wheelSteps, top, true), new Phase("trackpad-busy", steps, top, true)]) {
			b.busy = s.busy.ms;
			out.push(b);
		}

		// (the vertical scrollbar's thumb pressed and dragged down, then jumps: Option and a press on the track)
		var th = s.thumb, steps = [], x = s.width - 4.0, at = 0.0;
		function thumb():Float {
			var h:Float = page.height, d = Math.max(h, @:privateAccess page.docHeight), len = Math.max(20, h * h / d);
			return (d > h ? page.scrollY / (d - h) : 0) * (h - len) + len / 2;
		}
		steps.push(_ -> mouse(MouseDown, x, at = thumb()));
		for (i in 0...th.frames) steps.push(_ -> mouse(MouseMove, x, at += (page.height * th.drag) / th.frames));
		steps.push(_ -> mouse(MouseUp, x, at));
		var jumps = th.jumps;
		for (j in jumps) {
			steps.push(_ -> mouse(MouseDown, x, page.height * j, Mods.ALT));
			steps.push(_ -> mouse(MouseUp, x, page.height * j, Mods.ALT));
			for (i in 0...th.between) steps.push(_ -> {});
		}
		out.push(new Phase("thumb", steps, top, false));

		// (the pointer swept over the viewport, a point a frame, row by row)
		var hv = s.hover, steps = [];
		for (i in 0...hv.frames) {
			var col = i % hv.cols, row = Std.int(i / hv.cols) % hv.rows;
			var px = (col + 0.5) * s.width / hv.cols, py = (row + 0.5) * s.height / hv.rows;
			steps.push(_ -> mouse(MouseMove, row % 2 == 0 ? px : s.width - px, py));
		}
		out.push(new Phase("hover", steps, () -> {
			page.scrollTo(0, Math.min(s.height * hv.at, @:privateAccess page.docHeight));
			return true;
		}, false));

		// (the window's edge dragged in a step a frame and back)
		var rs = s.resize, steps = [];
		for (i in 0...rs.frames) {
			var half = rs.frames >> 1, f = i <= half ? i / half : (rs.frames - 1 - i) / (rs.frames - 1 - half);
			var width = Math.round(rs.from + (rs.to - rs.from) * f);
			steps.push(_ -> w.window.resize(width, s.height));
		}
		out.push(new Phase("resize", steps, () -> {
			page.scrollTo(0, s.height * rs.at);
			return true;
		}, false));

		// (a text field clicked, then typed into, a key a frame: where the page has one in view at its top)
		var tx = s.type, steps = [], field:Null<Array<Float>> = null;
		steps.push(_ -> mouse(MouseDown, field[0], field[1]));
		steps.push(_ -> mouse(MouseUp, field[0], field[1]));
		var text:String = tx.text;
		for (i in 0...text.length) steps.push(_ -> {
			var c = text.charCodeAt(i);
			event(KeyDown, e -> e.key = c);
			event(TextInput, e -> e.text = text.charAt(i));
			event(KeyUp, e -> e.key = c);
		});
		out.push(new Phase("type", steps, () -> {
			page.scrollTo(0, 0);
			page.update();
			return (field = input(page)) != null;
		}, false));
		return out;
	}

	// The wheel and the trackpad as soon as the first frame is drawn, the page still laid out in part (its idle
	// steps between the frames), down from the top, one after the other.
	public static function early(s:ScriptData, w:UiWindow):Array<Phase> {
		var all = phases(s, w);
		return [for (p in all) if (p.name == "wheel" || p.name == "trackpad") new Phase(p.name + "-early", p.steps, () -> true, true)];
	}

	// (a text field's point in the viewport, as the page hits it)
	static function input(page:Page):Null<Array<Float>> {
		var y = 4.0;
		while (y < page.height) {
			var x = 4.0;
			while (x < page.width) {
				var h = page.view.hit(x + page.scrollX, y + page.scrollY);
				var n = h == null ? null : h.node;
				while (n != null && n.nodeName != "INPUT" && n.nodeName != "TEXTAREA") n = n.parentNode;
				if (n != null && (n.nodeName == "TEXTAREA" || ["text", "search", ""].contains((cast n : helder.engine.dom.Element).getAttribute("type") ?? ""))) return [x + 6, y];
				x += 12;
			}
			y += 6;
		}
		return null;
	}
}
