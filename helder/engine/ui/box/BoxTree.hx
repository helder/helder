package helder.engine.ui.box;

import helder.core.Bitmap;
import helder.engine.css.CssCounters;
import helder.engine.css.CssStyles;
import helder.engine.css.CssTerm;
import helder.engine.dom.Document;
import helder.engine.dom.Element;
import helder.engine.dom.Node;
import helder.engine.dom.Slots;
import helder.engine.dom.Text;
import helder.engine.ui.flow.Contexts;

using StringTools;

typedef BoxTreeOptions = {
	// the formatting contexts a program lays out with (Contexts.all(): every
	// one; an app's, DocumentApp: what its sheets can make), the caller's so
	// that a program links only those
	?contexts:Contexts,
	// its counters and generated content (CssCounters; CssNoCounters for an
	// app whose sheets set none, DocumentApp), the caller's as contexts are
	?counters:CssStyles->helder.engine.css.CssCounting,
	// an image by its URL as written (an <img>'s src, content's url()); null: none
	?image:(url:String) -> Null<Bitmap>,
	// an SVG image by its URL as written, where image has none
	?svg:(url:String) -> Null<helder.engine.ui.svg.Svg>,
	// the URL an <img> shows (HTML's source selection: its srcset and sizes, its <picture>'s sources); null: its src
	?pick:Element->Null<String>,
	// for pages (GCPM 3): running elements out of the flow, string-set's values kept
	?paged:Bool,
	// a replaced content's box drawn again, laid out again (DocumentView's)
	?shown:Box->Void,
	?sized:Box->Void,
	// an element's style as its box is made, from the cascade's (an animation's values: DocumentMotion.styled)
	?styled:(Element, BoxStyle) -> BoxStyle,
	// a long document's boxes made a part at a time: about this many first, then more as its layout comes to
	// them (resume); none: all at once
	?budget:Int,
	// optional per-document arena for Box allocation and recycling
	?arena:LayoutArena
}

// The box tree of a document (CSS 2.1 §9.2, Display 3 §2): each element's
// boxes by its display, none and contents skipped, text runs, replaced
// elements, ::before, ::after and ::marker with their content (helder.engine.css's
// CssCounters: strings, attr(), counters in their styles, quotes, images),
// and anonymous boxes: inline-level runs beside
// blocks wrapped in anonymous blocks (white space alone dropped), an
// inline box holding a block split around it (§9.2.1.1).
class BoxTree {
	public final root:Null<Box>;
	// what this slice lays out in another way than its spec says, once each ("flex: ...")
	public final pending:Array<String> = [];
	public var count(default, null) = 0;
	// whether any of its boxes sticks (position: sticky)
	public var sticks(default, null) = false;

	final shown:Null<Box->Void>;
	final sized:Null<Box->Void>;
	final styled:Null<(Element, BoxStyle) -> BoxStyle>;
	final styles:DocumentStyles.BoxStyles;
	final contexts:Contexts;
	final arena:Null<LayoutArena>;
	final image:Null<String->Null<Bitmap>>;
	final svg:Null<String->Null<helder.engine.ui.svg.Svg>>;
	final pick:Null<Element->Null<String>>;
	// (the images a srcset or a picture chose, and what: chosen again at another width or pixel ratio, repick)
	final picked:Array<{box:Box, el:Element, url:Null<String>}> = [];
	// the images loading=lazy left for later: their boxes and URLs (loadLater takes one)
	public final lazy:Array<{box:Box, url:Null<String>}> = [];
	public final counters:helder.engine.css.CssCounting;
	// paged: each running element (its name, its boxes, where it was: a RUNNING holder, null when inline-level)
	public final running:Array<{name:String, box:Box, holder:Null<Box>}> = [];
	// paged: each element's string-set values, evaluated where the walk meets it
	public final strings = new haxe.ds.ObjectMap<Element, Array<{name:String, value:String}>>();
	// paged: the elements with bookmarks (bookmark-level, -label, -state), in document order
	public final bookmarks:Array<{element:Element, bookmark:helder.engine.css.CssCounters.CssBookmark}> = [];
	// each cross-reference's text box (target-counter(), target-counters(), target-text()), resolveTargets' to fill
	public final targets:Array<{box:Box, target:helder.engine.css.CssCounters.CssTarget}> = [];
	final paged:Bool;
	// (a long document's boxes made a part at a time (BoxTreeOptions.budget): the elements past where the making
	// stopped not styled nor made; each plain block around where it stopped holds a placeholder for the rest of
	// its children (Box.UNBUILT, a lazy layout stops before it), innermost first here, resume makes the first.
	// Their counters stay entered meanwhile: what comes after is made in the document's order)
	public final unbuilt:Array<Box> = [];
	final rests = new haxe.ds.ObjectMap<Box, {el:Element, style:BoxStyle, from:Null<Node>}>();
	var budget = -1;
	var stopped = false;
	// (whether the boxes around the element being made are plain blocks, a cut's: a lazy layout goes into each)
	var chain = false;
	var insertAt = 0;
	// (the boxes made first, for a first frame, and those resume makes at a time after)
	public static inline var FIRST = 4000;
	public static inline var STEP = 32000;
	// (each step twice the last, to this: fewer layouts again, a step's making no more than about 100 ms)
	static inline var MOST = 64000;
	var step = STEP;

	// whether its boxes are made in part: placeholders left (unbuilt)
	public var partial(get, never):Bool;

	inline function get_partial():Bool
		return unbuilt.length > 0;

	// (the cascade's styles: CascadeStyles)
	public static function build(doc:Document, styles:CssStyles, ?options:BoxTreeOptions):BoxTree
		return new BoxTree(doc, new CascadeStyles.CascadeBoxStyles(styles), options ?? {});

	public static function of(doc:Document, styles:DocumentStyles.BoxStyles, ?options:BoxTreeOptions):BoxTree
		return new BoxTree(doc, styles, options ?? {});

	// (how many trees were made: a style's cached inline style of an older one made again, BoxInline.of)
	@:allow(helder.engine.ui.box.BoxInline) static var made = 0;

	function new(doc:Document, styles:DocumentStyles.BoxStyles, options:BoxTreeOptions) {
		made++;
		this.styles = styles;
		contexts = options.contexts ?? throw "BoxTree: no formatting contexts (Contexts.all(), or an app's: DocumentApp)";
		arena = options.arena;
		image = options.image;
		svg = options.svg;
		pick = options.pick;
		paged = options.paged ?? false;
		shown = options.shown;
		sized = options.sized;
		styled = options.styled;
		counters = styles.counting(options.counters);
		budget = paged ? -1 : options.budget ?? -1;
		chain = budget >= 0;
		var out = [];
		var el = doc.documentElement;
		if (el != null) generate(el, out);
		root = out.length > 0 ? out[0] : null;
		// (cross-references to what the walk passed; a page counter's: 0 until the pages are known)
		if (!partial) resolve(_ -> 0);
		if (!partial) budget = -1;
	}

