package helder.js.dom;

import helder.engine.css.CssMedia;
import helder.engine.dom.Element;
import helder.engine.dom.EventTarget;
import helder.engine.dom.Event;
import helder.engine.dom.Node;
import helder.js.Lib.*;
import helder.js.Values;
import helder.js.dom.Bind.*;
import helder.js.dom.Bind.JsDom;
import helder.engine.ui.Clock;

// (DOMRect's and DOMRectReadOnly's)
class Rect {
	public var x:Float;
	public var y:Float;
	public var width:Float;
	public var height:Float;
	public final writable:Bool;

	public function new(x, y, width, height, writable) {
		this.x = x;
		this.y = y;
		this.width = width;
		this.height = height;
		this.writable = writable;
	}
}

// (MediaQueryList's: an EventTarget of change events)
class MediaList extends EventTarget {
	public final media:String;
	public final query:CssMedia;
	public var last:Bool;

	public function new(media:String) {
		super();
		this.media = media;
		query = CssMedia.text(media);
		last = matches();
	}

	public function matches():Bool
		return query.matches(Frames.context());
}

private typedef Observed = {target:Element, last:Array<Float>, state:Int};

// (a ResizeObserver's or an IntersectionObserver's: its targets and callback)
class Watcher {
	public final callback:Dynamic;
	public final resize:Bool;
	public final targets:Array<Observed> = [];
	public var thresholds:Array<Float> = [0];
	public var root:Null<Element> = null;
	public var self:Dynamic = null;

	public function new(callback, resize) {
		this.callback = callback;
		this.resize = resize;
	}
}

// The rendering's update as a script sees it (HTML 8.1.7.3): animation
// frame callbacks on helder's motion clock (helder.engine.ui.Clock: a window ticks
// it before each frame, a test by hand; with neither, a frame each 1/60 s of
// the clock's own time, so a run is the same each time), then
// ResizeObserver's and IntersectionObserver's observations from the
// document's layout (Document.host, the window's Page), then media
// queries' change events; getBoundingClientRect and DOMRect; matchMedia
@:access(helder.js.Builtins)
@:access(helder.engine.dom.EventTarget)
@:access(helder.engine.dom.Event)
class Frames {
	static var callbacks:Array<{id:Int, fn:Dynamic}> = [];
	static var next = 1;
	static var scheduled = false;
	static final watchers:Array<Watcher> = [];
	static final lists:Array<MediaList> = [];

