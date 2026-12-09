package helder.engine.ui;

import haxe.Timer;
import helder.engine.dom.Document;
import helder.engine.dom.Element;
import helder.engine.dom.ElementState;
import helder.engine.dom.Node as DomNode;
import helder.core.input.Mods;
import helder.core.input.PointerType;
import helder.engine.ui.access.AccessNode;
import helder.engine.ui.access.AccessTree;
import helder.engine.ui.box.DocumentAccess;
import helder.engine.ui.box.DocumentView;
import helder.engine.ui.box.DocumentView.DocumentCascade;
import helder.engine.ui.box.DocumentView.DocumentViewOptions;
import helder.engine.ui.box.DomInput;
import helder.engine.ui.box.ReplacedContent;
import helder.engine.ui.box.UiPainter;
import helder.engine.ui.draw.Damage;
import helder.engine.ui.draw.Layer;
import helder.engine.ui.draw.TextureCanvas;
import helder.engine.ui.scroll.Scrollbars;

// A window's document, its root (no tree of helder.engine.ui nodes around it):
// styled, laid out at the window's size and painted by the engine
// (DocumentView), scrolled as a page is (the viewport; its scroll
// containers by DocumentView), drawn onto the window's canvas each frame.
// The platform's input comes in as calls (pointerDown, wheel, keyDown...)
// and goes to the document's elements as DOM events (DomInput): hover and
// active on the element under the pointer and its ancestors, focus on what
// takes it (Tab between them, :focus-visible), a click on the nearest
// element both the press and the release were in, a link followed
// (onLink), text selected by a drag. Its accessibility tree is the
// document's (DocumentAccess). Its styles are compiled ones (CompiledStyles)
// until the program opens the world (HtmlOpen: the cascade's).
@:access(helder.engine.ui.box.DocumentView)
@:typescript
class Page implements helder.engine.ui.draw.Walk.WalkHost implements helder.engine.ui.scroll.ScrollHost {
	public final view:DocumentView;
	public var document(get, never):Document;
	public var width(default, null):Float;
	public var height(default, null):Float;
	// the window's pixels a unit: what the document's images are chosen by (srcset), resolution queries match
	public var scale(default, set) = 1.0;

	function set_scale(v:Float):Float {
		if (v == scale) return v;
		scale = v;
		if (view == null) return v;
		@:privateAccess view.options.resolution = v;
		// (its media queries asked again; its images chosen again)
		if (view.styles != null) {
			view.remedia(view.options.prefs);
			if (@:privateAccess view.tree != null && @:privateAccess view.tree.repick()) requestFrame();
			stale = true;
			requestFrame();
		}
		return v;
	}
	// the viewport's scroll
	public var scrollX(default, null) = 0.0;
	public var scrollY(default, null) = 0.0;
	public var needsFrame(default, null) = true;
	public var cursor(default, null):Cursor = Auto;
	// the modifier keys held, the pointer's last place
	public var mods(default, null):Mods = Mods.NONE;
	public var pointerX(default, null) = 0.0;
	public var pointerY(default, null) = 0.0;
	// the focus moved by the keyboard: its ring shows
	public var focusVisible(default, null) = false;
	// what copies text out (the window's: UiWindow sets it)
	public var clipboard:Null<ClipboardHost> = null;
	// the selection as it is rendered, and contenteditable (a program that shows any page: helder.web.host.Editable)
	public static var editor:Null<PageEditing> = null;
	// an <a href> followed: its URL resolved against the document's, the element (null: a script's
	// navigation, location.href set)
	public var onLink:Null<(url:String, a:Null<Element>) -> Void> = null;
	// the text selected, from one DOM position to another (null: none)
	public var selection(default, null):Null<{from:DomPosition, to:DomPosition}> = null;
	public final stats = new helder.engine.ui.box.DocumentStats();
	public var focused(default, null):Null<Element> = null;
	// dark or light: what prefers-color-scheme matches
	public var dark(default, set) = false;

	function set_dark(v:Bool):Bool {
		if (v == dark) return v;
		dark = v;
		options.scheme = v ? "dark" : "light";
		if (view.styles != null) view.retheme(options.theme, options.scheme);
		requestFrame();
		return v;
	}

	// the window's device and the system's settings, what hover, pointer and the preference queries match (null: a
	// printed page's: none)
	public var prefs(get, set):Null<helder.engine.css.CssMedia.CssMediaPrefs>;

	inline function get_prefs():Null<helder.engine.css.CssMedia.CssMediaPrefs>
		return options.prefs;

	function set_prefs(v:Null<helder.engine.css.CssMedia.CssMediaPrefs>):Null<helder.engine.css.CssMedia.CssMediaPrefs> {
		view.remedia(v);
		requestFrame();
		// (matchMedia's lists asked again: their change events)
		if (document.host != null && document.host.mediaChanged != null) document.host.mediaChanged();
		return v;
	}

	final painter = new UiPainter(null, 0, 0);
	// (the canvas elements drawn on since the last recording)
	final canvases:Array<helder.engine.dom.HTMLCanvasElement> = [];

	// a canvas element drawn on (its context's first drawing since it was last shown): its pixels drawn anew
	@:allow(helder.engine.ui.PageHost) function canvasDrawn(el:helder.engine.dom.HTMLCanvasElement) {
		canvases.push(el);
		view.canvasDrawn(el, el.bitmap());
	}
	// the screen it is in (its clock, timers, size)
	public final context:ScreenContext;
	final options:DocumentViewOptions;
	final damage = new Damage();
	var laidWidth = Math.NaN;
	var laidHeight = Math.NaN;
	var docHeight = 0.0;
	var docWidth = 0.0;
	var hoverChain:Array<Element> = [];
	var pressed:Null<Element> = null;
	// (the press's pointer: its id and type, its pointercancel's)
	var pressedId = 0;
	var pressedType:PointerType = Mouse;
	var anchor:Null<DomPosition> = null;
	var dragged = false;
	var seen = -1;
	// (the cascade documents are styled by once the world is opened: HtmlOpen's, every page's from then on)
	// the clock events and frames read (a headless run's, a scenario's: their own)
	public static var now:Void->Float = haxe.Timer.stamp;
	// bumped by each change of what assistive technology reads (the platforms' adapters send it again)
	public static var accessEpoch = 0;
	@:noCompletion public static var opener(default, null):Null<DocumentCascade> = null;
	static final pages:Array<Page> = [];

	// cascade: how the document is styled (the world's, compiled or the cascade's, unless given)
	public function new(width:Float, height:Float, ?document:Document, ?options:DocumentViewOptions, ?cascade:DocumentCascade) {
		this.width = width;
		this.height = height;
		this.options = options ?? {};
		if (this.options.contexts == null) this.options.contexts = helder.engine.ui.flow.Contexts.used();
		if (this.options.counters == null)
			this.options.counters = s -> s != null && DocumentView.counted != null ? DocumentView.counted(s) : ListCounters.made != null ? ListCounters.made() : new helder.engine.css.CssNoCounters();
		var d = document ?? Document.take() ?? new Document().implementation.createHTMLDocument();
		view = new DocumentView(d, cascade ?? opener ?? compiled, this.options);
		d.host = new PageHost(this);
		if (this.options.url != null) d.url = this.options.url;
		view.onChange = paint -> {
			// (a replaced content drawn again: its rectangles, the tiles elsewhere kept)
			var d = paint ? view.takeDamage() : null;
			if (d == null) pending = null else if (pending != null) {
				if (!stale) pending = [];
				for (v in d)
					pending.push(v);
			}
			stale = true;
			requestFrame();
		};
		view.onComposite = composited;
		walk.all();
		walk.host = this;
		trackpad = new helder.engine.ui.scroll.Trackpad(this);
		touch = helder.engine.ui.scroll.Touch.make(this);
		viewport = new PageScroller(this, this, null);
		pages.push(this);
		// (its screen's size and size class: the page made last in it, SizeClass.current)
		context = ScreenContext.current;
		context.surface = this;
		@:privateAccess context.resized(this, width, height);
		#if hxmc.dev
		DevTree.add(this);
		#end
	}

	// A page of a document styled as HTML is (its user agent sheet, its <style> and <link>s: DocumentView.html's)
	public static function html(width:Float, height:Float, document:Document, ?options:DocumentViewOptions):Page {
		DocumentAccess.useNames();
		return new Page(width, height, document, DocumentView.every(options), DocumentView.htmlCascade);
	}

	static function compiled(_, media, _):helder.engine.ui.box.DocumentStyles
		return new CompiledStyles(media);

	// (the world opened: documents styled by c, those shown already too)
	@:noCompletion public static function openWorld(c:DocumentCascade) {
		opener = c;
		for (p in pages) {
			p.view.recascade(c);
			p.laidWidth = Math.NaN;
			p.stale = true;
			p.pending = null;
			p.requestFrame();
		}
	}

	inline function get_document():Document
		return view.document;


	// (helder dev: a sheet swapped, every page styled and laid out again)
	@:noCompletion public static function restyleAll()
		for (p in pages) {
			p.view.recascade(@:privateAccess p.view.cascade);
			p.laidWidth = Math.NaN;
			p.stale = true;
			p.pending = null;
			p.requestFrame();
		}

	// the page showing a document (null: none)
	public static function of(document:Null<Document>):Null<Page> {
		for (p in pages)
			if (p.document == document) return p;
		return null;
	}

	// Synchronise this page's incremental DocumentView (styles & layout) on demand for script queries
	// without firing ResizeObserver callbacks or advancing scroll/frame state.
	@:noCompletion public function syncView():DocumentView {
		if (view.styles != null) {
			view.watch();
			var m = view.mutations();
			if (m != seen) {
				seen = m;
				Page.accessEpoch++;
			}
			var t0 = Timer.stamp();
			var redo = view.update(), d = view.takeDamage();
			if (redo != DocumentView.NOTHING) {
				stats.restyled(Timer.stamp() - t0, redo);
				if (redo == DocumentView.PAINT && d != null && pending != null) {
					if (!stale) pending = [];
					for (v in d)
						pending.push(v);
				} else pending = null;
				stale = true;
				requestFrame();
			}
		}
		if (width != laidWidth || height != laidHeight || view.styles == null) {
			var t0 = Timer.stamp();
			view.upTo(scrollY + 2 * height);
			view.layout(width, height);
			if (view.partial) queue();
			view.watch();
			stats.laid(Timer.stamp() - t0);
			laidWidth = width;
			laidHeight = height;
			stale = true;
			pending = null;
			requestFrame();
		}
		if (browsing) {
			measure();
			gutters();
		}
		return view;
	}

	// (a frame's page: given its element's size first)
	@:noCompletion public var sizing:Null<() -> Void> = null;

	// What a script measures: laid out as the document is now, where it changed since the last layout
	@:noCompletion public function settle() {
		if (sizing != null) sizing();
		if (view.styles == null || view.mutations() != seen || width != laidWidth || height != laidHeight) syncView();
	}

	// let go: no longer opened by the world's cascade
	public function dispose() {
		pages.remove(this);
		view.close();
	}

	// the document changed since the last update (a patch, a script between frames): a frame to show it
	public function mutated():Bool
		return view.styles != null && view.mutations() != seen;

	public function requestFrame()
		needsFrame = true;

	public function resize(w:Float, h:Float) {
		if (w == width && h == height) return;
		width = w;
		height = h;
		anchor = null;
		recomposite = true;
		// (the tree's places moved)
		Page.accessEpoch++;
		@:privateAccess context.resized(this, w, h);
		requestFrame();
	}

	// ---- the frame

	// what changed since the last frame made good: the program's writes (helder.view's graph), the
	// document's changes restyled and laid out, the viewport's scroll kept in it
	public function update() {
		helder.core.graph.Graph.flush();
		busy = false;
		tellScrolls();
		busy = true;
		// (a scroll come to rest: the tree's places moved, told once; while it moves, nothing)
		if (scrolledAt >= 0) {
			if (Page.now() - scrolledAt >= SCROLL_REST) {
				scrolledAt = -1;
				Page.accessEpoch++;
			} else requestFrame();
		}
		if (view.styles != null) {
			view.watch();
			var m = view.mutations();
			if (m != seen) {
				seen = m;
				Page.accessEpoch++;
			}
			var t0 = Timer.stamp();
			var redo = view.update(), d = view.takeDamage();
			if (redo != DocumentView.NOTHING) {
				stats.restyled(Timer.stamp() - t0, redo);
				// (a restyle of paint alone: what it changed, the layer's tiles elsewhere kept)
				if (redo == DocumentView.PAINT && d != null && pending != null) {
					if (!stale) pending = [];
					for (v in d)
						pending.push(v);
				} else pending = null;
				stale = true;
				requestFrame();
			}
		}
		if (width != laidWidth || height != laidHeight || view.styles == null) {
			var t0 = Timer.stamp();
			// (a long document laid out where it is seen and a screen past it, the rest in slices; what was at the
			// viewport's top kept there)
			var anchor = view.styles != null ? view.anchor(scrollY) : null;
			view.upTo(scrollY + 2 * height);
			view.layout(width, height);
			if (view.partial) queue();
			view.watch();
			stats.laid(Timer.stamp() - t0);
			laidWidth = width;
			laidHeight = height;
			stale = true;
			pending = null;
			requestFrame();
			if (anchor != null) {
				var by = view.moved(anchor);
				if (by != 0) {
					measure();
					scrollTo(scrollX, scrollY + by);
				}
			}
		} else if (!scrolling()) slice();
		uncover();
		measure();
		gutters();
		busy = false;
		// (what reads the layout: a script's ResizeObserver)
		if (stale && document.host != null && document.host.laidOut != null) document.host.laidOut();
		// (within the document, but while the viewport is stretched past an edge)
		if (!mirroredOut && !trackpad.holds(viewport)) scrollTo(scrollX, scrollY);
		if (hoverChain.length > 0) cursor = cursorOf(hoverChain[0]);
	}

