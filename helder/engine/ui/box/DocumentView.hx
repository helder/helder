package helder.engine.ui.box;

import haxe.io.Bytes;
import helder.core.Bitmap;
import helder.engine.canvas.Canvas;
import helder.engine.canvas.Painter;
import haxe.ds.ObjectMap;
import helder.engine.css.CssCascade;
import helder.engine.css.CssMedia;
import helder.engine.css.CssProperty;
import helder.engine.css.CssStyle;
import helder.engine.css.CssStyles;
import helder.engine.css.CssUrl;
import helder.engine.dom.CharacterData;
import helder.engine.dom.Document;
import helder.engine.dom.Element;
import helder.engine.dom.Node;
import helder.engine.dom.Slots;
import helder.engine.ui.box.BoxTexts.BoxPosition;
import helder.engine.ui.flow.Contexts;
import helder.engine.ui.flow.Lazy;
import helder.engine.ui.flow.Space;

typedef DocumentViewOptions = {
	// the document's URL: what links, images and fonts resolve against
	?url:String,
	// a stylesheet's text by its absolute URL (<link>, @import)
	?load:(url:String) -> Null<String>,
	// a stylesheet's source bytes and optional transport charset
	?loadBytes:helder.engine.css.CssSheet.CssSheetLoader,
	// an image by its absolute URL
	?image:(url:String) -> Null<Bitmap>,
	// an image by its absolute URL decoded later, off the loop's thread (a screen host's: ImageDecodes.start with its
	// file): a placeholder of its size now, its box at it, done with the image once decoded; in place of image where given
	?imageLater:(url:String, done:Null<Bitmap>->Void) -> Null<Bitmap>,
	// the device's pixels a CSS pixel (a window's scale): what srcset chooses by, what resolution queries match
	?resolution:Float,
	// a font file by its absolute URL (@font-face's src)
	?font:(url:String) -> Null<Bytes>,
	?fonts:FontMatch,
	?contexts:Contexts,
	// its counters and generated content (BoxTree's: html's CssCounters; an app's, DocumentApp)
	?counters:CssStyles->helder.engine.css.CssCounting,
	// what @media matches (default: a screen of the view's size)
	?media:CssMediaContext,
	// what vw and vh resolve against (default: the cascade's: on print, the
	// first page's area; else media's size); a paged host gives the page area
	?viewport:{width:Float, height:Float},
	// the canvas under the root's background (default white)
	?background:Int,
	// the user agent's sheet (default: HTML's)
	?userAgent:helder.engine.css.CssSheet,
	// author sheets after the document's own
	?author:Array<helder.engine.css.CssSheet>,
	// the theme's tokens: custom properties (name without its "--" to its component values) every element has where
	// none of its ancestors declares them (retheme)
	?theme:Map<String, Array<helder.core.css.CssValue>>,
	// prefers-color-scheme's where media isn't given: light (the default) or dark
	?scheme:String,
	// the window's device and the system's settings where media isn't given (null: a printed page's)
	?prefs:helder.engine.css.CssMedia.CssMediaPrefs,
	// optional per-document layout arena for Box and style pooling
	?arena:LayoutArena
}

// How a view's document is styled at a viewport: DocumentView.html (HTML's
// cascade: the user agent's sheet, <style>, <link>, style attributes,
// presentational hints, all parsed when the program runs) or an app's
// (CssCascade.themed with sheets compiled at build time: no parser linked).
// a block and where its top was: what a layout keeps in place (DocumentView.anchor)
typedef DocumentAnchor = {box:Box, y:Float};

typedef DocumentCascade = (document:Document, media:CssMediaContext, options:DocumentViewOptions) -> DocumentStyles;

// A helder.engine.dom document styled, laid out and painted: the cascade (the
// caller's, so that a program links only the one it uses), the box tree,
// flow layout into fragments, paint in CSS 2.1 Appendix E's order, hit
// testing.
//
//   var view = DocumentView.render(doc, 800, canvas);   // HTML's cascade; canvas: a Painter, 800 wide
//   var app = new DocumentView(doc, (d, media, _) -> new CascadeStyles(CssCascade.themed(d, [CssUserAgentTheme.sheet(), CssTheme.file("app.css")], {media: media})));
//   view.hit(10, 20);                                    // {node, offset}
//   view.selection({node: a, offset: 0}, {node: b, offset: 3});   // its rectangles
//   File.saveBytes("page.png", DocumentView.png(doc, 800, 600));
//
// Live (watch): the document's changes followed (DocumentChanges: helder.engine.css's
// CssRestyle and what changed in its tree), and update() redoing only what
// they need, by the impact of each restyled element's properties
// (CssProperties.impact): its boxes' styles swapped and painted again, the
// paint order made again (opacity, transforms), the boxes' layout redone
// where it changed (their caches and their ancestors' let go, the rest
// reused), or the box tree made again.
class DocumentView {
	// what update redid, the most of it
	public static inline var NOTHING = 0;
	public static inline var PAINT = 1;
	public static inline var ORDER = 2;
	public static inline var LAYOUT = 3;
	public static inline var TREE = 4;

	public final document:Document;
	public final fragments = new Fragments();
	public final arena:LayoutArena;
	public final fonts:FontMatch;
	// (its controls' text: TextControl's and SelectControl's)
	public var controlText:Null<helder.engine.ui.EngineText> = null;
	public var styles(default, null):Null<DocumentStyles> = null;
	public var tree(default, null):Null<BoxTree> = null;
	public var root(default, null) = -1;
	public var layoutEpoch(default, null) = 0;
	// (counts the boxes given or rid of a transform without a layout)
	public var transformEpoch(default, null) = 0;
	var svgEpoch = 0;
	final svgEpochs = new ObjectMap<Element, Int>();
	// (made when first asked for after a layout, by paint or a hit test: a layout alone, a test's or a
	// position query's, makes none)
	@:isVar public var order(get, null):Null<PaintOrder> = null;
	var orderDue = false;
	// (what the last paint recorded of each stacking context, for the next to copy: PaintSpans)
	final spans = new PaintSpans();
	// (the order before the last, made again into the next)
	var spareOrder:Null<PaintOrder> = null;
	// (a restyle changed what a paint order's steps hold: the next one made without the last one's)
	var orderFresh = false;

	function get_order():Null<PaintOrder> {
		if (orderDue) {
			orderDue = false;
			var last = orderFresh || sticky ? null : order;
			orderFresh = false;
			// (two orders, one made again in turn from the other: a frame's order allocates nothing once they are
			// as long as it)
			var made = spareOrder != null && root >= 0 ? spareOrder.again(root, long() ? seen() : null, last) : root < 0 ? null : new PaintOrder(fragments,
				root, null, order != null ? order.count + (order.count >> 3) : 0, long() ? seen() : null, last, null, moverOf != null);
			spareOrder = order;
			order = made;
		}
		return order;
	}

	final options:DocumentViewOptions;
	var cascade:DocumentCascade;
	final loaded = new Map<String, Null<Bitmap>>();
	final svgs = new Map<String, Null<helder.engine.ui.svg.Svg>>();
	// (the last document's images, decoded, and SVG images: taken by the next where it shows them, the rest let go
	// once it is laid out whole)
	var spare:Null<Map<String, Bitmap>> = null;
	var spareSvgs:Null<Map<String, helder.engine.ui.svg.Svg>> = null;
	var viewWidth = 0.0;
	// what the viewport's scrollbar takes of its width: what is laid out in it has the rest, what media queries and vw
	// read is the whole
	public var gutter = 0.0;
	var viewHeight = 0.0;
	// (the document's changes followed, watch; each node's boxes, made as asked
	// for; the boxes with lines; the fragments a whole layout made)
	var changes:Null<DocumentChanges> = null;
	var owners:Null<ObjectMap<Node, Array<Box>>> = null;
	var placed:Null<ObjectMap<Box, Int>> = null;
	var whole = 0;
	// (the glyph runs a window's paints placed: kept while the fragments are)
	final placedRuns = new BoxPainter.PlacedRuns();
	var sticky = false;
	// (a long document laid out to a cut (upTo's bottom), Lazy: its cuts; what is after them whose styles a
	// restyle left to work out, in the document's order (Box.UNSTYLED), the tail's boxes by element)
	var bottom = Math.POSITIVE_INFINITY;
	var lazy:Null<Lazy> = null;
	final unstyled:Array<Box> = [];
	var tailOf:Null<ObjectMap<Element, Box>> = null;
	// (a document of this many boxes is laid out to a cut where upTo gives one)
	public static inline var LONG = 50000;
	// (what a slice styles again before laying out more: about so many elements)
	static inline var RESTYLED = 2000;

	public function new(document:Document, cascade:DocumentCascade, ?options:DocumentViewOptions) {
		this.document = document;
		this.cascade = cascade;
		this.options = options ?? {};
		if (this.options.contexts == null) throw "DocumentView: no formatting contexts (DocumentView.html's: every one; an app's: DocumentApp)";
		arena = this.options.arena ?? new LayoutArena();
		this.options.arena = arena;
		fonts = this.options.fonts ?? new FontMatch();
	}

	// (counters and generated lists linked: where a program makes a list, its elements' factories)
	public static var counted(default, null):Null<CssStyles->helder.engine.css.CssCounting> = null;

	@:world.links("counters")
	public static function useCounters()
		counted = s -> new helder.engine.css.CssCounters(s);

	// A document styled as HTML is: DocumentCascade's HTML cascade, every formatting context.
	public static function html(doc:Document, ?options:DocumentViewOptions):DocumentView
		return new DocumentView(doc, htmlCascade, every(options));

	// (the options with every formatting context, unless they name theirs)
	public static function every(options:Null<DocumentViewOptions>):DocumentViewOptions {
		useImages();
		BoxPainter.useColours();
		var o:DocumentViewOptions = options ?? {};
		if (o.contexts == null) o.contexts = Contexts.all();
		if (o.counters == null) o.counters = s -> new helder.engine.css.CssCounters(s);
		return o;
	}

	public static function htmlCascade(document:Document, media:CssMediaContext, options:DocumentViewOptions):DocumentStyles {
		useImages();
		BoxPainter.useColours();
		return new CascadeStyles(CssCascade.styles(document, {
			media: media,
			viewport: options.viewport,
			load: options.load,
			loadBytes: options.loadBytes,
			url: options.url,
			userAgent: options.userAgent,
			author: options.author,
			hints: true
		}), options.arena);
	}

	public static function render(doc:Document, width:Int, painter:Painter, ?options:DocumentViewOptions):DocumentView {
		BoxPainter.useColours();
		var v = html(doc, options);
		v.layout(width, painter.height);
		v.paint(painter);
		return v;
	}

	// The document drawn on the CPU at width by height, as a PNG.
	public static function png(doc:Document, width:Int, height:Int, ?options:DocumentViewOptions):Bytes {
		var c = new Canvas(width, height);
		render(doc, width, c, options);
		return c.toPng();
	}

	// Styles and boxes (once, or again at another size where a media query
	// or a viewport unit reads it), then layout in a viewport of width by
	// height, the boxes' layout cache reused: the root's fragment.
	public function layout(width:Float, height:Float):Int {
		var media = mediaOf(width, height);
		// (at another size where only viewport units read it: the elements they styled, styled again, the
		// boxes and their kept content stay)
		var resizedWidth = width != viewWidth;
		var resized = styles != null && (width != viewWidth || height != viewHeight) && !styles.holds(media);
		// (what is past the cut not matched now: styled again before it is laid out, Box.UNSTYLED)
		var tail = resized ? tail() : null;
		var restyled = resized ? styles.resize(media, el -> {
			var b = tail == null ? null : tail.get(el);
			if (b != null) postpone(b);
			b != null;
		}) : null;
		var resizedView = width != viewWidth || height != viewHeight;
		if (styles == null || resized && restyled == null) {
			// (release the previous styles/tree/fragments before building the new cascade so peak live heap doesn't double)
			if (styles != null || tree != null) releaseLayout();
			styles = cascade(document, media, options);
			styles.prepare(fonts, options.theme, fontLoad());
			// (what an img's sizes reads: the viewport's)
			viewWidth = width;
			viewHeight = height;
			build();
			if (changes != null) {
				changes.detach();
				track();
			}
		}
		viewWidth = width;
		viewHeight = height;
		// (the images a srcset or a picture chose, chosen again at this size: what a sizes' vw gives)
		if (resizedView && tree != null) tree.repick();
		if (restyled != null) {
			// (before the fragments go: the cut it leaves for later is the last layout's)
			if (restyle(later(restyled), NOTHING) == TREE) build();
			// (the rules in effect others now, a query flipped: the tracker's selectors made again; not at every size a
			// viewport unit restyles, each all the sheets' selectors analysed again)
			if (changes != null && styles.rules() != tracked) {
				changes.detach();
				track();
			}
		}
		// (a long document at another width: nearly every box laid out again, the fragments before let go at once,
		// not kept for the cache till they are three layouts' worth, the boxes' intrinsic sizes and inline content
		// kept; an app's kept, its boxes of a set width laid out again from the cache)
		if (resizedWidth && long() && fragments.count > 0) {
			fragments.clear();
			placedRuns.clear();
			Box.forgetFragments();
			layoutEpoch++;
			root = -1;
			tailOf = null;
		}
		var f = lay();
		// (the lazy images it shows now loaded before its frame, laid out again with them: not empty a frame first)
		if (near()) {
			relayout = false;
			f = lay();
		}
		if (!partial) {
			spare = null;
			spareSvgs = null;
		}
		return f;
	}

	// what to do when it changed without a change of its document: a replaced content drawn again (its
	// host's: a window's next frame); paint: what changed only drawn again, where damage says
	public var onChange:Null<(paint:Bool) -> Void> = null;
	// what eases an element's style to a new one (CSS transitions: Transitions), made for a view by motions
	public var motion:Null<DocumentMotion> = null;
	public static var motions:Null<DocumentView->DocumentMotion> = null;

	// (the view's motion, made when first asked)
	function moving():DocumentMotion
		return motion ??= motions(this);

	// el styled again at the next update (what moves on the clock asks)
	public function restyleLater(el:Element) {
		if (changes == null) return;
		changes.restyle.mark(el);
		if (onChange != null) onChange(false);
	}

	// (a replaced content drawn again: nothing of the last paint copied)
	// (runs never hold replaced content: theirs kept)
	function shown(b:Box) {
		spans.fresh = true;
		// (its fragment alone: what the layer's tiles hold elsewhere kept, an image decoded as a scroll nears it)
		damaged(b);
		if (onChange != null) onChange(true);
	}