	// Makes the first placeholder's boxes, most more of them (the next step's by default), in its place: the rest of its element's children,
	// and where they stop again placeholders of their own; the block they went into (null: none left).
	public function resume(?most:Int):Null<Box> {
		if (unbuilt.length == 0) return null;
		var p = unbuilt.shift(), r = rests.get(p), box = p.parent;
		rests.remove(p);
		insertAt = 0;
		budget = count + (most ?? step);
		if (most == null) step = Std.int(Math.min(step * 2, MOST));
		stopped = false;
		var kids = [];
		contents(r.el, r.style, kids, true, r.from, true);
		p.remove();
		fill(box, orphans(kids, r.style, false), true);
		if (!stopped) counters.exit(r.el);
		if (!partial) {
			budget = -1;
			resolve(_ -> 0);
		}
		return box;
	}

	// Whether n's boxes are not made yet: it is in the document at or after where the making stopped (its earliest
	// rest's first node, in tree order). Others not made have none: display: none's, the head's, a detached node.
	public function ahead(n:Node):Bool {
		if (!partial || !n.isConnected) return false;
		// (in a fixed element made early: made)
		var e:Null<Node> = n;
		while (e != null) {
			if (e.nodeType == Node.ELEMENT_NODE && early.exists(cast e)) return false;
			e = Node.shadows == null ? e.parentNode : Slots.flatParent(e);
		}
		for (p in unbuilt) {
			var from = rests.get(p).from;
			if (from != null) {
				if (Node.shadows == null) return n == from || from.compareDocumentPosition(n) & Node.DOCUMENT_POSITION_FOLLOWING != 0;
				var cmp:Null<Node> = n;
				var fromRoot = from.getRootNode();
				while (cmp != null && cmp.getRootNode() != fromRoot) cmp = Slots.flatParent(cmp);
				return cmp != null && (cmp == from || from.compareDocumentPosition(cmp) & Node.DOCUMENT_POSITION_FOLLOWING != 0);
			}
		}
		return false;
	}

	// The rest of its boxes made.
	public function finish()
		while (resume(1 << 30) != null) {}

	// (a block in a chain of plain ones, its children's boxes made in part: in flow, a block container of its own
	// (not a flex, grid or table one), not a scroller of a set height: one a lazy layout goes into, BlockFlow.cutInto)
	static function plain(b:Box, s:BoxStyle):Bool {
		if (b.kind != Block || b.floating || b.absolute) return false;
		if (!s.scrollContainer) return true;
		var m = s.model();
		return helder.engine.ui.box.Len.Lens.isAuto(m.height) && helder.engine.ui.box.Len.Lens.isAuto(m.maxHeight);
	}

	// (where the making can stop, before n: an element whose boxes start a block in flow, the inline content before
	// it ended there)
	function before(n:Node):Bool {
		if (n.nodeType != Node.ELEMENT_NODE) return false;
		var s = style(cast n);
		return !s.none && !s.contents && s.outer != BoxStyle.INLINE && s.part == 0 && !s.floating && !s.absolute;
	}

	// (the rest of el's children, from from, left to make: a placeholder in out)
	function stop(el:Element, s:BoxStyle, from:Null<Node>, out:Array<Box>) {
		var p = make(Block, s.anonymousChild());
		p.flags |= Box.UNBUILT;
		rests.set(p, {el: el, style: s, from: from});
		unbuilt.insert(insertAt++, p);
		out.push(p);
		// (its fixed children past the stop made now, after it, once a parent: what the viewport holds shows from the
		// first frame (a browser's toolbar, last in a long document), not once the making gets there)
		if (!scanned.exists(el)) {
			scanned.set(el, true);
			var was = budget;
			budget = -1;
			var slotted = Node.shadows == null ? null : Slots.flatSlotNodes(el);
			if (slotted != null) {
				var i = from == null ? slotted.length : slotted.indexOf(from);
				if (i >= 0) while (i < slotted.length) {
					var n = slotted[i++];
					if (n.nodeType == Node.ELEMENT_NODE && style(cast n).position == "fixed") {
						early.set(cast n, true);
						generate(cast n, out);
					}
				}
			} else {
				var n = from;
				while (n != null) {
					if (n.nodeType == Node.ELEMENT_NODE && style(cast n).position == "fixed") {
						early.set(cast n, true);
						generate(cast n, out);
					}
					n = n.nextSibling;
				}
			}
			budget = was;
		}
		stopped = true;
	}

	// (fixed elements made before the rest around them, BoxTree.stop; the parents looked through for them)
	final early = new haxe.ds.ObjectMap<Element, Bool>();
	final scanned = new haxe.ds.ObjectMap<Element, Bool>();

	// An element's boxes made again from its styles (a display, a float,
	// its own or what is in it), in its box old's place: the boxes made
	// (old's parent's children now); null where it can't be: el no
	// longer one box of old's kind (unless old is a block among blocks and
	// they are blocks too, or none), a counter in it not reset in it (its
	// value the document's before it), more than REBUILT elements in it
	// (the whole tree made again then costs little more), on pages.
	public static inline var REBUILT = 20000;

	// (opt-in hooks registered by CascadeBoxStyles so BoxTree stays free of CascadeStyles in closed-world builds)
	@:allow(helder.engine.ui.box.CascadeBoxStyles) static var checkExplicit:Null<DocumentStyles.BoxStyles->Int> = null;
	@:allow(helder.engine.ui.box.CascadeBoxStyles) static var checkCounterFlags:Null<(DocumentStyles.BoxStyles, BoxStyle)->Int> = null;
	@:allow(helder.engine.ui.box.CascadeBoxStyles) static var checkListItem:Null<(DocumentStyles.BoxStyles, Element, BoxStyle)->Bool> = null;
	@:allow(helder.engine.ui.box.CascadeBoxStyles) static var checkExplicitReads:Null<(BoxStyle, Bool, Null<Map<String, Int>>)->Bool> = null;
	@:allow(helder.engine.ui.box.CascadeBoxStyles) static var checkPseudoReads:Null<(BoxStyle, Bool, Null<Map<String, Int>>)->Bool> = null;
	@:allow(helder.engine.ui.box.CascadeBoxStyles) static var otherResets:Null<BoxStyle->Array<String>> = null;
	var inlineCheck = false;
	var checkExplicitNow = false;
	var checkLimit = 0;
	var listResetDepth = 0;
	var explicitResets:Null<Map<String, Int>> = null;
	var checkAborted = false;