	// (a long document laid out to a cut: what the viewport shows laid out before the frame is drawn, and a screen
	// past it, exactly; what is above it laid out already, nothing moves)
	function uncover() {
		if (!view.unlaid(scrollY, scrollY + height)) return;
		var t0 = Timer.stamp();
		if (!view.extend(scrollY + 2 * height)) return;
		stats.laid(Timer.stamp() - t0);
		stale = true;
		pending = null;
		requestFrame();
	}

	// (a slice more of it between frames, about SLICE ms, until it is whole, before a scroll gets there; between
	// the loop's turns too (helder.core.async.Idle.tasks), so that it is laid out to its end whether frames are drawn or not)
	function slice() {
		if (!view.partial) return;
		queue();
		var t0 = slicedAt = Timer.stamp(), at = view.laidTo();
		view.extend(at + step, SLICE);
		var ms = (Timer.stamp() - t0) * 1000;
		stats.laid(ms / 1000);
		// (the slice's length from the last's time: about SLICE ms; a hundredth of what is laid out at least, as
		// a slice walks what is above its cut again: shorter ones would cost that walk alone, a long document's
		// end never reached)
		step = Math.max(Math.max(height, at / 100), Math.min(step * 4, step * SLICE / Math.max(ms, 0.5)));
		requestFrame();
	}

	// (a scroll in flight: one in the last SCROLL_REST)
	inline function scrolling():Bool
		return scrolledAt >= 0 && Page.now() - scrolledAt < SCROLL_REST;

	var step = 4000.0;
	var slicedAt = 0.0;
	var queued = false;
	static inline var SLICE = 10.0;

	function queue() {
		if (queued) return;
		queued = true;
		helder.core.async.Idle.tasks.push(() -> {
			if (!view.partial || pages.indexOf(this) < 0) return queued = false;
			// (a frame's slice just now: none more in its turn; none while a scroll is in flight, its frames' time: what
			// it shows laid out as it comes, uncover)
			if (!scrolling() && (Timer.stamp() - slicedAt) * 1000 > SLICE) {
				slice();
				measure();
			}
			return queued = view.partial;
		});
	}

	// (the document's extent: its root's margin box, or what overflows it, as far as anything paints)
	function measure() {
		var f = view.fragments, r = view.root;
		if (r < 0) {
			docHeight = docWidth = 0;
			return;
		}
		var b = view.tree.root;
		var h = f.y(r) + f.height(r) + Math.max(0, b.bottomPositive + b.bottomNegative);
		var ink = f.y(r) + f.inkBottom(r);
		docHeight = ink > h && ink < Math.POSITIVE_INFINITY ? ink : h;
		docWidth = f.x(r) + f.width(r);
		// (laid out in part again, a resize's: the extent last measured whole until the new end is laid out, not what
		// is laid out so far, a scrollbar's thumb at its bottom, then up as the slices go on; the same tree's, a new
		// document's unknown)
		if (!view.partial) {
			wholeHeight = docHeight;
			wholeOf = view.tree;
		} else if (wholeOf == view.tree && wholeHeight > docHeight) docHeight = wholeHeight;
	}

	// (the extent of the last layout laid out whole, and the tree it was of)
	var wholeHeight = 0.0;
	var wholeOf:Null<helder.engine.ui.box.BoxTree> = null;

	// The viewport scrolled to (x, y), within the document.
	public function scrollTo(x:Float, y:Float) {
		// (past what a long document has laid out: laid out to there first, as a browser's is whole)
		if (y > docHeight - height && view.partial && view.extend(y + 2 * height)) {
			stale = true;
			pending = null;
			measure();
		}
		var nx = Math.max(0, Math.min(x, docWidth - width)), ny = Math.max(0, Math.min(y, docHeight - height));
		if (nx == scrollX && ny == scrollY) return;
		scrollX = view.viewport[0] = nx;
		scrollY = view.viewport[1] = ny;
		owned.set(this, true);
		moved.set(this, Page.now());
		recomposite = true;
		scrolledAt = Page.now();
		document.dispatchEvent(new helder.engine.dom.Event("scroll", {bubbles: true}));
		requestFrame();
	}

	// The frame drawn on canvas: the document's part in the viewport, its scrollbar, the selection.
	public function paint(canvas:Canvas) {
		needsFrame = false;
		// (a thumb dragged while the content grew, a long document laid out on: kept under the pointer)
		if (grabbed != null) drag(grabbed.at);
		var g = Std.downcast(canvas, TextureCanvas);
		if (g != null && g.keeps()) {
			// (one layer yet: every frame drawn whole)
			damage.clear();
			damage.everything();
			g.damage(damage);
			g.redraw(0);
		}
		var t0 = Timer.stamp();
		// (scrolled past what the document's layer was recorded over: recorded again there)
		var l = top, w = Math.max(width, docWidth), h = Math.max(height, docHeight);
		// (what changed meanwhile kept: the tiles elsewhere, what the area takes in anew drawn)
		if (!stale && (scrollX < l.x0 && l.x0 > 0 || scrollY < l.y0 && l.y0 > 0 || scrollX + width > l.x1 && l.x1 < w || scrollY + height > l.y1 && l.y1 < h)) {
			stale = true;
			if (pending != null) pending = [];
		}
		if (stale && view.order != null) record(canvas);
		var r = helder.engine.ui.draw.Renderer.of(canvas);
		fading = false;
		draw(canvas, r);
		if (g != null && g.keeps()) g.redraw(-1);
		// (the compositor's frame: the layers walked once more, what each quad moves with tagged)
		if (r != null && r.composites() && (recomposite || fading)) {
			recomposite = false;
			r.redraw(-2);
			composing = r;
			draw(canvas, r);
			composing = null;
			r.redraw(-3);
			owned.clear();
		} else if (r == null || !r.composites()) owned.clear();
		if (fading) needsFrame = true;
		stats.painted(Timer.stamp() - t0, painter.rasters);
	}

	// (the viewport over the document's layer, its selection and scrollbars)
	function draw(canvas:Canvas, r:Null<helder.engine.ui.draw.Renderer>) {
		canvas.pushClip(0, 0, width, height, 0);
		frame(top, 0, 0, width, height, docWidth, docHeight, scrollX, scrollY);
		var c = composing, tagged = c != null && c.enter(top, 0), pushed = stretched(canvas, viewport, 0, 0, width, height);
		canvas.translate(-scrollX, -scrollY);
		// (while a scroll moves it, its tiles drawn where they fall, between device pixels too; drawn again where it
		// rests: update's frame then)
		@:privateAccess top.moving = scrolledAt >= 0;
		// (the document's layer from its tiles where the renderer keeps them: a scroll draws nothing anew)
		if (top.list.length > 0 && (r == null || !top.tiled() || !r.layerTiles(top))) top.list.replay(canvas, walk) else if (top.list.places != null) {
			// (over its tiles, what is not below its layers: each layer it holds and what is over one, in their order)
			walk.place = 1;
			top.list.replay(canvas, walk);
			walk.place = -1;
		}
		if (selection != null)
			for (q in view.selection(selection.from, selection.to, scrollY, scrollY + height)) canvas.rect(q.x, q.y, q.width, q.height, 0, SELECTION, 0, 0);
		else if (editor != null && editor.host(focused) != null) {
			var s = document.getSelection(), c = s.rangeCount == 0 ? null : view.caret(s.focusNode, s.focusOffset);
			if (c != null) canvas.rect(c.x, c.y, 1, c.height, 0, CARET, 0, 0);
		}
		canvas.translate(scrollX, scrollY);
		if (pushed) canvas.popTransform();
		if (tagged) c.leave();
		thumbs(canvas, top, 0, 0, width, height, docWidth, docHeight, scrollX, scrollY);
		canvas.popClip();
	}

	// (where a mover's box can be in the document as its scroller scrolls, the boxes under it too: a band of it, a
	// fixed one's over the page's scroll, a sticky one's within its containing block (Mover.offset at the scroll's
	// ends), across all of it; where its fragment is unknown, everywhere)
	function travel(frag:Int, mv:Null<helder.engine.ui.box.Mover>):Array<Float> {
		if (frag < 0 || mv == null) return [-1e9, -1e9, 1e9, 1e9];
		var fs = view.fragments, y = fs.absolute(frag).y, out = [0.0, 0.0], lo = 0.0, hi = Math.max(0, docHeight - height);
		if (!mv.fixed) {
			mv.offset(0, -1e7, out);
			lo = hi = out[1];
			mv.offset(0, 1e7, out);
			lo = Math.min(lo, out[1]);
			hi = Math.max(hi, out[1]);
		}
		return [-1e9, y + fs.inkTop(frag) + Math.min(0, lo), 1e9, y + fs.inkBottom(frag) + Math.max(0, hi)];
	}

	// (the renderer filling the compositor's frame, in the walk for it; whether
	// what it holds changed since the last: a recording, a scroll, the selection)
	var composing:Null<helder.engine.ui.draw.Renderer> = null;
	var recomposite = true;

	// (a scroller's frame for the compositor, as drawn: Layer.frame)
	function frame(l:Layer, x:Float, y:Float, w:Float, h:Float, ew:Float, eh:Float, sx:Float, sy:Float) {
		var q = @:privateAccess l.frame;
		q[0] = sx;
		q[1] = sy;
		q[2] = Math.max(0, ew - w);
		q[3] = Math.max(0, eh - h);
		var a = scrollbarArt, tx = Scrollbars.track(a, true, x, y, w, h, ew, eh), ty = Scrollbars.track(a, false, x, y, w, h, ew, eh);
		q[4] = tx[0];
		q[5] = tx[1];
		q[6] = Scrollbars.length(tx[1], w, Math.max(ew, w));
		q[7] = ty[0];
		q[8] = ty[1];
		q[9] = Scrollbars.length(ty[1], h, Math.max(eh, h));
		q[10] = x;
		q[11] = y;
		q[12] = x + w;
		q[13] = y + h;
		// (how far the compositor may scroll it and show what it recorded: the
		// document's layer as far as its area, a scroll container's all of it)
		var whole = l != top;
		q[14] = whole || l.x0 <= 0 ? -1e300 : l.x0 - sx;
		q[15] = whole || l.x1 >= ew ? 1e300 : l.x1 - (sx + w);
		q[16] = whole || l.y0 <= 0 ? -1e300 : l.y0 - sy;
		q[17] = whole || l.y1 >= eh ? 1e300 : l.y1 - (sy + h);
		// (its offsets the page's own since its last frame, or the compositor's: the same in both of a paint's
		// walks, let go once the compositor's frame took them)
		var key:Null<{}> = l == top ? this : keys.get(l);
		q[18] = key != null && owned.exists(key) ? 1 : 0;
	}

	// (the compositor's viewport past an edge: kept, not clamped)
	var mirroredOut = false;

	// (the compositor's offsets, taken at the program's turn: the viewport's or a scroll container's)
	function mirrored(l:Layer, x:Float, y:Float) {
		if (l == top) {
			glideOf(this).stop();
			mirroredOut = x < 0 || y < 0 || x > docWidth - width || y > docHeight - height;
			place(x, y);
			owned.remove(this);
			return;
		}
		var key = keys.get(l);
		if (key == null) return;
		glideOf(key).stop();
		scrolled(key, x, y);
		owned.remove(key);
	}

	// (the scrollers whose offsets the page set itself since its last frame (a scroll, a glide, a drag, a layout
	// clamping it), not the compositor's: the mirror takes those, keeps its own for the rest (Layer.frame's own))
	final owned = new haxe.ds.ObjectMap<{}, Bool>();