	// (a replaced content of another size: it and its ancestors laid out again)
	function sized(b:Box) {
		stale(b);
		spans.fresh = spans.stale = true;
		relayout = true;
		if (onChange != null) onChange(false);
	}

	// (the lazy images (loading=lazy) within a margin of the viewport, 1250 px
	// as Chromium's on a fast connection: loaded, laid out again, sized; those
	// past a long document's cut not yet)
	function near():Bool {
		if (tree == null || tree.lazy.length == 0 || root < 0) return false;
		var top = viewport[1] - LAZY_MARGIN, bottom = viewport[1] + viewHeight + LAZY_MARGIN, k = 0, any = false;
		while (k < tree.lazy.length) {
			var b = tree.lazy[k].box, f = kept(b), y = keptY;
			if (f >= 0 && y <= bottom && y + fragments.height(f) >= top) {
				tree.loadLater(k);
				any = true;
			} else k++;
		}
		return any;
	}

	static inline var LAZY_MARGIN = 1250;

	// (a box's fragment as its layout kept it, where its parents lead to this layout's root; -1: not so. Not every
	// box's fragment found, fragmentOf, a map of a long document's at each)
	function kept(b:Box):Int {
		var f = b.cacheFragment, up = f;
		if (f < 0 || f >= fragments.count || fragments.box(f) != b) return -1;
		keptY = 0;
		while (f >= 0) {
			keptY += fragments.y(f);
			up = f;
			f = fragments.parent(f);
		}
		return up == root ? b.cacheFragment : -1;
	}

	// (kept's fragment's top in the document)
	var keptY = 0.0;

	// (laid out again at the next update: a replaced content resized)
	var relayout = false;

	// (elements promoted to their own composited layer by repeated JS-driven transform/opacity mutations)
	final jsPromoted = new ObjectMap<Element, Bool>();
	var jsPromotedCount = 0;
	var liftedCount = 0;

	// (release the current layout's tree, styles, fragments, paint orders and caches so GC can reclaim them before rebuilding)
	function releaseLayout() {
		jsPromoted.clear();
		jsPromotedCount = 0;
		liftedCount = 0;
		styles = null;
		tree = null;
		fragments.release();
		placedRuns.clear();
		Box.forgetFragments();
		layoutEpoch++;
		root = -1;
		whole = 0;
		order = null;
		orderDue = false;
		spareOrder = null;
		spans.fresh = spans.stale = true;
		owners = null;
		placed = null;
		tailOf = null;
		lazy = null;
		reaching = null;
		boxTexts = null;
		unstyled.resize(0);
		waiting.resize(0);
		sticks.clear();
		movers.clear();
		moversOf = null;
		damage = [];
		arena.releaseBoxes();
		if (motion == null) arena.releaseStyles() else arena.detachStyles();
	}

	// Styled from now on by another cascade (a closed world opened: the
	// cascade's styles for compiled ones): everything styled and laid out
	// again at the next layout.
	public function recascade(c:DocumentCascade) {
		cascade = c;
		svgEpoch++;
		svgEpochs.clear();
		releaseLayout();
		if (changes != null) {
			changes.detach();
			mutated = mutations();
			changes = null;
		}
	}

	// (no longer shown: what moves on the clock stops)
	public var closed(default, null) = false;

	public function close() {
		closed = true;
		if (changes != null) changes.detach();
		mutated = mutations();
		changes = null;
		SvgImages.forget(document);
	}

	// A new document in place of the last (a navigation): what the last one's styles, layout, scroll offsets,
	// sticky boxes and transitions held let go at once, not kept by keys of its elements; its decoded images kept
	// only for the next layout to take where the new one shows them.
	public function navigated() {
		if (mediaDispose != null) mediaDispose(document);
		motion = null;
		recascade(cascade);
		arena.trim(LayoutArena.NAV_MAX_BOXES, LayoutArena.NAV_MAX_STYLES, LayoutArena.NAV_MAX_CSS_STYLES);
		spare = [for (k => b in loaded) if (b != null && !ImageDecodes.pending(b)) k => b];
		spareSvgs = [for (k => v in svgs) if (v != null) k => v];
		loaded.clear();
		svgs.clear();
		fonts.inlines.forget();
		window = [Math.NEGATIVE_INFINITY, Math.POSITIVE_INFINITY];
		scrolls.clear();
		moverKeys.clear();
	}

	// (the box tree made from the styles, nothing of the last one's layout kept)
	function build() {
		// (the controls of what is in it, before its boxes are made: the parser's, the DOM's own calls')
		if (controls != null) quietly(document);
		if (unstyled.length > 0) resume();
		// (drop old tree/order/caches before constructing the new BoxTree)
		tree = null;
		order = null;
		orderDue = false;
		spareOrder = null;
		owners = null;
		placed = null;
		tailOf = null;
		boxTexts = null;
		movers.clear();
		moversOf = null;
		sticks.clear();
		fragments.clear();
		placedRuns.clear();
		arena.releaseBoxes();
		tree = BoxTree.of(document, styles, {
			contexts: options.contexts,
			counters: options.counters,
			// (images where a program can show one, useImages: else none linked)
			image: imaging == null ? null : images(),
			svg: svg,
			shown: shown,
			sized: sized,
			styled: motions == null ? null : (el, s) -> moving().styled(el, s),
			pick: picker == null ? null : el -> picker(el, viewWidth, viewHeight, options.resolution ?? 1),
			// (a long document laid out to a bottom: its boxes made, and styled, as its layout comes to them)
			budget: bottom < Math.POSITIVE_INFINITY && !styles.crossReferences() ? BoxTree.FIRST : -1,
			arena: arena
		});
		fonts.inlines.forget();
		owners = null;
		tailOf = null;
		// (whether any box sticks: Sticky.apply walks every fragment)
		sticky = tree.sticks;
	}

	// (the next part of a tree made in part, where a lazy layout stopped before it: what knew its boxes forgotten,
	// the block it went into laid out again; whether there was one)
	function more():Bool {
		// (a part of what the time left allows, half of it, else a few ms' worth: a slice's making never runs past its
		// time, as making a step of 32,000 to 64,000 boxes at once did, 50 to 170 ms on the HTML Standard)
		var ms = deadline > 0 ? Math.max(1, (deadline - haxe.Timer.stamp()) * 500) : PART_MS;
		var n0 = tree.count, t0 = haxe.Timer.stamp();
		var b = tree.resume(Std.int(Math.max(500, Math.min(madeRate * ms, BoxTree.STEP))));
		var took = (haxe.Timer.stamp() - t0) * 1000;
		if (tree.count - n0 > 200 && took > 0.2) madeRate = (tree.count - n0) / took;
		if (b == null) return false;
		grown();
		stale(b);
		return true;
	}

	// (boxes made a millisecond, as the last part's were; a lay's end, its slice's time: 0, none)
	var madeRate = 1000.0;
	var deadline = 0.0;
	static inline var PART_MS = 8.0;

	// (the rest of a tree made in part)
	function complete() {
		if (!tree.partial) return;
		var grew = [];
		while (tree.partial) grew.push(tree.resume(1 << 30));
		grown();
		for (b in grew) stale(b);
	}

	inline function grown() {
		owners = null;
		placed = null;
		sticky = tree.sticks;
	}

	// Lays out, where the document is long (LONG boxes), from its top to
	// bottom at least (in its coordinates), exactly: the rest, past the
	// cut, not laid out yet, the document only as tall as what is (extend
	// lays out more). The layouts from the next on; infinity: whole.
	public function upTo(bottom:Float)
		this.bottom = bottom;

	// A long document's paint order made for what a paint shows (top...
	// bottom, in its coordinates) and a margin of twice as much, as a
	// window records it: made again only when less than half the margin is
	// left. A short one's is the whole document's.
	public function paints(top:Float, bottom:Float) {
		if (!long() || root < 0) return;
		var last = @:bypassAccessor order, w = last != null && !orderDue ? last.window : null, m = Math.max(bottom - top, 1) * 2;
		if (w != null && w[0] > Math.NEGATIVE_INFINITY && w[0] <= top - m / 2 && w[1] >= bottom + m / 2) return;
		window = [top - m, bottom + m];
		orderDue = false;
		// (the last one's contexts copied where its window is this one, as get_order's)
		var from = orderFresh || sticky ? null : last;
		orderFresh = false;
		// (two orders, one made again in turn from the other, as get_order's: a window's order allocates nothing
		// once they are as long as it, where a new one each time a scroll went past its window was 12 to 15 MB of
		// the HTML Standard's, garbage the next time)
		var made = spareOrder != null ? spareOrder.again(root, window, from) : new PaintOrder(fragments, root, null, last != null ? last.count : 0, window,
			from, null, moverOf != null);
		spareOrder = last;
		order = made;
	}

	// (a long document's paint order's window: Math's infinities till a paint asks)
	var window = [Math.NEGATIVE_INFINITY, Math.POSITIVE_INFINITY];

	// (a long document's window where no paint has asked for one yet: what is seen and twice as much each way, as
	// paints' is; not the whole document's order, about a million steps on the HTML Standard, its room then kept
	// by both orders for good)
	function seen():Array<Float> {
		if (window[0] > Math.NEGATIVE_INFINITY) return window;
		var h = Math.max(viewHeight, 1), top = viewport[1];
		return window = [top - 2 * h, top + 3 * h];
	}

	inline function long():Bool
		return tree != null && tree.count > LONG;

	// (a tree counts the boxes it made, those since replaced too: counted again past LONG, then each half more, or a
	// page that changes often is taken for a long one)
	function recount() {
		if (tree.count <= LONG || tree.partial || recounted == tree && tree.count < enough) return;
		var n = 0, b = tree.root;
		while (b != null) {
			n++;
			if (b.first != null) {
				b = b.first;
				continue;
			}
			while (b != null && b.next == null) b = b.parent;
			b = b?.next;
		}
		@:privateAccess tree.count = n;
		recounted = tree;
		enough = n + (n >> 1);
	}

	var recounted:Null<BoxTree> = null;
	var enough = 0;

	// whether the last layout stopped short of the document's end
	public var partial(get, never):Bool;

	inline function get_partial():Bool
		return lazy != null && lazy.count > 0;

	// Whether what top...bottom shows isn't laid out yet: past the cut.
	public function unlaid(top:Float, bottom:Float):Bool
		return partial && bottom > laidTo();

	// how far the document is laid out: its bottom where it is whole
	public function laidTo():Float
		return root < 0 ? 0 : partial ? fragments.y(root) + (lazy.at < Math.POSITIVE_INFINITY ? lazy.at : fragments.height(root)) : Math.POSITIVE_INFINITY;

	// Lays out to bottom at least, the cut moved on (what was laid out kept
	// as it is: what comes after it laid out): whether it laid out more.
	// ms: about how long it may take (0: as long as it takes), what is left past it laid out by the next
	public function extend(bottom:Float, ms = 0.0):Bool {
		if (!partial || tree == null || laidTo() >= bottom) return false;
		var was = this.bottom;
		this.bottom = Math.max(this.bottom, bottom);
		deadline = ms > 0 ? haxe.Timer.stamp() + ms / 1000 : 0;
		// (stopped where the tree is not made yet: made on first, then one layout, not one that stops where the last did)
		if (lazy != null && stoppedAt(Box.UNBUILT)) more();
		lay();
		// (stopped by its time: the bottom as far as it got, or the next layout (a restyle's, an image's size) would
		// go on to it in one go)
		if (deadline > 0 && partial) this.bottom = Math.max(was, laidTo());
		deadline = 0;
		return true;
	}

	// Lays out the rest of the document.
	public function finish() {
		bottom = Math.POSITIVE_INFINITY;
		if (partial) lay();
	}

	// What is at y, to keep in place across a layout (scroll anchoring): the
	// deepest block there, and its top.
	public function anchor(y:Float):Null<DocumentAnchor> {
		if (root < 0) return null;
		var f = root, x0 = 0.0, y0 = 0.0, out:Null<DocumentAnchor> = null;
		while (true) {
			var top = y0 + fragments.y(f);
			out = {box: fragments.box(f), y: top};
			var c = fragments.first(f), next = -1;
			while (c >= 0) {
				var cy = top + fragments.y(c);
				if (fragments.kind(c) == Fragments.BOX && cy <= y && cy + fragments.height(c) > y) {
					next = c;
					break;
				}
				c = fragments.next(c);
			}
			if (next < 0) return out;
			y0 = top;
			f = next;
		}
	}

	// How far an anchor's block moved since anchor gave it (0: it isn't laid out now).
	public function moved(a:DocumentAnchor):Float {
		// (down from the root through its ancestors' fragments: a frame's anchor without every fragment mapped)
		var path = [], b = a.box;
		while (b != null) {
			path.push(b);
			b = b.parent;
		}
		var f = root;
		if (f < 0 || fragments.box(f) != path[path.length - 1]) return 0;
		var y = fragments.y(f), k = path.length - 1;
		while (--k >= 0) {
			var c = fragments.first(f);
			while (c >= 0 && !(fragments.kind(c) == Fragments.BOX && fragments.box(c) == path[k])) c = fragments.next(c);
			if (c < 0) return 0;
			f = c;
			y += fragments.y(f);
		}
		return y - a.y;
	}

	// A box laid out where a layout to a cut stopped short of it (a link's
	// target): the cut moved past it.
	public function show(b:Box) {
		if (!partial || fragmentOf(b) >= 0) return;
		reaching = b;
		lay();
		// (a cut short of it all the same, before what a restyle left: on to its end)
		if (fragmentOf(b) < 0) finish();
	}

	// (the box the next layout lays out to)
	var reaching:Null<Box> = null;

	// (the boxes past the cuts, in the document's order, by element: what a restyle can leave for later)
	function tail():Null<ObjectMap<Element, Box>> {
		if (tailOf != null) return tailOf;
		var rests = partial ? lazy.rests : long() && bottom < Math.POSITIVE_INFINITY ? restsAt(bottom) : null;
		if (rests == null || rests.length == 0) return null;
		var m = new ObjectMap<Element, Box>();
		for (k in 0...rests.length) {
			var b = rests[k];
			while (b != null) {
				if (BoxTree.nodeOf(b) != null && BoxTree.nodeOf(b).nodeType == Node.ELEMENT_NODE && b.pseudo == null) m.set(cast BoxTree.nodeOf(b), b);
				b = b.next;
			}
		}
		return tailOf = m;
	}