	public function rebuild(el:Element, old:Box):Null<Array<Box>> {
		var p = old.parent;
		// (a split block's replacement also changes the inline pieces around it)
		if (paged || p == null || old.splitInlines() != null) return null;
		var ex = checkExplicit != null ? checkExplicit(styles) : -1;
		var fast = ex >= 0;
		if (!fast && counted(el)) return null;
		chain = false;
		var out = [], s = style(el);
		var countBefore = count, lazyBefore = lazy.length, pickedBefore = picked.length;
		if (fast) {
			inlineCheck = true;
			checkExplicitNow = ex == 1;
			checkLimit = REBUILT;
			listResetDepth = 0;
			explicitResets = null;
			checkAborted = false;
		}
		if (!s.none) {
			counters.enter(el);
			boxes(el, s, out);
			counters.exit(el);
		}
		var aborted = checkAborted;
		inlineCheck = false;
		checkExplicitNow = false;
		explicitResets = null;
		checkAborted = false;
		if (aborted) {
			count = countBefore;
			lazy.resize(lazyBefore);
			picked.resize(pickedBefore);
			return null;
		}
		var same = out.length == 1 && out[0].kind == old.kind;
		if (!same && !(among(p) && Lambda.foreach(out, b -> inFlowBlock(b) || outOfFlow(b)))) {
			count = countBefore;
			lazy.resize(lazyBefore);
			picked.resize(pickedBefore);
			return null;
		}
		if (out.length == 0) remove(old) else replace(old, out);
		return out;
	}

	// An element's boxes made and put among its parent's box's, after after
	// (null: first, after a ::before): the boxes made; null where it can't
	// be (the parent's box holds other than blocks, its boxes aren't blocks
	// or out of flow, a counter in it, on pages). known: parents' boxes seen
	// holding blocks alone (a splice's: each looked at once).
	public function insertElement(el:Element, parent:Box, after:Null<Box>, ?known:haxe.ds.ObjectMap<Box, Bool>):Null<Array<Box>> {
		if (paged || !(known != null && known.exists(parent)) && !among(parent)) return null;
		var ex = checkExplicit != null ? checkExplicit(styles) : -1;
		var fast = ex >= 0;
		if (!fast && counted(el)) return null;
		if (known != null) known.set(parent, true);
		chain = false;
		var out = [], s = style(el);
		var countBefore = count, lazyBefore = lazy.length, pickedBefore = picked.length;
		if (fast) {
			inlineCheck = true;
			checkExplicitNow = ex == 1;
			checkLimit = REBUILT;
			listResetDepth = 0;
			explicitResets = null;
			checkAborted = false;
		}
		if (!s.none) {
			counters.enter(el);
			boxes(el, s, out);
			counters.exit(el);
		}
		var aborted = checkAborted;
		inlineCheck = false;
		checkExplicitNow = false;
		explicitResets = null;
		checkAborted = false;
		if (aborted || !Lambda.foreach(out, b -> inFlowBlock(b) || outOfFlow(b))) {
			count = countBefore;
			lazy.resize(lazyBefore);
			picked.resize(pickedBefore);
			return null;
		}
		if (after == null && parent.first != null && parent.first.pseudo == "before") after = parent.first;
		for (b in out) {
			if (after == null) parent.insert(b, parent.first) else parent.insertAfter(b, after);
			after = b;
		}
		return out;
	}

	// (whether b can be removed individually by removeBoxes without rebuilding its parent)
	@:allow(helder.engine.ui.box.DocumentView)
	static function canRemoveBox(b:Box, known:haxe.ds.ObjectMap<Box, Bool>):Bool {
		var p = b.parent;
		if (p == null || !(inFlowBlock(b) || outOfFlow(b))) return false;
		var ok = known.get(p);
		if (ok == null) known.set(p, ok = among(p));
		return ok;
	}

	// Removed nodes' boxes taken out of their parents', each parent's
	// children gone through once: false where they can't be (a parent that
	// holds other than blocks, a box not a block or out of flow), nothing
	// taken out then.
	public function removeBoxes(boxes:Array<Box>):Bool {
		var parents = new haxe.ds.ObjectMap<Box, Bool>(), gone = new haxe.ds.ObjectMap<Box, Bool>();
		for (b in boxes) {
			var p = b.parent;
			if (p == null || !(inFlowBlock(b) || outOfFlow(b))) return false;
			if (!parents.exists(p)) {
				if (!among(p)) return false;
				parents.set(p, true);
			}
			gone.set(b, true);
		}
		for (p in parents.keys()) @:privateAccess {
			var prev:Null<Box> = null, k = p.first;
			while (k != null) {
				var next = k.next;
				if (gone.exists(k)) {
					if (prev == null) p.first = next else prev.next = next;
					k.parent = null;
					k.next = null;
				} else prev = k;
				k = next;
			}
			p.last = prev;
		}
		return true;
	}

	// (a block container's children all blocks or out of flow: none in an anonymous block, none in lines)
	static function among(p:Box):Bool {
		var k = p.first;
		while (k != null) {
			if (!inFlowBlock(k) && !outOfFlow(k)) return false;
			k = k.next;
		}
		return p.kind == Block || p.kind == Container;
	}

	static function remove(old:Box)
		@:privateAccess {
			var p = old.parent;
			var prev:Null<Box> = null, k = p.first;
			while (k != null && k != old) {
				prev = k;
				k = k.next;
			}
			if (prev == null) p.first = old.next else prev.next = old.next;
			if (p.last == old) p.last = prev;
			old.parent = null;
			old.next = null;
		}

	// (a counter el or what is in it reads that isn't reset in it, a list item's too: what generating it
	// alone gets wrong, its value the document's before it)
	inline function counted(el:Element):Bool
		return styles.counted(el, REBUILT);

	// Cross-references' texts, the pages they are on by pageOf: whether one changed.
	public function resolve(pageOf:Element->Int):Bool {
		counters.resolveTargets(pageOf);
		var changed = false;
		for (t in targets) {
			var text = t.target.text ?? "";
			if (t.box.text != text) {
				t.box.text = text;
				changed = true;
			}
		}
		return changed;
	}

	inline function style(el:Element):BoxStyle
		return styled == null ? styles.style(el) : styled(el, styles.style(el));

	function note(what:String)
		if (!pending.contains(what)) pending.push(what);

	function make(kind:BoxKind, s:BoxStyle, ?node:Node, ?pseudo:String):Box {
		count++;
		if (kind != Text && !sticks && s.position == "sticky") sticks = true;
		var b = arena != null ? arena.allocBox(kind, s, node, pseudo) : new Box(kind, s, node, pseudo);
		if (node != null && pseudo == null && node.nodeType == Node.ELEMENT_NODE) facts(b, cast node, s);
		if (b.flags & Box.FRAMESET != 0) b.context = contexts.framesetContext()
		else if (b.container || kind == TableWrapper) b.context = contexts.of(kind == TableWrapper ? BoxStyle.TABLE : s.inner, note);
		return b;
	}