	// the document recorded into its layer, whole, each scroll container's
	// content into a layer of its own, unscrolled: drawn at its offset as it
	// is then (a scroll in it records nothing); where none scrolls, what did
	// not change copied from the last recording (PaintSpans)
	function record(canvas:Canvas) {
		stale = false;
		recorded++;
		// (the canvases drawn on shown now, their pixels as drawn by now: told again at their next drawing)
		for (c in canvases) {
			c.drawn = false;
			final b = c.bitmap();
			if (b != null) painter.changed(b);
		}
		canvases.resize(0);
		// (its layers' paints one frame's: what any of them drew kept for the next, its paragraphs and images)
		painter.frame();
		recomposite = true;
		var w = Math.max(width, docWidth), h = Math.max(height, docHeight);
		// (what is seen and a viewport each way: recorded again once a scroll goes past it)
		var area = [Math.max(0, scrollX - width), Math.max(0, scrollY - height), Math.min(w, scrollX + 2 * width), Math.min(h, scrollY + 2 * height)];
		// (the window first: a long document's order read before it is the whole document's, about a million steps
		// on the HTML Standard, its room then kept by both orders for good)
		view.paints(area[1], area[3]);
		var order = view.order, any = false;
		for (s in 1...order.parents.length) if (order.scroller[s] || order.kinds[s] == helder.engine.ui.box.PaintOrder.MOVER || order.lifted(s)) any = true;
		keys.clear();
		sizes.clear();
		darkBars.clear();
		barless.clear();
		lifts.clear();
		liftedOf = order;
		// (its tiles outside what changed kept)
		var d = changed(area), units = top.list.places == null ? 0 : top.list.layers;
		if (!any) {
			held.clear();
			@:privateAccess top.damage = units == 0 ? d : null;
			pending = [];
			into(top, canvas, w, h);
			view.paint(painter, area);
			done(top, area[0], area[1], area[2], area[3], 0xFFFFFFFF);
			return;
		}
		pending = [];
		final was = held;
		held = new Map();
		moverLayers.clear();
		// (a held state's layer key: a scroller's its element's, a fixed or sticky box's its own)
		function keyOf(c:Int):{} {
			if (order.lifted(c)) {
				// (its box's own: not its element's, whose scroller's layer it may hold too)
				var b = view.fragments.box(order.layerFragment[c]);
				return b.source != null ? b : {};
			}
			return order.kinds[c] == helder.engine.ui.box.PaintOrder.MOVER ? view.moverKey(c) : view.scrollKey(c);
		}
		function paint(l:Layer, scope:Int) {
			into(l, canvas, w, h);
			var inner:Array<Int> = [];
			// (a scroller's steps in runs apart, what paints between them in another stacking context: its
			// layer drawn at the first, all of it; a known limit)
			view.paint(painter, scope == 0 ? area : [-1e6, -1e6, 1e6, 1e6], scope, c -> {
				if (inner.indexOf(c) >= 0) return;
				inner.push(c);
				var mv = view.mover(c), key = keyOf(c), k = held.get(key) ?? was.get(key) ?? new Layer(null, mv == null);
				// (a layer never in itself: one box's states met again under it)
				var up:Null<Layer> = l;
				while (up != null && up != k) up = @:privateAccess up.parent;
				if (up == k) return;
				held.set(key, k);
				@:privateAccess k.parent = l;
				l.list.layer(k, false);
				if (order.lifted(c)) {
					// (its group's bounds as the painter would have pushed them here: the view's, under a transform all)
					var v = painter.view;
					lifts.set(k, {state: c, group: painter.matrix.isIdentity() ? [v[0], v[1], v[2] - v[0], v[3] - v[1]] : null});
					k.reach = liftedReach(order, c) ?? [-1e9, -1e9, 1e9, 1e9];
					return;
				}
				if (order.kinds[c] == helder.engine.ui.box.PaintOrder.MOVER) {
					if (mv != null) moverLayers.set(k, mv);
					k.reach = travel(order.layerFragment[c], mv);
					return;
				}
				keys.set(k, key);
				var q = order.rects[c], e = view.range(order.layerFragment[c]);
				sizes.set(k, [q[0], q[1], q[2], q[3], e[2], e[3]]);
				// (a scroller's content inside its view)
				k.reach = q == null ? [-1e9, -1e9, 1e9, 1e9] : [q[0], q[1], q[0] + q[2], q[1] + q[3]];
			});
			if (scope == 0) done(l, area[0], area[1], area[2], area[3], 0xFFFFFFFF) else if (order.kinds[scope] == helder.engine.ui.box.PaintOrder.MOVER
				|| order.lifted(scope)) done(l, -1e6, -1e6, 1e6, 1e6, 0) else {
				var q = sizes.get(l), box = view.fragments.box(order.layerFragment[scope]), b = box.style;
				darkBars.set(l, boxIsDark(box));
				barless.set(l, hidesBars(helder.engine.ui.box.BoxTree.nodeOf(box), b));
				// (its tiles over its own background where that is opaque and alone)
				var under = b.backgroundColor >>> 24 == 255 && b.background == null ? b.backgroundColor : 0;
				done(l, q[0], q[1], q[0] + Math.max(q[2], q[4]), q[1] + Math.max(q[3], q[5]), under);
			}
			for (c in inner) paint(held.get(keyOf(c)), c);
		}
		paint(top, 0);
		// (what is below the layers it holds kept as tiles, what is over them drawn each frame: DisplayList.split;
		// where it holds others than before, what its tiles hold another split's: all drawn again)
		if (splitter != null) splitter(top.list);
		@:privateAccess top.damage = top.list.layers == units ? d : null;
	}

	// (what changed since the document's layer was last recorded, where only paint did, and what its area takes in
	// anew: its tiles there were drawn without what was past the last; null: all)
	function changed(a:Array<Float>):Null<Array<Float>> {
		var l = top;
		if (pending == null || l.list.length == 0) return null;
		var d = pending.copy();
		strip(d, a[0], a[1], a[2], Math.min(a[3], l.y0));
		strip(d, a[0], Math.max(a[1], l.y1), a[2], a[3]);
		strip(d, a[0], Math.max(a[1], l.y0), Math.min(a[2], l.x0), Math.min(a[3], l.y1));
		strip(d, Math.max(a[0], l.x1), Math.max(a[1], l.y0), a[2], Math.min(a[3], l.y1));
		return d;
	}

	static function strip(d:Array<Float>, x0:Float, y0:Float, x1:Float, y1:Float)
		if (x1 > x0 && y1 > y0)
			for (v in [x0, y0, x1, y1])
				d.push(v);

	function into(l:Layer, canvas:Canvas, w:Float, h:Float) {
		l.list.target = canvas;
		l.list.begin();
		painter.begin(l.list, Math.ceil(w), Math.ceil(h), scale, 0, 0, w, h);
	}

	// (what it was recorded over; what its tiles are drawn over, the document's the page's white, 0: none)
	function done(l:Layer, x0:Float, y0:Float, x1:Float, y1:Float, backdrop:Int) {
		painter.end();
		l.list.done();
		@:privateAccess {
			l.x0 = l.seenX0 = x0;
			l.y0 = l.seenY0 = y0;
			l.x1 = l.seenX1 = x1;
			l.y1 = l.seenY1 = y1;
			l.backdrop = backdrop;
			l.damagedFrom = l.content;
			l.content++;
			l.bump();
		}
	}

	// (the document's paint layer and its scrollers', by their key; recorded again when what they paint
	// changed: stale)
	final top = new Layer(null, true);
	var held = new Map<{}, Layer>();
	final keys = new Map<Layer, {}>();
	// (a scroller's clip, x, y, width, height, and its content's extent: its bars')
	final sizes = new Map<Layer, Array<Float>>();
	final walk = new helder.engine.ui.draw.Walk();
	var stale = true;
	// (what changed since the document's layer was recorded, where only paint did: DocumentView.damage; null: all)
	var pending:Null<Array<Float>> = null;

	// (a composited box's layer (PaintOrder.lifted), by its layer: its state in the order recorded, liftedOf, and
	// the bounds of the group its opacity pushes (null: all); drawn at its opacity and transform now, which
	// DocumentView.composite patches in place each tick of a transition: a frame of nothing recorded again)
	final lifts = new Map<Layer, {state:Int, group:Null<Array<Float>>}>();
	var liftedOf:Null<helder.engine.ui.box.PaintOrder> = null;
	final liftBounds = [0.0, 0.0, 0.0, 0.0];
	// how many times the document was recorded into its layers: a check's
	public var recorded(default, null) = 0;

	// (a composited layer met in its parent's: its opacity and transform now pushed as BoxPainter would have)
	function lifted(l:Layer, lift:{state:Int, group:Null<Array<Float>>}, c:Canvas, w:helder.engine.ui.draw.Walk) {
		var o = liftedOf, a = o.alphas[lift.state], m = o.matrices[lift.state], g = lift.group;
		// (faded out: nothing of it drawn; the compositor's frame still has its scrollers)
		if (a <= 0 && composing == null) return;
		var grouped = a < 1, turned = m != null && !m.isIdentity();
		if (grouped) {
			// (its group no larger than its content where it is now: the view's is the whole window, a render target
			// of the window's size cleared and drawn each tick for each such layer)
			var x0 = -1e6, y0 = -1e6, x1 = 1e6, y1 = 1e6, b = liftBounds;
			if (g != null) {
				x0 = g[0];
				y0 = g[1];
				x1 = g[0] + g[2];
				y1 = g[1] + g[3];
			}
			if (o.liftedBounds(lift.state, b)) {
				var q = corners(m, b);
				x0 = Math.max(x0, q[0] - 2);
				y0 = Math.max(y0, q[1] - 2);
				x1 = Math.min(x1, q[2] + 2);
				y1 = Math.min(y1, q[3] + 2);
			}
			c.pushGroup(a, x0, y0, Math.max(0, x1 - x0), Math.max(0, y1 - y0));
		}
		if (turned) c.pushTransform(m.a, m.b, m.c, m.d, m.e, m.f);
		l.list.replay(c, w);
		if (turned) c.popTransform();
		if (grouped) c.popOpacity();
	}

	// (where a composited layer's content can be in its parent's list: where it is now, and room to move, so that
	// a tick moving it within (composited) splits its parent's list as before; null: anywhere)
	static function liftedReach(o:helder.engine.ui.box.PaintOrder, st:Int):Null<Array<Float>> {
		var b = [0.0, 0.0, 0.0, 0.0];
		if (!o.liftedBounds(st, b)) return null;
		var q = corners(o.matrices[st], b), pad = 64 + Math.max(q[2] - q[0], q[3] - q[1]) / 2;
		return [q[0] - pad, q[1] - pad, q[2] + pad, q[3] + pad];
	}

	// (b's corners through m: their bounds)
	static function corners(m:Null<helder.engine.canvas.Matrix>, b:Array<Float>):Array<Float> {
		if (m == null) return b.copy();
		var x0 = Math.POSITIVE_INFINITY, y0 = x0, x1 = Math.NEGATIVE_INFINITY, y1 = x1;
		for (k in 0...4) {
			var x = k & 1 == 0 ? b[0] : b[2], y = k < 2 ? b[1] : b[3];
			var px = m.a * x + m.c * y + m.e, py = m.b * x + m.d * y + m.f;
			x0 = Math.min(x0, px);
			y0 = Math.min(y0, py);
			x1 = Math.max(x1, px);
			y1 = Math.max(y1, py);
		}
		return [x0, y0, x1, y1];
	}

	// (a compositor update, DocumentView.composite: where every layer of the boxes is held as recorded, and moved
	// no further than its reach, a frame drawing them moved, nothing recorded again; else recorded)
	function composited(o:helder.engine.ui.box.PaintOrder, boxes:Array<helder.engine.ui.box.Box>):Bool {
		if (stale || o != liftedOf) return false;
		var b = [0.0, 0.0, 0.0, 0.0];
		for (st in 1...o.parents.length) {
			if (!o.lifted(st) || boxes.indexOf(view.fragments.box(o.layerFragment[st])) < 0) continue;
			var l:Null<Layer> = null;
			for (k => v in lifts) if (v.state == st) l = k;
			if (l == null) return false;
			var r = l.reach;
			if (@:privateAccess l.parent == top && (r[0] > -1e9 || r[1] > -1e9 || r[2] < 1e9 || r[3] < 1e9)) {
				if (!o.liftedBounds(st, b)) return false;
				var q = corners(o.matrices[st], b);
				if (q[0] < r[0] || q[1] < r[1] || q[2] > r[2] || q[3] > r[3]) return false;
			}
		}
		recomposite = true;
		requestFrame();
		return true;
	}

	// (a fixed or sticky box's layer, by its layer: drawn moved by it (moverLayer))
	final moverLayers = new Map<Layer, helder.engine.ui.box.Mover>();
	static var drawMover:Null<(Page, Layer, helder.engine.ui.box.Mover, Canvas, helder.engine.ui.draw.Walk) -> Void> = null;

	// fixed and sticky boxes held as they scroll (helder.engine.ui.box.Mover), linked where a program can have one: the
	// open world, a compiled sheet or a style with position fixed or sticky
	public static function useMovers() {
		helder.engine.ui.box.DocumentView.useMovers();
		drawMover = (p, l, m, c, w) -> p.moverLayer(l, m, c, w);
		useSplit();
	}

	// the document's layer kept as tiles under the layers it holds (DisplayList.split), linked where a program can
	// have one: a scroll container's or a mover's; where none is linked, replayed whole each frame as before
	public static function useSplit()
		splitter = l -> l.split();

	static var splitter:Null<helder.engine.ui.draw.DisplayList->Void> = null;
	final moverAt = [0.0, 0.0];

	// (a fixed or sticky box's layer met in its parent's: moved by its Mover at its scroller's offsets now, the
	// viewport's or a scroll container's; in the compositor's frame tagged with it, which moves it the same)
	function moverLayer(l:Layer, m:helder.engine.ui.box.Mover, c:Canvas, w:helder.engine.ui.draw.Walk) {
		var o = m.scroller == null ? [scrollX, scrollY] : view.scrolls.get(m.scroller) ?? [0.0, 0.0];
		m.offset(o[0], o[1], moverAt);
		var dx = moverAt[0], dy = moverAt[1], g = composing;
		var scroller = m.scroller == null ? top : held.get(m.scroller);
		var tagged = g != null && scroller != null && g.mover(scroller, m.offset);
		c.translate(dx, dy);
		l.list.replay(c, w);
		c.translate(-dx, -dy);
		if (tagged) g.leaveMover();
	}

