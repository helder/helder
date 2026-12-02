package helder.engine.ui;

import helder.engine.css.CssCounters.CssGeneratedPart;
import helder.engine.css.CssCounting;
import helder.engine.dom.Element;

// A closed world's list items (CompiledStyles): each li's list-item
// counter in its ul, ol or menu (an ol's start attribute, an li's value),
// its marker HTML's user agent's: a disc, a circle one list deeper, a
// square deeper still; an ol's number in its type (1, a, A, i, I). No
// other counters or generated content: those open the world (HtmlOpen).
class ListCounters implements CssCounting {
	// (the lists entered: each its element and its count)
	final lists:Array<Element> = [];
	final counts:Array<Int> = [];

	public function new() {}

	// (a closed world's lists, linked by a list's tag: Page's counters then theirs)
	@:world.links("markers")
	public static function use()
		made = () -> new ListCounters();

	@:allow(helder.engine.ui, helder.platform) static var made:Null<Void->ListCounters> = null;

	static inline function list(el:Element):Bool
		return el.localName == "ul" || el.localName == "ol" || el.localName == "menu";

	public function enter(el:Element, ?pseudo:String) {
		if (pseudo != null) return;
		if (list(el)) {
			lists.push(el);
			var start = el.localName == "ol" ? Std.parseInt(el.getAttribute("start") ?? "") : null;
			counts.push((start ?? 1) - 1);
		} else if (el.localName == "li" && counts.length > 0) {
			var v = Std.parseInt(el.getAttribute("value") ?? "");
			counts[counts.length - 1] = v ?? counts[counts.length - 1] + 1;
		}
	}

	public function exit(el:Element, ?pseudo:String) {
		if (pseudo != null || !list(el) || lists.length == 0) return;
		lists.pop();
		counts.pop();
	}

	public function value(name:String):Int
		return name == "list-item" && counts.length > 0 ? counts[counts.length - 1] : 0;

	public function content(el:Element, ?pseudo:String):Null<Array<CssGeneratedPart>>
		return null;

	public function strings(el:Element, page = 0, pages = 0):Array<{name:String, value:String}>
		return [];

	public function bookmark(el:Element):Null<helder.engine.css.CssCounters.CssBookmark>
		return null;

	public function resolveTargets(pageOf:Element->Int) {}

	public function marker(el:Element, ?pseudo:String):Null<Array<CssGeneratedPart>> {
		// (a summary's: its details' disclosure, open or closed)
		if (el.localName == "summary") {
			var d = el.parentElement;
			return [Text(d != null && d.hasAttribute("open") ? "\u25BE " : "\u25B8 ")];
		}
		var n = lists.length;
		if (n == 0) return [Text("• ")];
		var l = lists[n - 1];
		if (l.localName == "ol") return [Text(listMarker(counts[n - 1], l.getAttribute("type") ?? "decimal"))];
		// (a ul's depth among the lists around it: disc, circle, square)
		return [Text(n == 1 ? "• " : n == 2 ? "◦ " : "▪ ")];
	}

	public function format(v:Int, style:String):String
		return Std.string(v);

	public function listMarker(v:Int, type:String):String
		return (switch type {
			case "a": alpha(v, 97);
			case "A": alpha(v, 65);
			case "i": roman(v).toLowerCase();
			case "I": roman(v);
			case _: Std.string(v);
		}) + ". ";

	static function alpha(v:Int, base:Int):String {
		if (v <= 0) return Std.string(v);
		var s = "";
		while (v > 0) {
			v--;
			s = String.fromCharCode(base + v % 26) + s;
			v = Std.int(v / 26);
		}
		return s;
	}

	static final VALUES = [1000, 900, 500, 400, 100, 90, 50, 40, 10, 9, 5, 4, 1];
	static final NUMERALS = ["M", "CM", "D", "CD", "C", "XC", "L", "XL", "X", "IX", "V", "IV", "I"];

	static function roman(v:Int):String {
		if (v <= 0 || v >= 4000) return Std.string(v);
		var s = "";
		for (i in 0...VALUES.length)
			while (v >= VALUES[i]) {
				s += NUMERALS[i];
				v -= VALUES[i];
			}
		return s;
	}
}