	public static function setup() {
		Builtins.globals.set("requestAnimationFrame", Builtins.native("requestAnimationFrame", 1, (_, a, _) -> {
			if (!isCallable(arg(a, 0))) return error("TypeError", "Failed to execute 'requestAnimationFrame' on 'Window': The callback provided as parameter 1 is not a function.");
			var id = next++;
			callbacks.push({id: id, fn: a[0]});
			schedule();
			return (id : Float);
		}));
		Builtins.globals.set("cancelAnimationFrame", Builtins.native("cancelAnimationFrame", 1, (_, a, _) -> {
			var id = long(arg(a, 0));
			callbacks = callbacks.filter(c -> c.id != id);
			return undef();
		}));
		Builtins.globals.set("matchMedia", Builtins.native("matchMedia", 1, (_, a, _) -> {
			if (a.length < 1) return error("TypeError", "Failed to execute 'matchMedia' on 'Window': 1 argument required, but only 0 present.");
			var l = new MediaList(str(a[0]));
			lists.push(l);
			// (the lists asked again when the window's settings change, a frame or not)
			var host = Dom.document.host;
			if (host != null && host.mediaChanged == null) host.mediaChanged = changes;
			return l.script = new JsDom(proto("MediaQueryList"), l);
		}));
		var global = Dom.global;
		global.setOwn("innerWidth", new Accessor(Builtins.native("get innerWidth", 0, (_, _, _) -> context().width), null), 0);
		global.setOwn("innerHeight", new Accessor(Builtins.native("get innerHeight", 0, (_, _, _) -> context().height), null), 0);
		global.setOwn("devicePixelRatio", new Accessor(Builtins.native("get devicePixelRatio", 0, (_, _, _) -> context().resolution), null), 0);

		var mq = iface("MediaQueryList", "EventTarget");
		attr(mq, "media", t -> self(t, MediaList).media);
		attr(mq, "matches", t -> self(t, MediaList).matches());
		Events.handler(mq, "onchange", "change");
		op(mq, "addListener", 1, (t, a) -> {
			if (a[0] != null) self(t, MediaList).listen("change", Events.callback(a[0]), a[0]);
			return undef();
		});
		op(mq, "removeListener", 1, (t, a) -> {
			if (a[0] != null) self(t, MediaList).unlisten("change", a[0]);
			return undef();
		});
		var change = iface("MediaQueryListEvent", "Event", 1, (a, nt) -> {
			var d = dict(arg(a, 1));
			var e = new MediaChange(str(a[0]), absent(member(d, "media")) ? "" : str(member(d, "media")), memberBool(d, "matches"));
			var o = Events.object(e, protoFor(nt, "MediaQueryListEvent"));
			e.script = o;
			return o;
		});
		attr(change, "media", t -> self(t, MediaChange).media);
		attr(change, "matches", t -> self(t, MediaChange).matches);

		var ro = iface("DOMRectReadOnly", null, 0, (a, nt) -> rect(a, nt, "DOMRectReadOnly", false));
		inline function r(t:Dynamic):Rect
			return self(t, Rect);
		for (k in ["x", "y", "width", "height"]) attr(ro, k, t -> switch k {
			case "x": r(t).x;
			case "y": r(t).y;
			case "width": r(t).width;
			case _: r(t).height;
		});
		attr(ro, "top", t -> Math.min(r(t).y, r(t).y + r(t).height));
		attr(ro, "left", t -> Math.min(r(t).x, r(t).x + r(t).width));
		attr(ro, "bottom", t -> Math.max(r(t).y, r(t).y + r(t).height));
		attr(ro, "right", t -> Math.max(r(t).x, r(t).x + r(t).width));
		op(ro, "toJSON", 0, (t, _) -> object(["x", "y", "width", "height", "top", "right", "bottom", "left"], [
			for (k in ["x", "y", "width", "height", "top", "right", "bottom", "left"]) getNamed(t, k)
		]));
		var w = iface("DOMRect", "DOMRectReadOnly", 0, (a, nt) -> rect(a, nt, "DOMRect", true));
		for (k in ["x", "y", "width", "height"]) attr(w, k, t -> switch k {
			case "x": r(t).x;
			case "y": r(t).y;
			case "width": r(t).width;
			case _: r(t).height;
		}, (t, v) -> switch k {
			case "x": r(t).x = num(v);
			case "y": r(t).y = num(v);
			case "width": r(t).width = num(v);
			case _: r(t).height = num(v);
		});

		var el = proto("Element");
		op(el, "getBoundingClientRect", 0, (t, _) -> {
			var b = bounds(self(t, Element));
			return made(new Rect(b[0], b[1], b[2], b[3], true));
		});
		op(el, "scrollIntoView", 0, (t, a) -> {
			var v = arg(a, 0), e = self(t, Element);
			if (absent(v)) e.scrollIntoView() else if (Std.isOfType(v, Bool)) e.scrollIntoView(bool(v)) else {
				var d = dict(v);
				e.scrollIntoView({block: strOrNull(member(d, "block")), "inline": strOrNull(member(d, "inline")), behavior: strOrNull(member(d, "behavior"))});
			}
			return null;
		});
		op(el, "getClientRects", 0, (t, _) -> array([for (b in rects(self(t, Element))) made(new Rect(b[0], b[1], b[2], b[3], false))]));
		// (CSSOM View's sizes from the element's first box: the root's client size the viewport's;
		// borders from its computed style; scroll sizes its client size, scroll positions 0, for now)
		inline function root(e:Element) return e.ownerDocument?.documentElement == e;
		attr(el, "clientWidth", t -> {
			var e = self(t, Element);
			return root(e) ? viewportSize(true) : rects(e).length == 0 ? 0.0 : Math.round(bounds(e)[2] - border(e, "left") - border(e, "right"));
		});
		attr(el, "clientHeight", t -> {
			var e = self(t, Element);
			return root(e) ? viewportSize(false) : rects(e).length == 0 ? 0.0 : Math.round(bounds(e)[3] - border(e, "top") - border(e, "bottom"));
		});
		attr(el, "clientLeft", t -> Math.round(border(self(t, Element), "left")));
		attr(el, "clientTop", t -> Math.round(border(self(t, Element), "top")));
		attr(el, "scrollWidth", t -> {
			var e = self(t, Element);
			return root(e) ? viewportSize(true) : rects(e).length == 0 ? 0.0 : Math.round(bounds(e)[2] - border(e, "left") - border(e, "right"));
		});
		attr(el, "scrollHeight", t -> {
			var e = self(t, Element);
			return root(e) ? viewportSize(false) : rects(e).length == 0 ? 0.0 : Math.round(bounds(e)[3] - border(e, "top") - border(e, "bottom"));
		});
		// (set: nothing scrolls an element here, so it stays where a box with no overflow is, 0)
		attr(el, "scrollTop", t -> 0.0, (t, v) -> {});
		attr(el, "scrollLeft", t -> 0.0, (t, v) -> {});
		attr(el, "assignedSlot", t -> null);
		var he = proto("HTMLElement");
		attr(he, "offsetWidth", t -> Math.round(bounds(self(t, Element))[2]));
		attr(he, "offsetHeight", t -> Math.round(bounds(self(t, Element))[3]));
		attr(he, "offsetLeft", t -> Math.round(bounds(self(t, Element))[0]));
		attr(he, "offsetTop", t -> Math.round(bounds(self(t, Element))[1]));
		attr(he, "offsetParent", t -> {
			var e = self(t, Element);
			return rects(e).length == 0 || root(e) ? null : wrap(e.ownerDocument?.body);
		});
		// (no shadow DOM yet: the interface, for instanceof)
		iface("ShadowRoot", "DocumentFragment");
		// (CSSOM View's: rendered, and with the options asked, not invisible or transparent)
		op(el, "checkVisibility", 0, (t, a) -> {
			var e = self(t, Element), host = e.ownerDocument?.host;
			if (host == null || rects(e).length == 0) return false;
			var d = absent(arg(a, 0)) ? null : dict(arg(a, 0));
			inline function asked(k:String) return d != null && bool(member(d, k));
			if ((asked("checkVisibilityCSS") || asked("visibilityProperty")) && host.computed(e, "visibility") != "visible") return false;
			if ((asked("checkOpacity") || asked("opacityProperty")) && host.computed(e, "opacity") == "0") return false;
			return true;
		});

		Styles.setup();
		Builtins.globals.set("getComputedStyle", Builtins.native("getComputedStyle", 1, (_, a, _) -> {
			var el = of(arg(a, 0), Element, "Element");
			return new JsDom(proto("CSSStyleDeclaration"), new Styles.Computed(el), true);
		}));

		var rs = iface("ResizeObserver", null, 1, (a, nt) -> watcher(a, nt, "ResizeObserver", true));
		var is = iface("IntersectionObserver", null, 1, (a, nt) -> {
			var o = watcher(a, nt, "IntersectionObserver", false);
			var w:Watcher = (o : JsDom).target;
			var d = dict(arg(a, 1));
			var root = member(d, "root");
			if (!absent(root) && root != null) w.root = of(root, Element, "Element");
			var t = member(d, "threshold");
			if (!absent(t)) {
				var list = isObject(t) ? [for (x in sequence(t)) num(x)] : [num(t)];
				for (x in list) if (x < 0 || x > 1 || Math.isNaN(x)) return error("RangeError", "Threshold values must be numbers between 0 and 1");
				list.sort(Reflect.compare);
				w.thresholds = list.length == 0 ? [0] : list;
			}
			return o;
		});
		attr(is, "root", t -> wrap(self(t, Watcher).root));
		attr(is, "rootMargin", t -> "0px 0px 0px 0px");
		attr(is, "thresholds", t -> array(cast self(t, Watcher).thresholds));
		op(is, "takeRecords", 0, (t, _) -> array([]));
		for (p in [rs, is]) {
			op(p, "observe", 1, (t, a) -> {
				var w = self(t, Watcher), el = of(a[0], Element, "Element");
				for (o in w.targets) if (o.target == el) return undef();
				w.targets.push({target: el, last: null, state: -1});
				if (watchers.indexOf(w) < 0) watchers.push(w);
				// (observed again after each of the window's layouts)
				var host = Dom.document.host;
				if (host != null && host.laidOut == null) host.laidOut = () -> for (x in watchers.copy()) observe(x, Clock.now * 1000);
				schedule();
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
				watchers.remove(w);
				return undef();
			});
		}
		for (name in ["ResizeObserverEntry", "IntersectionObserverEntry", "ResizeObserverSize"]) iface(name, null);
	}