	// (a scroller's layer met in its parent's: drawn at its offset now)
	@:noCompletion public function layer(l:Layer, c:Canvas, w:helder.engine.ui.draw.Walk) {
		var lift = lifts.get(l);
		if (lift != null) return lifted(l, lift, c, w);
		var mv = moverLayers.get(l);
		if (mv != null && drawMover != null) return drawMover(this, l, mv, c, w);
		var o = view.scrolls.get(keys.get(l));
		var x = o == null ? 0.0 : o[0], y = o == null ? 0.0 : o[1];
		var q = sizes.get(l), g = composing;
		if (q != null) frame(l, q[0], q[1], q[2], q[3], q[4], q[5], x, y);
		var tagged = g != null && q != null && g.enter(l, 0);
		var key = keys.get(l), sc = key == null ? null : scrollers.get(key);
		var pushed = q != null && sc != null && stretched(c, sc, q[0], q[1], q[0] + q[2], q[1] + q[3]);
		c.translate(-x, -y);
		var r = helder.engine.ui.draw.Renderer.of(c);
		if (r == null || !l.tiled() || !r.layerTiles(l)) l.list.replay(c, w);
		c.translate(x, y);
		if (pushed) c.popTransform();
		if (tagged) g.leave();
		if (q != null) thumbs(c, l, q[0], q[1], q[2], q[3], q[4], q[5], x, y);
	}

	// (a scroller's overlay scrollbars where its content overflows it: at its
	// right and its bottom, their thumbs where its offset puts them; shown as it
	// moves, while the pointer is over one and while one is dragged, then faded;
	// the platform's own where it draws them (scrollbarArt): over one, its track
	// shown and its thumb wider, as macOS's overlay scroller has them)
	function thumbs(c:Canvas, l:Layer, x:Float, y:Float, w:Float, h:Float, ew:Float, eh:Float, sx:Float, sy:Float) {
		// (a platform's scroll views showing their own)
		if (nativeBars || barless.get(l) == true || l == top && browsing && alwaysShowScrollbars && view.gutter == 0 && docHeight > height + 0.5) return;
		var key = l == top ? this : keys.get(l), now = Page.now();
		if (barKey == key || grabbed != null && grabbed.key == key) moved.set(key, now);
		var a = 1.0;
		if (!alwaysShowScrollbars) {
			var at = moved.get(key);
			if (at == null) return;
			var age = now - at;
			a = age < SHOWN ? 1.0 : 1 - (age - SHOWN) / FADE;
			if (a <= 0) return;
			if (a < 1 || age < SHOWN) fading = true;
		}
		var art = scrollbarArt, b = Scrollbars.size(art), g = composing;
		var surfaceDark = l == top ? viewportIsDark() : (darkBars.get(l) ?? viewportIsDark());
		for (horizontal in [false, true]) {
			if (!Scrollbars.overflows(horizontal, w, h, ew, eh) || l == top && !scrolls(horizontal)) continue;
			var t = Scrollbars.track(art, horizontal, x, y, w, h, ew, eh), view = horizontal ? w : h, content = horizontal ? ew : eh;
			var len = Scrollbars.length(t[1], view, content), along = Scrollbars.start(t, len, horizontal ? sx : sy, content - view);
			var active = grabbed != null && grabbed.key == key && grabbed.down != horizontal || barKey == key && barX == horizontal;
			if (art != null) {
				// (over it, or always-shown Windows scrollbars: track across the gutter; thumb expands when active)
				var gw = Scrollbars.gutter(art), edge = t[2] + b + Scrollbars.inset(art);
				var strip:Null<Array<Float>> = if (!active && !alwaysShowScrollbars) null
					else if (alwaysShowScrollbars) (horizontal ? [x, edge - gw, w, gw] : [edge - gw, y, gw, h])
					else (horizontal ? [t[0], edge - gw, t[1], gw] : [edge - gw, t[0], gw, t[1]]);
				var thick = active ? art.metrics(false)[1] : b, across = edge - Scrollbars.inset(art) - thick;
				var thumb = horizontal ? [along, across, len, thick] : [across, along, thick, len];
				var tagged = strip == null && g != null && g.enter(l, horizontal ? 1 : 2);
				// (hovered or dragged, the always-shown scroller's slot and knob: macOS's overlay scroller expanded)
				art.paint(c, !horizontal, !active, surfaceDark, scale, strip, thumb, active, a);
				if (tagged) g.leave();
				continue;
			}
			var colour:helder.core.Color = surfaceDark ? (active ? BAR_ACTIVE_DARK : BAR_DARK) : (active ? BAR_ACTIVE : BAR),
				tagged = g != null && g.enter(l, horizontal ? 1 : 2);
			colour = (Math.round(colour.a * a) << 24) | ((colour : Int) & 0xFFFFFF);
			if (horizontal) c.rect(along, t[2], len, b, b / 2, colour, 0, 0) else c.rect(t[2], along, b, len, b / 2, colour, 0, 0);
			if (tagged) g.leave();
		}
	}

	static function colorIsDark(bg:Int, fallback:Bool):Bool {
		var a = bg >>> 24;
		if (a == 0) return fallback;
		var r:Float = (bg >> 16) & 0xFF, g:Float = (bg >> 8) & 0xFF, b:Float = bg & 0xFF;
		if (a < 255) {
			var af = a / 255.0, base = fallback ? 0.0 : 255.0;
			r = r * af + base * (1.0 - af);
			g = g * af + base * (1.0 - af);
			b = b * af + base * (1.0 - af);
		}
		return 0.299 * r + 0.587 * g + 0.114 * b < 128.0;
	}

	function viewportIsDark():Bool {
		var o = @:privateAccess @:bypassAccessor view.order;
		if (o != null && o.canvas != null) {
			var bg = o.canvas.style.backgroundColor;
			if (bg >>> 24 > 0) return colorIsDark(bg, dark);
		}
		for (el in [document.body, document.documentElement]) {
			if (el == null) continue;
			for (bx in view.boxesOf(el)) {
				var bg = bx.style.backgroundColor;
				if (bg >>> 24 > 0) return colorIsDark(bg, dark);
			}
		}
		return dark;
	}

	function boxIsDark(box:Null<helder.engine.ui.box.Box>):Bool {
		var cur = box;
		while (cur != null) {
			var bg = cur.style.backgroundColor;
			if (bg >>> 24 > 0) return colorIsDark(bg, viewportIsDark());
			cur = cur.parent;
		}
		return viewportIsDark();
	}

	// the platform's own scrollbars, drawn where the page places them (UiWindow: macOS's / Windows'); null: helder's
	public var scrollbarArt:Null<helder.engine.ui.scroll.ScrollbarArt> = null;
	// keep scrollbars persistently visible on overflowing scrollers (Windows native feel; false: overlay fade)
	public var alwaysShowScrollbars = false;
	// the document's a web page's, shown as a browser shows it: its root's or body's overflow the viewport's (hidden: the
	// user doesn't scroll it, no scrollbar); with scrollbars always shown, theirs takes its width from the layout
	public var browsing = false;
	// (container <frame>/<iframe> scrolling attribute override: "no" disables scrolling, "yes" forces scroll)
	@:noCompletion public var frameScrolling:Null<String> = null;

	// the viewport's overflow on an axis: the root's, else the body's (Overflow 3 §3.3)
	public function overflow(across:Bool):String {
		if (frameScrolling == "no") return "hidden";
		if (frameScrolling == "yes") return "scroll";
		var root = document.documentElement, body = document.body, styles = view.styles;
		if (!browsing || root == null || styles == null) return "auto";
		inline function of(el:Null<Element>):String {
			var s = el == null ? null : styles.cached(el);
			// (the computed one: their boxes' own is visible)
			return s == null || s.css == null || s.none ? "visible" : s.css.keyword(across ? OverflowX : OverflowY);
		}
		var v = of(root);
		if (v == "visible") v = of(body);
		return v == "visible" ? "auto" : v;
	}

	inline function scrolls(across:Bool):Bool {
		var v = overflow(across);
		return v != "hidden" && v != "clip";
	}

	// (the width its scrollbar takes, where there is one to show: laid out again where it came or went)
	final barless = new Map<Layer, Bool>();

	// (a scroller without bars: scrollbar-width none, or its ::-webkit-scrollbar not shown)
	function hidesBars(n:Null<helder.engine.dom.Node>, s:helder.engine.ui.box.BoxStyle):Bool {
		if (s.rare.scrollbarWidth == "none") return true;
		if (view.styles == null || n == null || n.nodeType != helder.engine.dom.Node.ELEMENT_NODE) return false;
		var bar = view.styles.pseudo(cast n, "-webkit-scrollbar");
		return bar != null && (bar.none || bar.model().width.match(helder.engine.ui.box.Len.Px(0)) || bar.model().height.match(helder.engine.ui.box.Len.Px(0)));
	}

	function gutters() {
		if (!browsing || !alwaysShowScrollbars || view.styles == null || view.root < 0) return;
		var v = overflow(false), root = view.styles.cached(document.documentElement);
		var none = root != null && hidesBars(document.documentElement, root);
		var want = none || v == "hidden" || v == "clip" ? 0.0 : v == "scroll" || docHeight > height + 0.5 ? Scrollbars.gutter(scrollbarArt) : 0.0;
		if (want == view.gutter) return;
		view.gutter = want;
		view.relaid();
		stale = true;
		pending = null;
		measure();
		requestFrame();
	}
	static inline var BAR:helder.core.Color = 0x59000000;
	static inline var BAR_ACTIVE:helder.core.Color = 0x8C000000;
	static inline var BAR_DARK:helder.core.Color = 0x73FFFFFF;
	static inline var BAR_ACTIVE_DARK:helder.core.Color = 0xB3FFFFFF;
	final darkBars = new Map<Layer, Bool>();
	// (the scroller whose bar the pointer is over, by its key, and the bar's axis: shown, active)
	var barKey:Null<{}> = null;
	var barX = false;

	// (when each scroller last moved, by its key, the viewport's by the page: its thumbs shown then)
	final moved = new Map<{}, Float>();
	// (a thumb shown or fading in the last paint: frames until it is gone)
	var fading = false;

	static inline var SHOWN = 0.8;
	static inline var FADE = 0.3;


	@:noCompletion public function bars(n:helder.engine.ui.draw.Drawn, nw:Float, nh:Float, c:Canvas, w:helder.engine.ui.draw.Walk) {}

	@:noCompletion public function first(n:helder.engine.ui.draw.Drawn, entering:Bool) {}

	@:noCompletion public function flight(n:helder.engine.ui.draw.Drawn, x:Float, y:Float) {}

	@:noCompletion public function flights(c:Canvas, w:helder.engine.ui.draw.Walk) {}

	static inline var SELECTION:helder.core.Color = 0x663B82F6;
	static inline var CARET:helder.core.Color = 0xFF3B82F6;


	// ---- input

	static function elementOf(n:Null<DomNode>):Null<Element> {
		while (n != null && n.nodeType != DomNode.ELEMENT_NODE) n = n.parentNode;
		return cast n;
	}

	// (where an event goes: the element, else the document's body or root)
	function target(el:Null<Element>):Null<Element>
		return el ?? document.body ?? document.documentElement;

	// (what is under a point of the window: a text position, or an element; <img usemap> resolves to its hit <area>)
	function at(x:Float, y:Float):Null<{node:DomNode, offset:Int}> {
		if (view.order == null) {
			syncView();
			if (view.root >= 0) view.paints(scrollY, scrollY + height);
		}
		var h = view.order == null ? null : view.hit(x + scrollX, y + scrollY);
		if (h != null && h.node.nodeType == DomNode.ELEMENT_NODE) {
			var el:Element = cast h.node;
			if (el.localName == "img" && el.hasAttribute("usemap")) {
				var area = areaAt(el, x + scrollX, y + scrollY);
				if (area != null) return {node: area, offset: -1};
			}
		}
		return h;
	}

	// (HTML image map hit test: <area> in the <map> referenced by img[usemap] containing doc point (dx, dy))
	function areaAt(img:Element, dx:Float, dy:Float):Null<Element> {
		var usemap = img.getAttribute("usemap");
		if (usemap == null || !StringTools.startsWith(usemap, "#")) return null;
		var mapName = usemap.substr(1);
		if (mapName == "") return null;
		var boxes = view.boxesOf(img);
		if (boxes.length == 0) return null;
		var fid = view.fragmentOf(boxes[0]);
		if (fid < 0) return null;
		var o = view.fragments.absolute(fid), m = boxes[0].style.model();
		var cw = view.fragments.width(fid);
		var pl = helder.engine.ui.box.Len.Lens.resolve(m.padding[3], cw, 0);
		var pt = helder.engine.ui.box.Len.Lens.resolve(m.padding[0], cw, 0);
		var ix = dx - (o.x + m.border[3] + pl), iy = dy - (o.y + m.border[0] + pt);
		var maps = document.getElementsByTagName("map");
		var mapEl:Null<Element> = null;
		var low = mapName.toLowerCase();
		for (i in 0...maps.length) {
			var e = maps.item(i);
			var n = e.getAttribute("name"), id = e.getAttribute("id");
			if (n == mapName || id == mapName || (n != null && n.toLowerCase() == low)) {
				mapEl = e;
				break;
			}
		}
		if (mapEl == null) return null;
		var areas = mapEl.getElementsByTagName("area");
		for (i in 0...areas.length) {
			var a = areas.item(i);
			if (!a.hasAttribute("href")) continue;
			var shape = StringTools.trim((a.getAttribute("shape") ?? "rect").toLowerCase());
			if (shape == "default") return a;
			var nums = parseCoords(a.getAttribute("coords"));
			switch shape {
				case "" | "rect" | "rectangle" if (nums.length >= 4):
					var x0 = Math.min(nums[0], nums[2]), x1 = Math.max(nums[0], nums[2]);
					var y0 = Math.min(nums[1], nums[3]), y1 = Math.max(nums[1], nums[3]);
					if (ix >= x0 && ix <= x1 && iy >= y0 && iy <= y1) return a;
				case "circle" | "circ" if (nums.length >= 3):
					var cx = nums[0], cy = nums[1], r = nums[2];
					if (r > 0 && (ix - cx) * (ix - cx) + (iy - cy) * (iy - cy) <= r * r) return a;
				case "poly" | "polygon" if (nums.length >= 6):
					var pts = Std.int(nums.length / 2), inside = false, j = pts - 1;
					for (k in 0...pts) {
						var xi = nums[k * 2], yi = nums[k * 2 + 1];
						var xj = nums[j * 2], yj = nums[j * 2 + 1];
						if (((yi > iy) != (yj > iy)) && (ix < (xj - xi) * (iy - yi) / (yj - yi) + xi)) inside = !inside;
						j = k;
					}
					if (inside) return a;
				case _:
			}
		}
		return null;
	}

