package helder.js.dom;

import haxe.ds.ObjectMap;
import helder.engine.dom.Document;
import helder.engine.dom.Element;
import helder.engine.ui.Clock;
import helder.js.Lib.*;
import helder.js.Values;
import helder.js.dom.Bind.*;
import helder.js.dom.Bind.JsDom;
import helder.js.dom.Frames.Rect;

@:structInit private class Observed {
	public var target:Element;
	public var box:String;
	public var last:Null<Array<Float>> = null;
	public var state:Int;
}

// (a margin's top, right, bottom and left: px, or with percent a share of the root's size)
@:structInit private class Margin {
	public var px:Array<Float>;
	public var percent:Array<Bool>;
	public var text:String;
}

// An observer of the layout: its targets and callback.
private class Watcher {
	public final callback:Dynamic;
	public final resize:Bool;
	public final targets:Array<Observed> = [];
	public var thresholds:Dynamic = null;
	public var steps:Array<Float> = [0];
	public var root:Null<helder.engine.dom.Node> = null;
	public var margin:Null<Margin> = null;
	// (the scroll containers' between the root and a target)
	public var inner:Null<Margin> = null;
	public var self:Dynamic = null;
	public var layout = -1;
	public var x = Math.NaN;
	public var y = Math.NaN;
	// (the window whose script made it)
	public final view = Dom.view();

	public function new(callback, resize) {
		this.callback = callback;
		this.resize = resize;
	}
}

// ResizeObserver (Resize Observer 1) and IntersectionObserver: asked at each
// frame, and after a page's layout.
@:access(helder.js.dom.Frames)
@:access(helder.js.Builtins)
class Watchers {
	static final all:Array<Watcher> = [];
	static var layouts = 0;
	static var scrolled:Null<Document> = null;

	// (Frames.headless's: what contains el, and whether it clips what it holds along x (1) and y (2))
	public static var around:Null<Element -> {parent:Null<Element>, clips:Int}> = null;

	public static function setup() {
		var rs = iface("ResizeObserver", null, 1, (a, nt) -> make(a, nt, "ResizeObserver", true).self);
		var is = iface("IntersectionObserver", null, 1, (a, nt) -> {
			var w = make(a, nt, "IntersectionObserver", false), d = dict(arg(a, 1));
			var root:Dynamic = member(d, "root");
			if (!absent(root) && root != null) {
				w.root = of(root, helder.engine.dom.Node, "Element");
				if (!Std.isOfType(w.root, Element) && !Std.isOfType(w.root, Document)) return error("TypeError", "parameter is not of type 'Element'.");
			}
			w.margin = margin(member(d, "rootMargin"));
			w.inner = margin(member(d, "scrollMargin"));
			var t:Dynamic = member(d, "threshold");
			if (!absent(t)) {
				w.steps = isObject(t) ? [for (x in sequence(t)) num(x)] : [num(t)];
				for (x in w.steps) if (!Math.isFinite(x)) return error("TypeError", "The provided double value is non-finite.");
				for (x in w.steps) if (x < 0 || x > 1) return error("RangeError", "Threshold values must be numbers between 0 and 1");
				w.steps.sort(Reflect.compare);
				if (w.steps.length == 0) w.steps = [0];
			}
			w.thresholds = array(cast w.steps);
			@:privateAccess helder.js.Objects.integrity(w.thresholds, true);
			return w.self;
		});
		attr(is, "root", t -> wrap(self(t, Watcher).root));
		attr(is, "rootMargin", t -> text(self(t, Watcher).margin));
		attr(is, "scrollMargin", t -> text(self(t, Watcher).inner));
		attr(is, "thresholds", t -> self(t, Watcher).thresholds);
		op(is, "takeRecords", 0, (t, _) -> array([]));
		for (p in [rs, is]) {
			op(p, "observe", 1, (t, a) -> {
				var w = self(t, Watcher), el = of(a[0], Element, "Element"), box = "content-box";
				if (w.resize) {
					var b:Dynamic = member(dict(arg(a, 1)), "box");
					if (!absent(b)) box = str(b);
					if (["content-box", "border-box", "device-pixel-content-box"].indexOf(box) < 0) return error("TypeError", "The provided value '" + box + "' is not a valid enum value of type ResizeObserverBoxOptions.");
				}
				for (o in w.targets) if (o.target == el) {
					if (o.box == box) return undef();
					w.targets.remove(o);
					break;
				}
				w.targets.push({target: el, box: box, state: -1});
				w.layout = -1;
				if (all.indexOf(w) < 0) all.push(w);
				for (host in [Dom.document.host, el.ownerDocument.host]) if (host != null && host.laidOut == null) host.laidOut = () -> {
					layouts++;
					run(Frames.frameTimestamp(Clock.now));
				}
				if (!w.resize && scrolled != Dom.document) {
					scrolled = Dom.document;
					scrolled.addEventListener("scroll", _ -> if (all.length > 0) Frames.schedule(), {capture: true, passive: true});
				}
				Frames.schedule();
				return undef();
			});
			op(p, "unobserve", 1, (t, a) -> {
				var w = self(t, Watcher), el = of(a[0], Element, "Element");
				for (o in w.targets.copy()) if (o.target == el) w.targets.remove(o);
				return undef();
			});
			op(p, "disconnect", 0, (t, _) -> {
				var w = self(t, Watcher);
				w.targets.resize(0);
				all.remove(w);
				return undef();
			});
		}
		for (name in ["ResizeObserverEntry", "IntersectionObserverEntry", "ResizeObserverSize"]) iface(name, null);
		// (a window's program over: its observers)
		Dom.unloads.push(scope -> for (w in all.copy()) if (w.view == scope) all.remove(w));
	}

