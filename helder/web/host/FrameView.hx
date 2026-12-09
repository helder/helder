package helder.web.host;

import haxe.ds.ObjectMap;
import helder.core.input.Cursor;
import helder.engine.canvas.Painter;
import helder.engine.canvas.Path;
import helder.engine.dom.Document;
import helder.engine.dom.Dom;
import helder.engine.dom.Element;
import helder.engine.dom.Policies;
import helder.engine.ui.Page;
import helder.engine.ui.box.DocumentView;
import helder.engine.ui.box.ReplacedContent;
import helder.engine.ui.box.UiPainter;
import helder.web.csp.Csp.HeaderList;

// Paints and routes input for a same-origin <iframe> (about:blank, srcdoc,
// document.write, blob:, or same-origin URL) via a child Page hosted inside
// its replaced content box.
class FrameView extends ReplacedContent {
	public static final byElement = new ObjectMap<Element, FrameView>();
	public static final active:Array<FrameView> = [];

	public final element:Element;
	public var doc(default, null):Document;
	public var child(default, null):Page;

	final makeOptions:(Element, Document) -> DocumentViewOptions;
	final onWake:Null<Void->Void>;
	final at:Array<Float> = [0, 0, 0, 0];
	var depth:Int = 0;

	static var paintDepth = 0;
	static inline var MAX_DEPTH = 8;

	function new(el:Element, doc:Document, makeOptions:(Element, Document) -> DocumentViewOptions, onWake:Null<Void->Void>) {
		this.element = el;
		this.doc = doc;
		this.makeOptions = makeOptions;
		this.onWake = onWake;
		this.child = buildPage(doc);
		byElement.set(el, this);
		active.push(this);
	}

	function buildPage(d:Document):Page {
		applyFrameMargins(d);
		var opts = makeOptions(element, d);
		// Keep iframe background transparent by default so parent backdrop shows through
		// unless the iframe document's own root/body specifies a background.
		opts.background = 0;
		var p = Page.html(at[2] > 0 ? at[2] : 300, at[3] > 0 ? at[3] : 150, d, opts);
		p.browsing = true;
		p.frameScrolling = scrollingMode(element);
		// (a link in it: its own document's, or its target's)
		p.onLink = (url, a) -> {
			var target = a == null ? "" : (a.getAttribute("target") ?? "");
			if (target == "") target = d.baseTarget();
			var low = target.toLowerCase();
			#if helder.eval
			if (low == "" || low == "_self") return helder.js.dom.Iframes.follow(element, url);
			if (low == "_parent") {
				var pw = helder.js.dom.Iframes.windowOf(element.ownerDocument);
				if (pw != null) return helder.js.dom.Iframes.follow(pw.element, url);
			} else if (low != "_top" && low != "_blank") {
				var named = helder.js.dom.Iframes.findNamed(target, helder.js.dom.Iframes.windowOf(d));
				if (named != null) return helder.js.dom.Iframes.follow(named.element, url);
			}
			#end
			var topDoc = element.ownerDocument;
			while (true) {
				var parentFv = ofDocument(topDoc);
				if (parentFv == null) break;
				topDoc = parentFv.element.ownerDocument;
			}
			var parent = Page.of(topDoc);
			if (parent != null && parent.onLink != null) parent.onLink(url, a);
		};
		p.sizing = size;
		d.getSelection();
		#if helder.eval helder.js.dom.Editing.attachKeyboard(d); #end
		p.clipboard = Page.of(element.ownerDocument)?.clipboard;
		var origChange = p.view.onChange;
		p.view.onChange = paint -> {
			if (origChange != null) origChange(paint);
			repaint();
			if (onWake != null) onWake();
		};
		return p;
	}

	public function setDocument(d:Document):Void {
		if (d == doc) {
			// document.open() / document.write() / document.close() mutates the same Document in-place:
			// rebuild cascade, UA shadow controls, and layout boxes immediately.
			@:privateAccess child.view.recascade(child.view.cascade);
			Mount.relayout(child);
			repaint();
			if (onWake != null) onWake();
			return;
		}
		disposeOwner(doc);
		try @:privateAccess child.view.releaseLayout() catch (_:Dynamic) {}
		try child.dispose() catch (_:Dynamic) {}
		doc = d;
		child = buildPage(d);
		repaint();
		if (onWake != null) onWake();
	}

	// (csp: the response's Content Security Policy headers)
	public function loadHtml(url:String, html:String, csp:HeaderList):Void {
		#if helder.eval
		if (helder.js.dom.Iframes.documentOf(element) != null) {
			helder.js.dom.Iframes.loadHtml(element, url, html, csp);
			return;
		}
		#end
		var parsed = Dom.parse(html, null, true, element.ownerDocument.scripting);
		parsed.url = url;
		Policies.deliver(parsed, url, csp);
		Policies.parsed(parsed);
		setDocument(parsed);
	}

	public static function ofDocument(d:Document):Null<FrameView> {
		for (fv in active) {
			if (fv.doc == d) return fv;
		}
		return null;
	}