	static function parseCoords(s:Null<String>):Array<Float> {
		if (s == null) return [];
		var out:Array<Float> = [], i = 0, n = s.length;
		while (i < n) {
			while (i < n) {
				var c = s.charCodeAt(i);
				if ((c >= "0".code && c <= "9".code) || c == "-".code || c == "+".code || c == ".".code) break;
				i++;
			}
			if (i >= n) break;
			var start = i;
			while (i < n) {
				var c = s.charCodeAt(i);
				if ((c >= "0".code && c <= "9".code) || c == "-".code || c == "+".code || c == ".".code) i++ else break;
			}
			var v = Std.parseFloat(s.substring(start, i));
			if (!Math.isNaN(v)) out.push(v);
		}
		return out;
	}

	// (a pointer event and its mouse one: false when either's default was prevented)
	function fire(el:Null<Element>, kind:String, x:Float, y:Float, button:Int, id:Int, type:PointerType, pressure:Float):Bool {
		var t = target(el);
		if (t == null) return true;
		var ok = DomInput.fire(t, DomInput.pointerAt("pointer" + kind, x, y, button, mods, id, type, pressure));
		return ok && DomInput.fire(t, DomInput.pointerAt("mouse" + kind, x, y, button, mods, id, type, pressure)) && ok;
	}

	public function pointerMove(x:Float, y:Float, id = 0, pressure = 1.0, at = -1.0) {
		pointerX = x;
		pointerY = y;
		// (a touch's drag past its slop: the content follows it, its press cancelled)
		if (touch.move(id, x, y, Page.now() * 1000)) {
			if (pressed != null) pressCancelled(id);
			requestFrame();
			return;
		}
		var e = editing;
		if (e != null) {
			e.drag(x + scrollX, y + scrollY);
			requestFrame();
			return;
		}
		if (grabbed != null) {
			drag(grabbed.down ? y : x);
			return;
		}
		// (over a scroller's bar: shown, active)
		var was = barKey, wasX = barX;
		barKey = null;
		scrollbarAt(x, y, false);
		if (barKey != was || barX != wasX) {
			recomposite = true;
			requestFrame();
		}
		var h = this.at(x, y);
		var el = elementOf(h?.node);
		var hc = el == null ? null : ReplacedContent.of(el);
		if (hoveredContent != null && hoveredContent != hc) hoveredContent.leave();
		hoveredContent = hc;
		if (hc != null) hc.move(x + scrollX, y + scrollY);
		hover(el, x, y);
		// (text that can be selected, or edited)
		if (editor != null && cursor == Auto && h != null && (h.offset >= 0 && !unselectable(el) || editor.host(el) != null)) cursor = Text;
		if (hc != null) {
			var cc = hc.cursor();
			if (cc != null) cursor = cc;
		}
		fire(pressed ?? el, "move", x, y, 0, id, Mouse, pressure);
		if (anchor != null && !unselectable(el)) {
			var to = view.position(x + scrollX, y + scrollY);
			if (to != null && !unselectable(elementOf(to.node)) && (to.node != anchor.node || to.offset != anchor.offset)) {
				dragged = true;
				presses = 0;
				setSelection(anchor, to);
			}
		}
		requestFrame();
	}

	// the pointer out of the window
	public function pointerLeave() {
		anchor = null;
		if (hoveredContent != null) {
			hoveredContent.leave();
			hoveredContent = null;
		}
		hover(null, pointerX, pointerY);
	}

	function unselectable(el:Null<Element>):Bool {
		if (el == null || view.styles == null) return false;
		var n:Null<Element> = el;
		while (n != null) {
			switch view.styles.keyword(n, helder.engine.css.CssProperty.UserSelect) {
				case "none": return true;
				case "text" | "all" | "contain": return false;
				case _:
			}
			n = n.parentElement;
		}
		return false;
	}

	// (the element under the pointer and its ancestors hovered, the others not; the cursor its)
	function hover(el:Null<Element>, x:Float, y:Float) {
		var chain = [];
		var n = el;
		while (n != null) {
			chain.push(n);
			n = n.parentElement;
		}
		if (chain.length == hoverChain.length && (chain.length == 0 || chain[0] == hoverChain[0])) {
			cursor = cursorOf(el);
			return;
		}
		var was = hoverChain.length > 0 ? hoverChain[0] : null;
		if (was != null) {
			for (k in ["pointerout", "mouseout"]) DomInput.fire(was, DomInput.pointerAt(k, x, y, 0, mods, 0, Mouse, 0, el));
			for (h in hoverChain) if (chain.indexOf(h) < 0) for (k in ["pointerleave", "mouseleave"]) DomInput.fire(h, DomInput.pointerAt(k, x, y, 0, mods, 0, Mouse, 0, el));
		}
		if (el != null) {
			for (k in ["pointerover", "mouseover"]) DomInput.fire(el, DomInput.pointerAt(k, x, y, 0, mods, 0, Mouse, 0, was));
			var i = chain.length;
			while (--i >= 0) if (hoverChain.indexOf(chain[i]) < 0) for (k in ["pointerenter", "mouseenter"]) DomInput.fire(chain[i], DomInput.pointerAt(k, x, y, 0, mods, 0, Mouse, 0, was));
		}
		for (h in hoverChain) if (chain.indexOf(h) < 0) h.setState(ElementState.HOVER, false);
		for (h in chain) h.setState(ElementState.HOVER, true);
		hoverChain = chain;
		cursor = cursorOf(el);
		requestFrame();
	}

	function cursorOf(el:Null<Element>):Cursor {
		if (el != null) {
			var c = ReplacedContent.of(el);
			var cc = c == null ? null : c.cursor();
			if (cc != null) return cc;
		}
		if (el == null || view.styles == null) return Auto;
		return switch view.styles.keyword(el, helder.engine.css.CssProperty.Cursor) {
			case "pointer": Pointer;
			case "text": Text;
			case "auto": link(el) != null ? Pointer : Auto;
			case "default": Default;
			case "move": Move;
			case "crosshair": Crosshair;
			case "not-allowed": NotAllowed;
			case "grab": Grab;
			case "grabbing": Grabbing;
			case _: Auto;
		}
	}

	var auxPressed:Null<Element> = null;
	var auxButton = 0;

	// true: something under it took the press
	public function pointerDown(x:Float, y:Float, button:Int, id = 0, type:PointerType = Mouse, pressure = 1.0, at = -1.0, mods = -1):Bool {
		if (mods >= 0) this.mods = mods;
		pointerX = x;
		pointerY = y;
		// (non-primary buttons: dispatch pointerdown/mousedown and track for auxclick, without drag/selection/active)
		if (button > 1) {
			var h = this.at(x, y);
			var el = elementOf(h?.node);
			auxPressed = el;
			auxButton = button;
			fire(el, "down", x, y, button, id, type, pressure);
			requestFrame();
			return false;
		}
		if (grab(x, y)) return true;
		// (a finger: what its drag scrolls; a glide stopped)
		// (a platform's glides stopped by a touch)
		if (type == Touch && nativeScroll && nativeHalt != null) nativeHalt();
		if (type == Touch && !nativeScroll) {
			touch.stop();
			touch.down(id, x, y, Page.now() * 1000, panning(elementOf(this.at(x, y)?.node)));
		}
		var h = this.at(x, y);
		var el = elementOf(h?.node);
		pressed = el;
		pressedId = id;
		pressedType = type;
		var defaults = fire(el, "down", x, y, button, id, type, pressure);
		var n = el;
		while (n != null) {
			n.setState(ElementState.ACTIVE, true);
			n = n.parentElement;
		}
		if (defaults) {
			// (in a control that takes the press, a text field: its caret placed, Shift extending its selection,
			// a drag selecting)
			var c = el == null ? null : ReplacedContent.of(el);
			if (c != null && c.press(x + scrollX, y + scrollY, this.mods.has(Shift))) {
				focusOn(el, false);
				editing = c;
				requestFrame();
				return true;
			}
			if (unselectable(el)) {
				anchor = null;
			} else {
				var pos = h != null && h.offset >= 0 ? {node: h.node, offset: h.offset} : view.position(x + scrollX, y + scrollY);
				anchor = pos != null && !unselectable(elementOf(pos.node)) ? pos : null;
			}
			dragged = false;
			if (selection != null) setSelection(null, null);
			var host = editor == null ? null : editor.host(el);
			focusOn(host ?? focusTarget(el), false);
			if (editor != null && type == Mouse) clicked(x, y, host != null);
		}
		requestFrame();
		return el != null;
	}

	// (a click's default action, unless a listener prevented it: a control's own, a select's options shown; a
	// checkbox's, a radio's, a label's and a summary's are the DOM's, run as it dispatched the click: HtmlActivation)
	function activated(el:Element) {
		var c = ReplacedContent.of(el);
		if (c != null) c.activate();
	}

	// (the control a press is in, until its release; and the control the pointer is currently over)
	var editing:Null<ReplacedContent> = null;
	var hoveredContent:Null<ReplacedContent> = null;

	// (the focused element's control, a text field's: what keys, typed text and the clipboard edit)
	function field():Null<ReplacedContent>
		return focused == null ? null : ReplacedContent.of(focused);

	// the focused text field's caret in the window (an input method's place): null when none is
	public function textCaret():Null<{x:Float, y:Float, width:Float, height:Float}> {
		var f = field(), r = f == null ? null : f.caretRect();
		return r == null ? null : {x: r.x - scrollX, y: r.y - scrollY, width: r.width, height: r.height};
	}

	public function pointerUp(x:Float, y:Float, button:Int, id = 0, at = -1.0) {
		if (button > 1) {
			var el = auxPressed;
			var matchBtn = auxButton == button;
			auxPressed = null;
			auxButton = 0;
			var over = elementOf(this.at(x, y)?.node);
			fire(el ?? over, "up", x, y, button, id, Mouse, 0);
			if (matchBtn) {
				var both = common(el, over);
				if (both != null) DomInput.fire(both, DomInput.pointerAt("auxclick", x, y, button, mods, id, Mouse, 0));
			}
			requestFrame();
			return;
		}
		if (grabbed != null) {
			grabbed = null;
			recomposite = true;
			requestFrame();
			return;
		}
		// (a touch's drag let go: its glide, no click)
		if (touch.up(id, Page.now() * 1000, false)) {
			requestFrame();
			return;
		}
		var ed = editing;
		editing = null;
		if (ed != null && ed.release(x + scrollX, y + scrollY, button)) {
			var el = pressed;
			pressed = null;
			var n = el;
			while (n != null) {
				n.setState(ElementState.ACTIVE, false);
				n = n.parentElement;
			}
			anchor = null;
			requestFrame();
			return;
		}
		var el = pressed;
		pressed = null;
		var n = el;
		while (n != null) {
			n.setState(ElementState.ACTIVE, false);
			n = n.parentElement;
		}
		anchor = null;
		var over = elementOf(this.at(x, y)?.node);
		fire(el ?? over, "up", x, y, button, id, Mouse, 0);
		// (a click at the nearest element both the press and the release were in)
		var both = common(el, over);
		helder.engine.dom.HtmlActivation.followed = null;
		if (button <= 1 && both != null && DomInput.fire(both, DomInput.pointerAt("click", x, y, button, mods, id, Mouse, 0)) && !dragged) {
			// (a link the click's dispatch followed is not followed again)
			var a = link(el);
			if (a != null && helder.engine.dom.HtmlActivation.followed != a && over != null && link(over) == a) follow(a);
			activated(both);
		}
		requestFrame();
	}

	// a right-click's contextmenu at (x, y), after its release (Windows' order, Chrome's everywhere it shows the
	// menu on release): the element it was at, null when a listener prevented the menu. A field it was at takes
	// the focus, for the menu's edits
	public function contextMenu(x:Float, y:Float):Null<Element> {
		var el = target(elementOf(this.at(x, y)?.node));
		if (el == null || !DomInput.fire(el, DomInput.pointerAt("contextmenu", x, y, 3, mods, 0, Mouse, 0))) return null;
		var host = ReplacedContent.of(el) != null ? el : editor?.host(el);
		if (host != null && focused != host) focusOn(host, false);
		requestFrame();
		return el;
	}