	static function rect(a:Array<Dynamic>, nt:Dynamic, name:String, writable:Bool):Dynamic {
		inline function n(i:Int)
			return absent(arg(a, i)) ? 0.0 : num(a[i]);
		var x = new Rect(n(0), n(1), n(2), n(3), writable);
		return new JsDom(protoFor(nt, name), x);
	}

	static function made(r:Rect):Dynamic
		return new JsDom(proto(r.writable ? "DOMRect" : "DOMRectReadOnly"), r);

	static function watcher(a:Array<Dynamic>, nt:Dynamic, name:String, resize:Bool):Dynamic {
		if (!isCallable(a[0])) return error("TypeError", "Failed to construct '" + name + "': parameter 1 is not of type 'Function'.");
		var w = new Watcher(a[0], resize);
		return w.self = new JsDom(protoFor(nt, name), w);
	}

	// the media queries' context: the window's viewport, else 800 by 600, light
	public static function context():CssMediaContext {
		var l = Dom.document.host;
		if (l == null) return {type: "screen", width: 800, height: 600, resolution: 1, color: 8, scheme: "light"};
		var v = l.viewport();
		return {type: "screen", width: v.width, height: v.height, resolution: v.scale, color: 8, scheme: v.dark ? "dark" : "light", prefs: v.prefs};
	}

