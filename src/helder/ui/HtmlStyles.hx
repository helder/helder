package helder.ui;

import helder.dom.Element;
import helder.dom.ElementState;

// An element's look where its window's styles are compiled (CompiledStyles):
// its tag's defaults, then its CSS modules' classes' Styles in the modules'
// order, then its literal style attribute's, all compiled at build time
// (CssModule.load, HtmlRenderer.styleOf). A class under another (.list
// .item, .list > .item, .row:hover .icon) is a check of the element's
// ancestors (or parent) for that class in that state, made when it is
// styled; such a class's change, or its state's, styles again what is
// under it (CompiledStyles). Anything else opens the world (HtmlOpen), so a
// class or a style text not known here adds nothing.
#if !macro
class HtmlStyles {
	static final classes = new Map<String, {style:Style, order:Int}>();
	static final literals = new Map<String, Style>();
	static var count = 0;
	// (the rules under another class, by their own class; the classes they are under)
	static final contexts = new Map<String, Array<Context>>();
	@:allow(helder.ui) static final under = new Map<String, Bool>();
	// (whether a rule's target is a tag: what a class's change restyles under it every element)
	static var tagged = false;

	// a module's classes (their names as the class attribute has them) and their Styles
	public static function module(names:Array<String>, styles:Array<Style>) {
		for (k in 0...names.length)
			if (!classes.exists(names[k])) classes.set(names[k], {style: styles[k], order: count++});
		made.clear();
	}

	// a module's class under another (ancestor in state: hover, pressed,
	// focus, "" any; child: its parent) and its Style
	public static function context(ancestor:String, state:String, child:Bool, target:String, style:Style) {
		var list = contexts.get(target);
		if (list == null) contexts.set(target, list = []);
		var mask:Int = state == "hover" ? ElementState.HOVER : state == "pressed" ? ElementState.ACTIVE : state == "focus" ? ElementState.FOCUS : 0;
		list.push({ancestor: ancestor, state: mask, child: child, style: style, order: count++});
		under.set(ancestor, true);
		if (StringTools.startsWith(target, "tag:")) tagged = true;
		made.clear();
	}

	// (details and summary linked: their tags; a summary's marker ListCounters')
	@:world.links("details")
	public static function details()
		ListCounters.use();

	// a literal style attribute's Style
	public static function literal(text:String, style:Style) {
		if (literals.exists(text)) return;
		literals.set(text, style);
		made.clear();
	}

	// (each by its tag, class and style attributes)
	static final made = new Map<String, Style>();

	public static function of(el:Element):Style {
		var c = el.getAttribute("class"), t = el.getAttribute("style"), hidden = el.hasAttribute("hidden");
		// (a closed details' content: all but its first summary hidden)
		var p = el.parentElement;
		if (p != null && p.localName == "details" && !p.hasAttribute("open") && !(el.localName == "summary" && first(p, "summary") == el)) hidden = true;
		// (the top layer's: a dialog shown while open, a popover while :popover-open, HTML's user agent sheet's)
		var dialog = el.localName == "dialog", popover = el.hasAttribute("popover");
		if (dialog || popover) {
			var open = dialog && el.hasAttribute("open") || el.state & (ElementState.POPOVER_OPEN : Int) != 0;
			if (!open) hidden = true else return layered(el, keyed(el.localName, c, t, false, met(el, c)));
		}
		var s = keyed(tagOf(el), c, t, hidden, met(el, c));
		// (an open details' summary: a style of its own, its marker made again as it opens and closes)
		return el.localName == "summary" && p != null && p.hasAttribute("open") ? s.over(OPENED.props) : s;
	}

	static final OPENED = Style.of({order: 0});

	// (an input by its type: a text field's look, a checkbox's or radio's box, a button's)
	static function tagOf(el:Element):String {
		if (el.localName != "input") return el.localName;
		return switch (el.getAttribute("type") ?? "text").toLowerCase() {
			case "checkbox" | "radio": "input-check";
			case "button" | "submit" | "reset": "button";
			case "hidden": "input-hidden";
			case _: "input";
		}
	}

	static function met(el:Element, c:Null<String>):Null<Array<Context>>
		return !contexts.iterator().hasNext() ? null : matched(el, c ?? "");

	static function keyed(tag:String, c:Null<String>, t:Null<String>, hidden:Bool, met:Null<Array<Context>>):Style {
		var key = tag + "|" + c + "|" + t + (hidden ? "|h" : "") + (met == null ? "" : "|" + [for (m in met) m.order].join(","));
		var known = made.get(key);
		if (known != null) return known;
		var s = make(tag, c, t, hidden, met);
		made.set(key, s);
		return s;
	}

	// (an open dialog or popover: above the rest, bordered, its own look over it)
	static function layered(el:Element, own:Style):Style
		return (el.localName == "dialog" ? DIALOG : POPOVER).over(own.props);

	static function first(p:Element, tag:String):Null<Element> {
		var c = p.firstElementChild;
		while (c != null && c.localName != tag) c = c.nextElementSibling;
		return c;
	}

	// (dialogs and popovers linked: a dialog's tag)
	@:world.links("dialogs and popovers")
	public static function dialogs() {}

	// (the rules under another class that el's ancestors meet; null: none)
	static function matched(el:Element, c:String):Null<Array<Context>> {
		var out:Null<Array<Context>> = null;
		// (its classes', and its tag's: "tag:" and its name)
		for (name in c.split(" ").concat(["tag:" + el.localName])) {
			var list = contexts.get(name);
			if (list != null) for (x in list) if (meets(el, x)) (out ??= []).push(x);
		}
		return out;
	}

