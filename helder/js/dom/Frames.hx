package helder.js.dom;

import haxe.ds.ObjectMap;
import helder.engine.css.CssMedia;
import helder.engine.dom.Document;
import helder.engine.dom.DocumentMode;
import helder.engine.dom.Element;
import helder.engine.dom.Event;
import helder.engine.dom.EventTarget;
import helder.engine.dom.Node;
import helder.engine.dom.Range;
import helder.engine.dom.ShadowRoot;
import helder.engine.ui.Clock;
import helder.js.Lib.*;
import helder.js.Values;
import helder.js.dom.Bind.*;
import helder.js.dom.Bind.JsDom;

using StringTools;

// (Geometry interfaces' DOMRect backed by Geometry.DomRect)
typedef Rect = Geometry.DomRect;

// (Layout metrics for a laid-out element, supplied by headless layout hook when doc.host == null)
typedef BoxMetrics = {
	rects:Array<Array<Float>>,
	border:Array<Float>,        // [top, right, bottom, left]
	padding:Array<Float>,       // [top, right, bottom, left]
	margin:Array<Float>,        // [top, right, bottom, left]
	scrollMargin:Array<Float>,  // [top, right, bottom, left]
	scrollPadding:Array<Float>, // [top, right, bottom, left]
	scrollWidth:Float,
	scrollHeight:Float,
	scrollOriginX:Float,        // minimum scrollLeft (0 for LTR, negative for RTL/vertical-rl)
	scrollOriginY:Float,        // minimum scrollTop (0 for top-to-bottom, negative for bottom-to-top)
	contentMinX:Float,          // scrollable content min X in doc coords
	contentMinY:Float,          // scrollable content min Y in doc coords
	writingMode:String,
	direction:String,
	isInline:Bool,
	isTableOrCell:Bool,
	isPositioned:Bool,
	isAbsolute:Bool,
	isFixed:Bool,
	isFixedCb:Bool,
	isScrollContainer:Bool,
	isScrollableX:Bool,
	isScrollableY:Bool,
	overflowX:String,
	overflowY:String,
	displayNone:Bool,
	displayContents:Bool,
	zoom:Float
}

// (Lazy headless cascade/layout hook registered by Styles.setupInline() so Frames.setup()
// stays 100% free of helder.core.css parser symbols for closed-world tree-shaking)
typedef HeadlessEngine = {
	computed:(el:Element, property:String, pseudo:Null<String>) -> String,
	metrics:(el:Element) -> Null<BoxMetrics>,
	nodeRects:(n:Node) -> Array<Array<Float>>,
	rangeRects:(r:Range) -> Array<Array<Float>>,
	elementsAt:(doc:Document, x:Float, y:Float) -> Array<Element>,
	caretAt:(doc:Document, x:Float, y:Float) -> Null<{node:Node, offset:Int, rect:Array<Float>}>,
	rootScrollSize:(doc:Document) -> {w:Float, h:Float},
	serializeMedia:(q:String) -> String,
	scrollBehavior:(el:Element) -> String
}

// (MediaQueryList's: an EventTarget of change events)
class MediaList extends EventTarget {
	public final media:String;
	public final query:CssMedia;
	public var last:Bool;
	public final view = Dom.view();

	public function new(media:String) {
		super();
		this.media = Frames.headless != null ? Frames.headless.serializeMedia(media) : media;
		query = CssMedia.text(media);
		last = matches();
	}

	public function matches():Bool
		return query.matches(Frames.context(view == Dom.window ? null : Dom.documentOf(view)));
}

// (Screen & ScreenOrientation targets)
class ScreenTarget {
	public function new() {}
}

class ScreenOrientationTarget extends EventTarget {
	public function new() {
		super();
	}
}

// (CaretPosition target for document.caretPositionFromPoint)
class CaretPos {
	public final offsetNode:Node;
	public final offset:Int;
	public final rect:Array<Float>;

	public function new(offsetNode:Node, offset:Int, rect:Array<Float>) {
		this.offsetNode = offsetNode;
		this.offset = offset;
		this.rect = rect;
	}
}

private typedef Observed = {target:Element, last:Array<Float>, state:Int};

private typedef SmoothAnim = {
	doc:Null<Document>,
	el:Null<Element>,
	startX:Float,
	startY:Float,
	targetX:Float,
	targetY:Float,
	step:Int,
	totalSteps:Int,
	onDone:Bool->Void
};

// (a ResizeObserver's or an IntersectionObserver's: its targets and callback)
class Watcher {
	public final callback:Dynamic;
	public final resize:Bool;
	public final targets:Array<Observed> = [];
	public var thresholds:Array<Float> = [0];
	public var root:Null<Element> = null;
	public var margin:Null<Array<Float>> = null;
	public var percent:Array<Bool> = [];
	public var marginText = "0px 0px 0px 0px";
	public var self:Dynamic = null;
	public var lastLayout = -1;
	public var lastScrollX = Math.NaN;
	public var lastScrollY = Math.NaN;
	public var dirty = true;
	// (the window whose script made it)
	public final view = Dom.view();

	public function new(callback, resize) {
		this.callback = callback;
		this.resize = resize;
	}
}

// The rendering's update as a script sees it (HTML 8.1.7.3) & CSSOM View Module:
// animation frame callbacks on helder's motion clock, ResizeObserver and
// IntersectionObserver, matchMedia / MediaQueryList, Window/Screen/Document/
// Element/HTMLElement/Range geometry, scrolling, hit-testing, and GeometryUtils.
@:access(helder.js.Builtins)
@:access(helder.engine.dom.EventTarget)
@:access(helder.engine.dom.Event)
@:access(helder.engine.dom.Document)
class Frames {
	static var callbacks:Array<{id:Int, fn:Dynamic}> = [];
	static var next = 1;
	static var scheduled = false;
	static var layoutVersion = 0;
	static var scrollHookedDoc:Null<Document> = null;
	static final watchers:Array<Watcher> = [];
	static final lists:Array<MediaList> = [];

	// Registered by Styles.setupInline() so closed-world dom.frames links no CSS parser
	public static var headless:Null<HeadlessEngine> = null;

	// Per-document viewport scroll & window position, and per-element scroll offsets (headless)
	static final docScroll = new ObjectMap<Document, {x:Float, y:Float}>();
	static final elScroll = new ObjectMap<Element, {x:Float, y:Float}>();
	static final docWinPos = new ObjectMap<Document, {x:Float, y:Float, w:Float, h:Float}>();
	static final activeDocAnim = new ObjectMap<Document, SmoothAnim>();
	static final activeElAnim = new ObjectMap<Element, SmoothAnim>();
	static final smoothAnims:Array<SmoothAnim> = [];
	static final pendingScrollEnds:Array<{target:EventTarget, bubbles:Bool}> = [];
	static var screenObj:Null<Dynamic> = null;
	static var orientationObj:Null<Dynamic> = null;
	static var domRectProto:Null<JsObject> = null;
	static var domRectReadOnlyProto:Null<JsObject> = null;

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
		Builtins.globals.set("requestIdleCallback", Builtins.native("requestIdleCallback", 1, (_, a, _) -> {
			if (!isCallable(arg(a, 0))) return error("TypeError", "Failed to execute 'requestIdleCallback' on 'Window': The callback provided as parameter 1 is not a function.");
			var cb = a[0];
			return call2(Builtins.globals.get("setTimeout"), undef(), Builtins.native("", 0, (_, _, _) -> {
				var deadline = new JsObject(Builtins.ObjectProto);
				deadline.setOwn("didTimeout", false);
				deadline.setOwn("timeRemaining", Builtins.native("timeRemaining", 0, (_, _, _) -> (50.0 : Float)));
				try call(cb, Builtins.globals, [deadline]) catch (e:Dynamic) Dom.report(e);
				return undef();
			}), 1.0);
		}));
		Builtins.globals.set("cancelIdleCallback", Builtins.native("cancelIdleCallback", 1, (_, a, _) -> {
			call1(Builtins.globals.get("clearTimeout"), undef(), arg(a, 0));
			return undef();
		}));
		Builtins.globals.set("matchMedia", Builtins.native("matchMedia", 1, (_, a, _) -> {
			if (a.length < 1) return error("TypeError", "Failed to execute 'matchMedia' on 'Window': 1 argument required, but only 0 present.");
			var l = new MediaList(str(a[0]));
			lists.push(l);
			var host = Dom.document.host;
			if (host != null && host.mediaChanged == null) host.mediaChanged = changes;
			return l.script = new JsDom(proto("MediaQueryList"), l);
		}));

		// Screen & ScreenOrientation (CSSOM View §4.3)
		var so = iface("ScreenOrientation", "EventTarget");
		attr(so, "type", t -> {
			self(t, ScreenOrientationTarget);
			return "landscape-primary";
		});
		attr(so, "angle", t -> {
			self(t, ScreenOrientationTarget);
			return 0.0;
		});
		Events.handler(so, "onchange", "change");
		promiseOp(so, "lock", 1, (t, _) -> {
			self(t, ScreenOrientationTarget);
			return undef();
		});
		op(so, "unlock", 0, (t, _) -> {
			self(t, ScreenOrientationTarget);
			return undef();
		});
		var soTarget = new ScreenOrientationTarget();
		orientationObj = soTarget.script = new JsDom(so, soTarget);

		var scr = iface("Screen", null);
		attr(scr, "availWidth", t -> { self(t, ScreenTarget); return context().width; });
		attr(scr, "availHeight", t -> { self(t, ScreenTarget); return context().height; });
		attr(scr, "width", t -> { self(t, ScreenTarget); return context().width; });
		attr(scr, "height", t -> { self(t, ScreenTarget); return context().height; });
		attr(scr, "colorDepth", t -> { self(t, ScreenTarget); return 24.0; });
		attr(scr, "pixelDepth", t -> { self(t, ScreenTarget); return 24.0; });
		attr(scr, "availLeft", t -> { self(t, ScreenTarget); return 0.0; });
		attr(scr, "availTop", t -> { self(t, ScreenTarget); return 0.0; });
		attr(scr, "orientation", t -> { self(t, ScreenTarget); return orientationObj; });
		screenObj = new JsDom(scr, new ScreenTarget());

		// Window CSSOM-View properties & methods (CSSOM View §4)
		var global = Dom.global;
		global.setOwn("innerWidth", new Accessor(Builtins.native("get innerWidth", 0, (_, _, _) -> context().width), null), 0);
		global.setOwn("innerHeight", new Accessor(Builtins.native("get innerHeight", 0, (_, _, _) -> context().height), null), 0);
		global.setOwn("outerWidth", new Accessor(Builtins.native("get outerWidth", 0, (_, _, _) -> context().width), null), 0);
		global.setOwn("outerHeight", new Accessor(Builtins.native("get outerHeight", 0, (_, _, _) -> context().height), null), 0);
		global.setOwn("screenX", new Accessor(Builtins.native("get screenX", 0, (_, _, _) -> winPos(Dom.document).x), null), 0);
		global.setOwn("screenY", new Accessor(Builtins.native("get screenY", 0, (_, _, _) -> winPos(Dom.document).y), null), 0);
		global.setOwn("screenLeft", new Accessor(Builtins.native("get screenLeft", 0, (_, _, _) -> winPos(Dom.document).x), null), 0);
		global.setOwn("screenTop", new Accessor(Builtins.native("get screenTop", 0, (_, _, _) -> winPos(Dom.document).y), null), 0);
		global.setOwn("scrollX", new Accessor(Builtins.native("get scrollX", 0, (_, _, _) -> getWinScroll(Dom.document).x), null), 0);
		global.setOwn("scrollY", new Accessor(Builtins.native("get scrollY", 0, (_, _, _) -> getWinScroll(Dom.document).y), null), 0);
		global.setOwn("pageXOffset", new Accessor(Builtins.native("get pageXOffset", 0, (_, _, _) -> getWinScroll(Dom.document).x), null), 0);
		global.setOwn("pageYOffset", new Accessor(Builtins.native("get pageYOffset", 0, (_, _, _) -> getWinScroll(Dom.document).y), null), 0);
		global.setOwn("devicePixelRatio", new Accessor(Builtins.native("get devicePixelRatio", 0, (_, _, _) -> context().resolution), null), 0);
		global.setOwn("screen", new Accessor(Builtins.native("get screen", 0, (_, _, _) -> screenObj), null), 0);