	// A box's element or text node: its source where it is a document's (null: anonymous, or made from code).
	public static inline function nodeOf(b:Box):Null<Node>
		return b.flags & Box.MADE != 0 ? null : cast b.source;

	static final BUTTONS = ["button" => true, "submit" => true, "reset" => true];

	// (what layout and paint need of its element, on the box: its lang, an HTML table part's spans, the body,
	// an svg element)
	static function facts(b:Box, el:Element, s:BoxStyle) {
		var hasAttrs = el.hasAttributes();
		var ns = el.namespaceURI, ln = el.localName;
		if (ns == XHTML && (ln == "button" || (ln == "input" && hasAttrs && BUTTONS.exists((el.getAttribute("type") ?? "").toLowerCase())))) b.flags |= Box.BUTTON;
		if (hasAttrs) {
			var lang = el.getAttribute("lang") ?? el.getAttributeNS(XML, "lang");
			if (lang != null) b.lang = lang;
			var part = s.part;
			if ((part == BoxStyle.CELL || part == BoxStyle.COLUMN || part == BoxStyle.COLUMN_GROUP) && ns == XHTML) {
				b.colSpan = number(el.getAttribute("colspan"));
				b.rowSpan = number(el.getAttribute("rowspan"));
				b.span = number(el.getAttribute("span"));
			}
		}
		if (ln == "body") b.flags |= Box.BODY;
		if (ns == SVG) b.flags |= Box.INLINE_SVG;
		if (ns == XHTML && (ln == "iframe" || ln == "frame")) b.flags |= Box.EMBEDDED_DOCUMENT;
		if (ns == XHTML && ln == "frameset") b.flags |= Box.FRAMESET;
		// (a canvas: its bitmap, transparent with nothing drawn on it, its width and height attributes' size, 300 by 150
		// by default, HTML's)
		if (ns == XHTML && ln == "canvas") {
			// (its 2D context's pixels where one draws on it)
			var drawn = Std.downcast(el, helder.engine.dom.HTMLCanvasElement)?.bitmap();
			var w = hasAttrs ? number(el.getAttribute("width")) : -1, h = hasAttrs ? number(el.getAttribute("height")) : -1;
			b.image = drawn ?? new Bitmap(w < 0 ? 300 : w, h < 0 ? 150 : h);
		}
	}

	// (an HTML integer attribute, -1 where it is none or isn't one)
	static function number(v:Null<String>):Int {
		if (v == null) return -1;
		var n = Std.parseInt(StringTools.trim(v));
		return n == null ? -1 : n;
	}

	static inline var XML = "http://www.w3.org/XML/1998/namespace";
	static inline var XHTML = "http://www.w3.org/1999/xhtml";

	// ---- elements

	// (its boxes, its counters entered before and left after: helder.engine.css's CssCounters, in tree order)
	function generate(el:Element, out:Array<Box>) {
		if (checkAborted) return;
		var s = style(el);
		if (s.none) return;
		counters.enter(el);
		if (paged) {
			var set = counters.strings(el);
			if (set.length > 0) strings.set(el, set);
			var mark = counters.bookmark(el);
			if (mark != null) bookmarks.push({element: el, bookmark: mark});
		}
		// (a running element: its boxes kept apart for the margin boxes, a holder where it was when block-level)
		var name = paged ? styles.running(el) : null;
		if (name != null) {
			var kids = [];
			boxes(el, s, kids);
			var holder = s.outer == BoxStyle.INLINE ? null : make(Block, s.anonymousChild(), el);
			if (holder != null) {
				holder.flags |= Box.RUNNING;
				out.push(holder);
			}
			for (k in kids) running.push({name: name, box: k, holder: holder});
		} else
			boxes(el, s, out);
		// (stopped in it: its counters left entered, its rest's to leave)
		if (!stopped) counters.exit(el);
	}

	function boxes(el:Element, s:BoxStyle, out:Array<Box>) {
		var didReset = false;
		var ownResets:Null<Array<String>> = null;
		if (inlineCheck) {
			if (checkAborted || --checkLimit <= 0) {
				checkAborted = true;
				return;
			}
			var flags = checkCounterFlags(styles, s);
			if ((flags & 1) != 0) {
				didReset = true;
				listResetDepth++;
			}
			if (checkExplicitNow && (flags & 2) != 0) {
				ownResets = otherResets(s);
				var rm = explicitResets ??= new Map<String, Int>();
				for (n in ownResets) rm.set(n, (rm.get(n) ?? 0) + 1);
			}
			if ((listResetDepth == 0 && s.listItem && checkListItem(styles, el, s))
				|| (checkExplicitNow && (flags & 4) != 0 && checkExplicitReads(s, listResetDepth > 0, explicitResets))) {
				checkAborted = true;
				if (didReset) listResetDepth--;
				if (ownResets != null) for (n in ownResets) explicitResets.set(n, explicitResets.get(n) - 1);
				return;
			}
		}
		boxesInner(el, s, out);
		if (didReset) listResetDepth--;
		if (ownResets != null) for (n in ownResets) explicitResets.set(n, explicitResets.get(n) - 1);
	}