	// (where a cut at bottom would be in the layout there is, exact: each block of the root's formatting context
	// its first child past it, innermost first, as Lazy's rests)
	function restsAt(bottom:Float):Array<Box> {
		var out = [];
		if (root < 0) return out;
		var f = root, top = fragments.y(root);
		while (true) {
			var c = fragments.first(f), last = -1, past = -1;
			while (c >= 0) {
				if (fragments.kind(c) == Fragments.BOX) {
					if (top + fragments.y(c) > bottom) {
						past = c;
						break;
					}
					last = c;
				}
				c = fragments.next(c);
			}
			if (past >= 0) out.push(fragments.box(past));
			// (into the block straddling it, where it is of the same formatting context)
			if (last < 0) break;
			var b = fragments.box(last);
			if (b.kind != Block || helder.engine.ui.flow.BlockFlow.formattingRoot(b) && !helder.engine.ui.flow.BlockFlow.cutInto(b)) break;
			top += fragments.y(last);
			f = last;
		}
		out.reverse();
		return out;
	}

	// (the elements to style again left with the boxes postponed: what their rules' matches don't give)
	final waiting:Array<Element> = [];

	// (a box past the cut to style again before it is laid out)
	function postpone(b:Box) {
		if (b.flags & Box.UNSTYLED != 0) return;
		b.flags |= Box.UNSTYLED;
		unstyled.push(b);
	}

	// (of the elements to style again, those past the cut left for when it gets there, their box past it
	// postponed whole: the others)
	function later(els:Array<Element>):Array<Element> {
		var tail = tail();
		if (tail == null) return els;
		var now = [for (el in els) if (!postponed(el)) el];
		// (the document's order: the cut goes past them in it)
		if (unstyled.length > 1) {
			var rank = new ObjectMap<Box, Int>(), k = 0, rests = partial ? lazy.rests : restsAt(bottom);
			for (i in 0...rests.length) {
				var b = rests[i];
				while (b != null) {
					rank.set(b, k++);
					b = b.next;
				}
			}
			unstyled.sort((a, b) -> (rank.get(a) ?? 0) - (rank.get(b) ?? 0));
		}
		return now;
	}

	// (an element past the cut: its box there postponed, styled again before it is laid out)
	function postponed(el:Element):Bool {
		var tail = tail();
		if (tail == null) return false;
		var e:Null<Element> = el, b:Null<Box> = null;
		while (e != null && (b = tail.get(e)) == null) e = Node.shadows == null ? e.parentElement : Slots.flatParentElement(e);
		if (b == null) return false;
		postpone(b);
		waiting.push(el);
		return true;
	}

	// (what was postponed styled again, the tree to be made: the elements in it the rules the resizes changed
	// match, those left with it and what they pass down, not every one in it)
	function resume() {
		var els = waiting.copy();
		for (b in unstyled) {
			b.flags &= ~Box.UNSTYLED;
			if (BoxTree.nodeOf(b) != null && BoxTree.nodeOf(b).nodeType == Node.ELEMENT_NODE) for (el in styles.rematch(cast BoxTree.nodeOf(b))) els.push(el);
		}
		unstyled.resize(0);
		waiting.resize(0);
		styles.settle();
		var olds = new ObjectMap<Element, BoxStyle>();
		for (el in els) {
			var o = styles.cached(el);
			if (o != null) olds.set(el, o);
		}
		styles.forget(els);
		var k = 0;
		while (k < els.length) {
			var el = els[k++], old = olds.get(el);
			if (old == null) continue;
			var now = styles.style(el);
			if (now == old || !styles.passesDown(old, now)) continue;
			if (Node.shadows == null) {
				var ch = el.firstElementChild;
				while (ch != null) {
					var o = styles.cached(ch);
					if (o != null && !olds.exists(ch)) {
						olds.set(ch, o);
						styles.drop(ch);
						els.push(ch);
					}
					ch = ch.nextElementSibling;
				}
			} else {
				Slots.eachFlatChild(el, c -> if (c.nodeType == Node.ELEMENT_NODE) {
					var ch:Element = cast c;
					var o = styles.cached(ch);
					if (o != null && !olds.exists(ch)) {
						olds.set(ch, o);
						styles.drop(ch);
						els.push(ch);
					}
				});
			}
		}
	}

	// (the elements of a box (its element and what is in it), in tree order)
	static function elementsOf(b:Box, out:Array<Element>) {
		if (BoxTree.nodeOf(b) == null || BoxTree.nodeOf(b).nodeType != Node.ELEMENT_NODE) return;
		var stack:Array<Node> = [BoxTree.nodeOf(b)];
		while (stack.length > 0) {
			var n = stack.pop();
			if (n.nodeType != Node.ELEMENT_NODE) continue;
			out.push(cast n);
			if (Node.shadows == null) {
				var c = n.lastChild;
				while (c != null) {
					stack.push(c);
					c = c.previousSibling;
				}
			} else {
				var kids = Slots.flatChildren(n);
				var i = kids.length;
				while (i-- > 0) stack.push(kids[i]);
			}
		}
	}

	// (the next of what a restyle left past the cut styled, about RESTYLED elements: the cut goes on past them)
	function catchUp():Bool {
		if (unstyled.length == 0) return false;
		var els = [], k = 0;
		while (k < unstyled.length && els.length < RESTYLED) {
			unstyled[k].flags &= ~Box.UNSTYLED;
			elementsOf(unstyled[k++], els);
		}
		unstyled.splice(0, k);
		if (unstyled.length == 0) {
			waiting.resize(0);
			styles.settle();
		}
		if (restyle(els, NOTHING) == TREE) build();
		return true;
	}

	// (laid out at the view's size from the cache; the fragments of the layouts
	// before it, kept for the cache, dropped once they are a few times a whole
	// layout's, and everything laid out afresh; the elements kept to style
	// again in the blocks it will lay out styled first)
	function lay():Int {
		var f = once();
		// (stopped before what a restyle left past the cut, or what is not made yet, short of the bottom: styled or
		// made, laid out on)
		while (partial && laidTo() < bottom && (deadline <= 0 || haxe.Timer.stamp() < deadline)
			&& (stoppedAt(Box.UNSTYLED) && catchUp() || stoppedAt(Box.UNBUILT) && more()))
			f = once();
		// (what read a query container laid out at another size than it was styled at: styled again, laid out
		// again; twice at most, a container whose size its own descendants' styles keep changing left for the next
		// update)
		var passes = 0;
		while (passes++ < CONTAINER_PASSES && contained()) f = once();
		return f;
	}

	static inline var CONTAINER_PASSES = 2;

	// (the elements a resized container styled, styled again: whether their boxes are laid out again)
	function contained():Bool {
		if (styles == null || !styles.measure(containerSize)) return false;
		var els = styles.requery();
		if (els.length == 0) return false;
		var redo = restyle(later(els), NOTHING);
		if (redo == TREE) build();
		return redo >= LAYOUT;
	}

	// (a query container's content box as laid out: its first fragment less its borders and padding; null where it
	// has none, or isn't made yet)
	function containerSize(el:Element):Null<Array<Float>> {
		if (tree == null || tree.ahead(el)) return null;
		for (b in boxesOf(el)) if (b.pseudo == null) {
			var f = fragmentOf(b);
			if (f < 0) return null;
			return [
				Math.max(0, fragments.width(f) - b.style.edgesAcross(true)),
				Math.max(0, fragments.height(f) - b.style.edgesAcross(false))
			];
		}
		return null;
	}

	function stoppedAt(flag:Int):Bool {
		for (b in lazy.rests) if (b.flags & flag != 0) return true;
		return false;
	}

	function once():Int {
		boxTexts = null;
		placed = null;
		var r = tree.root;
		layoutEpoch++;
		if (motion != null) motion.laidOut();
		if (r == null) return root = -1;
		// (the fragments of the layouts before it, kept for the cache, a few times what the last one holds: let go,
		// everything laid out afresh)
		if (fragments.count > 3 * whole + 4096) {
			var held = holds();
			if (held * 2 > fragments.count) whole = held else {
				fragments.clear();
				placedRuns.clear();
				Box.forgetFragments();
				layoutEpoch++;
			root = -1;
			}
		}
		var fresh = fragments.count == 0;
		var space = new Space(fragments, fonts, viewWidth - gutter, viewHeight);
		space.quirks = document.mode == Quirks;
		recount();
		// (laid out to a cut while its tree was made in part: so on once it is whole, not laid out whole at once in
		// the frame that made its last part, United States' 70 ms)
		if (bottom < Math.POSITIVE_INFINITY && (tree.count > LONG || tree.partial || lazy != null)) {
			lazy ??= new Lazy();
			lazy.bottom = bottom;
			lazy.reset();
			if (reaching != null) lazy.reach(reaching, 2 * viewHeight);
			reaching = null;
			space.lazy = lazy;
		} else {
			lazy = null;
			// (laid out whole: made whole first)
			complete();
		}
		tailOf = null;
		var flow = r.absolute ? Std.downcast(options.contexts.flow, helder.engine.ui.flow.BlockFlow) : null;
		var f = flow != null ? flow.positionedDocument(r, space) : (r.context ?? options.contexts.flow).layout(r, space);
		// (what a cached layout's children were taken for given back: the tree drawn is whole)
		space.fragments.restore(f);
		// (past a box it was to reach: the cut where that left it)
		if (lazy != null) bottom = Math.max(bottom, lazy.bottom);
		if (flow == null) {
			var off = helder.engine.ui.flow.BlockFlow.offset(r, viewWidth - gutter, viewHeight);
			fragments.moveTo(f, r.marginLeft + off.x, r.topPositive + r.topNegative + off.y);
		}
		// (sticky boxes against their scrollport at a scroll of 0; printed pages have none: they stay)
		if (sticky && (options.media == null || options.media.type != "print")) {
			sticks.clear();
			helder.engine.ui.flow.Sticky.apply(fragments, f, viewWidth - gutter, viewHeight, sticks);
		}
		orderDue = true;
		if (fresh) whole = fragments.count;
		return root = f;
	}

	// (the fragments the last layout's tree holds)
	function holds():Int {
		if (root < 0) return 0;
		var n = 0, stack = [root];
		while (stack.length > 0) {
			var id = stack.pop();
			n++;
			var c = fragments.first(id);
			while (c >= 0) {
				stack.push(c);
				c = fragments.next(c);
			}
		}
		return n;
	}

	// Follows the document's changes from now on (its observer): update()
	// redoes what they need. After the first layout (its styles' selectors).
	// (the rules' count its tracker was made at: styles.rules())
	var tracked = -1;

	function track() {
		changes = new DocumentChanges(document, styles, mutations());
		tracked = styles.rules();
	}

	public function watch() {
		if (changes != null || styles == null) return;
		track();
	}

	// What gives the controls of the elements in a subtree (input, textarea, select) theirs as it is inserted, as
	// a browser does, however it was made: the parser, the DOM's own calls (the open world's: HtmlOpen); null, only
	// HtmlTags' factories give them
	public static var controls:Null<Node->Void> = null;
	// (the inserted nodes with controls in them, given what their styles say of them at the next update: settle)
	final fresh:Array<Node> = [];
	@:allow(helder.engine.ui.HtmlOpen) static var settle:Array<Node>->Void = _ -> {};

	@:allow(helder.engine.ui.HtmlOpen) function controlled(n:Node)
		if (n != document && changes != null) fresh.push(n) else settle([n]);

	// Opt-in media element hooks (wired by browser / open-world media host; null in closed-world apps).
	public static var mediaAttach:Null<(Element, Box) -> Null<ReplacedContent>> = null;
	public static var mediaDispose:Null<Document->Void> = null;
	// Opt-in same-origin <iframe> view hook (wired by browser / headless host; null in closed-world apps).
	public static var iframeAttach:Null<Element->Null<ReplacedContent>> = null;

	// (controls given to a subtree whose boxes are yet to be made: no box made again for each, the tree whole)
	@:allow(helder.engine.ui.box.DocumentChanges) static function quietly(n:Node) {
		ReplacedContent.quiet = true;
		try controls(n) catch (e:Dynamic) {
			ReplacedContent.quiet = false;
			throw e;
		}
		ReplacedContent.quiet = false;
	}

	// The document's changes since the last update, made good: the elements
	// they may restyle styled again, and by what changed in them, their boxes'
	// styles swapped (PAINT), the paint order made again (ORDER), the boxes
	// laid out again where they changed (LAYOUT), or the box tree made again
	// (TREE: children inserted or removed, a display, float, position or
	// generated content changed). What it redid, the most of it.
	// the document's changes seen so far, of any kind (a count: what changed since is told by another)
	public function mutations():Int
		return changes == null ? mutated : changes.count;

	// (the last tracker's count, the next one's start: a count seen before is never met again)
	var mutated = 0;