		var winScrollFn = Builtins.native("scroll", 0, (_, a, _) -> scrollPromiseOp(() -> windowScrollTo(a, false)));
		var winScrollToFn = Builtins.native("scrollTo", 0, (_, a, _) -> scrollPromiseOp(() -> windowScrollTo(a, false)));
		var winScrollByFn = Builtins.native("scrollBy", 0, (_, a, _) -> scrollPromiseOp(() -> windowScrollTo(a, true)));
		Builtins.globals.set("scroll", winScrollFn);
		Builtins.globals.set("scrollTo", winScrollToFn);
		Builtins.globals.set("scrollBy", winScrollByFn);
		global.setOwn("scroll", winScrollFn, 0);
		global.setOwn("scrollTo", winScrollToFn, 0);
		global.setOwn("scrollBy", winScrollByFn, 0);
		var winProto = proto("Window");
		if (winProto != null) Events.handler(winProto, "onscrollend", "scrollend");

		var moveToFn = Builtins.native("moveTo", 2, (_, a, _) -> {
			if (a.length < 2) return error("TypeError", "Failed to execute 'moveTo' on 'Window': 2 arguments required.");
			var p = winPos(Dom.document);
			p.x = long(a[0]);
			p.y = long(a[1]);
			return undef();
		});
		var moveByFn = Builtins.native("moveBy", 2, (_, a, _) -> {
			if (a.length < 2) return error("TypeError", "Failed to execute 'moveBy' on 'Window': 2 arguments required.");
			var p = winPos(Dom.document);
			p.x += long(a[0]);
			p.y += long(a[1]);
			return undef();
		});
		var resizeToFn = Builtins.native("resizeTo", 2, (_, a, _) -> {
			if (a.length < 2) return error("TypeError", "Failed to execute 'resizeTo' on 'Window': 2 arguments required.");
			return undef();
		});
		var resizeByFn = Builtins.native("resizeBy", 2, (_, a, _) -> {
			if (a.length < 2) return error("TypeError", "Failed to execute 'resizeBy' on 'Window': 2 arguments required.");
			return undef();
		});
		for (pair in [{n: "moveTo", f: moveToFn}, {n: "moveBy", f: moveByFn}, {n: "resizeTo", f: resizeToFn}, {n: "resizeBy", f: resizeByFn}]) {
			Builtins.globals.set(pair.n, pair.f);
			global.setOwn(pair.n, pair.f, 0);
		}