	function boxesInner(el:Element, s:BoxStyle, out:Array<Box>) {
		if (s.contents) {
			var from = out.length;
			contents(el, s, out);
			// (its lang on the boxes it leaves to its parent: they are its content's)
			var lang = el.getAttribute("lang") ?? el.getAttributeNS(XML, "lang");
			if (lang != null) for (k in from...out.length) if (out[k].lang == null) out[k].lang = lang;
			return;
		}
		var kind = kindOf(el, s);
		switch kind {
			case Break:
				out.push(make(Break, s, el));
			case InlineReplaced | BlockReplaced:
				var b = make(kind, s, el), c = ReplacedContent.of(el);
				if (el.namespaceURI == XHTML && el.localName == "video" && DocumentView.mediaAttach != null) {
					var posterUrl = chosen(b, el);
					if (posterUrl != null) source(b, posterUrl);
					var attached = DocumentView.mediaAttach(el, b);
					if (attached != null) c = attached;
				}
				if (c == null && el.namespaceURI == XHTML && (el.localName == "iframe" || el.localName == "frame") && DocumentView.iframeAttach != null) {
					var attached = DocumentView.iframeAttach(el);
					if (attached != null) c = attached;
				}
				if (c != null) {
					b.content = c;
					c.shown = shown == null ? null : () -> shown(b);
					c.sized = sized == null ? null : () -> sized(b);
					out.push(b);
					return;
				}
				if (el.namespaceURI == SVG) b.svg = styles.svg(el)
				// (a canvas's pixels its own: no source loaded over them)
				else if (b.flags & Box.EMBEDDED_DOCUMENT == 0 && !(el.localName == "canvas" && el.namespaceURI == XHTML)) {
					var url = chosen(b, el);
					// (loading=lazy on a screen: its box laid out empty (its width and height attributes' size) till
					// it nears the viewport, DocumentView.near; on pages every one)
					var loading = el.localName == "img" && !paged ? el.getAttribute("loading") : null;
					if (loading != null && loading.toLowerCase() == "lazy") lazy.push({box: b, url: url}) else source(b, url);
				}
				if (b.image == null && b.svg == null && el.localName == "video" && el.namespaceURI == XHTML)
					b.flags |= Box.EMBEDDED_DOCUMENT;
				if (b.image == null && b.svg == null && el.localName == "object") {
					contents(el, s, out);
					return;
				}
				out.push(b);
			case Inline:
				var kids = [];
				var mark = s.listItem ? marker(el, s) : null;
				if (mark != null) kids.push(mark);
				contents(el, s, kids);
				split(el, s, orphans(kids, s, true), out);
			case Container if (el.namespaceURI == XHTML && el.localName == "frameset"):
				var b = make(Container, s, el);
				var n = el.firstChild;
				while (n != null) {
					if (n.nodeType == Node.ELEMENT_NODE) {
						var child:Element = cast n;
						if (child.namespaceURI == XHTML && (child.localName == "frame" || child.localName == "frameset")) {
							var kids = [];
							generate(child, kids);
							for (k in kids) b.append(k);
						}
					}
					n = n.nextSibling;
				}
				out.push(b);
			case Container if (s.inner == BoxStyle.TABLE):
				var kids = [];
				contents(el, s, kids);
				out.push(table(s, el, kids));
			case Container if (s.inner == BoxStyle.TABLE_PART):
				var b = make(Container, s, el);
				var kids = [];
				contents(el, s, kids);
				part(b, kids);
				out.push(b);
			case _:
				var b = make(kind, s, el);
				var kids = [];
				var marker = s.listItem ? marker(el, s) : null;
				if (marker != null && marker.flags & Box.OUTSIDE == 0) kids.push(marker);
				contents(el, s, kids, chain && plain(b, s));
				fill(b, orphans(kids, s, false));
				firstLetter(el, b);
				if (marker != null && marker.flags & Box.OUTSIDE != 0) placeOutside(b, marker);
				out.push(b);
		}
	}

	function kindOf(el:Element, s:BoxStyle):BoxKind {
		var html = el.namespaceURI == "http://www.w3.org/1999/xhtml";
		var inlineLevel = s.outer == BoxStyle.INLINE;
		if (ReplacedContent.of(el) != null) return inlineLevel ? InlineReplaced : BlockReplaced;
		if (html) switch el.localName {
			case "br": return Break;
			case "frameset": return Container;
			case "img" | "iframe" | "frame" | "canvas" | "video": return inlineLevel ? InlineReplaced : BlockReplaced;
			case "select" if (!el.hasAttribute("multiple") && (Std.parseInt(el.getAttribute("size") ?? "") ?? 1) <= 1):
				return inlineLevel ? InlineReplaced : BlockReplaced;
			case "object" if (el.hasAttribute("data") && (load(el.getAttribute("data")) != null || vector(el.getAttribute("data")) != null)):
				return inlineLevel ? InlineReplaced : BlockReplaced;
			case _:
		}
		// (an svg element in HTML, outermost: a replaced element, SVG 2 §5.1)
		if (el.namespaceURI == SVG && el.localName == "svg") {
			var pe = Node.shadows == null ? el.parentElement : Slots.flatParentElement(el);
			if (pe == null || pe.namespaceURI != SVG) return inlineLevel ? InlineReplaced : BlockReplaced;
		}
		return switch s.inner {
			case BoxStyle.TABLE | BoxStyle.FLEX | BoxStyle.GRID | BoxStyle.TABLE_PART: Container;
			case BoxStyle.FLOW_ROOT if (inlineLevel): InlineBlock;
			case _ if (inlineLevel): Inline;
			case _: Block;
		}
	}

	// el's children's boxes, ::before and ::after around them; plain: el's a block in a chain of plain ones, which
	// can stop past the budget (a placeholder for the rest); resuming: from from on, its ::before made
	function contents(el:Element, s:BoxStyle, out:Array<Box>, plain = false, ?from:Node, resuming = false) {
		if (!resuming) {
			pseudo(el, "before", out);
			if (checkAborted) return;
		}
		var slotted = Node.shadows == null ? null : Slots.flatSlotNodes(el);
		if (slotted != null) {
			var i = 0;
			if (resuming) {
				if (from == null) i = slotted.length else {
					i = slotted.indexOf(from);
					if (i < 0) i = slotted.length;
				}
			}
			while (i < slotted.length) {
				var n = slotted[i++];
				if (plain && budget >= 0 && count >= budget && before(n)) {
					stop(el, s, n, out);
					return;
				}
				chain = plain;
				switch n.nodeType {
					case Node.ELEMENT_NODE if (early.exists(cast n)):
					case Node.ELEMENT_NODE:
						generate(cast n, out);
						if (checkAborted) return;
						if (stopped) {
							stop(el, s, i < slotted.length ? slotted[i] : null, out);
							return;
						}
					case Node.TEXT_NODE | Node.CDATA_SECTION_NODE:
						var t:Text = cast n;
						if (t.data.length > 0) {
							var b = make(Text, s, t);
							b.text = t.data;
							out.push(b);
						}
					case _:
				}
			}
		} else {
			var n = resuming ? from : (Node.shadows == null ? el.firstChild : Slots.flatFirstChild(el));
			while (n != null) {
				if (plain && budget >= 0 && count >= budget && before(n)) {
					stop(el, s, n, out);
					return;
				}
				chain = plain;
				switch n.nodeType {
					case Node.ELEMENT_NODE if (early.exists(cast n)):
					case Node.ELEMENT_NODE:
						generate(cast n, out);
						if (checkAborted) return;
						// (stopped in it: the rest of these children too)
						if (stopped) {
							stop(el, s, n.nextSibling, out);
							return;
						}
					case Node.TEXT_NODE | Node.CDATA_SECTION_NODE:
						var t:Text = cast n;
						if (t.data.length > 0) {
							var b = make(Text, s, t);
							b.text = t.data;
							out.push(b);
						}
					case _:
				}
				n = n.nextSibling;
			}
		}
		pseudo(el, "after", out);
	}