	static function meets(el:Element, x:Context):Bool {
		var p = el.parentElement;
		while (p != null) {
			if (has(p, x.ancestor) && (x.state == 0 || p.state & x.state != 0)) return true;
			if (x.child) return false;
			p = p.parentElement;
		}
		return false;
	}

	@:allow(helder.ui) static function has(el:Element, name:String):Bool {
		if (StringTools.startsWith(name, "tag:")) return el.localName == name.substr(4);
		var c = el.getAttribute("class");
		return c != null && (" " + c + " ").indexOf(" " + name + " ") >= 0;
	}

	static function make(name:String, c:Null<String>, t:Null<String>, hidden:Bool, met:Null<Array<Context>>):Style {
		var s = tag(name);
		if (hidden) return s.over(HIDDEN.props);
		if (c != null && c != "") {
			var found = [for (name in c.split(" ")) if (classes.exists(name)) classes.get(name)];
			found.sort((a, b) -> a.order - b.order);
			for (m in found) s = s.over(m.style.props);
		}
		// (a class under another: more specific than a class alone, after them)
		if (met != null) {
			met.sort((a, b) -> a.order - b.order);
			for (m in met) s = s.over(m.style.props);
		}
		if (t != null) {
			var l = literals.get(t);
			if (l != null) s = s.over(l.props);
		}
		return s;
	}

	// whether a tag is a phrasing element's: inline where nothing gives it a display
	public static function phrasing(name:String):Bool
		return tag(name) == Style.none || name == "b" || name == "strong" || name == "i" || name == "em" || name == "cite" || name == "var";

	// (HTML's user agent defaults, as styles hold them)
	static function tag(name:String):Style
		return switch name {
			case "body": BODY;
			case "button" | "select": BUTTON;
			case "input": INPUT;
			case "input-check": CHECK;
			case "input-hidden": HIDDEN;
			case "textarea": TEXTAREA;
			case "td": CELL;
			case "th": HEAD_CELL;
			case "table" | "caption" | "thead" | "tbody" | "tfoot" | "tr" | "colgroup" | "col": Style.none;
			case "h1": H1;
			case "h2": H2;
			case "h3": H3;
			case "h4" | "h5" | "h6": H4;
			case "ul" | "ol" | "menu": LIST;
			case "p" | "blockquote" | "pre" | "figure" | "dl": SPACED;
			case "b" | "strong": BOLD;
			case "i" | "em" | "cite" | "var": ITALIC;
			case "span" | "a" | "code" | "small" | "label" | "abbr" | "q" | "s" | "u" | "mark" | "sub" | "sup" | "kbd" | "time" | "br" | "bdi" | "bdo"
				| "data" | "del" | "ins" | "samp" | "dfn":
				Style.none;
			case _: BLOCK;
		}

	static final BLOCK = Style.of({display: Block});
	static final HIDDEN = Style.of({display: None});
	static final BODY = Style.of({display: Block, margin: 8});
	static final SPACED = Style.of({display: Block, margin: [16, 0]});
	static final LIST = Style.of({display: Block, margin: [16, 0], padding: [0, 0, 0, 40]});
	static final BOLD = Style.of({fontWeight: 700});
	static final ITALIC = Style.of({fontStyle: Italic});
	static final CELL = Style.of({padding: 1});
	static final CHECK = Style.of({width: 13, height: 13, margin: [3, 3, 3, 4]});
	// (until the top layer is a layer of its own: above the rest by its z-index, at its place in the flow)
	static final DIALOG = Style.of({
		display: Block,
		position: Absolute,
		zIndex: 2147483647,
		borderWidth: 3,
		borderColor: 0xFF000000,
		padding: 16,
		background: 0xFFFFFFFF,
		color: 0xFF000000
	});
	static final POPOVER = Style.of({
		display: Block,
		position: Absolute,
		zIndex: 2147483647,
		borderWidth: 3,
		borderColor: 0xFF000000,
		padding: 4,
		background: 0xFFFFFFFF,
		color: 0xFF000000
	});
	static final HEAD_CELL = Style.of({padding: 1, fontWeight: 700});
	// (a field's look as Chromium's, until the controls': a bordered box of 13.33px text)
	static final INPUT = Style.of({
		width: 150,
		padding: [1, 2],
		borderWidth: 2,
		borderColor: 0xFF767676,
		background: 0xFFFFFFFF,
		fontSize: 13.33,
		fontFamily: "sans-serif"
	});
	static final TEXTAREA = Style.of({
		width: 180,
		height: 36,
		padding: 2,
		borderWidth: 1,
		borderColor: 0xFF767676,
		background: 0xFFFFFFFF,
		fontSize: 13.33,
		fontFamily: "monospace"
	});
	static final BUTTON = Style.of({
		padding: [1, 6],
		borderWidth: 1,
		borderColor: 0xFF767676,
		borderRadius: 3,
		background: 0xFFEFEFEF,
		fontSize: 13.33,
		fontFamily: "sans-serif"
	});
	static final H1 = Style.of({display: Block, fontSize: 32, fontWeight: 700, margin: [21.44, 0]});
	static final H2 = Style.of({display: Block, fontSize: 24, fontWeight: 700, margin: [19.92, 0]});
	static final H3 = Style.of({display: Block, fontSize: 18.72, fontWeight: 700, margin: [18.72, 0]});
	static final H4 = Style.of({display: Block, fontWeight: 700, margin: [21.28, 0]});
}

private typedef Context = {ancestor:String, state:Int, child:Bool, style:Style, order:Int}
#end
