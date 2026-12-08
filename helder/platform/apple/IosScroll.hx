package helder.platform.apple;

import helder.platform.apple.objc.*;
import hxmc.unsafe.*;

// Ported from main's helder.engine.ui.platform.apple.IosScroll (the node world's),
// onto the page's scrollers (Page.scrollViews, nativeBegins, nativeScrolled).
// (The compositor told of the offsets as they move: owed with the
// compositor's own native views.)
//
// A UiWindow's scrollers driven by UIScrollViews on iOS (Page.nativeScroll),
// as WebKit's: one per scroller that overflows (Page.scrollViews), of a class
// made here (HxmcScrollView), over the window's view at the scroller's box,
// clear and taking no touch itself; its pan recogniser is the view's (the
// touches the view's, cancelled to the tree once it pans), and begins only
// for the scroller Page.nativeBegins gives the drag. Its offsets come back
// (scrollViewDidScroll: Page.nativeScrolled, past the ends while it bounces);
// the program's scrolls go to it. So iOS's own deceleration, bounce,
// indicators (but where scrollbar-width is none) and status bar tap (the
// first scroller that scrolls down) are the app's. A touch stops one gliding
// (Page.nativeHalt). Kept in step after each frame. The views are the main
// thread's (helder.core.async.OsThread); their offsets go to the window's
// compositor at once as they move, so that a glide and a bounce keep the
// display's pace while the program is busy, and to the program at its
// next call (OsThread.soon); a drag's start is asked of the program
// (OsThread.hold).
@:hxmc.unsafe(gc)
class IosScroll implements helder.engine.ui.scroll.NativeScroll {
	static var viewClass = Ptr.nil();
	static var delegate = Ptr.nil();
	static var rect:Ptr<CGRect> = Ptr.nil();
	static var size:Ptr<CGSize> = Ptr.nil();
	static var point:Ptr<CGPoint> = Ptr.nil();
	// (each scroll view's: its owner and node, by its address)
	static final owners = new Map<Int, {s:IosScroll, n:helder.engine.ui.scroll.Scroller}>();

	final ui:helder.engine.ui.Page;
	final view:Ptr;
	final views = new haxe.ds.ObjectMap<helder.engine.ui.scroll.Scroller, Ptr>();
	// what each was given (its frame, content size, offset: UIKit's points) and whether it shows its bars, scrolls to top
	final sent = new haxe.ds.ObjectMap<helder.engine.ui.scroll.Scroller, Array<Float>>();
	final seen = new haxe.ds.ObjectMap<helder.engine.ui.scroll.Scroller, Bool>();
	// (UIKit's points a UI pixel, as of the last update)
	var k = 1.0;

	public function new(window:helder.app.os.Window, ui:helder.engine.ui.Page) {
		this.ui = ui;
		ui.nativeScroll = true;
		view = window.surface.handle;
		if (viewClass.isNull()) helder.core.async.OsThread.run(classes);
		ui.nativeBars = true;
		ui.nativeHalt = halt;
	}

	static function classes() {
		rect = LibC.malloc(32);
		size = LibC.malloc(16);
		point = LibC.malloc(16);
		var c = ObjC.cls("HxmcScrollView"), fresh = c.isNull();
		if (fresh) c = Runtime.objc_allocateClassPair(ObjC.cls("UIScrollView"), Mem.cstr("HxmcScrollView"), 0);
		Runtime.class_replaceMethod(c, ObjC.sel("gestureRecognizerShouldBegin:"), Callback.addr(shouldBegin), Mem.cstr("B@:@"));
		if (fresh) Runtime.objc_registerClassPair(c);
		viewClass = c;
		var d = ObjC.cls("HxmcScrollDelegate");
		fresh = d.isNull();
		if (fresh) d = Runtime.objc_allocateClassPair(ObjC.cls("NSObject"), Mem.cstr("HxmcScrollDelegate"), 0);
		Runtime.class_replaceMethod(d, ObjC.sel("scrollViewDidScroll:"), Callback.addr(didScroll), Mem.cstr("v@:@"));
		if (fresh) {
			var p = Runtime.objc_getProtocol(Mem.cstr("UIScrollViewDelegate"));
			if (!p.isNull()) Runtime.class_addProtocol(d, p);
			Runtime.objc_registerClassPair(d);
		}
		delegate = Msg.id(Msg.id(d, ObjC.sel("alloc")), ObjC.sel("init"));
	}

	// (UIKit's points a UI pixel)
	function points():Float {
		var b = Msg.rect(view, ObjC.sel("bounds"));
		return ui.width > 0 ? b.size.width / ui.width : 1.0;
	}

	// (UiWindow: after each frame)
	public function update()
		helder.core.async.OsThread.run(updateNow);