	// (a border's width in CSS pixels, its computed value's)
	static function border(e:Element, side:String):Float {
		var v = Dom.document.host?.computed(e, 'border-$side-width');
		var n = v == null ? Math.NaN : Std.parseFloat(v);
		return Math.isNaN(n) ? 0 : n;
	}

	static function viewportSize(across:Bool):Float {
		var h = Dom.document.host;
		return h == null ? 0 : Math.round(across ? h.viewport().width : h.viewport().height);
	}

	static function rects(n:Node):Array<Array<Float>> {
		var l = Dom.document.host;
		return l == null || n.ownerDocument != Dom.document ? [] : l.rects(n);
	}

	static function bounds(n:Node):Array<Float> {
		var all = rects(n);
		if (all.length == 0) return [0, 0, 0, 0];
		var b = all[0].copy();
		for (r in all) {
			var x1 = Math.max(b[0] + b[2], r[0] + r[2]), y1 = Math.max(b[1] + b[3], r[1] + r[3]);
			b[0] = Math.min(b[0], r[0]);
			b[1] = Math.min(b[1], r[1]);
			b[2] = x1 - b[0];
			b[3] = y1 - b[1];
		}
		return b;
	}

	// a frame on the motion clock: the window's next, else 1/60 s of the clock's own time on
	static var running = false;