	// a context menu's edit of the focused field, else the selection: "cut", "copy" and "paste" with their
	// events, as their keys do, or "selectAll"
	public function edit(op:String) {
		if (op != "selectAll") clip(op) else {
			var f = field();
			if (f == null || !f.keyDown("a".code, Mods.META)) {
				var all = editor?.host(focused) ?? document.body;
				if (all != null) document.getSelection().selectAllChildren(all);
			}
		}
		requestFrame();
	}

	public function pointerCancel(id:Int) {
		touch.up(id, Page.now() * 1000, true);
		pressCancelled(id);
	}

	// (the axes a touch on el may pan, Pointer Events' touch-action: its value and its ancestors' up to the scroll
	// container around it intersected; 1 x, 2 y, 0 none)
	function panning(el:Null<Element>):Int {
		var axes = 3, n = el;
		while (n != null && axes != 0) {
			var boxes = view.boxesOf(n);
			if (boxes.length > 0) {
				var s = boxes[0].style;
				axes &= axesOf(s.rare.touchAction);
				if (s.scrolls) break;
			}
			n = n.parentElement;
		}
		return axes;
	}

	static function axesOf(v:String):Int {
		if (v == "auto" || v == "manipulation" || v == "") return 3;
		var a = 0;
		for (w in v.split(" ")) switch w {
			case "pan-x" | "pan-left" | "pan-right": a |= 1;
			case "pan-y" | "pan-up" | "pan-down": a |= 2;
			case _:
		}
		return a;
	}

	// (the press ended without a click: pointercancel at it, :active off)
	function pressCancelled(id:Int) {
		var el = pressed;
		pressed = null;
		anchor = null;
		var n = el;
		while (n != null) {
			n.setState(ElementState.ACTIVE, false);
			n = n.parentElement;
		}
		if (el != null) DomInput.fire(el, DomInput.pointerAt("pointercancel", pointerX, pointerY, 0, mods, pressedId, pressedType, 0));
		requestFrame();
	}

	static function common(a:Null<Element>, b:Null<Element>):Null<Element> {
		var n = a;
		while (n != null && b != null && !n.contains(b)) n = n.parentElement;
		return b == null ? null : n;
	}

	// A wheel or a trackpad's scroll at (x, y) (its phases, helder.core.input.ScrollPhase; time on Page.now's clock): a
	// trackpad's gesture as macOS's views take it where the window says (elastic: Trackpad, ported from main),
	// GTK's kinetic scrolling (kinetic); else a scroll container in the document under it, else the viewport,
	// a wheel's notches glided where the platform glides them (eased).
	public function wheel(x:Float, y:Float, deltaX:Float, deltaY:Float, eased = false, mods = -1, phase = 0, momentum = 0, time = -1.0) {
		if (mods >= 0) this.mods = mods;
		var t = target(elementOf(at(x, y)?.node));
		if (t != null && !DomInput.fire(t, DomInput.wheelAt(x, y, deltaX, deltaY, this.mods))) return;
		var c = t == null ? null : ReplacedContent.of(t);
		if (c != null && c.wheel(x + scrollX, y + scrollY, deltaX, deltaY, eased, this.mods, phase, momentum)) return;
		if (nativeScroll) return;
		if ((elastic || kinetic) && (phase != 0 || momentum != 0) && !this.mods.has(Control)) {
			trackpad.scroll(x, y, deltaX, deltaY, phase, momentum, time >= 0 ? time : Page.now());
			return;
		}
		var s = view.order == null ? null : view.scrollerAt(x + scrollX, y + scrollY, deltaX, deltaY);
		if (s != null) {
			var sdx = s.box.style.scrollsOn(true) ? deltaX : 0.0;
			var sdy = s.box.style.scrollsOn(false) ? deltaY : 0.0;
			var key = helder.engine.ui.box.Box.scrollKey(s.box), g = glideOf(key);
			if (eased) g.by(s.x, s.y, sdx, sdy, s.maxX, s.maxY) else {
				g.stop();
				scrolled(key, Math.max(0, Math.min(s.x + sdx, s.maxX)), Math.max(0, Math.min(s.y + sdy, s.maxY)));
			}
			return;
		}
		if (!scrolls(true)) deltaX = 0;
		if (!scrolls(false)) deltaY = 0;
		if (deltaX == 0 && deltaY == 0) return;
		var g = glideOf(this);
		if (eased) g.by(scrollX, scrollY, deltaX, deltaY, Math.max(0, docWidth - width), Math.max(0, docHeight - height)) else {
			g.stop();
			scrollTo(scrollX + deltaX, scrollY + deltaY);
		}
	}

	// the platform's own scroll views drive the scrollers (the browser's, iOS's: helder.engine.ui.scroll.NativeScroll): the
	// wheel and touches theirs, not the page's; their scrollbars shown, not the page's (nativeBars); a touch stops their
	// glides (nativeHalt)
	public var nativeScroll = false;
	public var nativeBars = false;
	public var nativeHalt:Null<Void->Bool> = null;

	// whether a platform's drag at x, y (the window's) moving the content by dx, dy is s's (main's Scrolling.begins):
	// none where the element's touch-action keeps the pointer; the nearest scroller there that can move that way, else
	// the innermost that scrolls on the drag's axis
	public function nativeBegins(s:helder.engine.ui.scroll.Scroller, x:Float, y:Float, dx:Float, dy:Float):Bool {
		var axes = panning(elementOf(this.at(x, y)?.node));
		if (axes & 1 == 0) dx = 0;
		if (axes & 2 == 0) dy = 0;
		if (dx == 0 && dy == 0) return false;
		var first:Null<helder.engine.ui.scroll.Scroller> = null, alongX = Math.abs(dx) > Math.abs(dy);
		for (n in scrollersAt(x, y)) {
			if (@:privateAccess helder.engine.ui.scroll.Trackpad.canScroll(n, dx, true) || @:privateAccess helder.engine.ui.scroll.Trackpad.canScroll(n, dy, false))
				return n == s;
			if (first == null && n.scrollsOn(alongX) && n.maxScroll(alongX) > 0) first = n;
		}
		return first == s;
	}

	// the scrollers as a platform's scroll views drive them, in paint order: the viewport, then each scroll container
	// (its padding box in the window, its ancestors' scrolls applied; its content's size; its offsets)
	public function scrollViews():Array<helder.engine.ui.scroll.ScrollView> {
		var out = [], vp = viewOf(viewport, null);
		vp.x = vp.y = 0;
		vp.width = width;
		vp.height = height;
		vp.contentWidth = Math.max(width, docWidth);
		vp.contentHeight = Math.max(height, docHeight);
		vp.offsetX = scrollX;
		vp.offsetY = scrollY;
		vp.scrollsX = docWidth > width + 0.5;
		vp.scrollsY = docHeight > height + 0.5;
		out.push(vp);
		var tree = view.tree;
		function walk(b:Null<helder.engine.ui.box.Box>, parent:helder.engine.ui.scroll.ScrollView, dx:Float, dy:Float) {
			while (b != null) {
				var p = parent, ox = dx, oy = dy;
				if (b.pseudo == null && b.style.scrolls && b.parent != null && b.parent.parent != null) {
					var id = view.fragmentOf(b);
					if (id >= 0) {
						var sc = scrollerOf(b), v = viewOf(sc, parent), a = view.fragments.absolute(id), r = view.range(id), m = b.style.model();
						v.x = a.x + m.border[3] - dx;
						v.y = a.y + m.border[0] - dy;
						v.width = r[0];
						v.height = r[1];
						v.contentWidth = Math.max(r[0], r[2]);
						v.contentHeight = Math.max(r[1], r[3]);
						v.offsetX = sc.scrollX;
						v.offsetY = sc.scrollY;
						v.scrollsX = sc.scrollsOn(true) && r[2] > r[0] + 0.5;
						v.scrollsY = sc.scrollsOn(false) && r[3] > r[1] + 0.5;
						out.push(v);
						p = v;
						ox = dx + sc.scrollX;
						oy = dy + sc.scrollY;
					}
				}
				walk(b.first, p, ox, oy);
				b = b.next;
			}
		}
		if (tree != null && tree.root != null) walk(tree.root, vp, scrollX, scrollY);
		return out;
	}

	function viewOf(s:helder.engine.ui.scroll.Scroller, parent:Null<helder.engine.ui.scroll.ScrollView>):helder.engine.ui.scroll.ScrollView {
		var v = views.get(s);
		if (v == null) views.set(s, v = @:privateAccess new helder.engine.ui.scroll.ScrollView(s));
		v.parent = parent;
		return v;
	}

	final views = new haxe.ds.ObjectMap<helder.engine.ui.scroll.Scroller, helder.engine.ui.scroll.ScrollView>();

	// a platform's scroll view moved its scroller to x, y (an event: what the graph was written lands at its end)
	public function nativeScrolled(s:helder.engine.ui.scroll.Scroller, x:Float, y:Float) {
		s.moved(x, y);
		helder.core.graph.Graph.flush();
	}

	// a trackpad's gestures as macOS's views take them (Trackpad: latched, stretched, sprung back, its momentum
	// replayed), and as GTK's kinetic scrolling does: the window's (UiWindow, by platform)
	public var elastic = false;
	public var kinetic = false;
	final trackpad:helder.engine.ui.scroll.Trackpad;
	// (a touch's drag and glide, Android's stretch: the target's, helder.engine.ui.scroll.Touch)
	final touch:helder.engine.ui.scroll.TouchScroll;

	// (ScrollHost's: a drag's move at x, y of the window by dx, dy: the nearest scroller there that can move that way
	// scrolled, else the viewport, and what it could not scroll)
	@:noCompletion public function dragScroll(x:Float, y:Float, dx:Float, dy:Float):Null<{scroller:helder.engine.ui.scroll.Scroller, overX:Float, overY:Float}> {
		var s = view.order == null ? null : view.scrollerAt(x + scrollX, y + scrollY, dx, dy);
		if (s != null) {
			var nx = Math.max(0, Math.min(s.x + dx, s.maxX)), ny = Math.max(0, Math.min(s.y + dy, s.maxY));
			scrolled(helder.engine.ui.box.Box.scrollKey(s.box), nx, ny);
			return {scroller: scrollerOf(s.box), overX: s.x + dx - nx, overY: s.y + dy - ny};
		}
		var tx = scrollX + dx, ty = scrollY + dy;
		scrollTo(tx, ty);
		return {scroller: viewport, overX: tx - scrollX, overY: ty - scrollY};
	}

	// (a stretch drawn: a scale along its axis anchored at the end it is past, x0..x1, y0..y1 its view; whether one was pushed)
	function stretched(c:Canvas, s:helder.engine.ui.scroll.Scroller, x0:Float, y0:Float, x1:Float, y1:Float):Bool {
		var st = touch.stretch;
		if (st == null) return false;
		var sx = st.of(s, true), sy = st.of(s, false);
		if (sx == 0 && sy == 0) return false;
		var ax = Math.abs(sx), ay = Math.abs(sy);
		c.pushTransform(1 + ax, 0, 0, 1 + ay, -(sx < 0 ? x0 : x1) * ax, -(sy < 0 ? y0 : y1) * ay);
		return true;
	}

	// (ScrollHost's: the scrollers under a point of the window, innermost first, the viewport last)
	@:noCompletion public function scrollersAt(x:Float, y:Float):Array<helder.engine.ui.scroll.Scroller> {
		var out:Array<helder.engine.ui.scroll.Scroller> = [];
		var h = view.order == null ? null : view.hitBox(x + scrollX, y + scrollY), b = h == null ? null : h.box;
		while (b != null) {
			if (b.pseudo == null && b.style.scrolls && b.parent != null && b.parent.parent != null) out.push(scrollerOf(b));
			b = b.parent;
		}
		out.push(viewport);
		return out;
	}

	@:noCompletion public function animate(step:Float->Bool)
		Clock.add(step);

	@:noCompletion public function clock():Float
		return Page.now();

	// (a scroll container's scroller, the same while it is: its key's)
	function scrollerOf(b:helder.engine.ui.box.Box):helder.engine.ui.scroll.Scroller {
		var key = helder.engine.ui.box.Box.scrollKey(b), s = scrollers.get(key);
		if (s == null) scrollers.set(key, s = new PageScroller(this, key, b));
		@:privateAccess s.box = b;
		return s;
	}

	final scrollers = new Map<{}, PageScroller>();
	final viewport:helder.engine.ui.scroll.Scroller;

	// (the viewport at x, y as given, past its edges while stretched)
	function place(x:Float, y:Float) {
		if (x == scrollX && y == scrollY) return;
		scrollX = view.viewport[0] = x;
		scrollY = view.viewport[1] = y;
		owned.set(this, true);
		moved.set(this, Page.now());
		recomposite = true;
		scrolledAt = Page.now();
		if (!quietScroll)
			document.dispatchEvent(new helder.engine.dom.Event("scroll", {bubbles: true}));
		requestFrame();
	}

	// (a script's scroll of a container, the viewport where b is null, within what it scrolls: DocumentHost.scrollTo)
	function scriptScroll(b:Null<helder.engine.ui.box.Box>, fromX:Float, fromY:Float, x:Float, y:Float, maxX:Float, maxY:Float, smooth:Bool) {
		var key:{} = b == null ? this : helder.engine.ui.box.Box.scrollKey(b), g = glideOf(key);
		if (!smooth) g.stop();
		if (x == fromX && y == fromY) return;
		if (smooth) g.by(fromX, fromY, x - fromX, y - fromY, maxX, maxY);
		else if (b != null) scrolled(key, x, y);
		else {
			quietScroll = true;
			place(x, y);
			quietScroll = false;
			told(document);
		}
	}