	// An inline box's parts: itself when it holds no block, else one part
	// between each block it holds (CSS 2.1 §9.2.1.1), each part's edges
	// only where the box starts and ends.
	function split(el:Element, s:BoxStyle, kids:Array<Box>, out:Array<Box>) {
		var part = make(Inline, s, el);
		for (k in kids) {
			if (!inFlowBlock(k)) {
				part.append(k);
				continue;
			}
			k.splitFrom(part);
			part.flags |= Box.NO_END;
			out.push(part);
			out.push(k);
			part = make(Inline, s, el);
			part.flags |= Box.NO_START;
		}
		out.push(part);
	}

	// A block container's children: inline-level runs beside blocks in
	// anonymous blocks, a run of collapsible white space alone dropped.
	function fill(b:Box, kids:Array<Box>, blocks = false) {
		// (a flex or grid container's items: each in-flow block, each run of inline content in an anonymous
		// block, a run of white space alone none, Flexbox §4, Grid §6)
		var inner = b.style.inner, items = inner == BoxStyle.FLEX || inner == BoxStyle.GRID;
		// (blocks: the rest of a block's children, after a block of its own)
		if (!items && !blocks && !anyBlock(kids)) {
			// (white space beside out-of-flow boxes alone makes no line: dropped, the block empty for its margins)
			var none = all(kids, 0, kids.length, true);
			for (k in kids) if (!none || !blank(k)) b.append(k);
			return;
		}
		// (each in-flow block, an item's out-of-flow box too, as it is; the runs between them in anonymous blocks)
		var from = 0;
		for (i in 0...kids.length) {
			var k = kids[i];
			if (inFlowBlock(k) || items && outOfFlow(k)) {
				run(b, kids, from, i, !items);
				b.append(k);
				from = i + 1;
			}
		}
		run(b, kids, from, kids.length, !items);
	}

	// (kids from...to, between blocks: an anonymous block around them; white space alone none, nor (between a block
	// container's blocks, out) floats and absolutely positioned boxes alone, which stay the blocks' siblings)
	function run(b:Box, kids:Array<Box>, from:Int, to:Int, out:Bool) {
		if (from == to) return;
		// (a flex or grid container's: preserved white space too)
		if (!out && spacesOnly(kids, from, to)) return;
		if (all(kids, from, to, out)) {
			if (out) for (i in from...to) if (!blank(kids[i])) b.append(kids[i]);
			return;
		}
		var anon = make(Block, b.style.anonymousChild());
		for (i in from...to)
			anon.append(kids[i]);
		b.append(anon);
	}

	static function spacesOnly(kids:Array<Box>, from:Int, to:Int):Bool {
		for (i in from...to) if (!whitespaceText(kids[i])) return false;
		return true;
	}

	// (whether each is blank, or out of flow too; loops, no closures: a box tree's every block)
	static function all(kids:Array<Box>, from:Int, to:Int, orOut:Bool):Bool {
		for (i in from...to)
			if (!blank(kids[i]) && !(orOut && outOfFlow(kids[i]))) return false;
		return true;
	}

	static function anyBlock(kids:Array<Box>):Bool {
		for (k in kids)
			if (inFlowBlock(k)) return true;
		return false;
	}

	static inline function outOfFlow(b:Box):Bool
		return b.floating || b.absolute;

	// (block-level and in flow: what puts the inline content around it in anonymous blocks)
	static inline function inFlowBlock(b:Box):Bool
		return b.blockLevel && !outOfFlow(b);

	// ---- ::first-letter (CSS 2.1 §5.12.2, Pseudo-Elements 4 §2.3)

	// The first letter of a block container's first formatted line, with the punctuation before and
	// after it, in a box of the element's ::first-letter style (an inline box, or a float when it floats).
	function firstLetter(el:Element, b:Box) {
		if (b.first == null) return;
		// (its ::first-line's colour: what its first line's text is drawn in, BoxPainter's)
		var line = styles.pseudo(el, "first-line");
		b.firstLineColor = line != null ? line.text.colour : 0;
		b.firstLine = line;
		var s = styles.pseudo(el, "first-letter");
		if (s == null) return;
		var t = firstText(b);
		if (t == null) return;
		var text = t.text, n = text.length, i = 0;
		while (i < n && white(StringTools.fastCodeAt(text, i))) i++;
		var start = i;
		while (i < n && Punctuation.is(code(text, i))) i += width(text, i);
		// (punctuation that ends its run, generated content's quote before an element's text: it alone, as Chromium's)
		if (i >= n && i == start || i < n && white(StringTools.fastCodeAt(text, i))) return;
		if (i < n) {
			i += width(text, i);
			// (its combining marks: a letter is its grapheme cluster)
			while (i < n && mark(code(text, i))) i += width(text, i);
			while (i < n && Punctuation.is(code(text, i))) i += width(text, i);
		}
		var box = make(s.floating ? Block : Inline, s, el, "first-letter");
		var letter = make(Text, s, nodeOf(t));
		letter.text = text.substring(start, i);
		letter.offset = t.offset + start;
		box.append(letter);
		var parts = [];
		if (start > 0) {
			var before = make(Text, t.style, nodeOf(t));
			before.text = text.substring(0, start);
			before.offset = t.offset;
			parts.push(before);
		}
		parts.push(box);
		if (i < n) {
			var after = make(Text, t.style, nodeOf(t));
			after.text = text.substring(i);
			after.offset = t.offset + i;
			parts.push(after);
		}
		replace(t, parts);
	}

	// (the text run the first line starts with: through inline boxes and first in-flow blocks;
	// none past an atomic inline, a replaced element or a forced break, which come first)
	static function firstText(b:Box):Null<Box> {
		var c = b.first;
		while (c != null) {
			switch c.kind {
				case Text:
					if (!spaces(c.text)) return c;
				// (a marker passed over, inside or out: not the first letter's)
				case Inline if (c.flags & Box.OUTSIDE != 0 || c.pseudo == "first-letter" || c.markerPseudo()):
					if (c.pseudo == "first-letter") return null;
				case Inline:
					var t = firstText(c);
					if (t != null) return t;
					if (c.first != null && !allBlank(c)) return null;
				case Block | Container if (c.floating || c.absolute):
				case Block if (c.blockLevel):
					return firstText(c);
				case _:
					return null;
			}
			c = c.next;
		}
		return null;
	}

	static function allBlank(b:Box):Bool {
		var c = b.first;
		while (c != null) {
			if (c.kind != Text || !spaces(c.text)) return false;
			c = c.next;
		}
		return true;
	}

	// (a box in its parent's children replaced by others)
	static function replace(old:Box, with:Array<Box>)
		@:privateAccess {
			var p = old.parent;
			var prev:Null<Box> = null, k = p.first;
			while (k != null && k != old) {
				prev = k;
				k = k.next;
			}
			var next = old.next;
			for (w in with) w.parent = p;
			for (j in 0...with.length - 1) with[j].next = with[j + 1];
			with[with.length - 1].next = next;
			if (prev == null) p.first = with[0] else prev.next = with[0];
			if (p.last == old) p.last = with[with.length - 1];
			old.parent = null;
			old.next = null;
		}