	function updateNow() {
		if (!ui.nativeScroll) {
			clear();
			return;
		}
		var list = ui.scrollViews(), top = true;
		k = points();
		seen.clear();
		for (s in list) {
			var n = s.node, v = views.get(n), last = sent.get(n);
			seen.set(n, true);
			if (v == null) {
				v = make(n);
				last = [-1, -1, -1, -1, -1, -1, -1, -1, -1, -1, 0];
				sent.set(n, last);
			}
			var x = s.x * k, y = s.y * k, w = s.width * k, h = s.height * k;
			if (x != last[0] || y != last[1] || w != last[2] || h != last[3]) {
				rect.value.origin.x = last[0] = x;
				rect.value.origin.y = last[1] = y;
				rect.value.size.width = last[2] = w;
				rect.value.size.height = last[3] = h;
				Msg.vRect(v, ObjC.sel("setFrame:"), rect.value);
			}
			var cw = s.contentWidth * k, ch = s.contentHeight * k;
			if (cw != last[4] || ch != last[5]) {
				size.value.width = last[4] = cw;
				size.value.height = last[5] = ch;
				Msg.vSize(v, ObjC.sel("setContentSize:"), size.value);
			}
			// (the program's scroll: what the view last said differs)
			var ox = s.offsetX * k, oy = s.offsetY * k;
			if (Math.abs(ox - last[6]) > 0.01 || Math.abs(oy - last[7]) > 0.01) {
				point.value.x = last[6] = ox;
				point.value.y = last[7] = oy;
				Msg.vPointBool(v, ObjC.sel("setContentOffset:animated:"), point.value, false);
			}
			var bars = s.bars ? 1 : 0;
			if (bars != last[8]) {
				last[8] = bars;
				Msg.vBool(v, ObjC.sel("setShowsVerticalScrollIndicator:"), s.bars);
				Msg.vBool(v, ObjC.sel("setShowsHorizontalScrollIndicator:"), s.bars);
			}
			// (the status bar's tap: one scroll view takes it, the first that scrolls down outside a popup)
			var tops = top && s.scrollsY && !s.layer;
			if (tops) top = false;
			if ((tops ? 1 : 0) != last[9]) {
				last[9] = tops ? 1 : 0;
				Msg.vBool(v, ObjC.sel("setScrollsToTop:"), tops);
			}
		}
		for (n in [for (n in views.keys()) n])
			if (!seen.exists(n)) drop(n);
	}

	function make(n:helder.engine.ui.scroll.Scroller):Ptr {
		rect.value.origin.x = rect.value.origin.y = 0;
		rect.value.size.width = rect.value.size.height = 1;
		var v = Msg.idRect(Msg.id(viewClass, ObjC.sel("alloc")), ObjC.sel("initWithFrame:"), rect.value);
		Msg.vBool(v, ObjC.sel("setUserInteractionEnabled:"), false);
		// (UIScrollViewContentInsetAdjustmentNever: the safe area is the layout's)
		Msg.vInt(v, ObjC.sel("setContentInsetAdjustmentBehavior:"), 2);
		Msg.vBool(v, ObjC.sel("setScrollsToTop:"), false);
		Msg.vPtr(v, ObjC.sel("setDelegate:"), delegate);
		Msg.vPtr(view, ObjC.sel("addSubview:"), v);
		Msg.vPtr(view, ObjC.sel("addGestureRecognizer:"), Msg.id(v, ObjC.sel("panGestureRecognizer")));
		views.set(n, v);
		owners.set(key(v), {s: this, n: n});
		return v;
	}

	function drop(n:helder.engine.ui.scroll.Scroller) {
		var v = views.get(n);
		if (v == null) return;
		views.remove(n);
		sent.remove(n);
		owners.remove(key(v));
		Msg.vPtr(v, ObjC.sel("setDelegate:"), Ptr.nil());
		Msg.vPtr(view, ObjC.sel("removeGestureRecognizer:"), Msg.id(v, ObjC.sel("panGestureRecognizer")));
		Msg.v(v, ObjC.sel("removeFromSuperview"));
		Runtime.objc_release(v);
	}

	function clear()
		for (n in [for (n in views.keys()) n])
			drop(n);

	// (Page.nativeHalt: the views gliding stopped where they are)
	function halt():Bool
		return helder.core.async.OsThread.get(haltNow);

	function haltNow():Bool {
		var any = false;
		for (v in views)
			if (Msg.b(v, ObjC.sel("isDecelerating"))) {
				var o = Msg.point(v, ObjC.sel("contentOffset"));
				point.value.x = o.x;
				point.value.y = o.y;
				Msg.vPointBool(v, ObjC.sel("setContentOffset:animated:"), point.value, false);
				any = true;
			}
		return any;
	}

	public function dispose() {
		helder.core.async.OsThread.run(clear);
		ui.nativeHalt = null;
		ui.nativeBars = false;
		ui.nativeScroll = false;
	}

	// (NativeScroll's: its views' scrolls come as they move, on the main thread's next call)
	public function poll() {}

	static inline function key(v:Ptr):Int {
		var a = v.toI64();
		return (a >> 32).toInt() ^ a.toInt();
	}

	// (its pan: begins for the drag Page.nativeBegins gives its scroller; the content's scroll the finger's other way)
	@:hxmc.callback static function shouldBegin(self:Ptr, cmd:Ptr, g:Ptr):Int {
		var o = owners.get(key(self));
		if (o == null || g != Msg.id(self, ObjC.sel("panGestureRecognizer"))) return 1;
		var s = o.s, k = s.k;
		var at = Msg.pointPtr(g, ObjC.sel("locationInView:"), s.view), d = Msg.pointPtr(g, ObjC.sel("velocityInView:"), s.view);
		if (d.x == 0 && d.y == 0) d = Msg.pointPtr(g, ObjC.sel("translationInView:"), s.view);
		var x = at.x / k, y = at.y / k, dx = -d.x, dy = -d.y;
		return helder.core.async.OsThread.hold(() -> s.ui.nativeBegins(o.n, x, y, dx, dy)) ? 1 : 0;
	}

	@:hxmc.callback static function didScroll(self:Ptr, cmd:Ptr, v:Ptr):Void {
		var o = owners.get(key(v));
		if (o == null) return;
		var s = o.s, k = s.k, p = Msg.point(v, ObjC.sel("contentOffset")), last = s.sent.get(o.n), n = o.n;
		if (last != null) {
			last[6] = p.x;
			last[7] = p.y;
		}
		var x = p.x / k, y = p.y / k;
		helder.core.async.OsThread.soon(() -> s.ui.nativeScrolled(n, x, y));
	}
}