	function applyFrameMargins(d:Document) {
		d.frameMarginWidth = element.getAttribute("marginwidth");
		d.frameMarginHeight = element.getAttribute("marginheight");
	}

	static function scrollingMode(el:Element):Null<String> {
		var sc = StringTools.trim(el.getAttribute("scrolling") ?? "").toLowerCase();
		return switch sc {
			case "no" | "n" | "off": "no";
			case "yes" | "y" | "on": "yes";
			case _: null;
		}
	}

	public static function syncAttributes(el:Element):Void {
		var fv = byElement.get(el);
		if (fv == null) return;
		fv.applyFrameMargins(fv.doc);
		fv.child.frameScrolling = scrollingMode(el);
		@:privateAccess fv.child.view.recascade(fv.child.view.cascade);
		Mount.relayout(fv.child);
		fv.repaint();
		if (fv.onWake != null) fv.onWake();
	}

	public function dispose():Void {
		disposeOwner(doc);
		if (byElement.get(element) == this) byElement.remove(element);
		active.remove(this);
		if (ReplacedContent.of(element) == this) {
			var wasQuiet = ReplacedContent.quiet;
			ReplacedContent.quiet = true;
			ReplacedContent.set(element, null);
			ReplacedContent.quiet = wasQuiet;
		}
		try @:privateAccess child.view.releaseLayout() catch (_:Dynamic) {}
		try child.dispose() catch (_:Dynamic) {}
	}

	public static function ensure(el:Element, makeOptions:(Element, Document) -> DocumentViewOptions, ?onWake:Void->Void):Null<FrameView> {
		var d = resolveDoc(el);
		if (d == null) return null;
		var existing = byElement.get(el);
		if (existing != null) {
			if (existing.doc != d) existing.setDocument(d);
			return existing;
		}
		var fv = new FrameView(el, d, makeOptions, onWake);
		var wasQuiet = ReplacedContent.quiet;
		ReplacedContent.quiet = true;
		ReplacedContent.set(el, fv);
		ReplacedContent.quiet = wasQuiet;
		return fv;
	}

	public static function notifyDocument(el:Element, d:Document, makeOptions:(Element, Document) -> DocumentViewOptions, ?onWake:Void->Void):Void {
		var existing = byElement.get(el);
		if (existing != null) {
			existing.setDocument(d);
		} else {
			var fv = new FrameView(el, d, makeOptions, onWake);
			ReplacedContent.set(el, fv);
			if (onWake != null) onWake();
		}
	}

	public static function detach(el:Element):Void {
		var fv = byElement.get(el);
		if (fv != null) fv.dispose();
	}

	public static function disposeOwner(ownerDoc:Document):Void {
		var i = active.length;
		while (--i >= 0) {
			if (i >= active.length) continue;
			var fv = active[i];
			if (fv.element.ownerDocument == ownerDoc) fv.dispose();
		}
	}

	public static function recascadeOwner(ownerDoc:Document):Void {
		for (fv in active) {
			if (fv.element.ownerDocument == ownerDoc) {
				@:privateAccess fv.child.view.recascade(fv.child.view.cascade);
				Mount.relayout(fv.child);
				fv.repaint();
			}
		}
	}

	public static function tickAll():Bool {
		var any = false;
		var i = active.length;
		while (--i >= 0) {
			if (i >= active.length) continue;
			var fv = active[i];
			if (!fv.element.isConnected) {
				fv.dispose();
				continue;
			}
			#if helder.eval
			var cur = helder.js.dom.Iframes.documentOf(fv.element);
			if (cur != null && cur != fv.doc) {
				fv.setDocument(cur);
				any = true;
				continue;
			}
			#end
			if (fv.child.mutated() || fv.child.needsFrame) {
				fv.repaint();
				any = true;
			}
		}
		return any;
	}

	static function resolveDoc(el:Element):Null<Document> {
		#if helder.eval
		var d = helder.js.dom.Iframes.documentOf(el);
		if (d != null) return d;
		#end
		var srcdoc = el.getAttribute("srcdoc");
		if (srcdoc != null) {
			var doc = Dom.parse(srcdoc, null, true, el.ownerDocument.scripting);
			doc.url = "about:srcdoc";
			doc.fallbackBaseUrl = el.ownerDocument.baseUrl();
			return doc;
		}
		return null;
	}