	static inline function white(c:Int):Bool
		return c == 32 || c == 9 || c == 10 || c == 13 || c == 12;

	static function code(s:String, i:Int):Int {
		var c = StringTools.fastCodeAt(s, i);
		if (c < 0xD800 || c >= 0xDC00 || i + 1 >= s.length) return c;
		var d = StringTools.fastCodeAt(s, i + 1);
		return d >= 0xDC00 && d < 0xE000 ? ((c - 0xD800) << 10) + (d - 0xDC00) + 0x10000 : c;
	}

	static inline function width(s:String, i:Int):Int
		return code(s, i) > 0xFFFF ? 2 : 1;

	// (combining marks: the common blocks)
	static inline function mark(c:Int):Bool
		return c >= 0x300 && c <= 0x36F || c >= 0x1AB0 && c <= 0x1AFF || c >= 0x1DC0 && c <= 0x1DFF || c >= 0x20D0 && c <= 0x20FF || c >= 0xFE20 && c <= 0xFE2F;

	// ---- tables (CSS 2.1 §17.2.1: anonymous table objects)

	static inline function isPart(b:Box):Bool
		return b.kind == Container && b.style.inner == BoxStyle.TABLE_PART;

	static inline function partOf(b:Box):Int
		return isPart(b) ? b.style.part : 0;

	// A table: its wrapper box (its captions above or below, CSS 2.1 §17.4) around the table box.
	function table(s:BoxStyle, el:Null<Element>, kids:Array<Box>, ?pseudo:String):Box {
		var wrapper = make(TableWrapper, s, el, pseudo);
		var t = make(Container, s, el, pseudo);
		var above = [], below = [];
		// A caption separates runs that need anonymous rows before it moves to the wrapper.
		runs(kids, k -> switch partOf(k) {
			case BoxStyle.ROW_GROUP | BoxStyle.HEADER_GROUP | BoxStyle.FOOTER_GROUP | BoxStyle.ROW | BoxStyle.COLUMN_GROUP | BoxStyle.COLUMN | BoxStyle.CAPTION: true;
			case _: false;
		}, run -> row(t.style, run), k -> {
			if (partOf(k) == BoxStyle.CAPTION) (k.style.rare.captionSide == "bottom" ? below : above).push(k) else t.append(k);
		});
		for (c in above) wrapper.append(c);
		wrapper.append(t);
		for (c in below) wrapper.append(c);
		return wrapper;
	}

	// A table part's children: a row group's rows, a row's cells, a column group's columns,
	// anonymous ones around what else is there; a cell's and a caption's as a block's.
	function part(b:Box, kids:Array<Box>)
		switch b.style.part {
			case BoxStyle.ROW_GROUP | BoxStyle.HEADER_GROUP | BoxStyle.FOOTER_GROUP:
				runs(kids, k -> partOf(k) == BoxStyle.ROW, run -> row(b.style, run), b.append);
			case BoxStyle.ROW:
				runs(kids, k -> partOf(k) == BoxStyle.CELL, run -> cell(b.style, run), b.append);
			case BoxStyle.COLUMN_GROUP:
				for (k in kids) if (partOf(k) == BoxStyle.COLUMN) b.append(k);
			case BoxStyle.COLUMN:
			case _:
				fill(b, orphans(kids, b.style, false));
				if (nodeOf(b) != null && b.pseudo == null) firstLetter(cast nodeOf(b), b);
		}

	function row(parent:BoxStyle, kids:Array<Box>):Box {
		var r = make(Container, parent.anonymousTable(BoxStyle.TABLE_PART, BoxStyle.ROW));
		part(r, kids);
		return r;
	}

	function cell(parent:BoxStyle, kids:Array<Box>):Box {
		var c = make(Container, parent.anonymousTable(BoxStyle.TABLE_PART, BoxStyle.CELL));
		fill(c, orphans(kids, c.style, false));
		return c;
	}

	// (table fixup drops a table's, row group's or row's whitespace-only text, CSS 2.1 §17.2.1's first rule, as
	// Chromium does: collapsible, even between inlines that an anonymous cell wraps; preserved, a run of it alone)
	static function runs(kids:Array<Box>, proper:Box->Bool, wrap:Array<Box>->Box, append:Box->Void) {
		var run = [];
		function flush() {
			if (run.length > 0 && !Lambda.foreach(run, whitespaceText)) append(wrap(run));
			run = [];
		}
		for (k in kids) {
			if (proper(k)) {
				flush();
				append(k);
			} else if (!whitespaceText(k) || !k.style.collapse)
				run.push(k);
		}
		flush();
	}

	// (runs of table parts out of a table: an anonymous table around each, §17.2.1's third rule;
	// white space between them in it, around them not)
	function orphans(kids:Array<Box>, s:BoxStyle, inlineParent:Bool):Array<Box> {
		var parts = false;
		for (k in kids)
			if (isPart(k)) {
				parts = true;
				break;
			}
		if (!parts) return kids;
		var out = [], run:Array<Box> = [];
		function flush() {
			var tail = [];
			while (run.length > 0 && !isPart(run[run.length - 1])) tail.unshift(run.pop());
			if (run.length > 0) out.push(table(s.anonymousTable(BoxStyle.TABLE, 0, inlineParent ? BoxStyle.INLINE : BoxStyle.BLOCK), null, run));
			for (t in tail) out.push(t);
			run = [];
		}
		for (k in kids) {
			if (isPart(k) || run.length > 0 && whitespaceText(k)) run.push(k) else {
				flush();
				out.push(k);
			}
		}
		flush();
		return out;
	}

	static function blank(b:Box):Bool
		return b.style.collapse && whitespaceText(b);

	static function whitespaceText(b:Box):Bool
		return b.kind == Text && spaces(b.text);

	// (all ASCII whitespace, or nothing)
	static function spaces(t:String):Bool {
		for (i in 0...t.length) switch StringTools.fastCodeAt(t, i) {
			case 32 | 9 | 10 | 13 | 12:
			case _: return false;
		}
		return true;
	}

	// ---- generated content