	public function update():Int {
		near();
		var c = changes;
		if (relayout && tree != null) {
			relayout = false;
			if (c == null || !c.dirty()) {
				redone(LAYOUT);
				return LAYOUT;
			}
		}
		if (c == null || styles == null || tree == null || !c.dirty()) return NOTHING;
		recount();
		// (what was inserted and never styled: styled as its controls and boxes are made, not again in the restyle)
		var made = c.structure && c.added != null && !c.sheetsChanged ? unstyledIn(c.added) : null;
		if (controls != null && (c.controlsAll || c.controlNodes.length > 0)) {
			if (c.controlsAll) {
				quietly(document);
			} else if (c.controlNodes.length == 1) {
				var n = c.controlNodes[0];
				if (n.isConnected) quietly(n);
			} else {
				var seen = new ObjectMap<Node, Bool>();
				for (n in c.controlNodes) if (n.isConnected) seen.set(n, true);
				var done = new ObjectMap<Node, Bool>();
				for (n in c.controlNodes) {
					if (!seen.exists(n) || done.exists(n)) continue;
					done.set(n, true);
					if (!inside(n, seen)) quietly(n);
				}
			}
		}
		if (fresh.length > 0) {
			styles.forget([]);
			settle(fresh);
			fresh.resize(0);
		}
		if (c.sheetsChanged || c.hosts.length > 0) svgEpoch++;
		for (el in c.svgDirty) touched(el);
		// (the document's sheets changed: try incremental sheet append first; fall back to full recascade)
		var sheetMarked:Null<Array<Element>> = null;
		if (c.sheetsChanged) {
			var t = tail();
			sheetMarked = styles.updateSheets(el -> {
				var b = t == null ? null : t.get(el);
				if (b != null) postpone(b);
				b != null;
			});
			if (sheetMarked == null) {
				recascade(cascade);
				return TREE;
			}
			if (styles.extend(c.restyle)) tracked = styles.rules();
		}
		// (what shadow scopes changed let go: styled again as their boxes are made)
		if (c.hosts.length > 0) styles.shadowed();
		// (children inserted and removed: their boxes put in and taken out where they can be, only unspliceable parents rebuilt)
		var structure = !c.structure ? NOTHING : c.added != null && c.taken != null && c.added.length + c.taken.length == 0 ? NOTHING : spliceOrRemake(c);
		// (an attribute boxes are made from: the element's made again, but one of no box: a <script>'s src)
		if (structure < TREE && c.remade.length > 0) {
			var els = [for (el in c.remade) if (el.isConnected && !(boxesOf(el).length == 0 && displayNone(el))) el];
			structure = long() && els.length > 0 ? TREE : rebuild(els, structure);
		}
		if (c.hosts.length > 0 && structure < TREE) structure = rebuild(hosts(c), structure);
		// (what is past the cut styled again when it is laid out)
		var marked = later(c.restyle.changed());
		if (sheetMarked != null && sheetMarked.length > 0) {
			for (el in sheetMarked) marked.push(el);
		}
		var fastChanges:Null<DocumentChanges> = null;
		if (c.styleOldCount > 0 && !c.structure && !c.sheetsChanged && c.hosts.length == 0 && c.texts.length == 0 && c.svgDirty.length == 0 && c.remade.length == 0
			&& (sheetMarked == null || sheetMarked.length == 0) && styles.fastReady(c.restyle)) {
			fastChanges = c;
		}
		var redo = restyle(marked, structure, c.svgDirty, fastChanges, made);
		// (inline <svg> mutations: refresh b.svg in place without rebuilding the document box tree)
		if (redo < TREE && c.svgDirty.length > 0) redo = refreshSvgs(c.svgDirty, c.added, redo);
		// (a text changed in place: its run's text, its blocks laid out again; empty/new text rebuilds only its parent)
		if (redo < TREE && c.texts.length > 0) {
			var textRemade:Null<Array<Element>> = null;
			for (t in c.texts) {
				if (!t.isConnected) continue;
				// (past where a tree made in part stopped: made from the text as it is then)
				if (tree != null && tree.ahead(t)) continue;
				var boxes = boxesOf(t);
				if (boxes.length == 1 && boxes[0].offset == 0 && t.data.length > 0) {
					boxes[0].text = t.data;
					stale(boxes[0]);
					if (redo < LAYOUT) redo = LAYOUT;
				} else {
					var p = Node.shadows == null ? t.parentNode : (Slots.flatParent(t) ?? t.parentNode);
					if (p != null && Node.shadows != null) {
						var h = Slots.hostOf(p);
						if (h != null) p = h;
					}
					if (boxes.length == 0 && p != null && displayNone(p)) continue;
					if (p == null || p.nodeType != Node.ELEMENT_NODE) {
						redo = TREE;
						break;
					}
					if (textRemade == null) textRemade = [];
					var pe:Element = cast p;
					if (textRemade.indexOf(pe) < 0) textRemade.push(pe);
				}
			}
			if (redo < TREE && textRemade != null) redo = rebuild(textRemade, redo);
		}
		if (c.taken != null) for (r in c.taken) if (!r.node.isConnected) gone(r.node);
		for (n in c.svgGone) if (!n.isConnected) gone(n);
		c.clear();
		document.shadowsSeen();
		redone(redo);
		if (changes != null && styles != null && styles.rules() != tracked) {
			if (styles.extend(changes.restyle)) tracked = styles.rules() else {
				changes.detach();
				track();
			}
		}
		return redo;
	}

	// (the elements of the inserted subtrees, their shadow trees' too, that have no style yet; null: none)
	function unstyledIn(added:Array<Node>):Null<ObjectMap<Element, Bool>> {
		var out:Null<ObjectMap<Element, Bool>> = null;
		for (n in added) {
			if (n.nodeType != Node.ELEMENT_NODE || !n.isConnected || out != null && out.exists(cast n)) continue;
			out = unstyledUnder(n, out);
		}
		return out;
	}

	function unstyledUnder(root:Node, out:Null<ObjectMap<Element, Bool>>):Null<ObjectMap<Element, Bool>> {
		var m:Null<Node> = root;
		while (m != null) {
			if (m.nodeType == Node.ELEMENT_NODE) {
				if (styles.cached(cast m) == null) (out ??= new ObjectMap()).set(cast m, true);
				var sr = Node.shadows == null ? null : Slots.shadowOf(cast m);
				if (sr != null && sr.firstChild != null) out = unstyledUnder(sr, out);
			}
			if (m.firstChild != null) m = m.firstChild else {
				while (m != root && m.nextSibling == null) m = m.parentNode;
				m = m == root ? null : m.nextSibling;
			}
		}
		return out;
	}

	// (the hosts whose shadow trees changed, but for those in what was inserted: made with it)
	function hosts(c:DocumentChanges):Array<Element> {
		var added = new ObjectMap<Node, Bool>();
		if (c.added != null) for (n in c.added) added.set(n, true);
		function made(el:Element):Bool {
			var n:Null<Node> = el;
			while (n != null) {
				if (added.exists(n)) return true;
				n = @:privateAccess n.shadowIncludingParent();
			}
			return false;
		}
		return [for (el in c.hosts) if (el.isConnected && !made(el)) el];
	}

	// (a removed node's styles let go, and those of what is in it)
	function gone(n:Node) {
		if (n.nodeType == Node.ELEMENT_NODE) {
			var el:Element = cast n;
			// (an element never styled has no styled descendants in the cascade cache)
			if (styles.cached(el) == null) return;
			styles.drop(el);
			var sr = Node.shadows == null ? null : Slots.shadowOf(el);
			if (sr != null) gone(sr);
		}
		var c = n.firstChild;
		while (c != null) {
			gone(c);
			c = c.nextSibling;
		}
	}

	// (hybrid splice: splice every eligible block child removal/insertion directly, and rebuild ONLY the parents
	// whose children cannot be spliced instead of discarding all splices when one unrelated text/shadow mutation occurs)
	function spliceOrRemake(c:DocumentChanges):Int {
		if (c.added == null || c.taken == null || tree.partial || unstyled.length > 0) return remake(c);
		var dirtyParents:Array<Element> = [];
		var dirtySet = new ObjectMap<Node, Bool>();
		var needTree = false;
		inline function markDirty(p:Null<Node>) {
			if (p != null && Node.shadows != null) {
				var h = Slots.hostOf(p);
				if (h != null) p = h;
			}
			if (p == null || p.nodeType != Node.ELEMENT_NODE) {
				needTree = true;
			} else if (p.isConnected && !dirtySet.exists(p)) {
				dirtySet.set(p, true);
				dirtyParents.push(cast p);
			}
		}
		inline function spliceableParent(p:Null<Node>):Bool {
			if (p == null || p.nodeType != Node.ELEMENT_NODE || !p.isConnected) return false;
			if (Node.shadows != null && (Slots.shown(p) != null || Slots.isSlot(p))) return false;
			return true;
		}
		var known = new ObjectMap<Box, Bool>();
		var out:Array<Box> = [], outNodes:Array<Node> = [], parents:Array<Box> = [];
		var outParentNodes:Array<Node> = [];
		var mixed = new ObjectMap<Box, Bool>(), gone = new ObjectMap<Box, Bool>();
		var lines = new ObjectMap<Box, Int>(), cut:Array<{box:Box, from:Node}> = [];
		for (r in c.taken) {
			if (!r.parent.isConnected) {
				disown(r.node);
				continue;
			}
			if (dirtySet.exists(r.parent)) {
				disown(r.node);
				continue;
			}
			if (!spliceableParent(r.parent)) {
				markDirty(r.parent);
				disown(r.node);
				continue;
			}
			var boxes = [for (b in boxesOf(r.node)) if (b.parent != null && BoxTree.nodeOf(b.parent) != r.node) b];
			if (boxes.length == 0) {
				var s = r.node.nodeType == Node.ELEMENT_NODE ? styles.cached(cast r.node) : null;
				if (s != null && !s.none) markDirty(r.parent);
				disown(r.node);
				continue;
			}
			if (boxes.length == 1 && boxes[0].kind == InlineBlock && BoxTree.nodeOf(boxes[0].parent) == r.parent && cuts(boxes[0], lines)) {
				cut.push({box: boxes[0], from: r.parent});
				disown(r.node);
				continue;
			}
			var ok = true;
			for (b in boxes) if (!BoxTree.canRemoveBox(b, known) || joins(b, mixed, gone)) {
				ok = false;
				break;
			}
			if (!ok) {
				markDirty(r.parent);
				disown(r.node);
				continue;
			}
			for (b in boxes) {
				gone.set(b, true);
				out.push(b);
				outParentNodes.push(r.parent);
				if (parents.indexOf(b.parent) < 0) parents.push(b.parent);
			}
			outNodes.push(r.node);
		}
		if (needTree) return TREE;
		for (c in cut) if (!dirtySet.exists(c.from)) {
			stale(c.box.parent);
			c.box.remove();
		}
		if (out.length > 0) {
			var filtered:Array<Box> = [];
			for (i in 0...out.length) if (!dirtySet.exists(outParentNodes[i])) filtered.push(out[i]);
			if (filtered.length > 0 && !tree.removeBoxes(filtered)) return remake(c);
			for (n in outNodes) disown(n);
			for (p in parents) {
				var pn = BoxTree.nodeOf(p);
				if (pn == null || !dirtySet.exists(pn)) stale(p);
			}
		}
		var added = new ObjectMap<Node, Bool>();
		for (n in c.added) added.set(n, true);
		for (n in c.added) {
			// (one in another inserted, made with it; one removed since, none)
			if (!n.isConnected || inside(n, added)) continue;
			var p = n.parentNode;
			if (p != null && dirtySet.exists(p)) continue;
			if (!spliceableParent(p)) {
				markDirty(Node.shadows == null ? p : (Slots.flatParent(n) ?? p));
				if (needTree) return TREE;
				continue;
			}
			if (n.nodeType != Node.ELEMENT_NODE) {
				// (whitespace among blocks: no box; other text, its parent made again)
				if (n.nodeType == Node.TEXT_NODE && blank((cast n : helder.engine.dom.Text).data) && blocks(p, known, mixed)) continue;
				markDirty(p);
				continue;
			}
			var pBoxes = boxesOf(p);
			var pBox:Null<Box> = null;
			var pCount = 0;
			for (b in pBoxes) if (b.pseudo == null) {
				pBox = b;
				pCount++;
			}
			if (pCount == 0 && displayNone(p)) continue;
			if (pCount != 1 || !attached(pBox)) {
				markDirty(p);
				continue;
			}
			var made = put(cast n, pBox, added, lines);
			if (made == null && fits(cast n, pBox, mixed)) made = tree.insertElement(cast n, pBox, after(n, pBox), known);
			if (made == null) {
				markDirty(p);
				continue;
			}
			owned(cast n, made, null, true);
			for (b in made) if (b.style.position == "sticky") sticky = true;
			stale(pBox);
		}
		tailOf = null;
		if (needTree) return TREE;
		return dirtyParents.length > 0 ? rebuild(dirtyParents, LAYOUT) : LAYOUT;
	}

	// ---- inline-level boxes put among lines' and taken out of them, their siblings' boxes and layouts kept

	// (what makes its lines, of a block container of inline content alone: -1 for another box, or one where
	// one box more or less changes the rest's: counters, a first letter, an anonymous table)
	function solid(b:Box):Int {
		if (b.kind != Block && b.kind != InlineBlock || b.pseudo != null || b.style.css == null || b.style.css.numbered()) return -1;
		var n = 0, k = b.first;
		while (k != null) {
			if (!k.floating && !k.absolute) {
				if (k.blockLevel || k.pseudo == null && BoxTree.nodeOf(k) == null) return -1;
				if (@:privateAccess !BoxTree.blank(k)) n++;
			}
			k = k.next;
		}
		var up:Null<Box> = b;
		while (up != null) {
			var el = up.pseudo == null ? BoxTree.nodeOf(up) : null;
			if (el != null && el.nodeType == Node.ELEMENT_NODE && styles.pseudo(cast el, "first-letter") != null) return -1;
			up = up.kind == InlineBlock ? null : up.parent;
		}
		return n;
	}

	// (white space alone has no boxes: what is left has to be lines, or nothing at all)
	function cuts(b:Box, lines:ObjectMap<Box, Int>):Bool {
		var p = b.parent, n = lines.get(p) ?? solid(p);
		lines.set(p, n == 1 && (p.first != b || b.next != null) ? -1 : n - (n > 0 ? 1 : 0));
		return n > 1 || n == 1 && p.first == b && b.next == null;
	}

	static function bare(p:Box):Bool {
		if (p.first != null) return false;
		var n = BoxTree.nodeOf(p)?.firstChild;
		while (n != null) {
			if (n.nodeType == Node.TEXT_NODE) return false;
			n = n.nextSibling;
		}
		return true;
	}

	// (an inline block's box made and put in its parent's lines; null: another way)
	function put(el:Element, p:Box, added:ObjectMap<Node, Bool>, lines:ObjectMap<Box, Int>):Null<Array<Box>> {
		var s = styles.style(el);
		if (s.outer != BoxStyle.INLINE || s.inner != BoxStyle.FLOW_ROOT || s.none || s.contents) return null;
		var n = lines.get(p) ?? solid(p);
		lines.set(p, n);
		if (n < 0 || n == 0 && !bare(p)) return null;
		// (the box before it: one whose boxes are in another's, a display: contents', says nothing of where)
		var at:Null<Box> = null, prev = el.previousSibling;
		while (at == null && prev != null) {
			for (b in boxesOf(prev)) if (b.parent == p && b.pseudo == null) at = b;
			if (at == null) switch prev.nodeType {
				case Node.ELEMENT_NODE if (!added.exists(prev) && !styles.style(cast prev).none): return null;
				case Node.TEXT_NODE if (!added.exists(prev) && (cast prev : helder.engine.dom.Text).data != ""): return null;
				case _:
			}
			prev = prev.previousSibling;
		}
		var hold = new Box(InlineBlock, s);
		place(hold, p, at, true);
		var made = tree.rebuild(el, hold);
		if (made == null) hold.remove() else lines.set(p, n + 1);
		return made;
	}

	// (after at; null: first, after its marker and its ::before)
	static function place(b:Box, p:Box, at:Null<Box>, before:Bool) {
		if (at == null) {
			var k = p.first;
			while (k != null && (k.pseudo == "marker" || before && k.pseudo == "before")) {
				at = k;
				k = k.next;
			}
		}
		if (at == null) p.insert(b, p.first) else p.insertAfter(b, at);
	}

