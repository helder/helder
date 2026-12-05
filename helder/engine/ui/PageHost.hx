package helder.engine.ui;

import haxe.ds.ObjectMap;
import helder.engine.dom.DocumentHost;
import helder.engine.dom.Node;
import helder.engine.ui.box.BoxTree;
import helder.engine.ui.box.Fragments;

// A Page as its document's script reads it (DocumentHost): each
// node's border boxes from the last layout's fragments, less the page's
// scroll; the window's size, scale and scheme
class PageHost implements DocumentHost {
	public function scrollIntoView(el:helder.engine.dom.Element, block:String, across:String, smooth:Bool)
		page.scrollIntoView(el, block, smooth ? -1 : 0, 0, -1, across);

	// (no window's clipboard: the page's own)
	final own = new helder.engine.ui.ClipboardHost.MemoryClipboard();

	final page:Page;
	public var laidOut:Null<() -> Void> = null;
	public var mediaChanged:Null<() -> Void> = null;
	var made:Null<ObjectMap<Node, Array<Array<Float>>>> = null;
	var madeEpoch = -1;
	var madeRoot = -2;
	var madeScrollX = Math.NaN;
	var madeScrollY = Math.NaN;

	public function new(page:Page)
		this.page = page;

	public function elementsAt(x:Float, y:Float):Array<helder.engine.dom.Element> {
		var e = @:privateAccess Page.elementOf(@:privateAccess page.at(x, y)?.node), out = [];
		while (e != null) {
			out.push(e);
			e = e.parentElement;
		}
		return out;
	}

	public function canvasDrawn(el:helder.engine.dom.Element)
		page.canvasDrawn(cast el);

	public function focusMoved(was:Null<helder.engine.dom.Element>, now:Null<helder.engine.dom.Element>, visible:Bool)
		page.focusMoved(was, now, visible);

	public function navigate(url:String)
		page.navigate(url);

	// (its boxes; laid out before the document last changed, a change not yet laid out: shown, as it will be)
	public function rendered(el:helder.engine.dom.Element):Bool
		return page.view.boxesOf(el).length > 0 || page.view.mutations() != @:privateAccess page.seen;

	public function selectionChanged(anchor:Null<Node>, anchorOffset:Int, focus:Null<Node>, focusOffset:Int)
		page.showSelection(anchor, anchorOffset, focus, focusOffset);

	public function rects(node:Node):Array<Array<Float>> {
		var view = page.view;
		// (made again only after a new layout or scroll change)
		if (made == null || madeEpoch != view.layoutEpoch || madeRoot != view.root || madeScrollX != page.scrollX || madeScrollY != page.scrollY) {
			made = new ObjectMap();
			madeEpoch = view.layoutEpoch;
			madeRoot = view.root;
			madeScrollX = page.scrollX;
			madeScrollY = page.scrollY;
			if (view.root >= 0) visit(view.fragments, view.root, -page.scrollX, -page.scrollY);
		}
		return [for (r in made.get(node) ?? []) r.copy()];
	}

	function visit(f:Fragments, id:Int, x:Float, y:Float) {
		x += f.x(id);
		y += f.y(id);
		var kind = f.kind(id);
		if (kind != Fragments.LINE) {
			var b = f.box(id);
			var n = BoxTree.nodeOf(b);
			if (n != null && b.pseudo == null) {
				var list = made.get(n);
				if (list == null) made.set(n, list = []);
				list.push([x, y, f.width(id), f.height(id)]);
			}
		}
		var c = f.first(id);
		while (c >= 0) {
			visit(f, c, x, y);
			c = f.next(c);
		}
	}

	public function computed(el:helder.engine.dom.Element, property:String):Null<String> {
		// (its box's style: what shows, a transition's values in it; else the cascade's)
		var s:Null<helder.engine.ui.box.BoxStyle> = null;
		for (b in page.view.boxesOf(el)) if (b.pseudo == null) {
			s = b.style;
			break;
		}
		if (s == null && page.view.styles != null) s = page.view.styles.cached(el);
		var css = s == null ? null : s.css;
		if (css != null) return css.text(property);
		// (a compiled style: what paint reads of it)
		if (s == null) return null;
		inline function colour(c:Int):String
			return 'rgba(${(c >> 16) & 0xFF}, ${(c >> 8) & 0xFF}, ${c & 0xFF}, ${Math.round(((c >>> 24) & 0xFF) / 255 * 1000) / 1000})';
		return switch property {
			case "opacity": Std.string(s.opacity);
			case "background-color": colour(s.backgroundColor);
			case "color": colour(s.text.color());
			case "box-shadow": s.shadows == null ? "none" : [for (b in s.shadows) colour(b.color) + " " + [for (l in b.lengths) Std.string(Math.round(l * 100) / 100) + "px"].join(" ")].join(", ");
			case "transform": s.transformed ? [for (t in s.rare.transform) term(t)].join(" ") : "none";
			case _: null;
		}
	}

	static function term(t:helder.engine.css.CssTerm):String {
		inline function n(v:Float)
			return Std.string(Math.round(v * 10000) / 10000);
		return switch t {
			case Func(name, args): name + "(" + [for (a in args) term(a)].join(", ") + ")";
			case Number(v, _): n(v);
			case Dimension(v, unit): n(v) + unit;
			case Percentage(v): n(v) + "%";
			case Keyword(k): k;
			case _: Std.string(t);
		}
	}

	public function writeText(text:String)
		(page.clipboard ?? own).write(text);

	public function readText(answer:Null<String>->Void)
		(page.clipboard ?? own).read(answer);

	public function viewport()
		return {width: page.width, height: page.height, scale: page.scale, dark: page.dark, prefs: page.prefs};
}