	public function paint(p:Painter, x:Float, y:Float, w:Float, h:Float):Void {
		at[0] = x;
		at[1] = y;
		at[2] = w;
		at[3] = h;
		if (w <= 0 || h <= 0 || paintDepth >= MAX_DEPTH) return;
		var up = Std.downcast(p, UiPainter);
		if (up != null) child.scale = up.pixels;
		paintDepth++;
		try {
			child.resize(w, h);
			child.update();
			child.view.paints(child.scrollY, child.scrollY + h);
			p.save();
			var clip = new Path();
			clip.rect(x, y, w, h);
			p.clip(clip);
			p.translate(x - child.scrollX, y - child.scrollY);
			if (up != null) {
				var vx0 = up.view[0], vy0 = up.view[1], vx1 = up.view[2], vy1 = up.view[3];
				up.view[0] = child.scrollX;
				up.view[1] = child.scrollY;
				up.view[2] = child.scrollX + w;
				up.view[3] = child.scrollY + h;
				child.view.paint(p, [child.scrollX, child.scrollY, child.scrollX + w, child.scrollY + h]);
				up.view[0] = vx0;
				up.view[1] = vy0;
				up.view[2] = vx1;
				up.view[3] = vy1;
			} else {
				child.view.paint(p, [child.scrollX, child.scrollY, child.scrollX + w, child.scrollY + h]);
			}
			p.restore();
			@:privateAccess child.needsFrame = false;
		} catch (_:Dynamic) {}
		paintDepth--;
	}

	// (its element's content box, as the document around it is now: what is painted to within a pixel)
	function size() {
		var parent = Page.of(element.ownerDocument);
		if (parent == null || paintDepth > 0) return;
		var rs = parent.document.host.rects(element), boxes = parent.view.boxesOf(element);
		if (rs.length == 0 || boxes.length == 0) return;
		var m = boxes[0].style.model();
		inline function pad(side:Int):Float
			return helder.engine.ui.box.Len.Lens.resolve(m.padding[side], rs[0][2], 0);
		var w = Math.max(0, rs[0][2] - m.border[3] - m.border[1] - pad(3) - pad(1));
		var h = Math.max(0, rs[0][3] - m.border[0] - m.border[2] - pad(0) - pad(2));
		if (Math.abs(w - child.width) >= 1 || Math.abs(h - child.height) >= 1) child.resize(w, h);
	}

	function toLocal(x:Float, y:Float):{x:Float, y:Float} {
		var parent = Page.of(element.ownerDocument);
		if (parent != null && parent.document.host != null) {
			var rs = parent.document.host.rects(element);
			if (rs.length > 0) {
				var vx = x - parent.scrollX;
				var vy = y - parent.scrollY;
				var ox = rs[0][0], oy = rs[0][1];
				var boxes = parent.view.boxesOf(element);
				if (boxes.length > 0) {
					var m = boxes[0].style.model();
					var pl = helder.engine.ui.box.Len.Lens.resolve(m.padding[3], rs[0][2], 0);
					var pt = helder.engine.ui.box.Len.Lens.resolve(m.padding[0], rs[0][2], 0);
					ox += m.border[3] + pl;
					oy += m.border[0] + pt;
				}
				return {x: vx - ox, y: vy - oy};
			}
		}
		return {x: x - at[0], y: y - at[1]};
	}

	override public function focus(on:Bool) {
		if (!on) child.document.moveFocus(null, false, true);
	}

	override public function press(x:Float, y:Float, extend:Bool):Bool {
		var pt = toLocal(x, y);
		child.pointerDown(pt.x, pt.y, 0);
		repaint();
		if (onWake != null) onWake();
		return true;
	}

	override public function drag(x:Float, y:Float) {
		var pt = toLocal(x, y);
		child.pointerMove(pt.x, pt.y);
		repaint();
	}

	override public function release(x:Float, y:Float, button:Int):Bool {
		var pt = toLocal(x, y);
		child.pointerUp(pt.x, pt.y, button);
		repaint();
		if (onWake != null) onWake();
		return true;
	}

	override public function move(x:Float, y:Float) {
		var pt = toLocal(x, y);
		child.pointerMove(pt.x, pt.y);
		if (child.needsFrame || child.mutated()) repaint();
	}

	override public function leave() {
		child.pointerLeave();
		if (child.needsFrame || child.mutated()) repaint();
	}

	override public function cursor():Null<Cursor>
		return child.cursor;

	override public function wheel(x:Float, y:Float, dx:Float, dy:Float, eased:Bool, mods:Int, phase:Int, momentum:Int):Bool {
		if (child.frameScrolling == "no") return false;
		var pt = toLocal(x, y);
		var dh = @:privateAccess child.docHeight;
		var dw = @:privateAccess child.docWidth;
		var canScrollY = dh > child.height + 1 && ((dy > 0 && child.scrollY < dh - child.height - 0.5) || (dy < 0 && child.scrollY > 0.5));
		var canScrollX = dw > child.width + 1 && ((dx > 0 && child.scrollX < dw - child.width - 0.5) || (dx < 0 && child.scrollX > 0.5));
		var sub = child.view.order == null ? null : child.view.scrollerAt(pt.x + child.scrollX, pt.y + child.scrollY, dx, dy);
		if (!canScrollY && !canScrollX && sub == null) return false;
		child.wheel(pt.x, pt.y, dx, dy, eased, mods, phase, momentum);
		repaint();
		if (onWake != null) onWake();
		return true;
	}

	override public function keyDown(key:Int, mods:Int):Bool {
		child.keyDown(key, mods);
		repaint();
		if (onWake != null) onWake();
		return true;
	}

	override public function typed(text:String):Bool {
		child.textInput(text);
		repaint();
		if (onWake != null) onWake();
		return true;
	}
}