	function regenerated(el:Element, now:BoxStyle, swaps:ObjectMap<BoxStyle, BoxStyle>, remade:Array<Element>, redo:Int):Int {
		var level = generated(el, now, swaps);
		if (level == NOTHING) return redo;
		damage = null;
		if (level != TREE) return level > redo ? level : redo;
		remade.push(el);
		return redo;
	}

	static final GENERATED = ["before", "after"];

	// (el's ::before and ::after as its rules are now: their boxes' styles swapped, made where one comes, taken out
	// where one goes; what it takes, TREE: el's boxes to be made again)
	function generated(el:Element, now:BoxStyle, swaps:ObjectMap<BoxStyle, BoxStyle>):Int {
		if (el.namespaceURI == DocumentChanges.SVG) return NOTHING;
		var boxes = boxesOf(el), own:Null<Box> = null, count = 0;
		for (b in boxes) if (b.pseudo == null) {
			own = b;
			count++;
		}
		if (own == null && !now.contents || own != null && (own.kind == Break || own.kind == InlineReplaced || own.kind == BlockReplaced)) return NOTHING;
		if (count == 1 && own.container && styles.pseudo(el, "first-letter") != null && @:privateAccess BoxTree.firstText(own) != null) return TREE;
		var redo = NOTHING;
		for (which in GENERATED) {
			var next = styles.pseudo(el, which), was:Null<Box> = null;
			if (next != null && next.none) next = null;
			for (b in boxes) if (b.pseudo == which && (b.parent == null || b.parent.pseudo != which)) was = b;
			if (was == null && next == null || was != null && next != null && (styles.same(was.style, next) || styles.level(was.style, next) != TREE)) continue;
			if (count != 1 || !regenerate(el, own, was, next, which)) return TREE;
			redo = LAYOUT;
		}
		// (those that stay, markers and first letters too)
		for (b in boxesOf(el)) if (b.pseudo != null) {
			var was = b.style, next = styles.pseudo(el, b.pseudo);
			if (next == null) return TREE;
			if (styles.same(was, next)) continue;
			orderFresh = true;
			spans.fresh = true;
			if (b.pseudo == "first-line" || was.decorates() || next.decorates()) spans.stale = true;
			damage = null;
			var l = styles.level(was, next);
			if (l == TREE) return TREE;
			swap(b, el, was, next, swaps, l == LAYOUT);
			if (l > redo) redo = l;
		}
		return redo;
	}

	// (text alone, in lines: what it is made of isn't counted by what comes after)
	function regenerate(el:Element, own:Box, was:Null<Box>, next:Null<BoxStyle>, which:String):Bool {
		if (was != null && (was.parent != own || !plain(was.style)) || next != null && !plain(next) || tree.partial) return false;
		var n = solid(own);
		if (n < 0 || was == null && n == 0 && !bare(own) || was != null && n == 1 && own.first != own.last) return false;
		if (was != null) {
			was.remove();
			owners.get(el).remove(was);
		}
		if (next != null) {
			var made = [];
			@:privateAccess tree.pseudo(el, which, made);
			for (b in made) if (which == "after") own.append(b) else place(b, own, null, false);
			owned(el, made, null, true);
		}
		stale(own);
		tailOf = null;
		return true;
	}

	function plain(s:BoxStyle):Bool {
		if (s.outer != BoxStyle.INLINE || s.inner != BoxStyle.FLOW && s.inner != BoxStyle.FLOW_ROOT || s.listItem || s.css == null) return false;
		for (t in s.css.terms(Content)) if (!t.match(Str(_))) return false;
		return true;
	}

	// (what splice can't put in place: the boxes of each changed node's parent made again, the nearest block around it
	// that can be, as a restyle's of another kind are; the whole tree only where none can be. A text set on an element
	// of a long document (textContent) made the whole tree again, the HTML Standard's 650,000 boxes)
	function remake(c:DocumentChanges):Int {
		if (c.added == null || c.taken == null) return TREE;
		var parents:Array<Element> = [];
		function parent(p:Null<Node>):Bool {
			if (p != null && Node.shadows != null) {
				var h = Slots.hostOf(p);
				if (h != null) p = h;
			}
			if (p == null || p.nodeType != Node.ELEMENT_NODE) return false;
			if (p.isConnected && parents.indexOf(cast p) < 0) parents.push(cast p);
			return true;
		}
		for (r in c.taken) if (!parent(r.parent)) return TREE;
		for (n in c.added) if (n.isConnected && !parent(Node.shadows == null ? n.parentNode : (Slots.flatParent(n) ?? n.parentNode))) return TREE;
		for (r in c.taken) disown(r.node);
		return rebuild(parents, NOTHING);
	}

	// (n inside another node of the set)
	static function inside(n:Node, set:ObjectMap<Node, Bool>):Bool {
		var p = n.parentNode;
		while (p != null) {
			if (set.exists(p)) return true;
			p = p.parentNode;
		}
		return false;
	}

	// (the last box of the nearest sibling before n with one in parent: what n's boxes go after; the one
	// inserted before it, in a splice in the document's order)
	function after(n:Node, parent:Box):Null<Box> {
		var s = n.previousSibling;
		while (s != null) {
			var found:Null<Box> = null;
			for (b in boxesOf(s)) if ((b = under(b, parent)) != null) found = b;
			if (found != null) return found;
			s = s.previousSibling;
		}
		return null;
	}

	// (the child of parent b is, or is in an anonymous block of; null: neither)
	static function under(b:Box, parent:Box):Null<Box>
		return b.parent == parent ? b : b.parent != null && b.parent.parent == parent && wraps(b.parent) ? b.parent : null;

	static inline function wraps(b:Box):Bool
		return b.kind == Block && b.pseudo == null && BoxTree.nodeOf(b) == null;

	// (whether p has inline content in anonymous blocks; mixed: those looked at)
	static function mixes(p:Box, mixed:ObjectMap<Box, Bool>):Bool {
		var known = mixed.get(p);
		if (known != null) return known;
		var k = p.first;
		while (k != null && !wraps(k)) k = k.next;
		mixed.set(p, k != null);
		return k != null;
	}

	// (whether inline content apart now is together without b: an anonymous block on each side of it, or one
	// and a float)
	static function joins(b:Box, mixed:ObjectMap<Box, Bool>, gone:ObjectMap<Box, Bool>):Bool {
		if (!mixes(b.parent, mixed) || b.floating || b.absolute) return false;
		// (beside it: 1 inline content, 2 a float; rest: how many stay in flow)
		var before = 0, after = 0, rest = 0, past = false, beyond = false, k = b.parent.first;
		while (k != null) {
			if (k == b) past = true
			else if (!gone.exists(k)) {
				var flows = !k.floating && !k.absolute, kind = !flows ? 2 : wraps(k) ? 1 : 0;
				if (flows) rest++;
				if (!past) before = flows ? kind : before | 2
				else if (!beyond) {
					after |= kind;
					beyond = flows;
				}
			}
			k = k.next;
		}
		var beside = before | after;
		return beside & 1 != 0 && (rest == 1 || beside == 3 || before == after);
	}

	// (whether el, a block, can be a child of p's beside its others: not in the middle of an anonymous block's content)
	function fits(el:Element, p:Box, mixed:ObjectMap<Box, Bool>):Bool {
		if (!mixes(p, mixed)) return true;
		var s = styles.style(el);
		if (s.none) return true;
		var sides:Array<Null<Box>> = [null, null];
		for (side in 0...2) {
			var n = side == 0 ? el.previousSibling : el.nextSibling;
			while (n != null && sides[side] == null) {
				for (b in boxesOf(n)) if (b.pseudo == null && b.parent != null && BoxTree.nodeOf(b.parent) != n) {
					var u = under(b, p), was = sides[side];
					if (u == null || was != null && was != u) return false;
					sides[side] = u;
				}
				n = side == 0 ? n.previousSibling : n.nextSibling;
			}
		}
		var a = sides[0], b = sides[1];
		return !(a != null && wraps(a) || b != null && wraps(b)) || a != b && !s.floating && !s.absolute;
	}

	// (an element of no box: display none, or under one)
	function displayNone(n:Node):Bool {
		var e:Null<Node> = n;
		while (e != null && e.nodeType == Node.ELEMENT_NODE) {
			if (styles.style(cast e).none) return true;
			e = Node.shadows == null ? e.parentNode : Slots.flatParent(e);
		}
		return false;
	}

	// (an element whose box holds blocks alone; known: those seen to)
	function blocks(p:Node, known:ObjectMap<Box, Bool>, mixed:ObjectMap<Box, Bool>):Bool {
		var own = [for (b in boxesOf(p)) if (b.pseudo == null) b];
		if (own.length != 1 || own[0].kind == Inline || mixes(own[0], mixed)) return false;
		if (known.exists(own[0])) return true;
		var k = own[0].first;
		while (k != null) {
			if (!k.blockLevel) return false;
			k = k.next;
		}
		known.set(own[0], true);
		return true;
	}

	static function blank(t:String):Bool {
		for (i in 0...t.length) switch StringTools.fastCodeAt(t, i) {
			case 32 | 9 | 10 | 13 | 12:
			case _: return false;
		}
		return true;
	}

	// (a removed node's boxes and those of what is in it: no longer its)
	function disown(n:Node) {
		var own = owners;
		if (own == null) return;
		if (Node.shadows == null) {
			var x:Null<Node> = n;
			while (x != null) {
				if (x.boxed) own.remove(x);
				x = @:privateAccess Node.following(x, n);
			}
			return;
		}
		var x:Null<Node> = n;
		while (x != null) {
			if (x.boxed) own.remove(x);
			var sr = Slots.shadowOf(x);
			if (sr != null) disown(sr);
			x = @:privateAccess Node.following(x, n);
		}
	}

	// (what a restyle redid, carried on: the tree made again and laid out, laid out, a paint order made again)
	// laid out again, another gutter
	public function relaid()
		redone(LAYOUT);

	function redone(redo:Int) {
		switch redo {
			case TREE:
				// (the elements under one whose display changed: blockified again)
				build();
				lay();
			case LAYOUT:
				lay();
			case ORDER:
				orderDue = false;
				orderFresh = false;
				var made = spareOrder != null && root >= 0 ? spareOrder.again(root, null, null) : new PaintOrder(fragments, root, null, 0, null, null, null, moverOf != null);
				spareOrder = order;
				order = made;
			case _:
		}
	}

	// The theme's tokens (CssStyles.retheme: custom properties every element
	// has where no ancestor declares them) and colour scheme
	// (prefers-color-scheme's, light or dark): what read a token that changed,
	// or what a query that flips with the scheme matches, styled again, its
	// boxes swapped and laid out at the last size. What it redid.
	public function retheme(tokens:Null<Map<String, Array<helder.core.css.CssValue>>>, ?scheme:String):Int {
		options.theme = tokens;
		var flips = scheme != null && scheme != (options.scheme ?? "light");
		if (scheme != null) options.scheme = scheme;
		if (styles == null) return NOTHING;
		var els = styles.retheme(tokens);
		if (flips) {
			var flipped = requeried();
			if (flipped == null) return TREE;
			els = els.concat(flipped);
		}
		if (els.length == 0) return NOTHING;
		var redo = restyle(later(els), NOTHING);
		redone(redo);
		return redo;
	}

	// The window's device and the system's settings (hover, pointer, prefers-reduced-motion, prefers-contrast,
	// forced-colors, inverted-colors): what a query that flips with them matches styled again. What it redid.
	public function remedia(prefs:Null<helder.engine.css.CssMedia.CssMediaPrefs>):Int {
		options.prefs = prefs;
		if (styles == null) return NOTHING;
		var els = requeried();
		if (els == null) return TREE;
		if (els.length == 0) return NOTHING;
		var redo = restyle(later(els), NOTHING);
		redone(redo);
		return redo;
	}

	// (the queries asked again at this size: the elements a flip reaches; null: styled again whole, laid out)
	function requeried():Null<Array<Element>> {
		var flipped = styles.resize(mediaOf(viewWidth, viewHeight));
		if (flipped == null) {
			styles = null;
			layout(viewWidth, viewHeight);
			return null;
		}
		if (changes != null) {
			changes.detach();
			track();
		}
		return flipped;
	}

	// (what @media matches at this size: the options' media (its own scheme), else a screen of it in the scheme)
	function mediaOf(width:Float, height:Float):CssMediaContext
		return options.media ?? {type: "screen", width: width, height: height, resolution: options.resolution ?? 1, color: 8, scheme: options.scheme, prefs: options.prefs};

	static inline function sameDim(a:Float, b:Float):Bool
		return a == b || (Math.isNaN(a) && Math.isNaN(b));

	// Refresh dirty inline <svg> replaced boxes in place (PAINT if intrinsic size unchanged, else LAYOUT).
	function refreshSvgs(dirty:Array<Element>, added:Null<Array<Node>>, redo:Int):Int {
		var addedSet:Null<ObjectMap<Node, Bool>> = null;
		if (added != null && added.length > 0) {
			addedSet = new ObjectMap();
			for (n in added) addedSet.set(n, true);
		}
		for (svgEl in dirty) {
			if (!svgEl.isConnected) continue;
			if (addedSet != null && (addedSet.exists(svgEl) || inside(svgEl, addedSet))) continue;
			var bs = boxesOf(svgEl);
			if (bs.length == 0) continue;
			for (b in bs) {
				if (b.pseudo != null) continue;
				if (b.kind != InlineReplaced && b.kind != BlockReplaced) continue;
				var oldSvg = b.svg;
				var newSvg = styles.svg(svgEl);
				if (oldSvg != null) SvgImages.drop(oldSvg);
				b.svg = newSvg;
				spans.fresh = spans.stale = true;
				var sameSize = oldSvg != null && newSvg != null
					&& sameDim(oldSvg.width, newSvg.width)
					&& sameDim(oldSvg.height, newSvg.height)
					&& sameDim(oldSvg.naturalWidth, newSvg.naturalWidth)
					&& sameDim(oldSvg.naturalHeight, newSvg.naturalHeight)
					&& sameDim(oldSvg.ratio, newSvg.ratio);
				if (sameSize) {
					damaged(b);
					if (redo < PAINT) redo = PAINT;
				} else {
					stale(b);
					damage = null;
					if (redo < LAYOUT) redo = LAYOUT;
				}
			}
		}
		return redo;
	}