		// MediaQueryList & MediaQueryListEvent (CSSOM View §4.2)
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
			var e = new MediaChange(
				str(a[0]),
				absent(member(d, "media")) ? "" : str(member(d, "media")),
				memberBool(d, "matches"),
				memberBool(d, "bubbles"),
				memberBool(d, "cancelable")
			);
			var o = Events.object(e, protoFor(nt, "MediaQueryListEvent"));
			e.script = o;
			return o;
		});
		attr(change, "media", t -> self(t, MediaChange).media);
		attr(change, "matches", t -> self(t, MediaChange).matches);

		// CaretPosition (CSSOM View §5.1)
		var cp = iface("CaretPosition", null);
		attr(cp, "offsetNode", t -> wrap(self(t, CaretPos).offsetNode));
		attr(cp, "offset", t -> int(self(t, CaretPos).offset));
		op(cp, "getClientRect", 0, (t, _) -> {
			var r = self(t, CaretPos).rect;
			return r == null ? null : made(new Rect(r[0], r[1], r[2], r[3], true));
		});

		Geometry.setup();
		domRectProto = proto("DOMRect");
		domRectReadOnlyProto = proto("DOMRectReadOnly");

		// Document CSSOM-View extensions (CSSOM View §5)
		var docProto = proto("Document");
		if (docProto != null) {
			Events.handler(docProto, "onscrollend", "scrollend");
			attr(docProto, "scrollingElement", t -> wrap(scrollingElementOf(self(t, Document))));
			op(docProto, "elementFromPoint", 2, (t, a) -> {
				var doc = self(t, Document);
				var pt = requirePointArgs(a, "elementFromPoint", "Document");
				var list = elementsFromPointForRoot(doc, doc, pt.x, pt.y);
				return list.length > 0 ? wrap(list[0]) : null;
			});
			op(docProto, "elementsFromPoint", 2, (t, a) -> {
				var doc = self(t, Document);
				var pt = requirePointArgs(a, "elementsFromPoint", "Document");
				var list = elementsFromPointForRoot(doc, doc, pt.x, pt.y);
				return array([for (e in list) wrap(e)]);
			});
			op(docProto, "caretPositionFromPoint", 2, (t, a) -> {
				var doc = self(t, Document);
				var pt = requirePointArgs(a, "caretPositionFromPoint", "Document");
				var hit = caretAtOf(doc, pt.x, pt.y);
				return hit == null ? null : new JsDom(proto("CaretPosition"), new CaretPos(hit.node, hit.offset, hit.rect));
			});
			op(docProto, "caretRangeFromPoint", 0, (t, a) -> {
				var doc = self(t, Document);
				var x = absent(arg(a, 0)) ? 0.0 : num(a[0]);
				var y = absent(arg(a, 1)) ? 0.0 : num(a[1]);
				if (!Math.isFinite(x) || !Math.isFinite(y)) return null;
				var hit = caretAtOf(doc, x, y);
				if (hit == null) return null;
				var r = new Range(doc);
				try {
					r.setStart(hit.node, hit.offset);
					r.setEnd(hit.node, hit.offset);
				} catch (_:Dynamic) {}
				return Ranges.object(r);
			});
		}

		// ShadowRoot hit-testing (CSSOM View §5 / DocumentOrShadowRoot)
		function installShadowRoot(sr:JsObject) {
			op(sr, "elementFromPoint", 2, (t, a) -> {
				var root = self(t, ShadowRoot);
				var pt = requirePointArgs(a, "elementFromPoint", "ShadowRoot");
				var doc = root.ownerDocument;
				if (doc == null) return null;
				var list = elementsFromPointForRoot(root, doc, pt.x, pt.y);
				return list.length > 0 ? wrap(list[0]) : null;
			});
			op(sr, "elementsFromPoint", 2, (t, a) -> {
				var root = self(t, ShadowRoot);
				var pt = requirePointArgs(a, "elementsFromPoint", "ShadowRoot");
				var doc = root.ownerDocument;
				if (doc == null) return array([]);
				var list = elementsFromPointForRoot(root, doc, pt.x, pt.y);
				return array([for (e in list) wrap(e)]);
			});
		}
		var srProto = Bind.protos.get("ShadowRoot");
		if (srProto != null) {
			installShadowRoot(srProto);
		} else {
			var prevHook = Shadows.onShadowRootProto;
			Shadows.onShadowRootProto = sr -> {
				if (prevHook != null) prevHook(sr);
				installShadowRoot(sr);
			};
		}

		// Element CSSOM-View extensions (CSSOM View §6)
		var el = proto("Element");
		Events.handler(el, "onscrollend", "scrollend");
		var animProto = iface("Animation", "EventTarget");
		op(el, "getAnimations", 0, (t, _) -> {
			self(t, Element);
			return new JsArray(Builtins.ArrayProto);
		});
		var docProto = proto("Document");
		if (docProto != null) op(docProto, "getAnimations", 0, (t, _) -> {
			self(t, Document);
			return new JsArray(Builtins.ArrayProto);
		});
		op(el, "animate", 1, (t, a) -> {
			var targetEl = self(t, Element);
			var keyframes = arg(a, 0);
			var opts = arg(a, 1);
			var fill = "none";
			if (isObject(opts)) {
				var fv = get(opts, "fill");
				if (!absent(fv) && fv != null) fill = str(fv);
			}
			function cssPropName(k:String):String {
				if (k == "cssFloat" || k == "float") return "float";
				if (StringTools.startsWith(k, "--")) return k;
				var buf = new StringBuf();
				for (i in 0...k.length) {
					var c = k.charCodeAt(i);
					if (c >= 65 && c <= 90) {
						buf.addChar('-'.code);
						buf.addChar(c + 32);
					} else buf.addChar(c);
				}
				return buf.toString();
			}
			function applyFinalKeyframes() {
				if (Styles.block == null || absent(keyframes) || keyframes == null || !isObject(keyframes)) return;
				if (Std.isOfType(keyframes, JsArray)) {
					var arr:JsArray = cast keyframes;
					var n = arr.length;
					if (n > 0) {
						var last = get(arr, Std.string(n - 1));
						if (isObject(last)) {
							for (k in keys(last)) {
								if (k == "offset" || k == "easing" || k == "composite") continue;
								var v = get(last, k);
								if (!absent(v) && v != null) Styles.block.set(targetEl, cssPropName(k), str(v), "");
							}
						}
					}
				} else {
					for (k in keys(keyframes)) {
						if (k == "offset" || k == "easing" || k == "composite") continue;
						var v = get(keyframes, k);
						if (Std.isOfType(v, JsArray)) {
							var va:JsArray = cast v;
							if (va.length > 0) {
								var lv = get(va, Std.string(va.length - 1));
								if (!absent(lv) && lv != null) Styles.block.set(targetEl, cssPropName(k), str(lv), "");
							}
						} else if (!absent(v) && v != null) {
							Styles.block.set(targetEl, cssPropName(k), str(v), "");
						}
					}
				}
			}
			var readyP = makePromise();
			var finishedP = makePromise();
			var animTarget = new EventTarget();
			var animObj = new JsDom(animProto, animTarget);
			animTarget.script = animObj;
			animObj.setOwn("playState", "running", 0);
			animObj.setOwn("ready", readyP, 0);
			animObj.setOwn("finished", finishedP, 0);
			animObj.setOwn("onfinish", null, 0);
			var settled = false;
			function finishAnim() {
				if (settled) return;
				settled = true;
				if (fill == "forwards" || fill == "both") applyFinalKeyframes();
				animObj.setOwn("playState", "finished", 0);
				helder.js.Promises.resolve(finishedP, animObj);
				var onf = get(animObj, "onfinish");
				if (isCallable(onf)) try call1(onf, animObj, new Event("finish")) catch (e:Dynamic) Dom.report(e);
			}
			animObj.setOwn("commitStyles", Builtins.native("commitStyles", 0, (_, _, _) -> {
				applyFinalKeyframes();
				return undef();
			}), 0);
			animObj.setOwn("finish", Builtins.native("finish", 0, (_, _, _) -> {
				finishAnim();
				return undef();
			}), 0);
			animObj.setOwn("cancel", Builtins.native("cancel", 0, (_, _, _) -> {
				if (!settled) {
					settled = true;
					animObj.setOwn("playState", "idle", 0);
					helder.js.Promises.reject(finishedP, Bind.toError(new helder.engine.dom.DOMException("The user aborted a request.", "AbortError")));
				}
				return undef();
			}), 0);
			animObj.setOwn("play", Builtins.native("play", 0, (_, _, _) -> undef()), 0);
			animObj.setOwn("pause", Builtins.native("pause", 0, (_, _, _) -> undef()), 0);
			helder.js.Promises.resolve(readyP, animObj);
			callbacks.push({id: next++, fn: Builtins.native("", 1, (_, _, _) -> {
				finishAnim();
				return undef();
			})});
			schedule();
			return animObj;
		});
		el.setOwn("getBoundingClientRect", Builtins.native("getBoundingClientRect", 0, (t, _, _) -> elementBoundingRect(self(t, Element))), 0);
		op(el, "getClientRects", 0, (t, _) -> Geometry.makeRectList([for (b in rects(self(t, Element))) new Rect(b[0], b[1], b[2], b[3], true)]));
		op(el, "scrollIntoView", 0, (t, a) -> scrollPromiseOp(() -> {
			var v = arg(a, 0), e = self(t, Element);
			var block = "start", inl = "nearest", behavior = "auto";
			if (absent(v) || v == null) {
				block = "start";
				inl = "nearest";
			} else if (Std.isOfType(v, Bool)) {
				var top = bool(v);
				block = top ? "start" : "end";
				inl = "nearest";
			} else if (isObject(v)) {
				var d = dict(v);
				var bv = member(d, "behavior");
				if (!absent(bv)) {
					behavior = str(bv);
					if (behavior != "auto" && behavior != "instant" && behavior != "smooth")
						return error("TypeError", "Failed to execute 'scrollIntoView' on 'Element': Invalid behavior '" + behavior + "'.");
				}
				var bl = member(d, "block");
				if (!absent(bl)) {
					block = str(bl);
					if (block != "start" && block != "center" && block != "end" && block != "nearest")
						return error("TypeError", "Failed to execute 'scrollIntoView' on 'Element': Invalid block '" + block + "'.");
				}
				var il = member(d, "inline");
				if (!absent(il)) {
					inl = str(il);
					if (inl != "start" && inl != "center" && inl != "end" && inl != "nearest")
						return error("TypeError", "Failed to execute 'scrollIntoView' on 'Element': Invalid inline '" + inl + "'.");
				}
			} else {
				var top = bool(v);
				block = top ? "start" : "end";
				inl = "nearest";
			}
			var host = e.ownerDocument?.host;
			if (host != null) {
				e.scrollIntoView({block: block, "inline": inl, behavior: behavior});
				return resolvedScroll(false);
			}
			return headlessScrollIntoView(e, block, inl, behavior);
		}));
		op(el, "scroll", 0, (t, a) -> scrollPromiseOp(() -> elementScrollTo(self(t, Element), a, false)));
		op(el, "scrollTo", 0, (t, a) -> scrollPromiseOp(() -> elementScrollTo(self(t, Element), a, false)));
		op(el, "scrollBy", 0, (t, a) -> scrollPromiseOp(() -> elementScrollTo(self(t, Element), a, true)));
		attr(el, "clientWidth", t -> clientSize(self(t, Element), true));
		attr(el, "clientHeight", t -> clientSize(self(t, Element), false));
		attr(el, "clientLeft", t -> clientEdge(self(t, Element), true));
		attr(el, "clientTop", t -> clientEdge(self(t, Element), false));
		attr(el, "scrollWidth", t -> scrollSize(self(t, Element), true));
		attr(el, "scrollHeight", t -> scrollSize(self(t, Element), false));
		attr(el, "scrollTop", t -> getElScroll(self(t, Element), false), (t, v) -> setElScroll(self(t, Element), false, num(v)));
		attr(el, "scrollLeft", t -> getElScroll(self(t, Element), true), (t, v) -> setElScroll(self(t, Element), true, num(v)));
		op(el, "scrollParent", 0, (t, _) -> wrap(scrollParentOf(self(t, Element))));
		attr(el, "currentCSSZoom", t -> currentZoomOf(self(t, Element)));

		// HTMLElement CSSOM-View extensions (CSSOM View §9)
		var he = proto("HTMLElement");
		attr(he, "offsetWidth", t -> offsetSize(self(t, Element), true));
		attr(he, "offsetHeight", t -> offsetSize(self(t, Element), false));
		attr(he, "offsetLeft", t -> offsetPos(self(t, Element), true));
		attr(he, "offsetTop", t -> offsetPos(self(t, Element), false));
		attr(he, "offsetParent", t -> wrap(offsetParentOf(self(t, Element))));

		// (HTML 3.2.7: text as rendered, so with the computed styles)
		attr(he, "innerText", t -> RenderedText.of(self(t, Element)), (t, v) -> RenderedText.set(self(t, Element), v == null ? "" : str(v)));
		attr(he, "outerText", t -> RenderedText.of(self(t, Element)), (t, v) -> RenderedText.setOuter(self(t, Element), v == null ? "" : str(v)));

		// HTMLImageElement.x / .y (CSSOM View §9)
		var imgProto = Bind.protos.get("HTMLImageElement");
		if (imgProto != null) {
			attr(imgProto, "x", t -> imgCoord(self(t, Element), true));
			attr(imgProto, "y", t -> imgCoord(self(t, Element), false));
		}

		// checkVisibility (CSSOM View §6)
		op(el, "checkVisibility", 0, (t, a) -> checkVisibilityOf(self(t, Element), arg(a, 0)));

		// Range CSSOM-View extensions (CSSOM View §6)
		var rangeProto = proto("Range");
		if (rangeProto != null) {
			op(rangeProto, "getClientRects", 0, (t, _) -> {
				var rs = rangeRectsOf(self(t, Range));
				return Geometry.makeRectList([for (b in rs) new Rect(b[0], b[1], b[2], b[3], true)]);
			});
			rangeProto.setOwn("getBoundingClientRect", Builtins.native("getBoundingClientRect", 0, (t, _, _) -> rangeBoundingRect(self(t, Range))), 0);
		}

		// GeometryUtils mixin on Element, Text, Document (CSSOM View §10)
		for (pName in ["Element", "Text", "Document"]) {
			var p = proto(pName);
			if (p != null) installGeometryUtils(p);
		}

		Styles.setup();
		Builtins.globals.set("getComputedStyle", Builtins.native("getComputedStyle", 1, (_, a, _) -> {
			var el = of(arg(a, 0), Element, "Element");
			var pe = arg(a, 1);
			var pseudo = absent(pe) || pe == null ? null : str(pe);
			return new JsDom(proto("CSSStyleDeclaration"), new Styles.Computed(el, pseudo), true);
		}));

		var rs = iface("ResizeObserver", null, 1, (a, nt) -> watcher(a, nt, "ResizeObserver", true));
		var is = iface("IntersectionObserver", null, 1, (a, nt) -> {
			var o = watcher(a, nt, "IntersectionObserver", false);
			var w:Watcher = (o : JsDom).target;
			var d = dict(arg(a, 1));
			var root = member(d, "root");
			if (!absent(root) && root != null) w.root = of(root, Element, "Element");
			var rm = member(d, "rootMargin");
			if (!absent(rm) && str(rm) != "") {
				var parts = ~/\s+/g.split(StringTools.trim(str(rm))), n:Array<Float> = [], pc = [];
				for (p in parts) {
					var v = Std.parseFloat(p), unit = ~/^[-+0-9.eE]+/.replace(p, "").toLowerCase();
					if (parts.length > 4 || Math.isNaN(v) || unit != "px" && unit != "%" && !(unit == "" && v == 0))
						return error("SyntaxError", "Failed to construct 'IntersectionObserver': rootMargin must be specified in pixels or percent.");
					n.push(v);
					pc.push(unit == "%");
				}
				var at = switch n.length {
					case 1: [0, 0, 0, 0];
					case 2: [0, 1, 0, 1];
					case 3: [0, 1, 2, 1];
					case _: [0, 1, 2, 3];
				}
				w.margin = [for (k in at) n[k]];
				w.percent = [for (k in at) pc[k]];
				w.marginText = [for (k in at) n[k] + (pc[k] ? "%" : "px")].join(" ");
			}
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
		attr(is, "rootMargin", t -> self(t, Watcher).marginText);
		attr(is, "thresholds", t -> array(cast self(t, Watcher).thresholds));
		op(is, "takeRecords", 0, (t, _) -> array([]));
		for (p in [rs, is]) {
			op(p, "observe", 1, (t, a) -> {
				var w = self(t, Watcher), el = of(a[0], Element, "Element");
				for (o in w.targets) if (o.target == el) return undef();
				w.targets.push({target: el, last: null, state: -1});
				w.dirty = true;
				if (watchers.indexOf(w) < 0) watchers.push(w);
				for (host in [Dom.document.host, el.ownerDocument.host]) if (host != null && host.laidOut == null) host.laidOut = () -> {
					layoutVersion++;
					var ms = frameTimestamp(Clock.now);
					for (x in watchers.copy()) observe(x, ms);
				};
				if (!w.resize && scrollHookedDoc != Dom.document) {
					scrollHookedDoc = Dom.document;
					Dom.document.addEventListener("scroll", _ -> if (watchers.length > 0) schedule());
				}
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
		// (a window's program over: its observers and lists)
		Dom.unloads.push(scope -> {
			for (w in watchers.copy()) if (w.view == scope) watchers.remove(w);
			for (l in lists.copy()) if (l.view == scope) lists.remove(l);
		});
		for (name in ["ResizeObserverEntry", "IntersectionObserverEntry", "ResizeObserverSize"]) iface(name, null);
	}

	// ---- Window / Document / Element scroll helpers

	static function winPos(doc:Null<Document>):{x:Float, y:Float, w:Float, h:Float} {
		if (doc == null) return {x: 0, y: 0, w: 800, h: 600};
		var p = docWinPos.get(doc);
		if (p == null) {
			p = {x: 0, y: 0, w: 800, h: 600};
			docWinPos.set(doc, p);
		}
		return p;
	}

	public static function getWinScroll(doc:Null<Document>):{x:Float, y:Float} {
		if (doc == null) return {x: 0, y: 0};
		var h = doc.host;
		if (h != null) {
			var v = h.viewport();
			if (v.scrollX != null || v.scrollY != null) return {x: v.scrollX ?? 0.0, y: v.scrollY ?? 0.0};
		}
		var s = docScroll.get(doc);
		if (s == null) {
			s = {x: 0, y: 0};
			docScroll.set(doc, s);
		}
		return s;
	}

	static inline function normalizeScrollNum(v:Float):Float
		return Math.isFinite(v) ? v : 0.0;

	static function parseScrollArgs(a:Array<Dynamic>, relative:Bool):Null<{hasX:Bool, x:Float, hasY:Bool, y:Float, behavior:String}> {
		if (a.length == 0) return null;
		if (a.length == 1) {
			var v = a[0];
			if (absent(v) || v == null) return {hasX: false, x: 0, hasY: false, y: 0, behavior: "auto"};
			if (!isObject(v)) return error("TypeError", "Failed to execute scroll: parameter 1 is not of type 'ScrollToOptions'.");
			var d = dict(v);
			var behavior = "auto";
			var bv = member(d, "behavior");
			if (!absent(bv)) {
				behavior = str(bv);
				if (behavior != "auto" && behavior != "instant" && behavior != "smooth")
					return error("TypeError", "Failed to execute scroll: The provided value '" + behavior + "' is not a valid enum value of type ScrollBehavior.");
			}
			var lv = member(d, "left"), tv = member(d, "top");
			var hasX = !absent(lv), hasY = !absent(tv);
			return {
				hasX: hasX,
				x: hasX ? normalizeScrollNum(num(lv)) : 0.0,
				hasY: hasY,
				y: hasY ? normalizeScrollNum(num(tv)) : 0.0,
				behavior: behavior
			};
		}
		return {
			hasX: true,
			x: normalizeScrollNum(num(a[0])),
			hasY: true,
			y: normalizeScrollNum(num(a[1])),
			behavior: "auto"
		};
	}

	static function makePromise():helder.js.Promises.JsPromise {
		Builtins.installPromise();
		return new helder.js.Promises.JsPromise(helder.js.Promises.PromiseProto);
	}

	static function resolvedScroll(interrupted = false):helder.js.Promises.JsPromise {
		var p = makePromise();
		helder.js.Promises.resolve(p, object(["interrupted"], [interrupted]));
		return p;
	}

	static function scrollPromiseOp(fn:() -> helder.js.Promises.JsPromise):helder.js.Promises.JsPromise {
		try {
			return fn();
		} catch (e:Dynamic) {
			var p = makePromise();
			helder.js.Promises.reject(p, Bind.toError(e));
			return p;
		}
	}

	static function isSmoothForDoc(doc:Document, behavior:String):Bool {
		if (behavior == "smooth") return true;
		if (behavior == "instant") return false;
		var root = doc.documentElement;
		return root != null && headless != null && headless.scrollBehavior(root) == "smooth";
	}

	static function isSmoothForEl(e:Element, behavior:String):Bool {
		if (behavior == "smooth") return true;
		if (behavior == "instant") return false;
		return headless != null && headless.scrollBehavior(e) == "smooth";
	}

	static function cancelDocAnim(doc:Document) {
		var anim = activeDocAnim.get(doc);
		if (anim != null) {
			activeDocAnim.remove(doc);
			smoothAnims.remove(anim);
			anim.onDone(true);
		}
	}

	static function cancelElAnim(e:Element) {
		var anim = activeElAnim.get(e);
		if (anim != null) {
			activeElAnim.remove(e);
			smoothAnims.remove(anim);
			anim.onDone(true);
		}
	}

	static function dispatchScrollEvent(target:EventTarget, type:String, bubbles:Bool) {
		var ev = new Event(type, {bubbles: bubbles, cancelable: false});
		ev.isTrusted = true;
		target.dispatch(ev);
	}

	static function queueScrollEnd(target:EventTarget, bubbles:Bool) {
		for (p in pendingScrollEnds) if (p.target == target) return;
		pendingScrollEnds.push({target: target, bubbles: bubbles});
		schedule();
	}

	static function flushScrollEnds() {
		if (pendingScrollEnds.length == 0) return;
		var list = pendingScrollEnds.copy();
		pendingScrollEnds.resize(0);
		for (p in list) dispatchScrollEvent(p.target, "scrollend", p.bubbles);
	}

	static function windowScrollTo(a:Array<Dynamic>, relative:Bool):helder.js.Promises.JsPromise {
		var parsed = parseScrollArgs(a, relative);
		if (parsed == null) return resolvedScroll(false);
		var doc = Dom.document;
		if (doc == null) return resolvedScroll(false);
		if (doc.host != null) {
			var root = scrollingElementOf(doc) ?? doc.documentElement;
			if (root != null) hostScroll(root, parsed.hasX, parsed.x, parsed.hasY, parsed.y, relative, parsed.behavior);
			return resolvedScroll(false);
		}
		var s = getWinScroll(doc);
		var nx = parsed.hasX ? (relative ? s.x + parsed.x : parsed.x) : s.x;
		var ny = parsed.hasY ? (relative ? s.y + parsed.y : parsed.y) : s.y;
		var p = makePromise();
		applyWinScroll(doc, nx, ny, parsed.behavior, interrupted -> {
			helder.js.Promises.resolve(p, object(["interrupted"], [interrupted]));
		});
		return p;
	}

	static function applyWinScroll(doc:Document, nx:Float, ny:Float, behavior = "instant", ?onDone:Bool->Void):{dx:Float, dy:Float} {
		var s = getWinScroll(doc);
		var view = context();
		var rootSize = headless != null ? headless.rootScrollSize(doc) : {w: view.width, h: view.height};
		var maxX = Math.max(0.0, rootSize.w - view.width);
		var maxY = Math.max(0.0, rootSize.h - view.height);
		var cx = clamp(normalizeScrollNum(nx), 0.0, maxX);
		var cy = clamp(normalizeScrollNum(ny), 0.0, maxY);
		var dx = cx - s.x, dy = cy - s.y;
		cancelDocAnim(doc);
		if (cx == s.x && cy == s.y) {
			if (onDone != null) onDone(false);
			return {dx: 0.0, dy: 0.0};
		}
		if (isSmoothForDoc(doc, behavior)) {
			var anim:SmoothAnim = {
				doc: doc,
				el: null,
				startX: s.x,
				startY: s.y,
				targetX: cx,
				targetY: cy,
				step: 0,
				totalSteps: 2,
				onDone: onDone != null ? onDone : _ -> {}
			};
			activeDocAnim.set(doc, anim);
			smoothAnims.push(anim);
			schedule();
			return {dx: dx, dy: dy};
		}
		s.x = cx;
		s.y = cy;
		dispatchScrollEvent(doc, "scroll", true);
		queueScrollEnd(doc, true);
		if (onDone != null) onDone(false);
		return {dx: dx, dy: dy};
	}

	// (a hosted document's element or viewport scrolled: each axis given)
	static function hostScroll(e:Element, hasX:Bool, x:Float, hasY:Bool, y:Float, relative:Bool, behavior:String) {
		var doc = e.ownerDocument, a = hostedArea(e);
		if (a == null) return;
		var smooth = behavior == "smooth" || behavior == "auto" && doc.host.computed(e, "scroll-behavior") == "smooth";
		doc.host.scrollTo(isViewportScroller(e, doc) ? null : e, hasX ? normalizeScrollNum(x) + (relative ? a[4] : 0) : a[4],
			hasY ? normalizeScrollNum(y) + (relative ? a[5] : 0) : a[5], smooth);
	}

	static function elementScrollTo(e:Element, a:Array<Dynamic>, relative:Bool):helder.js.Promises.JsPromise {
		var parsed = parseScrollArgs(a, relative);
		if (parsed == null) return resolvedScroll(false);
		var doc = e.ownerDocument;
		if (doc != null && doc.host != null) {
			if (e.isConnected) hostScroll(e, parsed.hasX, parsed.x, parsed.hasY, parsed.y, relative, parsed.behavior);
			return resolvedScroll(false);
		}
		if (doc != null && isViewportScroller(e, doc)) {
			var s = getWinScroll(doc);
			var nx = parsed.hasX ? (relative ? s.x + parsed.x : parsed.x) : s.x;
			var ny = parsed.hasY ? (relative ? s.y + parsed.y : parsed.y) : s.y;
			var p = makePromise();
			applyWinScroll(doc, nx, ny, parsed.behavior, interrupted -> {
				helder.js.Promises.resolve(p, object(["interrupted"], [interrupted]));
			});
			return p;
		}
		var m = metricsOf(e);
		if (m == null || !m.isScrollContainer) return resolvedScroll(false);
		var cur = elScroll.get(e);
		var curX = cur == null ? 0.0 : cur.x;
		var curY = cur == null ? 0.0 : cur.y;
		var nx = parsed.hasX ? (relative ? curX + parsed.x : parsed.x) : curX;
		var ny = parsed.hasY ? (relative ? curY + parsed.y : parsed.y) : curY;
		var p = makePromise();
		applyElScroll(e, m, nx, ny, parsed.behavior, interrupted -> {
			helder.js.Promises.resolve(p, object(["interrupted"], [interrupted]));
		});
		return p;
	}

	static function applyElScroll(e:Element, m:BoxMetrics, nx:Float, ny:Float, behavior = "instant", ?onDone:Bool->Void):{dx:Float, dy:Float} {
		var cw = clientSizeFromMetrics(e, m, true);
		var ch = clientSizeFromMetrics(e, m, false);
		var maxSpanX = Math.max(0.0, m.scrollWidth - cw);
		var maxSpanY = Math.max(0.0, m.scrollHeight - ch);
		var negX = isNegScrollX(m);
		var negY = isNegScrollY(m);
		var minX = negX ? -maxSpanX : 0.0;
		var maxX = negX ? 0.0 : maxSpanX;
		var minY = negY ? -maxSpanY : 0.0;
		var maxY = negY ? 0.0 : maxSpanY;
		var cx = m.isScrollableX ? clamp(normalizeScrollNum(nx), minX, maxX) : 0.0;
		var cy = m.isScrollableY ? clamp(normalizeScrollNum(ny), minY, maxY) : 0.0;
		var cur = elScroll.get(e);
		var prevX = cur == null ? 0.0 : cur.x;
		var prevY = cur == null ? 0.0 : cur.y;
		var dx = cx - prevX, dy = cy - prevY;
		cancelElAnim(e);
		if (cx == prevX && cy == prevY) {
			if (onDone != null) onDone(false);
			return {dx: 0.0, dy: 0.0};
		}
		if (isSmoothForEl(e, behavior)) {
			var anim:SmoothAnim = {
				doc: null,
				el: e,
				startX: prevX,
				startY: prevY,
				targetX: cx,
				targetY: cy,
				step: 0,
				totalSteps: 2,
				onDone: onDone != null ? onDone : _ -> {}
			};
			activeElAnim.set(e, anim);
			smoothAnims.push(anim);
			schedule();
			return {dx: dx, dy: dy};
		}
		if (cur == null) {
			cur = {x: cx, y: cy};
			elScroll.set(e, cur);
		} else {
			cur.x = cx;
			cur.y = cy;
		}
		dispatchScrollEvent(e, "scroll", false);
		queueScrollEnd(e, false);
		if (onDone != null) onDone(false);
		return {dx: dx, dy: dy};
	}

	static function tickSmoothAnims() {
		var list = smoothAnims.copy();
		for (anim in list) {
			if (smoothAnims.indexOf(anim) < 0) continue;
			anim.step++;
			var done = anim.step >= anim.totalSteps;
			var frac = anim.step / anim.totalSteps;
			var nx = done ? anim.targetX : Math.round(anim.startX + (anim.targetX - anim.startX) * frac);
			var ny = done ? anim.targetY : Math.round(anim.startY + (anim.targetY - anim.startY) * frac);
			if (anim.doc != null) {
				var doc = anim.doc;
				var s = getWinScroll(doc);
				var changed = nx != s.x || ny != s.y;
				s.x = nx;
				s.y = ny;
				if (changed) dispatchScrollEvent(doc, "scroll", true);
				if (done) {
					activeDocAnim.remove(doc);
					smoothAnims.remove(anim);
					dispatchScrollEvent(doc, "scrollend", true);
					anim.onDone(false);
				}
			} else if (anim.el != null) {
				var e = anim.el;
				var m = metricsOf(e);
				if (m == null || m.displayNone || m.rects.length == 0) {
					activeElAnim.remove(e);
					smoothAnims.remove(anim);
					anim.onDone(true);
					continue;
				}
				var cur = elScroll.get(e);
				var prevX = cur == null ? 0.0 : cur.x;
				var prevY = cur == null ? 0.0 : cur.y;
				if (cur == null) {
					cur = {x: nx, y: ny};
					elScroll.set(e, cur);
				} else {
					cur.x = nx;
					cur.y = ny;
				}
				if (nx != prevX || ny != prevY) dispatchScrollEvent(e, "scroll", false);
				if (done) {
					activeElAnim.remove(e);
					smoothAnims.remove(anim);
					dispatchScrollEvent(e, "scrollend", false);
					anim.onDone(false);
				}
			}
		}
	}

	static function isVerticalMode(wm:String):Bool
		return wm == "vertical-lr" || wm == "vertical-rl" || wm == "sideways-lr" || wm == "sideways-rl";

	static function isNegScrollX(m:BoxMetrics):Bool {
		var vert = isVerticalMode(m.writingMode);
		var rtl = m.direction == "rtl";
		return (!vert && rtl) || m.writingMode == "vertical-rl" || m.writingMode == "sideways-rl";
	}

	static function isNegScrollY(m:BoxMetrics):Bool {
		var vert = isVerticalMode(m.writingMode);
		var rtl = m.direction == "rtl";
		return vert && ((m.writingMode == "sideways-lr" && !rtl) || (m.writingMode != "sideways-lr" && rtl));
	}

	static function getElScroll(e:Element, across:Bool):Float {
		var doc = e.ownerDocument;
		if (doc == null) return 0.0;
		if (doc.host != null) {
			if (!e.isConnected || doc.mode == Quirks && e == doc.documentElement) return 0.0;
			if (isViewportScroller(e, doc)) {
				var s = getWinScroll(doc);
				return across ? s.x : s.y;
			}
			var a = doc.host.scrollArea(e);
			return a == null ? 0.0 : across ? a[4] : a[5];
		}
		if (isViewportScroller(e, doc)) {
			var s = getWinScroll(doc);
			return across ? s.x : s.y;
		}
		// In quirks mode, documentElement.scrollTop/Left is 0 when body is the scrollingElement
		if (doc.mode == Quirks && e == doc.documentElement && scrollingElementOf(doc) == doc.body) return 0.0;
		var m = metricsOf(e);
		if (m == null || !m.isScrollContainer) return 0.0;
		var cur = elScroll.get(e);
		if (cur == null) return 0.0;
		var cw = clientSizeFromMetrics(e, m, true);
		var ch = clientSizeFromMetrics(e, m, false);
		if (across) {
			var maxSpanX = Math.max(0.0, m.scrollWidth - cw);
			var negX = isNegScrollX(m);
			return clamp(cur.x, negX ? -maxSpanX : 0.0, negX ? 0.0 : maxSpanX);
		}
		var maxSpanY = Math.max(0.0, m.scrollHeight - ch);
		var negY = isNegScrollY(m);
		return clamp(cur.y, negY ? -maxSpanY : 0.0, negY ? 0.0 : maxSpanY);
	}

	static function setElScroll(e:Element, across:Bool, val:Float) {
		var doc = e.ownerDocument;
		if (doc == null) return;
		if (doc.host != null) {
			if (!e.isConnected || doc.mode == Quirks && e == doc.documentElement) return;
			hostScroll(e, across, val, !across, val, false, "auto");
			return;
		}
		if (isViewportScroller(e, doc)) {
			var s = getWinScroll(doc);
			if (across) applyWinScroll(doc, val, s.y, "auto") else applyWinScroll(doc, s.x, val, "auto");
			return;
		}
		if (doc.mode == Quirks && e == doc.documentElement && scrollingElementOf(doc) == doc.body) return;
		var m = metricsOf(e);
		if (m == null || !m.isScrollContainer) return;
		var cur = elScroll.get(e);
		var cx = cur == null ? 0.0 : cur.x;
		var cy = cur == null ? 0.0 : cur.y;
		if (across) applyElScroll(e, m, val, cy, "auto") else applyElScroll(e, m, cx, val, "auto");
	}

	static function composedParentEl(n:Node):Null<Element> {
		var cur:Null<Node> = n.parentNode;
		while (cur != null) {
			if (cur.nodeType == Node.ELEMENT_NODE) return cast cur;
			if (Std.isOfType(cur, ShadowRoot)) {
				cur = (cast cur : ShadowRoot).host;
				if (cur != null && cur.nodeType == Node.ELEMENT_NODE) return cast cur;
			} else {
				return null;
			}
		}
		return null;
	}

	// Next element up the containing-block chain for e (returns null if CB is initial containing block / viewport)
	static function containingBlockElement(e:Element, m:Null<BoxMetrics>):Null<Element> {
		if (m != null && m.isFixed) {
			var p = composedParentEl(e);
			while (p != null) {
				var pm = metricsOf(p);
				if (pm != null && pm.isFixedCb) return p;
				p = composedParentEl(p);
			}
			return null;
		}
		if (m != null && m.isAbsolute) {
			var p = composedParentEl(e);
			while (p != null) {
				var pm = metricsOf(p);
				if (pm != null && (pm.isPositioned || pm.isFixedCb)) return p;
				p = composedParentEl(p);
			}
			return null;
		}
		var p = composedParentEl(e);
		while (p != null) {
			var pm = metricsOf(p);
			if (pm == null || !pm.displayContents) return p;
			p = composedParentEl(p);
		}
		return null;
	}

	static function flipAlign(align:String):String {
		return switch align {
			case "start": "end";
			case "end": "start";
			case _: align;
		};
	}

	static function headlessScrollIntoView(e:Element, block:String, inl:String, behavior = "auto"):helder.js.Promises.JsPromise {
		var doc = e.ownerDocument;
		if (!shown(doc) || !e.isConnected) return resolvedScroll(false);
		var m = metricsOf(e);
		if (m == null || m.rects.length == 0) return resolvedScroll(false);
		var eb = unionRects(m.rects); // document coordinates
		var sm = m.scrollMargin;
		var tL = eb[0] - sm[3];
		var tT = eb[1] - sm[0];
		var tR = eb[0] + eb[2] + sm[1];
		var tB = eb[1] + eb[3] + sm[2];

		var p = makePromise();
		var pending = 1; // +1 for synchronous walk completion
		var anyInterrupted = false;
		function oneDone(interrupted:Bool) {
			if (interrupted) anyInterrupted = true;
			pending--;
			if (pending == 0) helder.js.Promises.resolve(p, object(["interrupted"], [anyInterrupted]));
		}

		// Walk containing-block ancestor chain inner-to-outer
		var fixedToViewport = false;
		var curEl = e;
		var curM:Null<BoxMetrics> = m;
		while (true) {
			if (curM != null && curM.isFixed) {
				var cb = containingBlockElement(curEl, curM);
				if (cb == null) {
					fixedToViewport = true;
					break;
				}
				curEl = cb;
			} else {
				curEl = containingBlockElement(curEl, curM);
				if (curEl == null) break;
			}
			if (isViewportScroller(curEl, doc)) break;
			curM = metricsOf(curEl);
			if (curM != null && curM.isScrollContainer && curM.rects.length > 0) {
				var pb = curM.rects[0];
				var cw = Math.max(0.0, pb[2] - curM.border[3] - curM.border[1]);
				var ch = Math.max(0.0, pb[3] - curM.border[0] - curM.border[2]);
				var cur = elScroll.get(curEl);
				var sx = cur == null ? 0.0 : cur.x;
				var sy = cur == null ? 0.0 : cur.y;
				var vert = isVerticalMode(curM.writingMode);
				var negX = isNegScrollX(curM);
				var negY = isNegScrollY(curM);
				var xAlign = vert ? block : inl;
				var yAlign = vert ? inl : block;
				if (negX) xAlign = flipAlign(xAlign);
				if (negY) yAlign = flipAlign(yAlign);
				var port0X = negX ? (curM.contentMinX + Math.max(cw, curM.scrollWidth) - cw) : curM.contentMinX;
				var port0Y = negY ? (curM.contentMinY + Math.max(ch, curM.scrollHeight) - ch) : curM.contentMinY;
				var sp = curM.scrollPadding;
				var nx = computeAlignAxis(sx, tL, tR, port0X, cw, sp[3], sp[1], xAlign);
				var ny = computeAlignAxis(sy, tT, tB, port0Y, ch, sp[0], sp[2], yAlign);
				pending++;
				var delta = applyElScroll(curEl, curM, nx, ny, behavior, oneDone);
				tL -= delta.dx;
				tR -= delta.dx;
				tT -= delta.dy;
				tB -= delta.dy;
			}
		}
		if (!fixedToViewport) {
			// Finally scroll the viewport
			var view = context();
			var ws = getWinScroll(doc);
			var rootEl = doc.documentElement;
			var rm = rootEl != null ? metricsOf(rootEl) : null;
			var rSp = rm != null ? rm.scrollPadding : [0.0, 0.0, 0.0, 0.0];
			var vert = rm != null && isVerticalMode(rm.writingMode);
			var xAlign = vert ? block : inl;
			var yAlign = vert ? inl : block;
			var ny = computeAlignAxis(ws.y, tT, tB, 0.0, view.height, rSp[0], rSp[2], yAlign);
			var nx = computeAlignAxis(ws.x, tL, tR, 0.0, view.width, rSp[3], rSp[1], xAlign);
			pending++;
			applyWinScroll(doc, nx, ny, behavior, oneDone);
		}
		oneDone(false);
		return p;
	}

	static function computeAlignAxis(curScroll:Float, tStart:Float, tEnd:Float, portOrigin0:Float, portSize:Float, padStart:Float, padEnd:Float, align:String):Float {
		var effPort = Math.max(0.0, portSize - padStart - padEnd);
		var portStart = portOrigin0 + curScroll + padStart;
		var portEnd = portStart + effPort;
		var tSize = tEnd - tStart;
		return switch align {
			case "start":
				tStart - portOrigin0 - padStart;
			case "end":
				tEnd - portOrigin0 - (portSize - padEnd);
			case "center":
				(tStart + tEnd) / 2.0 - portOrigin0 - padStart - effPort / 2.0;
			case _: // "nearest"
				if (tStart < portStart && tEnd > portEnd) {
					curScroll;
				} else if (tStart < portStart && tEnd <= portEnd) {
					// Target is before scrollport
					if (tSize <= effPort) tStart - portOrigin0 - padStart
					else tEnd - portOrigin0 - (portSize - padEnd);
				} else if (tEnd > portEnd && tStart >= portStart) {
					// Target is after scrollport
					if (tSize <= effPort) tEnd - portOrigin0 - (portSize - padEnd)
					else tStart - portOrigin0 - padStart;
				} else {
					curScroll;
				}
		};
	}

	static inline function clamp(v:Float, lo:Float, hi:Float):Float
		return v < lo ? lo : (v > hi ? hi : v);

	// ---- scrollingElement, client*, scroll*, offset*, scrollParent

	static function isPotentiallyScrollable(e:Element, doc:Document):Bool {
		var m = metricsOf(e);
		if (m == null) return false;
		if (m.overflowX == "visible" && m.overflowY == "visible") return false;
		var root = doc.documentElement;
		if (root == null) return false;
		var rm = metricsOf(root);
		if (rm == null) return false;
		return rm.overflowX != "visible" || rm.overflowY != "visible";
	}

	static function scrollingElementOf(doc:Document):Null<Element> {
		if (doc.mode == Quirks) {
			var body = doc.body;
			if (body != null && !isPotentiallyScrollable(body, doc)) return body;
			return null;
		}
		return doc.documentElement;
	}

	static function isViewportScroller(e:Element, doc:Document):Bool {
		if (doc.mode == Quirks) return e == doc.body && scrollingElementOf(doc) == e;
		return e == doc.documentElement;
	}

	static function metricsOf(e:Element):Null<BoxMetrics> {
		if (e.ownerDocument != Dom.document || !e.isConnected) return null;
		if (e.ownerDocument.host != null) return null;
		return headless == null ? null : headless.metrics(e);
	}

	static function clientSizeFromMetrics(e:Element, m:BoxMetrics, across:Bool):Float {
		if (m.rects.length == 0 || m.isInline) return 0.0;
		var b = m.rects[0];
		if (e.localName == "table" && (e.namespaceURI == null || e.namespaceURI == "http://www.w3.org/1999/xhtml")) {
			return across ? b[2] : b[3];
		}
		return across
			? Math.max(0.0, b[2] - m.border[3] - m.border[1])
			: Math.max(0.0, b[3] - m.border[0] - m.border[2]);
	}

	static function clientSize(e:Element, across:Bool):Float {
		var doc = e.ownerDocument;
		if (!shown(doc) || !e.isConnected) return 0.0;
		if (isViewportScroller(e, doc)) return viewportSize(across, doc);
		if (doc.host != null) {
			var l = hosted(e);
			if (l == null || inlineBox(e)) return 0.0;
			return Math.round(across ? l[2] - l[5] - l[7] : l[3] - l[4] - l[6]);
		}
		var m = metricsOf(e);
		if (m == null || m.rects.length == 0 || m.isInline) return 0.0;
		return Math.round(clientSizeFromMetrics(e, m, across));
	}

	static function clientEdge(e:Element, left:Bool):Float {
		var doc = e.ownerDocument;
		if (!shown(doc) || !e.isConnected) return 0.0;
		if (e.localName == "table" && (e.namespaceURI == null || e.namespaceURI == "http://www.w3.org/1999/xhtml")) return 0.0;
		if (doc.host != null) {
			var l = hosted(e);
			return l == null ? 0.0 : Math.round(left ? l[7] : l[4]);
		}
		var m = metricsOf(e);
		if (m == null || m.rects.length == 0 || m.isInline) return 0.0;
		return Math.round(left ? m.border[3] : m.border[0]);
	}

	// (an inline box, not a replaced one: no client or scroll size)
	static function inlineBox(e:Element):Bool
		return e.ownerDocument.host.computed(e, "display") == "inline" && switch e.localName {
			case "img" | "video" | "canvas" | "svg" | "iframe" | "input" | "textarea" | "select" | "button" | "object" | "embed": false;
			case _: true;
		}

	static function scrollSize(e:Element, across:Bool):Float {
		var doc = e.ownerDocument;
		if (!shown(doc) || !e.isConnected) return 0.0;
		if (isViewportScroller(e, doc)) {
			var vw = viewportSize(across, doc);
			if (doc.host != null) {
				var a = hostedArea(e);
				return a == null ? vw : Math.round(across ? a[2] : a[3]);
			}
			if (headless != null) {
				var rs = headless.rootScrollSize(doc);
				return Math.round(Math.max(vw, across ? rs.w : rs.h));
			}
			return vw;
		}
		if (doc.host != null) {
			if (inlineBox(e)) return 0.0;
			var a = hostedArea(e);
			return a == null ? 0.0 : Math.round(across ? a[2] : a[3]);
		}
		var m = metricsOf(e);
		if (m == null || m.rects.length == 0) return 0.0;
		return Math.round(across ? m.scrollWidth : m.scrollHeight);
	}

	static inline function isHtmlBody(e:Element):Bool
		return e.localName == "body" && (e.namespaceURI == null || e.namespaceURI == "http://www.w3.org/1999/xhtml");

	static function offsetParentOf(e:Element):Null<Element> {
		var doc = e.ownerDocument;
		if (!shown(doc) || !e.isConnected) return null;
		if (e == doc.documentElement || isHtmlBody(e)) return null;
		if (doc.host != null) {
			if (rects(e).length == 0) return null;
			var pos = doc.host.computed(e, "position");
			if (pos == "fixed") return null;
			var p = e.parentElement;
			while (p != null) {
				if (p == doc.body) return p;
				var pPos = doc.host.computed(p, "position");
				if (pPos != null && pPos != "" && pPos != "static") return p;
				if ((pos == null || pos == "" || pos == "static") && (p.localName == "td" || p.localName == "th" || p.localName == "table")) return p;
				p = p.parentElement;
			}
			return null;
		}
		var m = metricsOf(e);
		if (m == null || m.rects.length == 0 || m.displayNone || m.displayContents) return null;
		if (m.isFixed) {
			var p = composedParentEl(e);
			while (p != null) {
				var pm = metricsOf(p);
				if (pm != null && pm.isFixedCb) return p;
				p = composedParentEl(p);
			}
			return null;
		}
		var p = e.parentElement;
		while (p != null) {
			if (p == doc.body) return p;
			var pm = metricsOf(p);
			if (pm != null && (pm.isPositioned || pm.isFixedCb)) return p;
			if (!m.isPositioned && pm != null && pm.isTableOrCell) return p;
			p = p.parentElement;
		}
		return null;
	}

	static function offsetSize(e:Element, across:Bool):Float {
		var doc = e.ownerDocument;
		if (!shown(doc) || !e.isConnected) return 0.0;
		if (doc.host != null) {
			var l = hosted(e);
			return l == null ? 0.0 : Math.round(across ? l[2] : l[3]);
		}
		var m = metricsOf(e);
		if (m == null || m.rects.length == 0) return 0.0;
		var b = unionRects(m.rects);
		return Math.round(across ? b[2] : b[3]);
	}

	static function offsetPos(e:Element, across:Bool):Float {
		var doc = e.ownerDocument;
		if (!shown(doc) || !e.isConnected) return 0.0;
		if (isHtmlBody(e)) return 0.0;
		if (doc.host != null) {
			var l = hosted(e);
			if (l == null) return 0.0;
			var p = offsetParentOf(e), o = p == null || p == doc.body && (doc.host.computed(p, "position") ?? "static") == "static" ? null : doc.host.layout(p);
			return Math.round(across ? l[0] - (o == null ? 0 : o[0] + o[7]) : l[1] - (o == null ? 0 : o[1] + o[4]));
		}
		var m = metricsOf(e);
		if (m == null || m.rects.length == 0) return 0.0;
		// First fragment border-box top-left in document coordinates
		var first = m.rects[0];
		var ex = first[0], ey = first[1];
		var op = offsetParentOf(e);
		if (op == null) return Math.round(across ? ex : ey);
		var opm = metricsOf(op);
		if (opm == null || opm.rects.length == 0) return Math.round(across ? ex : ey);
		// CSSOM View §9: if offsetParent is the HTML body element and not positioned, offset is relative to initial containing block (0, 0)
		if (op == doc.body && !opm.isPositioned) return Math.round(across ? ex : ey);
		var opFirst = opm.rects[0];
		// CSSOM View §9: for an inline offsetParent, offset is relative to the border edge of its first box (not padding edge)
		var refX = opm.isInline ? opFirst[0] : opFirst[0] + opm.border[3];
		var refY = opm.isInline ? opFirst[1] : opFirst[1] + opm.border[0];
		return Math.round(across ? ex - refX : ey - refY);
	}

	static function currentZoomOf(e:Element):Float {
		var doc = e.ownerDocument;
		if (!shown(doc) || !e.isConnected) return 1.0;
		var em = metricsOf(e);
		if (em == null || em.displayNone || em.rects.length == 0) return 1.0;
		var z = 1.0;
		var cur:Null<Element> = e;
		while (cur != null) {
			var m = metricsOf(cur);
			if (m != null && m.zoom > 0) z *= m.zoom;
			cur = composedParentEl(cur);
		}
		return z;
	}

	static function imgCoord(e:Element, across:Bool):Float {
		var doc = e.ownerDocument;
		if (!shown(doc) || !e.isConnected) return 0.0;
		var rs = rects(e);
		if (rs.length == 0) return 0.0;
		var b = unionRects(rs);
		return Math.round(across ? b[0] : b[1]);
	}

	static function scrollParentOf(e:Element):Null<Element> {
		var doc = e.ownerDocument;
		if (!shown(doc) || !e.isConnected) return null;
		var se = scrollingElementOf(doc);
		if (e == doc.documentElement || e == se) return null;
		var m = metricsOf(e);
		if (m == null || m.rects.length == 0 || m.displayNone || m.displayContents) return null;

		var cur:Element = e;
		var curM:Null<BoxMetrics> = m;
		while (true) {
			if (curM != null && curM.isFixed) {
				var cb = containingBlockElement(cur, curM);
				if (cb == null) return null; // Fixed to initial containing block / viewport
				cur = cb;
			} else {
				var cb = containingBlockElement(cur, curM);
				if (cb == null) return se;
				cur = cb;
			}
			if (cur == doc.documentElement) return se;
			curM = metricsOf(cur);
			if (curM != null && curM.isScrollContainer && !isViewportScroller(cur, doc)) return cur;
		}
	}

	static function isHiddenByClosedDetails(e:Element):Bool {
		var child:Element = e;
		var p = e.parentElement;
		while (p != null) {
			if (p.localName == "details" && !p.hasAttribute("open")) {
				// First direct <summary> element child stays visible; everything else inside closed <details> is hidden
				var firstSummary:Null<Element> = null;
				var c = p.firstChild;
				while (c != null) {
					if (c.nodeType == Node.ELEMENT_NODE && (cast c : Element).localName == "summary") {
						firstSummary = cast c;
						break;
					}
					c = c.nextSibling;
				}
				if (firstSummary == null || child != firstSummary) return true;
			}
			child = p;
			p = p.parentElement;
		}
		return false;
	}

	static function checkVisibilityOf(e:Element, optArg:Dynamic):Bool {
		var doc = e.ownerDocument;
		if (!shown(doc) || !e.isConnected) return false;
		if (isHiddenByClosedDetails(e)) return false;
		var d = absent(optArg) || optArg == null ? null : dict(optArg);
		inline function asked(k:String) return d != null && bool(member(d, k));
		var checkVis = asked("checkVisibilityCSS") || asked("visibilityProperty");
		var checkOp = asked("checkOpacity") || asked("opacityProperty");
		var checkCv = asked("contentVisibilityAuto");

		var host = doc.host;
		if (host != null) {
			if (rects(e).length == 0) return false;
			if (checkVis) {
				var v = host.computed(e, "visibility");
				if (v == "hidden" || v == "collapse") return false;
			}
			if (checkOp) {
				var cur:Null<Element> = e;
				while (cur != null) {
					if (host.computed(cur, "opacity") == "0") return false;
					cur = cur.parentElement;
				}
			}
			return true;
		}
		if (headless == null) return false;
		var m = headless.metrics(e);
		if (m == null || m.displayNone || m.displayContents || m.rects.length == 0) return false;
		if (checkVis) {
			var v = headless.computed(e, "visibility", null);
			if (v == "hidden" || v == "collapse") return false;
		}
		if (checkOp) {
			var cur:Null<Element> = e;
			while (cur != null) {
				var op = headless.computed(cur, "opacity", null);
				if (op == "0") return false;
				cur = cur.parentElement;
			}
		}
		if (checkCv) {
			var cur:Null<Element> = e;
			while (cur != null) {
				var cv = headless.computed(cur, "content-visibility", null);
				if (cv == "hidden") return false;
				if (cv == "auto") {
					var b = bounds(cur);
					var v = context();
					if (b[0] + b[2] < 0 || b[1] + b[3] < 0 || b[0] > v.width || b[1] > v.height) return false;
				}
				cur = cur.parentElement;
			}
		}
		return true;
	}

	// ---- Hit testing & caret

	static function requirePointArgs(a:Array<Dynamic>, method:String, ifaceName:String):{x:Float, y:Float} {
		if (a.length < 2)
			return error("TypeError", 'Failed to execute \'$method\' on \'$ifaceName\': 2 arguments required, but only ${a.length} present.');
		var x = num(a[0]);
		var y = num(a[1]);
		if (!Math.isFinite(x) || !Math.isFinite(y))
			return error("TypeError", 'Failed to execute \'$method\' on \'$ifaceName\': The provided double value is non-finite.');
		return {x: x, y: y};
	}

	static function rootOf(n:Node):Node {
		var r = n;
		while (r.parentNode != null) r = r.parentNode;
		return r;
	}

	static function isShadowInclusiveAncestor(ancestorRoot:Node, nodeRoot:Node):Bool {
		var cur:Null<Node> = nodeRoot;
		while (cur != null) {
			if (cur == ancestorRoot) return true;
			if (Std.isOfType(cur, ShadowRoot)) {
				var host = (cast cur : ShadowRoot).host;
				cur = host != null ? rootOf(host) : null;
			} else {
				return false;
			}
		}
		return false;
	}

	static function elementsFromPointForRoot(targetRoot:Node, doc:Document, x:Float, y:Float):Array<Element> {
		var raw = elementsFromPointOf(doc, x, y);
		var out:Array<Element> = [];
		var seen = new ObjectMap<Element, Bool>();
		for (el in raw) {
			var cur:Null<Element> = el;
			while (cur != null) {
				var r = rootOf(cur);
				if (r == targetRoot || isShadowInclusiveAncestor(r, targetRoot)) break;
				if (Std.isOfType(r, ShadowRoot)) {
					cur = (cast r : ShadowRoot).host;
				} else {
					cur = null;
					break;
				}
			}
			if (cur != null && !seen.exists(cur)) {
				seen.set(cur, true);
				out.push(cur);
			}
		}
		return out;
	}

	static function elementsFromPointOf(doc:Document, x:Float, y:Float):Array<Element> {
		if (!shown(doc)) return [];
		if (!Math.isFinite(x) || !Math.isFinite(y)) return [];
		var v = context(doc);
		if (x < 0 || y < 0 || x >= v.width || y >= v.height) return [];
		if (doc.host != null) return doc.host.elementsAt(x, y);
		if (headless == null) return [];
		return headless.elementsAt(doc, x, y);
	}

	static function caretAtOf(doc:Document, x:Float, y:Float):Null<{node:Node, offset:Int, rect:Array<Float>}> {
		if (doc != Dom.document) return null;
		if (!Math.isFinite(x) || !Math.isFinite(y)) return null;
		var v = context();
		if (x < 0 || y < 0 || x >= v.width || y >= v.height) return null;
		if (doc.host != null) {
			doc.host.flush();
			return doc.host.caretAt(x, y);
		}
		if (headless == null) return null;
		return headless.caretAt(doc, x, y);
	}

	// ---- GeometryUtils mixin (CSSOM View §10)

	static function installGeometryUtils(p:JsObject) {
		op(p, "getBoxQuads", 0, (t, a) -> {
			var n = self(t, Node);
			var d = absent(arg(a, 0)) || arg(a, 0) == null ? null : dict(arg(a, 0));
			var boxType = parseBoxType(d == null ? undef() : member(d, "box"));
			var rel = d == null ? undef() : member(d, "relativeTo");
			var relNode:Node = absent(rel) || rel == null ? (n.nodeType == Node.DOCUMENT_NODE ? n : (n.ownerDocument ?? Dom.document)) : of(rel, Node, "Node");
			var relOrigin = nodeBoxOrigin(relNode, "border");
			var boxes = nodeBoxesForType(n, boxType);
			var quads:Array<Dynamic> = [];
			for (b in boxes) {
				var x = b[0] - relOrigin[0];
				var y = b[1] - relOrigin[1];
				var w = b[2];
				var h = b[3];
				quads.push(makeQuadFromRect(x, y, w, h));
			}
			return array(quads);
		});
		op(p, "convertQuadFromNode", 2, (t, a) -> {
			var toNode = self(t, Node);
			var quadArg = a[0];
			var fromNode = of(a[1], Node, "Node");
			var d = absent(arg(a, 2)) || arg(a, 2) == null ? null : dict(arg(a, 2));
			var fromBox = parseBoxType(d == null ? undef() : member(d, "fromBox"));
			var toBox = parseBoxType(d == null ? undef() : member(d, "toBox"));
			var fo = requireNodeBoxOrigin(fromNode, fromBox);
			var to = requireNodeBoxOrigin(toNode, toBox);
			var dx = fo[0] - to[0], dy = fo[1] - to[1];
			var qd = dict(quadArg);
			function pt(key:String):Geometry.DomPoint {
				var pv = member(qd, key);
				var pd = absent(pv) || pv == null ? null : dict(pv);
				inline function dn(k:String, def:Float) {
					if (pd == null) return def;
					var v = member(pd, k);
					return absent(v) ? def : num(v);
				}
				return new Geometry.DomPoint(dn("x", 0) + dx, dn("y", 0) + dy, dn("z", 0), dn("w", 1), true);
			}
			return makeQuad(pt("p1"), pt("p2"), pt("p3"), pt("p4"));
		});
		op(p, "convertRectFromNode", 2, (t, a) -> {
			var toNode = self(t, Node);
			var rectArg = dict(a[0]);
			var fromNode = of(a[1], Node, "Node");
			var d = absent(arg(a, 2)) || arg(a, 2) == null ? null : dict(arg(a, 2));
			var fromBox = parseBoxType(d == null ? undef() : member(d, "fromBox"));
			var toBox = parseBoxType(d == null ? undef() : member(d, "toBox"));
			var fo = requireNodeBoxOrigin(fromNode, fromBox);
			var to = requireNodeBoxOrigin(toNode, toBox);
			var dx = fo[0] - to[0], dy = fo[1] - to[1];
			inline function dn(k:String) {
				var v = member(rectArg, k);
				return absent(v) ? 0.0 : num(v);
			}
			return makeQuadFromRect(dn("x") + dx, dn("y") + dy, dn("width"), dn("height"));
		});
		op(p, "convertPointFromNode", 2, (t, a) -> {
			var toNode = self(t, Node);
			var ptArg = dict(a[0]);
			var fromNode = of(a[1], Node, "Node");
			var d = absent(arg(a, 2)) || arg(a, 2) == null ? null : dict(arg(a, 2));
			var fromBox = parseBoxType(d == null ? undef() : member(d, "fromBox"));
			var toBox = parseBoxType(d == null ? undef() : member(d, "toBox"));
			var fo = requireNodeBoxOrigin(fromNode, fromBox);
			var to = requireNodeBoxOrigin(toNode, toBox);
			var dx = fo[0] - to[0], dy = fo[1] - to[1];
			inline function dn(k:String, def:Float) {
				var v = member(ptArg, k);
				return absent(v) ? def : num(v);
			}
			return Geometry.makePoint(dn("x", 0) + dx, dn("y", 0) + dy, dn("z", 0), dn("w", 1), true);
		});
	}

	static function parseBoxType(v:Dynamic):String {
		if (absent(v)) return "border";
		var s = str(v);
		if (s != "margin" && s != "border" && s != "padding" && s != "content")
			return error("TypeError", "The provided value '" + s + "' is not a valid enum value of type CSSBoxType.");
		return s;
	}

	static function nodeBoxesForType(n:Node, boxType:String):Array<Array<Float>> {
		if (n.nodeType == Node.DOCUMENT_NODE) {
			var doc:Document = cast n;
			if (doc != Dom.document) return [];
			var v = context();
			var ws = getWinScroll(doc);
			return [[ws.x, ws.y, v.width, v.height]];
		}
		if (n.nodeType == Node.ELEMENT_NODE) {
			var el:Element = cast n;
			var m = metricsOf(el);
			if (m == null || m.rects.length == 0) return [];
			return [for (r in m.rects) adjustBox(r, m, boxType)];
		}
		// Text node
		if (headless == null || n.ownerDocument != Dom.document) return [];
		return [for (r in headless.nodeRects(n)) r.copy()];
	}

	static function adjustBox(r:Array<Float>, m:BoxMetrics, boxType:String):Array<Float> {
		return switch boxType {
			case "margin":
				[r[0] - m.margin[3], r[1] - m.margin[0], r[2] + m.margin[3] + m.margin[1], r[3] + m.margin[0] + m.margin[2]];
			case "padding":
				[r[0] + m.border[3], r[1] + m.border[0], Math.max(0.0, r[2] - m.border[3] - m.border[1]), Math.max(0.0, r[3] - m.border[0] - m.border[2])];
			case "content":
				var l = m.border[3] + m.padding[3], rgt = m.border[1] + m.padding[1];
				var t = m.border[0] + m.padding[0], bot = m.border[2] + m.padding[2];
				[r[0] + l, r[1] + t, Math.max(0.0, r[2] - l - rgt), Math.max(0.0, r[3] - t - bot)];
			case _:
				r.copy();
		};
	}

	static function nodeBoxOrigin(n:Node, boxType:String):Array<Float> {
		var boxes = nodeBoxesForType(n, boxType);
		if (boxes.length == 0) return [0.0, 0.0];
		return [boxes[0][0], boxes[0][1]];
	}

	static function requireNodeBoxOrigin(n:Node, boxType:String):Array<Float> {
		var boxes = nodeBoxesForType(n, boxType);
		if (boxes.length == 0) return throw new helder.engine.dom.DOMException("Node has no CSS box.", "NotFoundError");
		return [boxes[0][0], boxes[0][1]];
	}

	static function makeQuadFromRect(x:Float, y:Float, w:Float, h:Float):Dynamic {
		return makeQuad(
			new Geometry.DomPoint(x, y, 0, 1, true),
			new Geometry.DomPoint(x + w, y, 0, 1, true),
			new Geometry.DomPoint(x + w, y + h, 0, 1, true),
			new Geometry.DomPoint(x, y + h, 0, 1, true)
		);
	}

	static function makeQuad(p1:Geometry.DomPoint, p2:Geometry.DomPoint, p3:Geometry.DomPoint, p4:Geometry.DomPoint):Dynamic {
		var q = new Geometry.DomQuad(p1, p2, p3, p4);
		q.w1 = new JsDom(proto("DOMPoint"), p1);
		q.w2 = new JsDom(proto("DOMPoint"), p2);
		q.w3 = new JsDom(proto("DOMPoint"), p3);
		q.w4 = new JsDom(proto("DOMPoint"), p4);
		return new JsDom(proto("DOMQuad"), q);
	}

	// ---- Rects & Bounds

	static inline function makeDomRect(x:Float, y:Float, w:Float, h:Float):Dynamic
		return new JsDom(domRectProto ?? proto("DOMRect"), new Rect(x, y, w, h, true));

	static function made(r:Rect):Dynamic
		return new JsDom(r.writable ? (domRectProto ?? proto("DOMRect")) : (domRectReadOnlyProto ?? proto("DOMRectReadOnly")), r);

	static function watcher(a:Array<Dynamic>, nt:Dynamic, name:String, resize:Bool):Dynamic {
		if (!isCallable(a[0])) return error("TypeError", "Failed to construct '" + name + "': parameter 1 is not of type 'Function'.");
		var w = new Watcher(a[0], resize);
		return w.self = new JsDom(protoFor(nt, name), w);
	}

	// (laid out: the program's document, or a frame's with a page of its own)
	static inline function shown(doc:Null<Document>):Bool
		return doc != null && (doc == Dom.document || doc.host != null);

	// the media queries' context: the window's viewport, else 800 by 600, light
	public static function context(?doc:Document):CssMediaContext {
		var l = (doc ?? Dom.document).host;
		if (l == null) return {type: "screen", width: 800, height: 600, resolution: 1, color: 8, scheme: "light"};
		var v = l.viewport();
		return {type: "screen", width: v.width, height: v.height, resolution: v.scale, color: 8, scheme: v.dark ? "dark" : "light", prefs: v.prefs};
	}

	// (a border's width in CSS pixels as laid out: none without a style, whatever its computed value)
	public static function border(e:Element, side:String):Float {
		var host = e.ownerDocument.host, style = host?.computed(e, 'border-$side-style');
		var v = style == "none" || style == "hidden" ? null : host?.computed(e, 'border-$side-width');
		var n = v == null ? Math.NaN : Std.parseFloat(v);
		return Math.isNaN(n) ? 0 : n;
	}

	static function viewportSize(across:Bool, doc:Document):Float {
		var h = doc.host;
		// (less its scrollbar's, as innerWidth isn't)
		if (h != null) return Math.round(across ? h.viewport().width - (h.viewport().gutter ?? 0.0) : h.viewport().height);
		var ctx = context();
		return Math.round(across ? ctx.width : ctx.height);
	}

	static function rects(n:Node):Array<Array<Float>> {
		var doc = n.ownerDocument;
		if (doc == null) return [];
		var l = doc.host;
		if (l != null) {
			if (!observing) l.flush();
			return l.rects(n);
		}
		if (doc != Dom.document) return [];
		if (headless == null) return [];
		var isEl = Std.isOfType(n, Element);
		var m:Null<BoxMetrics> = isEl ? headless.metrics(cast n) : null;
		var raw = isEl ? (m == null ? [] : m.rects) : headless.nodeRects(n);
		if (raw.length == 0) return [];
		// Subtract scroll offsets along the containing-block chain
		var ox = 0.0, oy = 0.0;
		var fixedToViewport = false;
		var curEl:Null<Element> = isEl ? (cast n : Element) : composedParentEl(n);
		var curM:Null<BoxMetrics> = isEl ? m : (curEl != null ? metricsOf(curEl) : null);
		if (!isEl && curEl != null && !isViewportScroller(curEl, doc)) {
			var ps = elScroll.get(curEl);
			if (ps != null) {
				ox += ps.x;
				oy += ps.y;
			}
		}
		while (curEl != null) {
			if (curM != null && curM.isFixed) {
				var cb = containingBlockElement(curEl, curM);
				if (cb == null) {
					fixedToViewport = true;
					break;
				}
				curEl = cb;
			} else {
				curEl = containingBlockElement(curEl, curM);
				if (curEl == null) break;
			}
			if (isViewportScroller(curEl, doc)) break;
			var ps = elScroll.get(curEl);
			if (ps != null) {
				ox += ps.x;
				oy += ps.y;
			}
			curM = metricsOf(curEl);
		}
		if (!fixedToViewport) {
			var ws = getWinScroll(doc);
			ox += ws.x;
			oy += ws.y;
		}
		return [for (r in raw) [r[0] - ox, r[1] - oy, r[2], r[3]]];
	}

	static function rangeRectsOf(r:Range):Array<Array<Float>> {
		var doc = r.startContainer.nodeType == Node.DOCUMENT_NODE ? (cast r.startContainer : Document) : r.startContainer.ownerDocument;
		if (doc == null || doc != Dom.document) return [];
		if (doc.host != null) {
			doc.host.flush();
			return doc.host.rangeRects(r);
		}
		if (headless == null) return [];
		var raw = headless.rangeRects(r);
		if (raw.length == 0) return [];
		var ws = getWinScroll(doc);
		return [for (b in raw) [b[0] - ws.x, b[1] - ws.y, b[2], b[3]]];
	}

	static function elementBoundingRect(e:Element):Dynamic {
		var doc = e.ownerDocument;
		if (doc == null) return makeDomRect(0.0, 0.0, 0.0, 0.0);
		var l = doc.host;
		if (l != null) {
			l.flush();
			var raw = l.rects(e);
			var len = raw.length;
			if (len == 0) return makeDomRect(0.0, 0.0, 0.0, 0.0);
			var r0 = raw[0];
			if (len == 1) return makeDomRect(r0[0], r0[1], r0[2], r0[3]);
			var minX = r0[0], minY = r0[1], maxX = r0[0] + r0[2], maxY = r0[1] + r0[3];
			for (i in 1...len) {
				var r = raw[i];
				var rx = r[0], ry = r[1], rx1 = rx + r[2], ry1 = ry + r[3];
				if (rx < minX) minX = rx;
				if (ry < minY) minY = ry;
				if (rx1 > maxX) maxX = rx1;
				if (ry1 > maxY) maxY = ry1;
			}
			return makeDomRect(minX, minY, maxX - minX, maxY - minY);
		}
		if (doc != Dom.document) return makeDomRect(0.0, 0.0, 0.0, 0.0);
		if (headless == null) return makeDomRect(0.0, 0.0, 0.0, 0.0);
		var m = headless.metrics(e);
		if (m == null || m.rects.length == 0) return makeDomRect(0.0, 0.0, 0.0, 0.0);
		var ox = 0.0, oy = 0.0;
		var fixedToViewport = false;
		var curEl:Null<Element> = e;
		var curM:Null<BoxMetrics> = m;
		while (curEl != null) {
			if (curM != null && curM.isFixed) {
				var cb = containingBlockElement(curEl, curM);
				if (cb == null) {
					fixedToViewport = true;
					break;
				}
				curEl = cb;
			} else {
				curEl = containingBlockElement(curEl, curM);
				if (curEl == null) break;
			}
			if (isViewportScroller(curEl, doc)) break;
			var ps = elScroll.get(curEl);
			if (ps != null) {
				ox += ps.x;
				oy += ps.y;
			}
			curM = metricsOf(curEl);
		}
		if (!fixedToViewport) {
			var ws = getWinScroll(doc);
			ox += ws.x;
			oy += ws.y;
		}
		var raw = m.rects;
		var len = raw.length;
		var r0 = raw[0];
		if (len == 1) return makeDomRect(r0[0] - ox, r0[1] - oy, r0[2], r0[3]);
		var minX = r0[0], minY = r0[1], maxX = r0[0] + r0[2], maxY = r0[1] + r0[3];
		for (i in 1...len) {
			var r = raw[i];
			var rx = r[0], ry = r[1], rx1 = rx + r[2], ry1 = ry + r[3];
			if (rx < minX) minX = rx;
			if (ry < minY) minY = ry;
			if (rx1 > maxX) maxX = rx1;
			if (ry1 > maxY) maxY = ry1;
		}
		return makeDomRect(minX - ox, minY - oy, maxX - minX, maxY - minY);
	}

	static function rangeBoundingRect(r:Range):Dynamic {
		var doc = r.startContainer.nodeType == Node.DOCUMENT_NODE ? (cast r.startContainer : Document) : r.startContainer.ownerDocument;
		if (doc != null && doc == Dom.document && doc.host != null) {
			var b = unionRects(rangeRectsOf(r));
			return makeDomRect(b[0], b[1], b[2], b[3]);
		}
		if (doc == null || doc != Dom.document || headless == null) return makeDomRect(0.0, 0.0, 0.0, 0.0);
		var raw = headless.rangeRects(r);
		var len = raw.length;
		if (len == 0) return makeDomRect(0.0, 0.0, 0.0, 0.0);
		var ws = getWinScroll(doc);
		var r0 = raw[0];
		if (len == 1) return makeDomRect(r0[0] - ws.x, r0[1] - ws.y, r0[2], r0[3]);
		var minX = r0[0], minY = r0[1], maxX = r0[0] + r0[2], maxY = r0[1] + r0[3];
		for (i in 1...len) {
			var b = raw[i];
			var bx = b[0], by = b[1], bx1 = bx + b[2], by1 = by + b[3];
			if (bx < minX) minX = bx;
			if (by < minY) minY = by;
			if (bx1 > maxX) maxX = bx1;
			if (by1 > maxY) maxY = by1;
		}
		return makeDomRect(minX - ws.x, minY - ws.y, maxX - minX, maxY - minY);
	}

	static function unionRects(all:Array<Array<Float>>):Array<Float> {
		if (all.length == 0) return [0.0, 0.0, 0.0, 0.0];
		var b = all[0].copy();
		for (i in 1...all.length) {
			var r = all[i];
			var x1 = Math.max(b[0] + b[2], r[0] + r[2]), y1 = Math.max(b[1] + b[3], r[1] + r[3]);
			b[0] = Math.min(b[0], r[0]);
			b[1] = Math.min(b[1], r[1]);
			b[2] = x1 - b[0];
			b[3] = y1 - b[1];
		}
		return b;
	}

	// (an element's layout, its document's host's, what changed laid out first: DocumentHost.layout)
	static function hosted(e:Element):Null<Array<Float>> {
		var h = e.ownerDocument.host;
		h.flush();
		return h.layout(e);
	}

	// (its scroll container's, or the viewport's)
	static function hostedArea(e:Element):Null<Array<Float>> {
		var h = e.ownerDocument.host;
		h.flush();
		return h.scrollArea(isViewportScroller(e, e.ownerDocument) ? null : e);
	}

	// (the observers' turn, after a layout: nothing laid out again for them)
	static var observing = false;

	static function bounds(n:Node):Array<Float>
		return unionRects(rects(n));

	// a frame on the motion clock: the window's next, else 1/60 s of the clock's own time on
	static var running = false;

	public static function reset() {
		callbacks = [];
		scheduled = false;
		running = false;
		smoothAnims.resize(0);
		pendingScrollEnds.resize(0);
		lists.resize(0);
		Clock.clear();
	}

	static function schedule() {
		if (running) return;
		if (scheduled) return;
		scheduled = true;
		var ran = false;
		Clock.add(t -> {
			ran = true;
			frame(t);
			return false;
		});
		// When a real DocumentHost (Page / UiWindow / ContentProcess) drives Clock.tick at 60Hz,
		// use a generous fallback delay so setTimeout never competes with VSync or starves I/O.
		var delay = Dom.document.host == null ? 0.0 : 50.0;
		call2(Builtins.globals.get("setTimeout"), undef(), Builtins.native("", 0, (_, _, _) -> {
			if (!ran) Clock.tick(Clock.now + 1 / 60);
			return undef();
		}), delay);
	}

	static function frame(t:Float) {
		scheduled = false;
		running = true;
		try run(t) catch (e:Dynamic) {
			running = false;
			throw e;
		}
		running = false;
		if (callbacks.length > 0 || smoothAnims.length > 0 || pendingScrollEnds.length > 0) schedule();
	}

	static var timeOrigin = -1.0;

	// Align real-clock rAF/observer timestamps with performance.now()'s monotonic time origin
	// (HTML §8.1.7.3), while preserving synthetic Clock.tick(t) (< 1e7) for deterministic tests/exports.
	static function frameTimestamp(t:Float):Float {
		if (t < 1e7) return t * 1000.0;
		var perf = Builtins.globals.get("performance");
		if (perf != null) {
			var fn = get(perf, "now");
			if (isCallable(fn)) {
				var ms = try num(call(fn, perf, [])) catch (_:Dynamic) Math.NaN;
				if (!Math.isNaN(ms)) return ms;
			}
		}
		if (timeOrigin < 0) timeOrigin = t;
		return (t - timeOrigin) * 1000.0;
	}

	static function run(t:Float) {
		var ms = frameTimestamp(t);
		if (smoothAnims.length > 0) tickSmoothAnims();
		flushScrollEnds();
		var now = callbacks;
		callbacks = [];
		for (c in now) try call1(c.fn, undef(), ms) catch (e:Dynamic) Dom.report(e);
		for (w in watchers.copy()) observe(w, ms);
		changes();
	}

	static var lastMediaW = Math.NaN;
	static var lastMediaH = Math.NaN;
	static var lastMediaRes = Math.NaN;
	static var lastMediaScheme = "";
	static var lastMediaLists = -1;

	// (each list whose match flipped: its change event)
	static function changes() {
		if (lists.length == 0) return;
		var ctx = context();
		var w = ctx.width, h = ctx.height, res = ctx.resolution ?? 1.0, scheme = ctx.scheme ?? "";
		if (w == lastMediaW && h == lastMediaH && res == lastMediaRes && scheme == lastMediaScheme && lists.length == lastMediaLists) return;
		lastMediaW = w;
		lastMediaH = h;
		lastMediaRes = res;
		lastMediaScheme = scheme;
		lastMediaLists = lists.length;
		for (l in lists) {
			var m = l.matches();
			if (m == l.last) continue;
			l.last = m;
			var e = new MediaChange("change", l.media, m);
			e.isTrusted = true;
			l.dispatch(e);
		}
	}

	static function observe(w:Watcher, ms:Float) {
		if (w.targets.length == 0) return;
		observing = true;
		var entries = try observed(w, ms) catch (e:Dynamic) {
			observing = false;
			throw e;
		}
		observing = false;
		if (entries != null && entries.length > 0) try call2(w.callback, w.self, array(entries), w.self) catch (e:Dynamic) Dom.report(e);
	}

	static function observed(w:Watcher, ms:Float):Null<Array<Dynamic>> {
		var host = Dom.documentOf(w.view).host;
		var sx = 0.0, sy = 0.0;
		var view:CssMediaContext;
		if (host != null) {
			var v = host.viewport();
			sx = v.scrollX ?? 0.0;
			sy = v.scrollY ?? 0.0;
			if (!w.dirty && w.lastLayout == layoutVersion && (w.resize || (w.lastScrollX == sx && w.lastScrollY == sy))) return null;
			w.lastLayout = layoutVersion;
			w.lastScrollX = sx;
			w.lastScrollY = sy;
			w.dirty = false;
			view = {type: "screen", width: v.width, height: v.height, resolution: v.scale, color: 8, scheme: v.dark ? "dark" : "light", prefs: v.prefs};
		} else {
			view = context();
		}
		var entries:Array<Dynamic> = [];
		var root:Null<Array<Float>> = w.resize ? null : (w.root == null ? [0.0, 0, view.width, view.height] : bounds(w.root));
		// (rootMargin: top, right, bottom, left; a percentage of the root's size)
		if (root != null && w.margin != null) {
			var m = w.margin, g = [for (k in 0...4) m[k] < -1e8 ? 0.0 : w.percent[k] ? m[k] / 100 * (k & 1 == 0 ? root[3] : root[2]) : m[k]];
			root = [root[0] - g[3], root[1] - g[0], root[2] + g[1] + g[3], root[3] + g[0] + g[2]];
		}
		for (o in w.targets) {
			var rs = rects(o.target);
			var b = unionRects(rs);
			if (w.resize && host != null) {
				// (its content box, transforms aside)
				var l = host.layout(o.target);
				b = l == null ? [0.0, 0, 0, 0] : [l[0], l[1], l[8], l[9]];
				if (o.last != null && o.last[2] == b[2] && o.last[3] == b[3]) continue;
				o.last = b;
				var size = object(["inlineSize", "blockSize"], [b[2], b[3]]), outer = l == null ? size : object(["inlineSize", "blockSize"], [l[2], l[3]]);
				var device = object(["inlineSize", "blockSize"], [Math.round(b[2] * (view.resolution ?? 1)), Math.round(b[3] * (view.resolution ?? 1))]);
				entries.push(object(["target", "contentRect", "borderBoxSize", "contentBoxSize", "devicePixelContentBoxSize"],
					[wrap(o.target), made(new Rect(0, 0, b[2], b[3], false)), array([outer]), array([size]), array([device])]));
			} else if (w.resize) {
				if (o.last != null && o.last[2] == b[2] && o.last[3] == b[3]) continue;
				o.last = b;
				var size = object(["inlineSize", "blockSize"], [b[2], b[3]]);
				entries.push(object(["target", "contentRect", "borderBoxSize", "contentBoxSize", "devicePixelContentBoxSize"],
					[wrap(o.target), made(new Rect(0, 0, b[2], b[3], false)), array([size]), array([size]), array([size])]));
			} else {
				var x0 = Math.max(b[0], root[0]), y0 = Math.max(b[1], root[1]);
				var x1 = Math.min(b[0] + b[2], root[0] + root[2]), y1 = Math.min(b[1] + b[3], root[1] + root[3]);
				var meets = x1 >= x0 && y1 >= y0 && o.target.isConnected && rs.length > 0;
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
		return entries;
	}
}

// (a MediaQueryList's change event)
class MediaChange extends Event {
	public final media:String;
	public final matches:Bool;

	public function new(type:String, media:String, matches:Bool, bubbles = false, cancelable = false) {
		super(type, {bubbles: bubbles, cancelable: cancelable});
		this.media = media;
		this.matches = matches;
	}
}