	static function make(a:Array<Dynamic>, nt:Dynamic, name:String, resize:Bool):Watcher {
		if (!isCallable(a[0])) error("TypeError", "Failed to construct '" + name + "': parameter 1 is not of type 'Function'.");
		var w = new Watcher(a[0], resize);
		w.self = new JsDom(protoFor(nt, name), w);
		return w;
	}

	static function margin(v:Dynamic):Null<Margin> {
		if (absent(v)) return null;
		var parts = ~/\s+/g.split(StringTools.trim(str(v))), n:Array<Float> = [], percent = [];
		if (parts.length == 1 && parts[0] == "") return null;
		for (p in parts) {
			var r = ~/^([-+]?(?:\d+\.?\d*|\.\d+)(?:e[-+]?\d+)?)(px|%|cm|mm|q|in|pc|pt)?$/i;
			if (parts.length > 4 || !r.match(p) || r.matched(2) == null && Std.parseFloat(p) != 0)
				throw new helder.engine.dom.DOMException("Failed to construct 'IntersectionObserver': rootMargin must be specified in pixels or percent.", "SyntaxError");
			var unit = (r.matched(2) ?? "px").toLowerCase();
			percent.push(unit == "%");
			n.push(Std.parseFloat(p) * switch unit {
				case "cm": 96 / 2.54;
				case "mm": 96 / 25.4;
				case "q": 96 / 101.6;
				case "in": 96;
				case "pc": 16;
				case "pt": 96 / 72;
				case _: 1;
			});
		}
		var at = [0, n.length > 1 ? 1 : 0, n.length > 2 ? 2 : 0, n.length > 3 ? 3 : n.length > 1 ? 1 : 0];
		for (k in 0...n.length) n[k] = percent[k] ? n[k] : Math.ffloor(Math.abs(n[k])) * (n[k] < 0 ? -1 : 1);
		return {px: [for (k in at) n[k]], percent: [for (k in at) percent[k]], text: [for (k in at) n[k] + (percent[k] ? "%" : "px")].join(" ")};
	}

	static function text(m:Null<Margin>):String
		return m == null ? "0px 0px 0px 0px" : m.text;

	static function grown(r:Array<Float>, m:Null<Margin>):Array<Float> {
		if (m == null) return r;
		var g = [for (k in 0...4) m.percent[k] ? m.px[k] / 100 * (k & 1 == 0 ? r[3] : r[2]) : m.px[k]];
		return [r[0] - g[3], r[1] - g[0], r[2] + g[1] + g[3], r[3] + g[0] + g[2]];
	}

	public static function reset() {
		all.resize(0);
		scrolled = null;
	}