	// (the elements marked styled again, those their changes reach too, their
	// boxes' styles swapped: what it takes, the most of it and redo)
	// (made: elements styled for the first time as this update made their boxes, under their parents as they are now:
	// styled again only where a parent's style changes; an animation's start as before)
	function restyle(marked:Array<Element>, redo:Int, ?svgDirty:Array<Element>, ?fastChanges:DocumentChanges, ?made:ObjectMap<Element, Bool>):Int {
		var olds = new ObjectMap<Element, BoxStyle>(), queued = new ObjectMap<Element, Bool>();
		if (redo >= TREE) made = null;
		var toForget:Null<Array<Element>> = fastChanges != null || made != null ? [] : null;
		for (el in marked) {
			var o = styles.cached(el);
			queued.set(el, true);
			if (made != null && made.exists(el)) {
				if (o == null || o.css == null || o.css.keyword(AnimationName) == "none") continue;
				made.remove(el);
			}
			if (o != null) olds.set(el, o);
			if (toForget != null && (fastChanges == null || !fastChanges.styleOld.exists(el) || fastChanges.otherDirty.exists(el))) toForget.push(el);
		}
		if (toForget == null) styles.forget(marked)
		else if (toForget.length > 0 || made != null) styles.forget(toForget);
		// (the elements whose style changed: what was made under them styled again)
		var changed = made == null ? null : new ObjectMap<Element, Bool>();
		var swaps = new ObjectMap<BoxStyle, BoxStyle>(), quiet = new ObjectMap<BoxStyle, BoxStyle>(), remade:Array<Element> = [];
		var levels = new ObjectMap<BoxStyle, ObjectMap<BoxStyle, Int>>();
		var patched:Array<Box> = [];
		// (parents before what is in them, by their depth: one styled while what is around it waited for a custom
		// property from further up kept the old one's value. One element alone: what it reaches comes so already)
		var rows = marked.length > 1 ? byDepth(marked) : [marked], depth = 0, k = 0;
		while (redo < TREE) {
			while (depth < rows.length && k >= rows[depth].length) {
				depth++;
				k = 0;
			}
			if (depth >= rows.length) break;
			var el = rows[depth][k++], old = olds.get(el);
			// (an element never styled is under display: none, or new: an insertion's tree, styled as it was made but
			// where what it inherits changed since)
			if (old == null) {
				if (made == null || !made.exists(el) || !changed.exists(Slots.flatParentElement(el) ?? el)) continue;
				old = styles.cached(el);
				if (old == null) continue;
				styles.drop(el);
			}
			var now:Null<BoxStyle> = null;
			var fastMask = 0;
			if (fastChanges != null && fastChanges.styleOld.exists(el) && !fastChanges.otherDirty.exists(el)) {
				now = styles.fastInline(el, old, fastChanges.styleOld.get(el), el.getAttribute("style") ?? "");
				if (now != null) {
					fastMask = styles.fastInlineMask();
				} else {
					styles.forget([el]);
					now = styles.style(el);
				}
			} else {
				now = styles.style(el);
			}
			if (motions != null) moving();
			if (motion != null) {
				// (the style shown: a transition's, else the cascade's)
				var shownStyle = motion.shown(el);
				// (the same style, one with an animation: not started yet, a shape's in an <svg>)
				if (shownStyle != null || now != old || now.css == null || now.css.keyword(AnimationName) != "none") {
					if (shownStyle != null) old = shownStyle;
					var beforeMotion = now;
					now = motion.restyled(el, old, now);
					if (now != beforeMotion) fastMask = 0;
					// (a layer of its own while its opacity or transform moves, none once it rests: the order made again)
					if (lift(el, motion.promoted(el) || (jsPromotedCount > 0 && jsPromoted.exists(el)))) {
						orderFresh = true;
						spans.fresh = true;
						damage = null;
						if (redo < ORDER) redo = ORDER;
					}
				}
			}
			if (now == old) {
				redo = regenerated(el, now, swaps, remade, redo);
				continue;
			}
			if (changed != null) changed.set(el, true);
			// (what paints other boxes' text or the canvas: the runs of the last paint not copied)
			if (old.decorates() || now.decorates() || el == document.documentElement || el == document.body) spans.stale = true;
			var level:Int;
			var passes = false;
			var compOnly = false;
			var hasComp = false;
			if (fastMask != 0) {
				compOnly = (fastMask & 4) == 0;
				hasComp = (fastMask & 3) != 0;
				level = compOnly ? ORDER : PAINT;
			} else {
				// (what the change of one style to another takes, and whether it passes down, worked out once per pair: many elements share both)
				var pairs = levels.get(old);
				if (pairs == null) levels.set(old, pairs = new ObjectMap());
				var packed = pairs.get(now);
				if (packed == null) {
					var lv = styles.level(old, now);
					var pd = styles.passesDown(old, now) ? 16 : 0;
					pairs.set(now, packed = lv | pd);
				}
				level = packed & 15;
				passes = packed & 16 != 0;
				compOnly = level == ORDER && styles.compositeOnly(old, now);
				hasComp = level == PAINT && old.css != null && now.css != null && old.css.effects != now.css.effects;
			}
			// (what its children inherit, or their blockification, changed: they are styled again too)
			if (passes) {
				if (depth + 1 == rows.length) rows.push([]);
				var below = rows[depth + 1];
				if (Node.shadows == null) {
					var ch = el.firstElementChild;
					while (ch != null) {
						var o = styles.cached(ch);
						if (o != null && !queued.exists(ch) && !postponed(ch)) {
							olds.set(ch, o);
							queued.set(ch, true);
							if (!styles.inherit(ch, old, now)) styles.drop(ch);
							below.push(ch);
						} else if (fastChanges != null && queued.exists(ch)) slowly(ch, fastChanges);
						ch = ch.nextElementSibling;
					}
				} else {
					Slots.eachFlatChild(el, c -> if (c.nodeType == Node.ELEMENT_NODE) {
						var ch:Element = cast c;
						var o = styles.cached(ch);
						if (o != null && !queued.exists(ch) && !postponed(ch)) {
							olds.set(ch, o);
							queued.set(ch, true);
							if (!styles.inherit(ch, old, now)) styles.drop(ch);
							below.push(ch);
						} else if (fastChanges != null && queued.exists(ch)) slowly(ch, fastChanges);
					});
				}
			}
			if (level == NOTHING) {
				// (nothing of it shows, a custom property: its boxes given it, or the next change finds them in another)
				for (b in styledBy(el, now)) if (b.pseudo == null) swap(b, el, old, now, quiet, false, true);
				redo = regenerated(el, now, swaps, remade, redo);
				continue;
			}
			if (el.namespaceURI == DocumentChanges.SVG) {
				var r = DocumentChanges.svgRoot(el);
				if (r != null) {
					touched(r);
					if (svgDirty != null && svgDirty.indexOf(r) < 0) svgDirty.push(r);
					// SVG descendants have no boxes in BoxTree; refreshing r's inline Svg handles all visual/display changes.
					if (el != r && boxesOf(el).length == 0) continue;
				}
			}
			if (level == TREE) {
				if (jsPromotedCount > 0 && jsPromoted.remove(el)) jsPromotedCount--;
				remade.push(el);
				continue;
			}
			if (level == LAYOUT && jsPromotedCount > 0 && jsPromoted.remove(el)) jsPromotedCount--;
			var boxes = styledBy(el, now);
			// (JS-driven opacity/transform mutation: promote on first change so subsequent scroll/rAF frames
			// patch the held layer in place with zero PaintOrder rebuild or DisplayList re-record)
			if (compOnly && onComposite != null) {
				var ready = @:bypassAccessor order != null && boxes.length > 0;
				for (b in boxes) if (b.pseudo == null && b.flags & Box.COMPOSITED == 0) ready = false;
				if (ready) {
					for (b in boxes) if (b.pseudo == null) {
						swap(b, el, old, now, swaps, false);
						patched.push(b);
					}
					// (its ::before and ::after are other styles': a link's underline stayed)
					redo = regenerated(el, now, swaps, remade, redo);
					continue;
				}
				if (!jsPromoted.exists(el)) jsPromotedCount++;
				jsPromoted.set(el, true);
				lift(el, true);
			} else if (level == PAINT && hasComp) {
				// Both paint (e.g. background-color) and composite (transform/opacity) changed on this element:
				// if already COMPOSITED, patch PaintOrder layer in place and repaint; else promote and rebuild order.
				var ready = @:bypassAccessor order != null && boxes.length > 0;
				for (b in boxes) if (b.pseudo == null && b.flags & Box.COMPOSITED == 0) ready = false;
				if (ready) {
					spans.fresh = true;
					damage = null;
					for (b in boxes) if (b.pseudo == null) {
						swap(b, el, old, now, swaps, false);
						patched.push(b);
					}
					if (redo < PAINT) redo = PAINT;
					redo = regenerated(el, now, swaps, remade, redo);
					continue;
				}
				if (onComposite != null) {
					if (!jsPromoted.exists(el)) jsPromotedCount++;
					jsPromoted.set(el, true);
					lift(el, true);
				}
				level = ORDER;
			}
			// (what the paint order's steps hold changed: the next made afresh, nothing of the last one's used; what
			// a paint recorded of it changed: nothing copied from the last paint)
			if (level == ORDER) orderFresh = true;
			if (level == ORDER || level == PAINT) spans.fresh = true;
			if (level == PAINT) {
				if (redo <= PAINT && damage != null) for (b in boxes) damaged(b);
			} else damage = null;
			for (b in boxes) if (b.pseudo == null) swap(b, el, old, now, swaps, level == LAYOUT);
			redo = regenerated(el, now, swaps, remade, redo);
			if (level > redo) redo = level;
		}
		if (patched.length > 0) {
			var o = @:bypassAccessor order;
			if (redo == NOTHING && remade.length == 0 && o != null) {
				for (b in patched) o.patch(b);
				composited++;
				if (onComposite != null && onComposite(o, patched)) {
					if (swaps.keys().hasNext()) fonts.inlines.restyled();
					return NOTHING;
				}
			} else if (redo == PAINT && remade.length == 0 && o != null && !orderFresh) {
				for (b in patched) o.patch(b);
				spans.fresh = true;
				damage = null;
				if (swaps.keys().hasNext()) fonts.inlines.restyled();
				return PAINT;
			}
			orderFresh = true;
			spans.fresh = true;
			damage = null;
			if (redo < ORDER) redo = ORDER;
		}
		redo = rebuild(remade, redo);
		// (styles swapped: the font sets' lookups by style made older, or they keep the old styles)
		if (swaps.keys().hasNext()) fonts.inlines.restyled();
		return redo;
	}

	// (the boxes of el's style: its own; display: contents has none, but its texts' have it: a button's, in its shadow tree's slot)
	function styledBy(el:Element, now:BoxStyle):Array<Box> {
		var out = boxesOf(el);
		if (!now.contents) return out;
		out = out.copy();
		Slots.eachFlatChild(el, c -> if (c.nodeType == Node.TEXT_NODE || c.nodeType == Node.CDATA_SECTION_NODE) for (b in boxesOf(c)) out.push(b));
		return out;
	}

	// (one whose style attribute alone changed, under a parent of other inherited values: cascaded, not its old style patched)
	function slowly(el:Element, c:DocumentChanges) {
		c.other(el);
		styles.drop(el);
	}

	// (elements by how deep they are in the flat tree)
	static function byDepth(els:Array<Element>):Array<Array<Element>> {
		var rows:Array<Array<Element>> = [], last:Null<Node> = null, at = 0;
		for (el in els) {
			var p:Null<Node> = Slots.flatParent(el);
			if (p == null || p != last) {
				last = p;
				at = 0;
				while (p != null) {
					at++;
					p = Slots.flatParent(p);
				}
			}
			while (rows.length <= at) rows.push([]);
			rows[at].push(el);
		}
		return rows;
	}

	inline function touched(svg:Element)
		svgEpochs.set(svg, (svgEpochs.get(svg) ?? 0) + 1);

	// (el's boxes composited (Box.COMPOSITED) or not: whether any changed)
	function lift(el:Element, on:Bool):Bool {
		if (!on && liftedCount == 0) return false;
		var changed = false;
		for (b in boxesOf(el)) if (b.pseudo == null && (b.flags & Box.COMPOSITED != 0) != on) {
			b.flags ^= Box.COMPOSITED;
			if (on) liftedCount++ else if (liftedCount > 0) liftedCount--;
			changed = true;
		}
		return changed;
	}

	// The compositor's path (a transition's tick): el shown in now, only its
	// opacity and transforms moved, its boxes composited (Box.COMPOSITED,
	// DocumentMotion.promoted): their styles swapped and their layers patched
	// in the paint order in place (PaintOrder.patch), nothing styled, laid
	// out or ordered again, the next paint copying what it can of the last
	// (PaintSpans). False where it can't be (no order yet, a box of it not
	// composited): restyleLater then.
	public function composite(el:Element, now:BoxStyle):Bool {
		var o = @:bypassAccessor order;
		if (o == null || styles == null) return false;
		var boxes = [for (b in boxesOf(el)) if (b.pseudo == null) b];
		if (boxes.length == 0) return false;
		for (b in boxes) if (b.flags & Box.COMPOSITED == 0) return false;
		var swaps = new ObjectMap<BoxStyle, BoxStyle>();
		for (b in boxes) swap(b, el, b.style, now, swaps, false);
		for (b in boxes) o.patch(b);
		fonts.inlines.restyled();
		composited++;
		// (its layers held by the host: drawn moved, nothing recorded again; else where the layer was and is now:
		// all of it painted again)
		if (onComposite != null && onComposite(o, boxes)) return true;
		damage = null;
		if (onChange != null) onChange(true);
		return true;
	}

	// the host told of a compositor update (composite): the order patched and the boxes whose layers moved; true:
	// it draws them moved itself (Page's held layers), else they are painted again (onChange)
	public var onComposite:Null<(PaintOrder, Array<Box>) -> Bool> = null;

	// how many compositor updates were made (composite): a check's
	public var composited(default, null) = 0;

