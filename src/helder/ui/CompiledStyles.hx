package helder.ui;

import haxe.ds.ObjectMap;
import helder.css.CssCounting;
import helder.css.CssMedia.CssMediaContext;
import helder.css.CssProperty;
import helder.css.CssStyles;
import helder.dom.Document;
import helder.dom.DomObserver;
import helder.dom.Element;
import helder.dom.ElementState;
import helder.dom.Node;
import helder.ui.box.BoxStyle;
import helder.ui.box.DocumentStyles;
import helder.ui.box.DocumentView;
import helder.ui.box.FontMatch;
import helder.ui.flow.InlineBasicStyle;

// A closed world's styles (DocumentStyles): each element's box style its
// HtmlStyles (tag defaults, CSS modules' classes, literal style, all
// compiled at build time) in its states (hover, active, focus), resolved
// by Resolve with CSS's defaults (Resolve.HTML) and its parent's text. No
// selector is matched when the program runs: an element is styled again
// when its class, style or hidden attribute or its state changes, its
// children too where what they inherit changed. No pseudo-elements but
// list items' markers (ListCounters), no other counters, no media
// queries: what needs them opens the world (HtmlOpen).
class CompiledStyles implements DocumentStyles {
	final made = new ObjectMap<Element, BoxStyle>();

	// (HTML's initial text: black, a serif at 16px, line-height normal)
	static final root:InlineBasicStyle = {
		var t = new InlineBasicStyle();
		t.families = ["serif"];
		t;
	}

	public function new() {}

	public function style(el:Element):BoxStyle {
		var s = made.get(el);
		if (s != null) return s;
		var p = el.parentElement, ps = p == null ? null : style(p);
		// (a flex or grid container's children blockified, CSS Display 3 §2.7)
		var item = ps != null && (ps.inner == BoxStyle.FLEX || ps.inner == BoxStyle.GRID);
		var own = HtmlStyles.of(el), d = own.props.display;
		var given = d == null ? html(el.localName) : Resolve.HTML;
		var kind = item ? Resolve.HTML : given != Resolve.HTML ? given : HtmlStyles.phrasing(el.localName) ? Resolve.HTML_INLINE : (el.localName == "li" || el.localName == "summary")
			&& (d == null || d == Block) ? Resolve.HTML_LIST : Resolve.HTML;
		s = Resolve.of(own, mask(el.state), ps == null ? root : ps.text, Theme.base, kind);
		made.set(el, s);
		return s;
	}

	// (HTML's display of a tag that has its own: a table's and its parts', a control's inline-block)
	static function html(tag:String):Int
		return switch tag {
			case "table": Resolve.HTML_TABLE;
			case "caption": Resolve.HTML_PART + BoxStyle.CAPTION;
			case "thead": Resolve.HTML_PART + BoxStyle.HEADER_GROUP;
			case "tbody": Resolve.HTML_PART + BoxStyle.ROW_GROUP;
			case "tfoot": Resolve.HTML_PART + BoxStyle.FOOTER_GROUP;
			case "tr": Resolve.HTML_PART + BoxStyle.ROW;
			case "td" | "th": Resolve.HTML_PART + BoxStyle.CELL;
			case "colgroup": Resolve.HTML_PART + BoxStyle.COLUMN_GROUP;
			case "col": Resolve.HTML_PART + BoxStyle.COLUMN;
			case "input" | "select" | "textarea" | "button": Resolve.HTML_INLINE_BLOCK;
			case _: Resolve.HTML;
		}

	// (an element's states as a style's variants: :hover, :active, :focus)
	static function mask(state:Int):Int
		return (state & (ElementState.HOVER : Int) != 0 ? Style.HOVER : 0) | (state & (ElementState.ACTIVE : Int) != 0 ? Style.PRESSED : 0)
			| (state & (ElementState.FOCUS : Int) != 0 ? Style.FOCUS : 0);

	// (an li's marker: its text's, inline; no other pseudo-element)
	public function pseudo(el:Element, which:String):Null<BoxStyle>
		return which == "marker" && style(el).listItem && style(el).rare.listStyleType != "none" ? Resolve.of(Style.none, 0, style(el).text, Theme.base,
			Resolve.HTML_INLINE) : null;

	public function word(s:BoxStyle, name:String):String
		return "";

	public function keyword(el:Element, property:CssProperty):Null<String> {
		var s = style(el);
		return switch property {
			case Display: s.none ? "none" : s.outer == BoxStyle.INLINE ? "inline" : "block";
			case Visibility: s.visible ? "visible" : "hidden";
			case Cursor:
				var c:Null<String> = cast HtmlStyles.of(el).props.cursor;
				c ?? "auto";
			case _: null;
		}
	}

	public function generated(el:Element, which:String):String
		return "";