	public static function run(ms:Float) {
		// (each round of what observers' callbacks resized, deeper in the tree than the last's)
		var depth = -1;
		while (true) {
			var least = 1 << 30, late = false;
			for (w in all.copy()) if (w.resize && due(w)) {
				var got = resized(w, depth);
				late = late || got.late;
				if (got.entries.length == 0) continue;
				if (got.depth < least) least = got.depth;
				tell(w, got.entries);
			}
			if (least == 1 << 30) {
				if (late) Dom.report(new helder.engine.dom.DOMException("ResizeObserver loop completed with undelivered notifications.", "Error"));
				break;
			}
			depth = least;
			// (a page's next layout asks again)
			if (Dom.document.host != null) break;
		}
		for (w in all.copy()) if (!w.resize && due(w)) tell(w, met(w, ms));
	}

	static function tell(w:Watcher, entries:Array<Dynamic>)
		if (entries.length > 0) try call2(w.callback, w.self, array(entries), w.self) catch (e:Dynamic) Dom.report(e);

	// (whether the layout, or for what is seen the scroll, changed since it was asked)
	static function due(w:Watcher):Bool {
		if (w.targets.length == 0) return false;
		var host = Dom.documentOf(w.view).host;
		if (host == null) return true;
		var v = host.viewport(), x = v.scrollX ?? 0.0, y = v.scrollY ?? 0.0;
		if (w.layout == layouts && (w.resize || w.x == x && w.y == y)) return false;
		w.layout = layouts;
		w.x = x;
		w.y = y;
		return true;
	}

	// (f's reads of a page's layout: as it is, none made)
	static function still<T>(f:() -> T):T {
		Frames.observing = true;
		var r = try f() catch (e:Dynamic) {
			Frames.observing = false;
			throw e;
		}
		Frames.observing = false;
		return r;
	}

	static function entry(name:String, keys:Array<Dynamic>, values:Array<Dynamic>):Dynamic {
		var o:JsObject = object(keys, values);
		o.reproto(proto(name));
		return o;
	}

	static function rect(r:Array<Float>):Dynamic
		return Frames.made(new Rect(r[0], r[1], r[2], r[3], false));

	static function resized(w:Watcher, depth:Int):{entries:Array<Dynamic>, depth:Int, late:Bool} {
		var out = {entries: [], depth: 1 << 30, late: false};
		var ratio = Frames.context(Dom.documentOf(w.view)).resolution ?? 1.0;
		still(() -> for (o in w.targets) {
			// (its content box in its border box, and that one's size)
			var box = sizes(o.target), last = o.last;
			var now = switch o.box {
				case "border-box": [box[4], box[5]];
				case "content-box": [box[2], box[3]];
				case _: [Math.fround(box[2] * ratio), Math.fround(box[3] * ratio)];
			}
			if (last != null && last[0] == now[0] && last[1] == now[1]) continue;
			var at = 0, p = o.target;
			while ((p = Frames.composedParentEl(p)) != null) at++;
			if (at <= depth) {
				out.late = true;
				continue;
			}
			if (at < out.depth) out.depth = at;
			o.last = now;
			function size(x:Float, y:Float):Dynamic
				return array([entry("ResizeObserverSize", ["inlineSize", "blockSize"], box[6] == 1 ? [y, x] : [x, y])]);
			out.entries.push(entry("ResizeObserverEntry", ["target", "contentRect", "borderBoxSize", "contentBoxSize", "devicePixelContentBoxSize"],
				[wrap(o.target), rect(box), size(box[4], box[5]), size(box[2], box[3]), size(Math.round(box[2] * ratio), Math.round(box[3] * ratio))]));
		});
		return out;
	}

	static function replaced(el:Element):Bool
		return switch el.localName {
			case "img" | "canvas" | "video" | "iframe" | "svg" | "embed" | "object" | "input" | "textarea" | "select" | "button": true;
			case _: false;
		}