	function pseudo(el:Element, which:String, out:Array<Box>) {
		var s = styles.pseudo(el, which);
		if (s == null || s.none) return;
		if (inlineCheck) {
			if (listResetDepth == 0 && s.listItem) {
				checkAborted = true;
				return;
			}
			if (checkExplicitNow && (checkCounterFlags(styles, s) & 8) != 0 && checkPseudoReads(s, listResetDepth > 0, explicitResets)) {
				checkAborted = true;
				return;
			}
		}
		counters.enter(el, which);
		var mark = s.listItem ? marker(el, s, which + "::marker") : null;
		var kids = parts(el, s, which, counters.content(el, which));
		counters.exit(el, which);
		if (mark != null && mark.flags & Box.OUTSIDE == 0) kids.unshift(mark);
		kids = orphans(kids, s, s.outer == BoxStyle.INLINE);
		var kind:BoxKind = s.contents ? Inline : kindOf(el, s);
		if (kind == Break || kind == InlineReplaced || kind == BlockReplaced) kind = s.outer == BoxStyle.INLINE ? Inline : Block;
		if (kind == Inline) {
			var b = make(Inline, s, el, which);
			for (k in kids) b.append(k);
			out.push(b);
		} else if (kind == Container && s.inner == BoxStyle.TABLE) {
			out.push(table(s, el, kids, which));
		} else if (kind == Container && s.inner == BoxStyle.TABLE_PART) {
			var b = make(Container, s, el, which);
			part(b, kids);
			out.push(b);
		} else {
			var b = make(kind, s, el, which);
			fill(b, kids);
			if (mark != null && mark.flags & Box.OUTSIDE != 0) placeOutside(b, mark);
			out.push(b);
		}
	}

	// (generated content's parts, resolved by CssCounters: text runs and images)
	function parts(el:Element, s:BoxStyle, which:String, list:Null<Array<CssGeneratedPart>>):Array<Box> {
		var out = [];
		if (list != null) for (p in list) switch p {
			case Text(text) if (text != ""):
				var b = make(Text, s, null, which);
				b.text = text;
				out.push(b);
			case Image(Url(url, _)):
				var b = make(InlineReplaced, s.anonymousChild(), el, which);
				source(b, url);
				out.push(b);
			// (a cross-reference: its text once the targets are resolved; a leader: its fill, repeated by the lines)
			case Target(target):
				var b = make(Text, s, null, which);
				b.text = target.text ?? "";
				targets.push({box: b, target: target});
				out.push(b);
			case Leader(fill) if (fill != ""):
				// (a style of its own: its text found in the lines by it)
				var b = make(Text, s.anonymousChild(), null, which);
				b.text = b.fill = fill;
				b.flags |= Box.LEADER;
				out.push(b);
			case _:
		}
		return out;
	}

	// A list item's ::marker (CssCounters': its content, else list-style-image, else
	// list-style-type's text for its list-item counter).
	function marker(el:Element, item:BoxStyle, which = "marker"):Null<Box> {
		var s = styles.pseudo(el, which);
		if (s == null) return null;
		counters.enter(el, which);
		var kids = parts(el, s, which, counters.marker(el, which));
		// (a list-style-image that doesn't load: list-style-type's marker, Lists 3 §3.2)
		if (kids.length == 1 && kids[0].kind == InlineReplaced && kids[0].image == null && kids[0].svg == null) {
			var type = styles.word(s, "list-style-type");
			kids = type == "none" || type == "" ? [] : parts(el, s, which, [Text(counters.listMarker(counters.value("list-item"), type))]);
		}
		counters.exit(el, which);
		if (kids.length == 0) return null;
		var b = make(Inline, s, el, which);
		for (k in kids) b.append(k);
		if ((item.outer != BoxStyle.INLINE || item.inner == BoxStyle.FLOW_ROOT) && styles.word(item, "list-style-position") != "inside") b.flags |= Box.OUTSIDE;
		return b;
	}

	// (an outside marker goes in the first line: the first descendant block of inline content)
	function placeOutside(b:Box, marker:Box) {
		var at = b;
		while (true) {
			var first = at.first;
			while (first != null && outOfFlow(first)) first = first.next;
			if (first == null || !first.blockLevel) break;
			if (first.kind != Block) return;
			at = first;
		}
		@:privateAccess {
			marker.parent = at;
			marker.next = at.first;
			at.first = marker;
			if (at.last == null) at.last = marker;
		}
	}

	function load(url:Null<String>):Null<Bitmap>
		return url == null || url == "" || image == null ? null : image(url);

	function vector(url:Null<String>):Null<helder.engine.ui.svg.Svg>
		return url == null || url == "" || svg == null ? null : svg(url);

	// (a replaced box's image: a raster, else an SVG)
	// (an element's image's URL: an <img>'s chosen from its sources, else its src, a <video>'s poster, an <object>'s data)
	function chosen(b:Box, el:Element):Null<String> {
		if (el.localName == "object") return el.getAttribute("data");
		if (el.localName == "video") return el.getAttribute("poster");
		if (el.localName != "img" || pick == null) return el.getAttribute("src");
		var url = pick(el), p = el.parentElement;
		if (el.hasAttribute("srcset") || p != null && p.localName == "picture") picked.push({box: b, el: el, url: url});
		return url;
	}

	// The images a srcset or a picture chose, chosen again (another width, another pixel ratio): those that change
	// shown and laid out again (sized); whether any did.
	public function repick():Bool {
		if (pick == null) return false;
		var any = false;
		for (p in picked) {
			var url = pick(p.el);
			if (url == p.url) continue;
			p.url = url;
			// (one not loaded yet: its URL the one it will load)
			var later = Lambda.find(lazy, l -> l.box == p.box);
			if (later != null) {
				later.url = url;
				continue;
			}
			p.box.image = null;
			p.box.svg = null;
			source(p.box, url);
			if (sized != null) sized(p.box);
			any = true;
		}
		return any;
	}

	// A lazy image loaded (lazy's kth), its box laid out again (sized).
	public function loadLater(k:Int) {
		var l = lazy[k];
		lazy.splice(k, 1);
		source(l.box, l.url);
		if (sized != null && (l.box.image != null || l.box.svg != null)) sized(l.box);
	}

	function source(b:Box, url:Null<String>) {
		b.image = load(url);
		if (b.image == null) b.svg = vector(url);
	}

	static inline var SVG = "http://www.w3.org/2000/svg";

	// The tree, a box a line, indented (tests and the dev tool).
	public function dump():String {
		var out = new StringBuf();
		function walk(b:Box, depth:Int) {
			// (its element's name, as the box has none of its own)
			var n:Null<Node> = cast b.source, name = n != null && n.nodeType == Node.ELEMENT_NODE ? " " + n.nodeName.toLowerCase() : "";
			var line = b.toString(), kind = Std.string(b.kind);
			out.add("".lpad(" ", depth * 2) + kind + name + line.substr(kind.length) + "\n");
			var c = b.first;
			while (c != null) {
				walk(c, depth + 1);
				c = c.next;
			}
		}
		if (root != null) walk(root, 0);
		return out.toString();
	}
}