	// (the page's: a closed world's lists, ListCounters, which read no styles)
	public function counting(make:Null<CssStyles->CssCounting>):CssCounting
		return make == null ? new helder.css.CssNoCounters() : make(null);

	public function counted(el:Element, limit:Int):Bool
		return false;

	public function running(el:Element):Null<String>
		return null;

	public function svg(el:Element):Null<helder.canvas.Svg>
		return null;

	public function prepare(fonts:FontMatch, theme:Null<Map<String, Array<helder.css.CssValue>>>, font:Null<(url:String) -> Null<haxe.io.Bytes>>) {}

	public function holds(media:CssMediaContext):Bool
		return true;

	public function resize(media:CssMediaContext, ?later:Element->Bool):Null<Array<Element>>
		return [];

	public function retheme(tokens:Null<Map<String, Array<helder.css.CssValue>>>):Array<Element>
		return [];

	public function rematch(el:Element):Array<Element>
		return [el];

	public function settle() {}

	public function cached(el:Element):Null<BoxStyle>
		return made.get(el);

	public function forget(els:Array<Element>)
		for (el in els) made.remove(el);

	public function drop(el:Element)
		made.remove(el);

	public function passesDown(old:BoxStyle, now:BoxStyle):Bool
		return old.text != now.text;

	public function level(old:BoxStyle, now:BoxStyle):Int {
		if (old.none != now.none || old.outer != now.outer || old.inner != now.inner || old.position != now.position) return DocumentView.TREE;
		// (a list item's style changed: its marker made again, a summary's as its details opens)
		if (old.listItem && now.listItem && old != now) return DocumentView.TREE;
		return switch Resolve.level(old, now) {
			case Resolve.NOTHING: DocumentView.NOTHING;
			case Resolve.PAINT: DocumentView.PAINT;
			case Resolve.LAYOUT: DocumentView.LAYOUT;
			case _: DocumentView.ORDER;
		}
	}

	// (the paint order made again for any composited change)
	public function composites(old:BoxStyle, now:BoxStyle):Bool
		return false;

	public function same(box:BoxStyle, old:BoxStyle):Bool
		return box == old || box.anonymous && box.text == old.text;

	public function restyled(box:BoxStyle, now:BoxStyle):BoxStyle
		return box.anonymous ? now.anonymousChild() : now;

	public function tracker(document:Document):DocumentRestyle
		return new CompiledRestyle();
}

// (a closed world's elements to style again: those whose class, style or
// hidden attribute or state changed)
private class CompiledRestyle implements DocumentRestyle {
	final marked:Array<Element> = [];
	final seen = new ObjectMap<Element, Bool>();

	public function new() {}

	public function mark(el:Element)
		if (!seen.exists(el)) {
			seen.set(el, true);
			marked.push(el);
		}

	public function dirty():Bool
		return marked.length > 0;

	public function clear() {
		marked.resize(0);
		seen.clear();
	}

	public function changed():Array<Element>
		return marked.copy();

	public function inserted(parent:Node, node:Node) {}

	public function removed(parent:Node, node:Node, previous:Null<Node>, next:Null<Node>) {}

	public function attributeChanged(el:Element, namespace:Null<String>, localName:String, old:Null<String>, value:Null<String>) {
		if (namespace != null || localName != "class" && localName != "style" && localName != "hidden" && localName != "open" && localName != "popover"
			&& localName != "type") return;
		mark(el);
		if (localName == "class" && (over(old) || over(value))) below(el);
		// (a details opened or closed: its children shown or hidden)
		if (localName == "open" && el.localName == "details") {
			var c = el.firstElementChild;
			while (c != null) {
				mark(c);
				c = c.nextElementSibling;
			}
		}
	}

	public function dataChanged(node:helder.dom.CharacterData) {}

	public function stateChanged(el:Element, old:Int, value:Int)
		if ((old ^ value) & STYLED != 0) {
			mark(el);
			if (over(el.getAttribute("class"))) below(el);
		}

	// (whether a class list holds a class some rule is under: HtmlStyles' contexts)
	static function over(c:Null<String>):Bool {
		if (c == null || !@:privateAccess HtmlStyles.under.iterator().hasNext()) return false;
		for (n in c.split(" "))
			if (@:privateAccess HtmlStyles.under.exists(n)) return true;
		return false;
	}

	// (what is under el that a rule under a class may style: each element with a class, every one where a rule
	// names a tag)
	function below(el:Element) {
		var n = el.firstElementChild, tags = @:privateAccess HtmlStyles.tagged;
		while (n != null) {
			if (tags || n.hasAttribute("class")) mark(n);
			below(n);
			n = n.nextElementSibling;
		}
	}

	// (hover, active, focus, :modal, :popover-open: ElementState's)
	static inline var STYLED = 1 | 2 | 4 | 512 | 1024;
}