	static function sizes(el:Element):Array<Float> {
		var host = el.ownerDocument.host;
		if (host != null) {
			var l = host.layout(el);
			if (l == null || host.computed(el, "display") == "inline" && l[2] == l[8] && !replaced(el)) return [0.0, 0, 0, 0, 0, 0, 0];
			inline function side(name:String):Float {
				var v = Std.parseFloat(host.computed(el, "padding-" + name) ?? "0");
				return Math.isNaN(v) ? 0 : v;
			}
			return [side("left"), side("top"), l[8], l[9], l[2], l[3], 0];
		}
		var m = Frames.metricsOf(el);
		if (m == null || m.rects.length == 0 || m.isInline && !replaced(el)) return [0.0, 0, 0, 0, 0, 0, 0];
		var b = m.rects[0], p = m.padding, e = m.border;
		return [p[3], p[0], Math.max(0, b[2] - p[1] - p[3] - e[1] - e[3]), Math.max(0, b[3] - p[0] - p[2] - e[0] - e[2]), b[2], b[3], StringTools.startsWith(m.writingMode, "horizontal") ? 0 : 1];
	}

	static function common(a:Array<Float>, b:Array<Float>, clips = 3):Null<Array<Float>> {
		var x0 = a[0], y0 = a[1], x1 = x0 + a[2], y1 = y0 + a[3];
		if (clips & 1 != 0) {
			x0 = Math.max(x0, b[0]);
			x1 = Math.min(x1, b[0] + b[2]);
		}
		if (clips & 2 != 0) {
			y0 = Math.max(y0, b[1]);
			y1 = Math.min(y1, b[1] + b[3]);
		}
		return x1 < x0 || y1 < y0 ? null : [x0, y0, x1 - x0, y1 - y0];
	}

	// (what a clipping element shows of what it holds: its padding box, in the viewport)
	static function port(el:Element):Array<Float> {
		var b = Frames.bounds(el), l = el.ownerDocument.host?.layout(el), e = l != null ? l.slice(4, 8) : Frames.metricsOf(el)?.border;
		return e == null ? b : [b[0] + e[3], b[1] + e[0], b[2] - e[1] - e[3], b[3] - e[0] - e[2]];
	}

	static function met(w:Watcher, ms:Float):Array<Dynamic> {
		var doc = Dom.documentOf(w.view), size = Frames.context(doc), out = [];
		var known = new ObjectMap<Element, {parent:Null<Element>, clips:Int}>(), ports = new ObjectMap<Element, Array<Float>>();
		function near(el:Element) {
			var a = known.get(el);
			if (a == null) known.set(el, a = around == null ? {parent: Frames.composedParentEl(el), clips: 0} : around(el));
			return a;
		}
		still(() -> {
			var root = Std.downcast(w.root, Element);
			var shown = root == null ? [0.0, 0, size.width, size.height] : near(root).clips != 0 ? port(root) : Frames.bounds(root);
			shown = grown(shown, w.margin);
			for (o in w.targets) {
				var el = o.target, rs = el.isConnected ? Frames.rects(el) : [], b = Frames.unionRects(rs);
				var seen:Null<Array<Float>> = rs.length == 0 || el == root ? null : b;
				if (seen != null && (w.inner != null || common(seen, shown) != null)) {
					var at = near(el).parent;
					while (seen != null && at != null && at != root && !Frames.isViewportScroller(at, at.ownerDocument)) {
						var a = near(at);
						if (a.clips != 0) {
							var p = ports.get(at);
							if (p == null) ports.set(at, p = grown(port(at), w.inner));
							seen = common(seen, p, a.clips);
						}
						at = a.parent;
					}
					// (a root that does not contain it)
					if (root != null && at != root) seen = null;
				}
				if (seen != null) seen = common(seen, shown);
				var area = b[2] * b[3], ratio = seen == null ? 0.0 : area > 0 ? Math.min(1, seen[2] * seen[3] / area) : 1.0;
				var state = 0;
				if (seen != null) while (state < w.steps.length && w.steps[state] <= ratio) state++;
				if (state == o.state) continue;
				o.state = state;
				out.push(entry("IntersectionObserverEntry", ["time", "rootBounds", "boundingClientRect", "intersectionRect", "isIntersecting", "intersectionRatio", "target"],
					[ms, rect(rs.length == 0 ? [0.0, 0, 0, 0] : shown), rect(b), rect(seen ?? [0.0, 0, 0, 0]), state > 0, ratio, wrap(el)]));
			}
		});
		return out;
	}
}