	// (boxes of another kind, or of changed children: the nearest block around them that can be made again from its
	// styles, or the tree; one past where a tree made in part stopped made as it is then)
	function rebuild(els:Array<Element>, redo:Int):Int {
		var again = new ObjectMap<Element, Bool>();
		function within(el:Element):Bool {
			var e:Null<Element> = el;
			while (e != null) {
				if (again.exists(e)) return true;
				e = Node.shadows == null ? e.parentElement : Slots.flatParentElement(e);
			}
			return false;
		}
		for (k => el in els) {
			if (k > 0 && within(el)) continue;
			if (redo == TREE) break;
			if (tree != null && tree.ahead(el)) continue;
			// (in what shows nothing, <head>'s <title> say: nothing to make again)
			if (boxesOf(el).length == 0 && displayNone(el)) continue;
			// (it, else the nearest block around it that can be: a list item's marker counts on its list, say; one
			// in what was made again already is)
			var e:Null<Element> = el, done = false;
			while (e != null && !done) {
				var eBoxes = boxesOf(e);
				var eBox:Null<Box> = null;
				var eCount = 0;
				for (b in eBoxes) if (b.pseudo == null) {
					eBox = b;
					eCount++;
				}
				if (eCount > 0 && !attached(eBox)) done = true;
				else if (eCount == 1 && eBox.parent != null && (e == el || eBox.kind == Block || eBox.kind == Container) && !flows(e, eBox)) {
					var p = eBox.parent, made = tree.rebuild(e, eBox);
					if (made != null) {
						stale(p);
						owned(e, made, eBox, false);
						tailOf = null;
						for (b in made) if (b.style.position == "sticky") sticky = true;
						again.set(e, true);
						done = true;
					}
				}
				e = Node.shadows == null ? e.parentElement : Slots.flatParentElement(e);
			}
			redo = done ? (redo > LAYOUT ? redo : LAYOUT) : TREE;
		}
		return redo;
	}

	// (whether el goes in the flow, or out of it, beside inline content: its parent's children arranged again)
	function flows(el:Element, b:Box):Bool {
		var s = styles.style(el), out = b.floating || b.absolute;
		if (!s.none && out == (s.floating || s.absolute)) return false;
		var p = b.parent, k = p.first;
		if (wraps(p)) return true;
		while (k != null) {
			if (wraps(k) || !k.blockLevel && !k.floating && !k.absolute) return true;
			k = k.next;
		}
		return false;
	}

	// (the boxes of el and what is in it, made again: those of its nodes)
	function owned(el:Element, made:Array<Box>, ?oldBox:Null<Box>, fresh = false) {
		if (owners == null) return;
		if (!fresh) {
			if (oldBox != null) {
				var oldStack = [oldBox];
				while (oldStack.length > 0) {
					var b = oldStack.pop();
					var n = BoxTree.nodeOf(b);
					if (n != null) owners.remove(n);
					var c = b.first;
					while (c != null) {
						oldStack.push(c);
						c = c.next;
					}
				}
			} else {
				var stack:Array<Node> = [el];
				while (stack.length > 0) {
					var n = stack.pop();
					if (n.boxed) owners.remove(n);
					if (Node.shadows == null) {
						var c = n.firstChild;
						while (c != null) {
							stack.push(c);
							c = c.nextSibling;
						}
					} else {
						Slots.eachFlatChild(n, c -> stack.push(c));
					}
				}
			}
		}
		var boxes = made.copy();
		while (boxes.length > 0) {
			var b = boxes.pop();
			var n = BoxTree.nodeOf(b);
			if (n != null) {
				var list = owners.get(n);
				if (list == null) {
					owners.set(n, list = []);
					n.boxed = true;
				}
				list.push(b);
			}
			var c = b.first;
			while (c != null) {
				boxes.push(c);
				c = c.next;
			}
		}
	}

	// (in the tree, not in a part of it made again)
	function attached(b:Box):Bool {
		while (b.parent != null) b = b.parent;
		return b == tree.root;
	}

	// (an element's boxes and what they hold of it, its text runs and anonymous
	// boxes, given its new style; laid out again: their caches and their
	// ancestors' let go)
	function swap(b:Box, el:Element, old:BoxStyle, now:BoxStyle, swaps:ObjectMap<BoxStyle, BoxStyle>, relayout:Bool, quiet = false) {
		if (styles.same(b.style, old)) {
			// (one swap a style shared by many boxes, but where it went to another for another element: a
			// container query's, read at another container's size)
			var s = swaps.get(b.style);
			if (s == null || s.css != now.css) swaps.set(b.style, s = styles.restyled(b.style, now));
			if (s.transformed != b.style.transformed) transformEpoch++;
			b.restyle(s);
			// (the lines it is in keep its old inline style: built again)
			var p:Null<Box> = quiet ? null : b;
			while (p != null) {
				p.inlineCache = null;
				p = p.parent;
			}
			if (relayout) stale(b);
		}
		var c = b.first;
		while (c != null) {
			if ((c.pseudo == null || c.pseudo == b.pseudo) && (BoxTree.nodeOf(c) == null || BoxTree.nodeOf(c) == el || BoxTree.nodeOf(c).nodeType != Node.ELEMENT_NODE)) swap(c, el, old, now, swaps, relayout, quiet);
			c = c.next;
		}
	}

	// Re-apply @font-face font bytes after async font loads without re-parsing CSS sheets or rebuilding BoxTree.
	public function reloadFonts():Void {
		if (styles == null) return;
		styles.prepare(fonts, options.theme, fontLoad());
		fragments.clear();
		placedRuns.clear();
		Box.forgetFragments();
		layoutEpoch++;
		root = -1;
		order = null;
		orderDue = false;
		spareOrder = null;
		spans.fresh = spans.stale = true;
		placed = null;
		boxTexts = null;
		tailOf = null;
		movers.clear();
		moversOf = null;
		sticks.clear();
		if (tree != null) staleTree(tree.root);
		relayout = true;
	}

	static function staleTree(b:Null<Box>) {
		if (b == null) return;
		b.uncache();
		b.inlineCache = null;
		b.cacheWidth = b.minContent = b.maxContent = b.contentMin = b.contentMax = Math.NaN;
		var c = b.first;
		while (c != null) {
			staleTree(c);
			c = c.next;
		}
	}

	// (a box and its ancestors laid out again)
	static function stale(b:Null<Box>) {
		while (b != null) {
			b.uncache();
			b.inlineCache = null;
			b.cacheWidth = b.minContent = b.maxContent = b.contentMin = b.contentMax = Math.NaN;
			b = b.parent;
		}
	}

	// (a box's fragment from its layout cache (cacheFragment or cacheMore) if attached to this layout's root; -1: not found)
	@:allow(helder.engine.ui.PageHost)
	function cachedFragment(b:Box):Int {
		var r = root;
		if (r < 0) return -1;
		var f = b.cacheFragment;
		if (f >= 0 && f < fragments.count && fragments.box(f) == b && fragments.kind(f) == Fragments.BOX) {
			var cur = f, up = f;
			while (cur >= 0) {
				up = cur;
				cur = fragments.parent(cur);
			}
			if (up == r) return f;
		}
		var m = b.cacheMore;
		if (m != null) {
			var k = 4;
			while (k < m.length) {
				var mf = Std.int(m[k]);
				if (mf >= 0 && mf < fragments.count && fragments.box(mf) == b && fragments.kind(mf) == Fragments.BOX) {
					var cur = mf, up = mf;
					while (cur >= 0) {
						up = cur;
						cur = fragments.parent(cur);
					}
					if (up == r) return mf;
				}
				k += 5;
			}
		}
		return -1;
	}

	// A box's fragment in this layout (its first, in the fragments' tree
	// order: a box broken across lines has several); -1: none. (Fragments of
	// layouts before, kept for the cache, are not this one's.)
	public function fragmentOf(b:Box):Int {
		if (placed == null) {
			var cf = cachedFragment(b);
			if (cf >= 0) return cf;
			var m = new ObjectMap<Box, Int>();
			if (root >= 0) {
				// (in tree order: a fragment, then its children, then its next sibling)
				var stack = [root];
				while (stack.length > 0) {
					var id = stack.pop();
					var box = fragments.box(id);
					if (box != null && !m.exists(box)) m.set(box, id);
					if (id != root && fragments.next(id) >= 0) stack.push(fragments.next(id));
					if (fragments.first(id) >= 0) stack.push(fragments.first(id));
				}
			}
			placed = m;
		}
		return placed.get(b) ?? -1;
	}

	// A node's boxes: an element's (its parts, its pseudo-elements'), a text's runs.
	public function boxesOf(n:Node):Array<Box> {
		if (owners == null) {
			var m = new ObjectMap<Node, Array<Box>>();
			if (tree != null && tree.root != null) {
				var stack = [tree.root];
				while (stack.length > 0) {
					var b = stack.pop();
					var n = BoxTree.nodeOf(b);
					if (n != null) {
						var list = m.get(n);
						if (list == null) {
							m.set(n, list = []);
							n.boxed = true;
						}
						list.push(b);
					}
					var c = b.first;
					while (c != null) {
						stack.push(c);
						c = c.next;
					}
				}
			}
			owners = m;
		}
		// (in what is not made yet, past where the making stopped: the rest made; a node that has no boxes, none)
		var own = n.boxed ? owners.get(n) : null;
		if (own == null && tree != null && tree.ahead(n)) {
			complete();
			return boxesOf(n);
		}
		return own ?? [];
	}

	// Paints on p: all of it, or (area: x0, y0, x1, y1) what is seen of it
	// alone, as a window's view of a long document (the canvas's background
	// over that area, under everything).
	//
	// Into layers (held: a window's): what scope's scroller holds alone (0:
	// the document), unscrolled; each scroller met in it handed to held, its
	// clip entered, in place of its content.
	public function paint(p:Painter, ?area:Array<Float>, scope = 0, ?held:Int->Void) {
		if (scope == 0) p.clear(options.background ?? 0xFFFFFFFF);
		// (a root without a box, display: none: its background the canvas's still, as Chromium paints it)
		if (tree != null && tree.root == null && styles != null && document.documentElement != null) {
			var s = styles.style(document.documentElement);
			var all = area == null ? [0.0, 0.0, p.width * 1.0, p.height * 1.0] : [area[0], area[1], area[2] - area[0], area[3] - area[1]];
			Backgrounds.paint(p, s, 0, 0, all[2], all[3], images(), all, false, false, false, false, svg);
		}
		if (order == null) return;
		if (scope == 0) fragments.painting();
		var bp = new BoxPainter(fragments, order, images(), svg);
		bp.svgEpoch = changes != null ? svgEpoch : -1;
		bp.svgEpochs = changes != null ? svgEpochs : null;
		bp.styleOf = styles == null ? null : styles.style;
		if (area != null) {
			if (scope == 0) placedRuns.next();
			bp.placedRuns = placedRuns;
		}
		if (held != null) {
			bp.held = held;
			bp.scope = scope;
			bp.area = area;
			bp.propagate = scope == 0;
			if (scope == 0 && area != null) bp.canvasArea = [area[0], area[1], area[2] - area[0], area[3] - area[1]];
			spans.fresh = spans.stale = true;
			bp.paint(p);
			return;
		}
		bp.scrolls = scrolls;
		bp.moved = moves == null ? null : moverMove;
		if (area != null) {
			bp.spans = spans;
			bp.area = area;
			bp.canvasArea = [area[0], area[1], area[2] - area[0], area[3] - area[1]];
		}
		bp.paint(p);
	}

	// What is at (x, y): its box and the offset there (BoxTexts' position), as HitTest finds it.
	public function hitBox(x:Float, y:Float):Null<BoxPosition>
		return order == null ? null : HitTest.at(fragments, order, x, y, scrolls, moves == null ? null : moverMove);

	// What is at (x, y): a text node and the offset there, or an element (offset -1).
	public function hit(x:Float, y:Float):Null<{node:Node, offset:Int}> {
		var p = hitBox(x, y);
		return p == null ? null : domOf(p);
	}

	// A box position as the document has it: a text box's its text node's (the box's text a slice of it from
	// its offset); an atomic's its element's 0 or 1; else the nearest element's (offset -1), a text's parent's
	public function domOf(p:BoxPosition):Null<{node:Node, offset:Int}> {
		var n = BoxTree.nodeOf(p.box);
		if (n != null && p.box.kind == Text && n.nodeType == Node.TEXT_NODE) return {node: n, offset: p.box.offset + p.offset};
		if (n != null && p.offset >= 0 && p.box.pseudo == null && n.nodeType == Node.ELEMENT_NODE) return {node: n, offset: p.offset};
		var b:Null<Box> = p.box;
		while (b != null && BoxTree.nodeOf(b) == null) b = b.parent;
		if (b == null) return null;
		var e = BoxTree.nodeOf(b);
		return {node: e.nodeType == Node.TEXT_NODE ? e.parentNode : e, offset: -1};
	}

	// A DOM position as a box position: in a text node, the run of it holding the offset (a ::first-letter's
	// or the rest's); an element's, its first box's; null: no box has it
	public function boxOf(node:Node, offset:Int):Null<BoxPosition> {
		var boxes = boxesOf(node);
		if (boxes.length == 0) return null;
		if (node.nodeType != Node.TEXT_NODE) return {box: boxes[0], offset: offset};
		var last = boxes[0];
		for (b in boxes) {
			if (b.kind != Text) continue;
			last = b;
			if (offset < b.offset + b.text.length) return {box: b, offset: Std.int(Math.max(0, offset - b.offset))};
		}
		return {box: last, offset: offset - last.offset};
	}

	// a scroller fragment's size inside its borders and its content's extent
	// (its children's margin boxes' far edges, and its padding's at the end):
	// width, height, extent's width, height
	public function range(id:Int):Array<Float> {
		var m = fragments.box(id).style.model();
		var cw = fragments.width(id) - m.border[1] - m.border[3], ch = fragments.height(id) - m.border[0] - m.border[2];
		var ew = 0.0, eh = 0.0, c = fragments.first(id);
		while (c >= 0) {
			ew = Math.max(ew, fragments.x(c) + fragments.width(c));
			eh = Math.max(eh, fragments.y(c) + fragments.height(c));
			c = fragments.next(c);
		}
		eh += helder.engine.ui.box.Len.Lens.resolve(m.padding[2], cw, 0) - m.border[0];
		ew -= m.border[3];
		return [cw, ch, ew, eh];
	}

	// what paint-level restyles changed since taken (takeDamage): rectangles
	// x0, y0, x1, y1 in the document's coordinates, each a box's fragment and
	// what it holds, widened by what it paints past them; null: unknown, all
	public var damage(default, null):Null<Array<Float>> = [];

	public function takeDamage():Null<Array<Float>> {
		var d = damage;
		damage = [];
		return d;
	}

	function damaged(b:Box) {
		var d = damage;
		if (d == null) return;
		if (d.length >= 64) {
			damage = null;
			return;
		}
		var id = kept(b);
		if (id < 0 && (b.kind == Block || b.kind == Container)) id = fragmentOf(b);
		if (b.kind != Block && b.kind != Container && b.kind != BlockReplaced && b.kind != InlineReplaced) id = -1;
		if (id < 0 || b.pseudo != null) {
			damage = null;
			return;
		}
		var a = fragments.absolute(id), r = [a.x, a.y, a.x + fragments.width(id), a.y + fragments.height(id)];
		function inside(f:Int, x:Float, y:Float) {
			var c = fragments.first(f);
			while (c >= 0) {
				var cx = x + fragments.x(c), cy = y + fragments.y(c);
				r[0] = Math.min(r[0], cx);
				r[1] = Math.min(r[1], cy);
				r[2] = Math.max(r[2], cx + fragments.width(c));
				r[3] = Math.max(r[3], cy + fragments.height(c));
				inside(c, cx, cy);
				c = fragments.next(c);
			}
		}
		inside(id, a.x, a.y);
		var reach = @:privateAccess BoxPainter.reach(b.style) + 2;
		for (v in [r[0] - reach, r[1] - reach, r[2] + reach, r[3] + reach])
			d.push(v);
	}