	// (a script's own scroll of the viewport: its event later)
	var quietScroll = false;
	final toTell:Array<helder.engine.dom.EventTarget> = [];

	function told(t:helder.engine.dom.EventTarget) {
		if (toTell.indexOf(t) < 0) toTell.push(t);
		requestFrame();
	}

	// (the scroll events of scroll containers and of scripts' scrolls, before the frame's layout)
	function tellScrolls() {
		if (toTell.length == 0) return;
		var all = toTell.splice(0, toTell.length), moved = false;
		for (t in all) {
			if (t != document) moved = true;
			t.dispatchEvent(new helder.engine.dom.Event("scroll", {bubbles: t == document}));
		}
		// (what watches what is seen: an IntersectionObserver's, in the container)
		if (moved && document.host != null && document.host.laidOut != null) document.host.laidOut();
	}

	// (laying out, drawing: a script's read of the layout then, a callback's, the last's)
	var busy = false;

	// (a scroll container's offset set)
	function scrolled(key:{}, x:Float, y:Float) {
		var el = Std.downcast(key, Element);
		if (el != null) told(el);
		view.scrolls.set(key, [x, y]);
		owned.set(key, true);
		moved.set(key, Page.now());
		recomposite = true;
		scrolledAt = Page.now();
		// (its layer drawn at its offset: nothing recorded again, but where no layer holds it)
		if (!held.exists(key)) {
			view.spans.fresh = true;
			stale = true;
			pending = null;
		}
		requestFrame();
	}

	// (a wheel's glide of a scroll container by its key, the viewport's by the page)
	function glideOf(key:{}):Glide {
		var g = glides.get(key);
		if (g == null) glides.set(key, g = new Glide(key == this ? place : (x, y) -> scrolled(key, x, y)));
		return g;
	}

	final glides = new Map<{}, Glide>();

	// (a scrollbar's thumb dragged: its axis, the pointer's and the offset's
	// start, offset per point, how far it goes, and its setter)
	// (a thumb dragged: where in it it was grabbed, its track's start and length, the view's size along it, the
	// content's now (a long document's grows as it is laid out), the pointer's last place along it)
	var grabbed:Null<{key:{}, down:Bool, grip:Float, t0:Float, track:Float, view:Float, extent:Void->Float, at:Float, set:Float->Void}> = null;

	// (the dragged thumb under the pointer at along: its grip there, the offset that puts it there at the content's
	// size now, as main's scrollbar kept it while the content grew)
	function drag(along:Float) {
		var g = grabbed, content = g.extent(), max = content - g.view;
		g.at = along;
		var len = Scrollbars.length(g.track, g.view, content), room = g.track - len;
		g.set(room > 0 && max > 0 ? Math.max(0, Math.min(1, (along - g.grip - g.t0) / room)) * max : 0);
	}

	// (a press on a scrollbar, the viewport's or a scroll container's, the
	// innermost first: its thumb grabbed)
	function grab(x:Float, y:Float):Bool
		return scrollbarAt(x, y, true);

	// (the innermost scroller with a bar at x, y: pressed (its thumb dragged, its track paged, Option jumping
	// there), else the pointer over it noted; whether there is one)
	function scrollbarAt(x:Float, y:Float, press:Bool):Bool {
		for (l => q in sizes) {
			if (barless.get(l) == true) continue;
			// (where it is in the window: its ancestors' scrolls and the viewport's taken off)
			var dx = -scrollX, dy = -scrollY, p = @:privateAccess l.parent;
			while (p != null && p != top) {
				var o = view.scrolls.get(keys.get(p));
				if (o != null) {
					dx -= o[0];
					dy -= o[1];
				}
				p = @:privateAccess p.parent;
			}
			var key = keys.get(l), o = view.scrolls.get(key) ?? [0.0, 0.0];
			// (its content's extent as its layer has it now)
			var extent = (h:Bool) -> {
				var now = sizes.get(l) ?? q;
				h ? now[4] : now[5];
			};
			if (barIn(key, press, x, y, q[0] + dx, q[1] + dy, q[2], q[3], q[4], q[5], o[0], o[1], (sx, sy) -> scrolled(key, sx, sy), extent)) return true;
		}
		return barIn(this, press, x, y, 0, 0, width, height, scrolls(true) ? docWidth : width, scrolls(false) ? docHeight : height, scrollX, scrollY, scrollTo, h -> h ? docWidth : docHeight);
	}

	// (a press, or the pointer, at px, py on a scroller's bar: its gutter across, its track along, as macOS's
	// overlay scroller takes it, and main's Ui did)
	function barIn(key:{}, press:Bool, px:Float, py:Float, x:Float, y:Float, w:Float, h:Float, ew:Float, eh:Float, sx:Float, sy:Float,
			set:(x:Float, y:Float) -> Void, extent:Bool->Float):Bool {
		if (px < x || py < y || px > x + w || py > y + h) return false;
		var art = scrollbarArt, gw = Scrollbars.gutter(art), edge = Scrollbars.size(art) + Scrollbars.inset(art);
		for (horizontal in [false, true]) {
			if (!Scrollbars.overflows(horizontal, w, h, ew, eh)) continue;
			var t = Scrollbars.track(art, horizontal, x, y, w, h, ew, eh), along = horizontal ? px : py, across = horizontal ? py : px;
			if (across < t[2] + edge - gw || across > t[2] + edge || along < t[0] || along > t[0] + t[1]) continue;
			if (!press) {
				barKey = key;
				barX = horizontal;
				return true;
			}
			var view = horizontal ? w : h, content = horizontal ? ew : eh, max = content - view, offset = horizontal ? sx : sy;
			var len = Scrollbars.length(t[1], view, content), start = Scrollbars.start(t, len, offset, max);
			inline function put(v:Float) {
				v = Math.max(0, Math.min(v, max));
				if (horizontal) set(v, sy) else set(sx, v);
				return v;
			}
			// (Option: the thumb's middle where it was pressed, dragged from there; on the track: a page toward it)
			if (mods.has(Alt) && (along < start || along > start + len)) offset = put((along - len / 2 - t[0]) / Math.max(1, t[1] - len) * max);
			else if (along < start || along > start + len) {
				put(offset + (along < start ? -view : view));
				return true;
			}
			grabbed = {key: key, down: !horizontal, grip: along - Scrollbars.start(t, len, offset, max), t0: t[0], track: t[1], view: view,
				extent: () -> extent(horizontal), at: along, set: v -> horizontal ? set(v, sy) : set(sx, v)};
			requestFrame();
			return true;
		}
		return false;
	}

	// ---- the selection

	// (a press in text: what is edited has its caret there, a second one selects the word, a third its block)
	var presses = 0;
	var pressedAt = -1.0;
	var pressedX = 0.0;
	var pressedY = 0.0;

	static inline var AGAIN_S = 0.5;

	function clicked(x:Float, y:Float, edited:Bool) {
		var now = Page.now();
		presses = presses < 3 && now - pressedAt < AGAIN_S && Math.abs(x - pressedX) < 4 && Math.abs(y - pressedY) < 4 ? presses + 1 : 1;
		pressedAt = now;
		pressedX = x;
		pressedY = y;
		var at = anchor;
		if (at == null) return;
		if (presses == 1) {
			if (edited) document.getSelection().collapse(at.node, at.offset);
			return;
		}
		if (at.node.nodeType != DomNode.TEXT_NODE) return;
		anchor = null;
		if (presses == 2) {
			var d:String = (cast at.node : helder.engine.dom.Text).data, a = at.offset, b = at.offset;
			while (a > 0 && inWord(d, a - 1)) a--;
			while (b < d.length && inWord(d, b)) b++;
			if (b > a) setSelection({node: at.node, offset: a}, {node: at.node, offset: b});
			return;
		}
		var block = at.node.parentElement;
		while (block != null && block.parentElement != null && StringTools.startsWith(view.styles.keyword(block, helder.engine.css.CssProperty.Display), "inline"))
			block = block.parentElement;
		if (block != null) document.getSelection().selectAllChildren(block);
	}

	static function inWord(s:String, i:Int):Bool {
		var c = StringTools.fastCodeAt(s, i);
		return c >= "0".code && c <= "9".code || c >= "a".code && c <= "z".code || c >= "A".code && c <= "Z".code || c == "_".code || c == "'".code || c >= 0xC0 && c != 0xD7 && c != 0xF7 && (c < 0x2000 || c > 0x206F);
	}

	// (the selection from one position to another, painted again; null: none; the document's
	// set to it where a script has one, Document.selecting)
	function setSelection(from:Null<DomPosition>, to:Null<DomPosition>) {
		selection = from == null || to == null ? null : {from: from, to: to};
		recomposite = true;
		requestFrame();
		var tell = document.selecting;
		if (tell != null) tell(from?.node, from?.offset ?? 0, to?.node, to?.offset ?? 0);
	}

	// (a script's navigation: the host's, as a link followed)
	@:allow(helder.engine.ui.PageHost) function navigate(url:String, ?source:Element)
		if (onLink != null) onLink(url, source);

	// (the document's selection, a script's, shown: a caret's none)
	@:allow(helder.engine.ui.PageHost) function showSelection(a:Null<DomNode>, ao:Int, f:Null<DomNode>, fo:Int) {
		selection = a == null || f == null || a == f && ao == fo ? null : {from: {node: a, offset: ao}, to: {node: f, offset: fo}};
		recomposite = true;
		requestFrame();
	}

	// the text selected, as it reads in the DOM (each text node's part in tree order)
	public function selectedText():String {
		var s = selection;
		if (s == null) return "";
		var from = s.from, to = s.to;
		if (from.node.compareDocumentPosition(to.node) & DomNode.DOCUMENT_POSITION_PRECEDING != 0
			|| from.node == to.node && to.offset < from.offset) {
			var t = from;
			from = to;
			to = t;
		}
		var out = new StringBuf(), n:Null<DomNode> = from.node;
		while (n != null) {
			if (n.nodeType == DomNode.TEXT_NODE) {
				var d:String = (cast n : helder.engine.dom.Text).data;
				var a = n == from.node ? from.offset : 0, b = n == to.node ? to.offset : d.length;
				if (b > a) out.add(d.substring(a, b));
			}
			if (n == to.node) break;
			n = next(n);
		}
		return out.toString();
	}

	static function next(n:DomNode):Null<DomNode> {
		if (n.firstChild != null) return n.firstChild;
		while (n != null) {
			if (n.nextSibling != null) return n.nextSibling;
			n = n.parentNode;
		}
		return null;
	}

	// (the <a href> or <area href> it is in)
	static function link(el:Null<Element>):Null<Element> {
		while (el != null) {
			if ((el.localName == "a" || el.localName == "area") && el.hasAttribute("href")) return el;
			el = el.parentElement;
		}
		return null;
	}

	function follow(a:Element) {
		var href = a.getAttribute("href");
		if (StringTools.startsWith(href, "#")) {
			var target = document.getElementById(href.substr(1));
			if (target != null) reveal(target, true);
		}
		var base = document.baseUrl();
		if (base == "" || base == "about:blank") base = options.url ?? base;
		if (onLink != null) onLink(helder.engine.css.CssUrl.resolve(base, href), a);
	}

	// ---- the keyboard

	static function takesFocus(el:Element):Bool
		return helder.engine.ui.access.HtmlRoles.takesFocus(el);

	static function focusTarget(el:Null<Element>):Null<Element> {
		while (el != null && !takesFocus(el)) el = el.parentElement;
		return el;
	}

	// (the focus on el, :focus-visible as a key moved it, :focus-within up from it: the document's, Document.moveFocus)
	function focusOn(el:Null<Element>, visible:Bool)
		document.moveFocus(el, visible, true);

	// (the document's focus moved, a script's or the page's: its text fields told, drawn again)
	@:allow(helder.engine.ui.PageHost) function focusMoved(was:Null<Element>, el:Null<Element>, visible:Bool) {
		focused = el;
		focusVisible = visible;
		var wasField = was == null ? null : ReplacedContent.of(was), nowField = el == null ? null : ReplacedContent.of(el);
		if (wasField != null) wasField.focus(false);
		if (nowField != null) nowField.focus(true);
		Page.accessEpoch++;
		requestFrame();
	}