	static function schedule() {
		// (a frame's callbacks asking for another: the next tick's, not this one's)
		if (running) return;
		if (scheduled) return;
		scheduled = true;
		var ran = false;
		Clock.add(t -> {
			ran = true;
			frame(t);
			return false;
		});
		call2(Builtins.globals.get("setTimeout"), undef(), Builtins.native("", 0, (_, _, _) -> {
			if (!ran) Clock.tick(Clock.now + 1 / 60);
			return undef();
		}), 16.0);
	}

	static function frame(t:Float) {
		scheduled = false;
		running = true;
		try run(t) catch (e:Dynamic) {
			running = false;
			throw e;
		}
		running = false;
		// (after this tick: a step added while the clock runs its steps would run in it)
		if (callbacks.length > 0) call2(Builtins.globals.get("setTimeout"), undef(), Builtins.native("", 0, (_, _, _) -> {
			if (callbacks.length > 0) schedule();
			return undef();
		}), 0.0);
	}

	static function run(t:Float) {
		var ms = t * 1000;
		var now = callbacks;
		callbacks = [];
		for (c in now) try call1(c.fn, undef(), ms) catch (e:Dynamic) Dom.report(e);
		for (w in watchers.copy()) observe(w, ms);
		changes();
	}

	// (each list whose match flipped: its change event)
	static function changes()
		for (l in lists) {
			var m = l.matches();
			if (m == l.last) continue;
			l.last = m;
			var e = new MediaChange("change", l.media, m);
			e.isTrusted = true;
			l.dispatch(e);
		}

	static function observe(w:Watcher, ms:Float) {
		var entries = [];
		var view = context();
		for (o in w.targets) {
			var b = bounds(o.target);
			if (w.resize) {
				if (o.last != null && o.last[2] == b[2] && o.last[3] == b[3]) continue;
				o.last = b;
				var size = object(["inlineSize", "blockSize"], [b[2], b[3]]);
				entries.push(object(["target", "contentRect", "borderBoxSize", "contentBoxSize", "devicePixelContentBoxSize"],
					[wrap(o.target), made(new Rect(0, 0, b[2], b[3], false)), array([size]), array([size]), array([size])]));
			} else {
				var root = w.root == null ? [0.0, 0, view.width, view.height] : bounds(w.root);
				var x0 = Math.max(b[0], root[0]), y0 = Math.max(b[1], root[1]);
				var x1 = Math.min(b[0] + b[2], root[0] + root[2]), y1 = Math.min(b[1] + b[3], root[1] + root[3]);
				var meets = x1 >= x0 && y1 >= y0 && o.target.isConnected && rects(o.target).length > 0;
				var inter = meets ? [x0, y0, x1 - x0, y1 - y0] : [0.0, 0, 0, 0];
				var area = b[2] * b[3];
				var ratio = !meets ? 0.0 : area > 0 ? inter[2] * inter[3] / area : 1.0;
				var state = 0;
				if (meets) for (th in w.thresholds) if (ratio >= th) state++;
				if (meets && state == 0) state = 1;
				if (state == o.state) continue;
				o.state = state;
				entries.push(object(["time", "rootBounds", "boundingClientRect", "intersectionRect", "isIntersecting", "intersectionRatio", "target"], [
					ms, made(new Rect(root[0], root[1], root[2], root[3], false)), made(new Rect(b[0], b[1], b[2], b[3], false)),
					made(new Rect(inter[0], inter[1], inter[2], inter[3], false)), meets, ratio, wrap(o.target)
				]));
			}
		}
		if (entries.length > 0) try call2(w.callback, w.self, array(entries), w.self) catch (e:Dynamic) Dom.report(e);
	}
}

// (a MediaQueryList's change event)
class MediaChange extends Event {
	public final media:String;
	public final matches:Bool;

	public function new(type:String, media:String, matches:Bool) {
		super(type);
		this.media = media;
		this.matches = matches;
	}
}