	// a scroller state's key in scrolls (BoxPainter.held's)
	public function scrollKey(state:Int):{}
		return Box.scrollKey(fragments.box(order.layerFragment[state]));

	// Scroll containers' offsets (x, y) by their element: what paint and hit testing move their content by.
	public final scrolls = new ObjectMap<{}, Array<Float>>();

	// The viewport's offsets (x, y): what a fixed box, a sticky one in no scroll container, is moved by (its page's).
	public final viewport = [0.0, 0.0];

	// The fixed or sticky box a paint order state paints (PaintOrder.MOVER), as the compositor moves it too; null:
	// not one.
	public function mover(state:Int):Null<Mover>
		return moverOf == null ? null : moverOf(this, state);

	// (fixed and sticky boxes held as the page scrolls: linked where a program can have one, useMovers)
	static var moverOf:Null<(DocumentView, Int) -> Null<Mover>> = null;
	static var moves:Null<(DocumentView, Int) -> Array<Float>> = null;

	// Fixed and sticky boxes held as their scroller scrolls (Mover), linked where a program can have one: the
	// open world, a sheet or a style with position: fixed or sticky.
	@:world.links("fixed and sticky boxes held as they scroll")
	public static function useMovers() {
		moverOf = (v, st) -> v.makeMover(st);
		moves = (v, st) -> v.moverMoveNow(st);
	}

	function makeMover(state:Int):Null<Mover> {
		var o = order;
		if (o == null || o.kinds[state] != PaintOrder.MOVER) return null;
		if (moversOf != o) {
			moversOf = o;
			movers.clear();
		}
		var m = movers.get(state);
		if (m != null) return m;
		var b = fragments.box(o.layerFragment[state]), k = sticks.get(b);
		m = b.style.position == "fixed" ? Mover.anchored() : k != null ? Mover.sticky(k.data, k.port) : null;
		if (m != null) movers.set(state, m);
		return m;
	}

	// a mover state's move now: its scroller's offsets now (the viewport's, a scroll container's)
	public function moverMove(state:Int):Array<Float>
		return moves == null ? [0.0, 0.0] : moves(this, state);

	function moverMoveNow(state:Int):Array<Float> {
		var m = mover(state), out = [0.0, 0.0];
		if (m == null) return out;
		var o = m.scroller == null ? viewport : scrolls.get(m.scroller) ?? [0.0, 0.0];
		m.offset(o[0], o[1], out);
		return out;
	}

	// a mover state's key, the same from one paint order to the next while its element is: its layer's
	public function moverKey(state:Int):{} {
		var b = Box.scrollKey(fragments.box(order.layerFragment[state]));
		var k = moverKeys.get(b);
		if (k == null) moverKeys.set(b, k = {});
		return k;
	}

	// (what Sticky kept of each sticky box: what moves it; the movers of an order, by state; their layers' keys)
	final sticks = new ObjectMap<Box, {data:Array<Float>, port:Null<Box>}>();
	final movers = new Map<Int, Mover>();
	var moversOf:Null<PaintOrder> = null;
	final moverKeys = new ObjectMap<{}, {}>();

	// The innermost scroll container at (x, y) that can scroll by dx, dy
	// (within its content's extent): its box, its offset and how far it
	// scrolls; null: none can.
	public function scrollerAt(x:Float, y:Float, dx:Float, dy:Float):Null<{box:Box, x:Float, y:Float, maxX:Float, maxY:Float}> {
		var h = hitBox(x, y);
		var b = h == null ? null : h.box;
		while (b != null) {
			if (b.pseudo == null && b.style.scrolls && b.parent != null && b.parent.parent != null) {
				var id = fragmentOf(b);
				if (id >= 0) {
					var r = range(id), o = scrolls.get(Box.scrollKey(b)) ?? [0.0, 0.0];
					var scrollX = b.style.scrollsOn(true), scrollY = b.style.scrollsOn(false);
					var mx = scrollX ? Math.max(0, r[2] - r[0]) : 0.0;
					var my = scrollY ? Math.max(0, r[3] - r[1]) : 0.0;
					var sx = scrollX ? Math.max(0, Math.min(o[0] + dx, mx)) : o[0];
					var sy = scrollY ? Math.max(0, Math.min(o[1] + dy, my)) : o[1];
					if (sx != o[0] || sy != o[1]) return {box: b, x: o[0], y: o[1], maxX: mx, maxY: my};
				}
			}
			b = b.parent;
		}
		return null;
	}

	// The innermost scroll container at (x, y) that can scroll by dx, dy
	// scrolled (within its content's extent): the element; null: none can.
	public function scrollBy(x:Float, y:Float, dx:Float, dy:Float):Null<Element> {
		var s = scrollerAt(x, y, dx, dy);
		if (s == null) return null;
		scrolls.set(Box.scrollKey(s.box), [Math.max(0, Math.min(s.x + dx, s.maxX)), Math.max(0, Math.min(s.y + dy, s.maxY))]);
		return cast BoxTree.nodeOf(s.box);
	}

	// The text of this layout by box position (BoxTexts): made when first asked
	public function texts():BoxTexts
		return boxTexts ??= new BoxTexts(fragments, tree == null || root < 0 ? null : tree.root);

	var boxTexts:Null<BoxTexts> = null;

	// The text position nearest (x, y), as a selection's end follows the
	// pointer (BoxTexts.position), as the document has it; null: no text.
	public function position(x:Float, y:Float):Null<{node:Node, offset:Int}> {
		var p = texts().position(x, y);
		return p == null ? null : domOf(p);
	}

	// The caret at a DOM position (a text node and an offset in it) in the
	// document, its line's height; null: not in any lines. Transforms aside.
	public function caret(node:Node, offset:Int):Null<{x:Float, y:Float, height:Float}> {
		var p = boxOf(node, offset);
		return p == null ? null : texts().caret(p);
	}

	// The rectangles a selection from one DOM position to another covers in
	// the document (BoxTexts.rects). Transforms aside.
	public function selection(from:{node:Node, offset:Int}, to:{node:Node, offset:Int}, top = Math.NEGATIVE_INFINITY,
			bottom = Math.POSITIVE_INFINITY):Array<{x:Float, y:Float, width:Float, height:Float}> {
		var a = boxOf(from.node, from.offset), z = boxOf(to.node, to.offset);
		return a == null || z == null ? [] : texts().rects(a, z, top, bottom);
	}

	// (font-src, where the document has policies: each URL checked once)
	var fontChecks:Null<Map<String, Bool>> = null;

	function fontLoad():Null<String->Null<Bytes>> {
		var load = options.font, fetching = helder.engine.dom.Policies.fetching;
		if (load == null || document.csp == null || fetching == null) return load;
		var checks = fontChecks ??= new Map();
		return url -> {
			var blocked = checks.get(url);
			if (blocked == null) checks.set(url, blocked = fetching(document, null, "font", url));
			blocked ? null : load(url);
		};
	}

	function image(url:String):Null<Bitmap> {
		if (rasters == null) return null;
		var abs = CssUrl.resolve(options.url, url);
		if (loaded.exists(abs)) return loaded.get(abs);
		// (Content Security Policy's img-src, where the document has one)
		var fetching = helder.engine.dom.Policies.fetching;
		if (document.csp != null && fetching != null && fetching(document, null, "image", abs)) {
			loaded.set(abs, null);
			return null;
		}
		var kept = spare?.get(abs);
		if (kept != null) {
			loaded.set(abs, kept);
			return kept;
		}
		if (!StringTools.startsWith(abs, "data:") && StringTools.endsWith(abs.split("#")[0].split("?")[0].toLowerCase(), ".svg")) {
			loaded.set(abs, null);
			return null;
		}
		var b = options.imageLater != null && !StringTools.startsWith(abs, "data:") ? options.imageLater(abs, decoded.bind(abs, _)) : rasters(abs, options);
		loaded.set(abs, b);
		return b;
	}

	// (a canvas element drawn on: its boxes show its pixels, drawn the next frame)
	public function canvasDrawn(el:helder.engine.dom.HTMLCanvasElement, b:Null<Bitmap>) {
		if (tree != null && tree.root != null)
			for (k in boxesOf(el)) {
				if (k.kind != BlockReplaced && k.kind != InlineReplaced) continue;
				if (b != null) k.image = b;
				damaged(k);
			}
		spans.fresh = spans.stale = true;
		if (onChange != null) onChange(true);
	}

	// (an image decoded off the loop's thread: in place of its placeholder in the boxes that show it, a
	// background's read again as it paints; drawn the next frame)
	function decoded(abs:String, b:Null<Bitmap>) {
		var was = loaded.get(abs);
		if (was == null || !ImageDecodes.pending(was)) return;
		loaded.set(abs, b);
		var sized = b == null || b.width != was.width || b.height != was.height, moved = false;
		if (tree != null && tree.root != null) {
			var stack = [tree.root];
			while (stack.length > 0) {
				var k = stack.pop();
				if (k.image == was) {
					k.image = b;
					if (b == null) {
						var n = BoxTree.nodeOf(k);
						if (n != null && n.nodeType == Node.ELEMENT_NODE) {
							var el:Element = cast n;
							if (el.namespaceURI == "http://www.w3.org/1999/xhtml" && el.localName == "video") k.flags |= Box.EMBEDDED_DOCUMENT;
						}
					}
					// (another size than its placeholder's: laid out again)
					if (sized) {
						stale(k);
						moved = true;
					}
					// (where it is: what the layer's tiles hold elsewhere kept)
					damaged(k);
				}
				var c = k.first;
				while (c != null) {
					stack.push(c);
					c = c.next;
				}
			}
		}
		// (laid out at the next layout: many come at once)
		if (moved) relayout = true;
		spans.fresh = spans.stale = true;
		if (onChange != null) onChange(!moved);
	}

	// (an SVG image fetched asynchronously: drop its null cache entry and attach to any <img> boxes showing it)
	public function svgLoaded(abs:String) {
		svgs.remove(abs);
		var v = svg(abs);
		if (v == null) return;
		var any = false;
		if (tree != null && tree.root != null) {
			var stack = [tree.root];
			while (stack.length > 0) {
				var k = stack.pop();
				if ((k.kind == BlockReplaced || k.kind == InlineReplaced) && k.image == null && k.svg == null) {
					var n = BoxTree.nodeOf(k);
					if (n != null && n.nodeType == Node.ELEMENT_NODE) {
						var el:Element = cast n;
						var src = el.localName == "video" ? el.getAttribute("poster") : el.getAttribute("src");
						if (src != null && CssUrl.resolve(options.url, src) == abs) {
							k.svg = v;
							k.flags &= ~Box.EMBEDDED_DOCUMENT;
							stale(k);
							damaged(k);
							any = true;
						}
					}
				}
				var c = k.first;
				while (c != null) {
					stack.push(c);
					c = c.next;
				}
			}
		}
		spans.fresh = spans.stale = true;
		if (onChange != null) onChange(!any);
	}

	// (an SVG image: a data: URL's, or a .svg file read as text)
	function svg(url:String):Null<helder.engine.ui.svg.Svg> {
		if (pictures == null) return null;
		var abs = CssUrl.resolve(options.url, url);
		if (svgs.exists(abs)) return svgs.get(abs);
		var kept = spareSvgs?.get(abs);
		if (kept != null) {
			svgs.set(abs, kept);
			return kept;
		}
		var v = pictures(abs, options);
		svgs.set(abs, v);
		return v;
	}

	// (images read and decoded, SVG images read: linked by what may show one, useImages; else none is)
	static var rasters:Null<(String, DocumentViewOptions) -> Null<Bitmap>> = null;
	// (an <img>'s source chosen: its srcset, sizes and picture, linked with the images)
	static var picker:Null<(Element, Float, Float, Float) -> Null<String>> = null;
	static var pictures:Null<(String, DocumentViewOptions) -> Null<helder.engine.ui.svg.Svg>> = null;

	// Images shown: an <img>'s, a background's (a program that makes no image element and has its styles
	// compiled links no decoder): a data: URL's decoded here, the rest by the host's loader (options.image);
	// SVG images by their text.
	static var imaging:Null<(DocumentView, String) -> Null<Bitmap>> = null;

	// (its images by URL where a program can show one: none else)
	function images():String->Null<Bitmap>
		return imaging == null ? noImage : url -> imaging(this, url);

	static function noImage(_:String):Null<Bitmap>
		return null;

	@:world.links("images")
	public static function useImages() {
		imaging = (v, url) -> v.image(url);
		rasters = (url, options) -> BoxImages.data(url) != null ? BoxImages.raster(url) : options.image == null ? null : try options.image(url) catch (_:Dynamic) null;
		pictures = (url, options) -> BoxImages.svg(url, options.load);
		picker = ImageSource.pick;
		useSvg();
	}

	// SVG drawn: an inline <svg>'s (its document's cascade, no parser) or an
	// SVG image's (useImages, which reads them: XmlParser, a cascade of their own)
	@:world.links("svg")
	public static function useSvg() {
		BoxImages.drawSvg = (v, p, x, y, w, h, c) -> {
			// (on the screen an image, drawn once (SvgImages); a PDF's its paths)
			var u = Std.downcast((p : Dynamic), UiPainter);
			if (u == null || !SvgImages.draw(v, u, x, y, w, h, c)) v.paint(p, x, y, w, h, c);
		};
	}
}

// What eases an element's style from the one it had to the one it is given
// (CSS transitions, CSS animations): the style to show now
interface DocumentMotion {
	function shown(el:Element):Null<BoxStyle>;
	// el's first style, as its boxes are made (an animation it starts with: its values from the first frame)
	function styled(el:Element, now:BoxStyle):BoxStyle;
	function restyled(el:Element, old:BoxStyle, now:BoxStyle):BoxStyle;
	// whether el keeps a layer of its own (its opacity or transform moving): Box.COMPOSITED
	function promoted(el:Element):Bool;
	// (the document laid out again: what a scroll timeline drives)
	function laidOut():Void;
}