	public function keyDown(key:Int, mods:Int) {
		this.mods = mods;
		var t = target(focused);
		if (t != null && !DomInput.fire(t, DomInput.key("keydown", key, this.mods))) return;
		var command = this.mods.has(Meta) || this.mods.has(Control);
		// (copy, cut and paste: their events, then what the field or the page does)
		if (command && (key == "c".code || key == "x".code || key == "v".code)) {
			clip(key == "c".code ? "copy" : key == "x".code ? "cut" : "paste");
			requestFrame();
			return;
		}
		// (an open popup's control takes the keys first, then the focused element's: a field's, a select's)
		var m = ReplacedContent.modal, f = field();
		if (m != null && m.keyDown(key, this.mods) || f != null && f.keyDown(key, this.mods)) {
			requestFrame();
			return;
		}
		// (all of it selected: what is edited, else the page)
		if (command && key == "a".code && editor != null) {
			var all = editor.host(focused) ?? document.body;
			if (all != null) document.getSelection().selectAllChildren(all);
			requestFrame();
			return;
		}
		if (key == Key.TAB) {
			var back = this.mods.has(Shift);
			var all = [], n:Null<DomNode> = document.documentElement;
			while (n != null) {
				// (none inert: an inert subtree's, or outside the topmost modal dialog)
				if (n.nodeType == DomNode.ELEMENT_NODE && takesFocus(cast n) && view.boxesOf(n).length > 0 && !helder.engine.dom.TopLayer.inert(n))
					all.push((cast n : Element));
				n = next(n);
			}
			if (all.length == 0) return;
			var i = focused == null ? -1 : all.indexOf(focused);
			var j = back ? (i <= 0 ? all.length - 1 : i - 1) : (i + 1) % all.length;
			focusOn(all[j], true);
			reveal(all[j]);
		} else if ((key == Key.ENTER || key == Key.SPACE) && focused != null) {
			var a = link(focused);
			var c = ReplacedContent.of(focused), el = focused;
			if (a != null && key == Key.ENTER) follow(a) else if (key == Key.SPACE && (c != null || el.localName == "button" || el.localName == "summary")
				|| key == Key.ENTER && a == null) {
				if (DomInput.fire(el, new helder.engine.dom.MouseEvent("click", {bubbles: true, cancelable: true, composed: true, detail: 1}))) activated(el);
			}
		}
		requestFrame();
	}

	public function keyUp(key:Int, mods:Int) {
		this.mods = mods;
		var t = target(focused);
		if (t != null) DomInput.fire(t, DomInput.key("keyup", key, this.mods));
		requestFrame();
	}

	// text typed (a key's, an input method's committed): to the focused element (item 4's controls edit it)
	public function textInput(text:String) {
		var t = target(focused), f = field();
		// (a composition committed: its end)
		if (imeOn && t != null) {
			imeOn = false;
			DomInput.fire(t, new helder.engine.dom.CompositionEvent("compositionend", {bubbles: true, data: text}));
		}
		if (t != null && DomInput.fire(t, new helder.engine.dom.InputEvent("beforeinput", {bubbles: true, cancelable: true, data: text, inputType: "insertText"}))) {
			var host = f == null && editor != null ? editor.host(focused) : null;
			if (f != null) f.typed(text) else if (host != null) editor.insert(host, text, "insertText", true);
		}
		requestFrame();
	}

	// an input method's composition (its caret in it): its events (compositionstart, update; an empty one's end),
	// beforeinput's insertCompositionText, shown in the focused field until typed
	public function composition(text:String, caret:Int) {
		var t = target(focused), f = field();
		if (t == null) return;
		if (!imeOn && text != "") {
			imeOn = true;
			DomInput.fire(t, new helder.engine.dom.CompositionEvent("compositionstart", {bubbles: true, data: ""}));
		}
		if (imeOn) DomInput.fire(t, new helder.engine.dom.CompositionEvent("compositionupdate", {bubbles: true, data: text}));
		if (DomInput.fire(t, new helder.engine.dom.InputEvent("beforeinput", {bubbles: true, cancelable: true, data: text, inputType: "insertCompositionText",
			isComposing: true})) && f != null)
			f.compose(text);
		if (imeOn && text == "") {
			imeOn = false;
			DomInput.fire(t, new helder.engine.dom.CompositionEvent("compositionend", {bubbles: true, data: ""}));
		}
		requestFrame();
	}

	// (an input method imeOn in the focused field)
	var imeOn = false;

	// (copy, cut or paste: its ClipboardEvent at the focus, then, unless a listener prevented it, the
	// field's selection or the page's to the clipboard, the field's cut, the clipboard's text pasted into it;
	// a listener's data put on the clipboard where it prevented the default)
	function clip(type:String) {
		var t = target(focused), f = field();
		if (t == null) return;
		var data = new helder.engine.dom.DataTransfer();
		if (type == "paste") {
			if (clipboard == null) return;
			clipboard.read(text -> {
				data.setData("text/plain", text ?? "");
				if (DomInput.fire(t, new helder.engine.dom.ClipboardEvent("paste", {bubbles: true, cancelable: true, composed: true, clipboardData: data}))
					&& text != null) {
					var host = f == null && editor != null ? editor.host(focused) : null;
					if (f != null) f.paste(text) else if (host != null) editor.insert(host, text, "insertFromPaste", false);
				}
				requestFrame();
			});
			return;
		}
		var go = DomInput.fire(t, new helder.engine.dom.ClipboardEvent(type, {bubbles: true, cancelable: true, composed: true, clipboardData: data}));
		if (clipboard == null) return;
		if (!go) {
			var put = data.getData("text/plain");
			if (put != "") clipboard.write(put);
			return;
		}
		var own = f == null ? null : f.copyText(), text = own ?? (selection == null ? "" : editor != null ? editor.selectedText(document) : selectedText());
		if (text == "") return;
		clipboard.write(text);
		if (type != "cut") return;
		var host = f == null && editor != null ? editor.host(focused) : null;
		if (own != null) f.cut() else if (host != null) editor.cut(host);
	}

	// an input method's edit of the focused field's text around its caret (TSF's, Wayland's, Android's), and its selection
	public function replaceText(start:Int, end:Int, text:String) {
		var f = field();
		if (f != null) f.replaceRange(start, end, text);
		requestFrame();
	}

	public function selectText(start:Int, end:Int) {
		var f = field();
		if (f != null) f.selectRange(start, end);
		requestFrame();
	}

	// the focused text field's text input (helder.app.ui.TextInput's): its caret in the window, its text and
	// selection, whether it has lines; null when none has the focus
	public function textField():Null<{element:Element, caret:{x:Float, y:Float, width:Float, height:Float}, text:String, start:Int, end:Int, multiline:Bool}> {
		var f = field(), s = f == null ? null : f.textState(), r = textCaret();
		if (s == null || r == null) return null;
		return {element: focused, caret: r, text: s.text, start: s.start, end: s.end, multiline: s.multiline};
	}

	// el brought into its nearest scroller's view (CSSOM View's scrollIntoView, main's Scrolling.reveal): block and
	// inline "start", "center", "end" or "nearest"; margin around it; bottom, where the view ends in the window (the
	// soft keyboard's top: the window's height less its height; < 0 the view's own end); duration, the glide's
	// (seconds; 0 at once, < 0 by its distance)
	public function scrollIntoView(el:Element, block = "start", duration = 0.0, margin = 0.0, bottom = -1.0, across = "nearest") {
		var boxes = view.boxesOf(el);
		if (boxes.length == 0) return;
		var id = view.fragmentOf(boxes[0]);
		if (id < 0) return;
		var f = view.fragments, at = f.absolute(id), ew = f.width(id), eh = f.height(id);
		// (its nearest scroller: a scroll container around it, else the viewport)
		var b = boxes[0].parent;
		while (b != null && !(b.pseudo == null && b.style.scrolls && b.parent != null && b.parent.parent != null)) b = b.parent;
		var s:helder.engine.ui.scroll.Scroller = viewport, ox = 0.0, oy = 0.0, top = 0.0;
		if (b != null && view.fragmentOf(b) >= 0) {
			var sid = view.fragmentOf(b), sa = f.absolute(sid), m = b.style.model();
			s = scrollerOf(b);
			ox = sa.x + m.border[3];
			oy = sa.y + m.border[0];
			top = oy - scrollY;
		}
		var vw = s.viewSize(true), vh = s.viewSize(false);
		if (bottom >= 0) vh = Math.max(0, Math.min(vh, bottom - top));
		function to(how:String, start:Float, size:Float, off:Float, view:Float):Float
			return switch how {
				case "start": start - margin;
				case "end": start + size + margin - view;
				case "center": start + size / 2 - view / 2;
				case _: start - margin < off ? start - margin : start + size + margin > off + view ? Math.min(start + size + margin - view, start - margin) : off;
			}
		var x = to(across, at.x - ox, ew, s.scrollX, vw), y = to(block, at.y - oy, eh, s.scrollY, vh);
		x = Math.max(0, Math.min(x, s.maxScroll(true)));
		y = Math.max(0, Math.min(y, s.maxScroll(false)));
		if (Math.abs(x - s.scrollX) < 0.5 && Math.abs(y - s.scrollY) < 0.5) return;
		var g = glideOf(s == viewport ? this : @:privateAccess (cast s : PageScroller).key);
		if (duration == 0) {
			g.stop();
			s.moved(x, y);
			return;
		}
		g.fixed = Math.max(0, duration);
		g.by(s.scrollX, s.scrollY, x - s.scrollX, y - s.scrollY, s.maxScroll(true), s.maxScroll(false));
		g.fixed = 0;
	}

	// An element scrolled into view: to the top of the viewport, or a third down when out of it.
	public function reveal(el:Element, top = false) {
		var f = view.fragments, boxes = view.boxesOf(el);
		if (boxes.length == 0) return;
		var id = view.fragmentOf(boxes[0]);
		if (id < 0) return;
		var p = f.absolute(id), h = f.height(id);
		if (top) scrollTo(scrollX, p.y) else if (p.y < scrollY || p.y + h > scrollY + height) scrollTo(scrollX, p.y - height / 3);
	}

	// ---- assistive technology

	var accessible:Null<DocumentAccess> = null;

	// The window's accessibility tree: the document's (DocumentAccess), under a group the window's size.
	public function accessTree():AccessTree {
		// (made again only when what it reads changed (accessEpoch), as main's Ui kept it: a frame that changed none
		// of it, a hover's, a scroll's under way, walks nothing)
		if (accessKept != null && accessKeptAt == Page.accessEpoch) return accessKept;
		var parts = (accessible ??= new DocumentAccess(view, () -> {x: -scrollX, y: -scrollY})).parts() ?? [];
		var f = focused == null ? 0 : accessible.idOf(focused);
		accessKeptAt = Page.accessEpoch;
		return accessKept = AccessTree.ofParts(width, height, parts, f);
	}

	var accessKept:Null<AccessTree> = null;
	var accessKeptAt = -1;
	// (when a scroll last moved the viewport or a scroll container; -1: at rest, told)
	var scrolledAt = -1.0;
	static inline var SCROLL_REST = 0.15;

	public function accessAction(id:Int, action:helder.engine.ui.access.AccessAction, ?value:String):Bool {
		var el = accessible?.element(id);
		if (el == null) return false;
		switch action {
			case Click | Expand | Collapse | Select:
				if (!DomInput.fire(el, new helder.engine.dom.MouseEvent("click", {bubbles: true, cancelable: true, composed: true, detail: 1}))) return true;
				var a = link(el);
				if (a != null) follow(a);
			case Focus:
				if (!takesFocus(el)) return false;
				focusOn(el, true);
			case SetValue:
				if (value == null || (el.localName != "input" && el.localName != "textarea")) return false;
				if (el.localName == "textarea") el.textContent = value else el.setAttribute("value", value);
				DomInput.fire(el, new helder.engine.dom.InputEvent("input", {bubbles: true, data: value, inputType: "insertReplacementText"}));
			case ScrollIntoView:
				reveal(el);
			case Increment | Decrement:
				if (takesFocus(el)) focusOn(el, true);
				var k = action == Increment ? "ArrowRight" : "ArrowLeft";
				DomInput.fire(el, new helder.engine.dom.KeyboardEvent("keydown", {bubbles: true, cancelable: true, composed: true, key: k, code: k}));
				DomInput.fire(el, new helder.engine.dom.KeyboardEvent("keyup", {bubbles: true, cancelable: true, composed: true, key: k, code: k}));
			case _:
				return false;
		}
		requestFrame();
		return true;
	}
}

// a place in the document: a text node and an offset in it
typedef DomPosition = {node:DomNode, offset:Int};

// (a scroller of the page's, Trackpad's: its viewport (box null), a scroll container by its key)
@:access(helder.engine.ui.Page)
private class PageScroller implements helder.engine.ui.scroll.Scroller {
	public var scrollX(get, never):Float;
	public var scrollY(get, never):Float;

	final page:Page;
	final key:{};
	var box:Null<helder.engine.ui.box.Box>;

	public function new(page:Page, key:{}, box:Null<helder.engine.ui.box.Box>) {
		this.page = page;
		this.key = key;
		this.box = box;
	}

	function get_scrollX():Float
		return box == null ? page.scrollX : (page.view.scrolls.get(key) ?? [0.0, 0.0])[0];

	function get_scrollY():Float
		return box == null ? page.scrollY : (page.view.scrolls.get(key) ?? [0.0, 0.0])[1];

	// (its size inside its borders and its content's extent: DocumentView.range)
	function range():Array<Float> {
		var id = page.view.fragmentOf(box);
		return id < 0 ? [0.0, 0.0, 0.0, 0.0] : page.view.range(id);
	}

	public function maxScroll(x:Bool):Float {
		if (box == null) return Math.max(0, x ? page.docWidth - page.width : page.docHeight - page.height);
		var r = range();
		return Math.max(0, x ? r[2] - r[0] : r[3] - r[1]);
	}

	public function viewSize(x:Bool):Float {
		if (box == null) return x ? page.width : page.height;
		var r = range();
		return x ? r[0] : r[1];
	}

	public function scrollsOn(x:Bool):Bool {
		if (box == null) return page.scrolls(x);
		var w = x ? box.style.overflowX : box.style.overflowY;
		return w == "scroll" || w == "auto";
	}

	public function moved(x:Float, y:Float)
		if (box == null) page.place(x, y) else page.scrolled(key, x, y);
}
