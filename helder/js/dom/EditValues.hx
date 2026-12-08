package helder.js.dom;

import helder.engine.dom.Document;
import helder.engine.dom.Element;
import helder.engine.dom.Names;
import helder.engine.dom.Node;
import helder.engine.dom.Text;
import helder.js.dom.EditNodes.*;

@:structInit
class Recorded {
	public var node:Node;
	public var command:String;
	public var value:Null<String>;
}

// The execCommand specification's inline formatting: the value an element
// specifies for a command (a link, a colour, bold...), the one in effect at
// a node, and a value set on the selection: cleared, pushed down, forced
class EditValues extends EditTree {
	static final SIZES = " x-small small medium large x-large xx-large xxx-large".split(" ");
	static final PIXELS = [0, 10, 13, 16, 18, 24, 32, 48];
	static final INLINE = "subscript bold fontname fontsize forecolor hilitecolor italic strikethrough underline".split(" ");

	// (a CSS colour's computed text, null for none: the cascade's installer sets it, so editing alone links no CSS parser)
	public static var color:String->Null<String> = v -> v;

	static function property(command:String):Null<String>
		return switch command {
			case "bold": "font-weight";
			case "italic": "font-style";
			case "forecolor": "color";
			case "backcolor" | "hilitecolor": "background-color";
			case "fontname": "font-family";
			case "fontsize": "font-size";
			case _: null;
		}

	static function isColor(command:String):Bool
		return command == "forecolor" || command == "backcolor" || command == "hilitecolor";

	// (whether a command's value is its on state)
	static function activated(command:String, v:Null<String>):Bool
		return switch command {
			case "bold": v == "bold" || v == "600" || v == "700" || v == "800" || v == "900";
			case "italic": v == "italic" || v == "oblique";
			case "strikethrough": v == "line-through";
			case _: v == command;
		}

	static function isToggle(command:String):Bool
		return switch command {
			case "bold" | "italic" | "strikethrough" | "subscript" | "superscript" | "underline": true;
			case _: false;
		}

	static function weight(v:String):String
		return v == "bold" ? "700" : v == "normal" ? "400" : v;

	static function same(command:String, a:Null<String>, b:Null<String>):Bool {
		if (a == null || b == null) return a == b;
		return a == b || command == "bold" && weight(a) == weight(b) || isColor(command) && color(a) == color(b);
	}

	static function similar(command:String, a:Null<String>, b:Null<String>):Bool {
		if (same(command, a, b)) return true;
		if (command != "fontsize" || a == null || b == null) return false;
		var i = SIZES.indexOf(a), j = SIZES.indexOf(b);
		return i > 0 && b == PIXELS[i] + "px" || j > 0 && a == PIXELS[j] + "px";
	}

	// #rrggbb, of a colour with no alpha
	static function simpleColor(v:String):Null<String> {
		var c = color(v);
		if (c == null || !StringTools.startsWith(c, "rgb(")) return null;
		return "#" + [for (p in c.substring(4, c.length - 1).split(",")) StringTools.hex(Std.parseInt(StringTools.trim(p)), 2).toLowerCase()].join("");
	}

	// ---- font sizes

	// (the legacy size 1 to 7 a number is, a signed one from 3)
	static function legacyNumber(v:String):Int {
		v = StringTools.trim(v);
		if (!~/^[-+]?[0-9]+(\.[0-9]+)?([eE][-+]?[0-9]+)?$/.match(v)) return 0;
		var c = v.charAt(0), n = Std.parseInt(c == "+" || c == "-" ? v.substr(1) : v);
		n = c == "+" ? 3 + n : c == "-" ? 3 - n : n;
		return n < 1 ? 1 : n > 7 ? 7 : n;
	}

	static function legacySize(v:Null<String>):String {
		if (v == null) return "";
		var n = legacyNumber(v);
		if (n == 0) n = SIZES.indexOf(v);
		if (n > 0) return Std.string(n);
		var unit = switch v.substr(v.length - 2) {
			case "px": 1.0;
			case "pt": 4 / 3;
			case "pc": 16.0;
			case "in": 96.0;
			case "cm": 96 / 2.54;
			case "mm": 96 / 25.4;
			case _: return "";
		}
		var px = Math.floor(Std.parseFloat(v) * unit);
		for (i in 1...7) if (px < (PIXELS[i] + PIXELS[i + 1]) / 2) return Std.string(i);
		return "7";
	}

	// ---- an element's values

	static function effectiveValue(n:Null<Node>, command:String):Null<String> {
		if (!isElement(n)) n = n == null ? null : n.parentElement;
		if (n == null) return null;
		switch command {
			case "createlink" | "unlink":
				while (n != null && !isLink(n)) n = n.parentNode;
				return n == null ? null : (cast n : Element).getAttribute("href");
			case "backcolor" | "hilitecolor":
				while (true) {
					var v = Styles.computed(cast n, "background-color");
					if (v != "" && v != "rgba(0, 0, 0, 0)" && v != "transparent" || n.parentElement == null) return v;
					n = n.parentElement;
				}
			case "subscript" | "superscript":
				var sub = false, sup = false;
				while (isInline(n)) {
					if (is(n, "sub")) sub = true else if (is(n, "sup")) sup = true;
					n = n.parentNode;
				}
				return sub && sup ? "mixed" : sub ? "subscript" : sup ? "superscript" : null;
			case "strikethrough" | "underline":
				var line = command == "underline" ? command : "line-through";
				while (isElement(n)) {
					if (Styles.computed(cast n, "text-decoration-line").indexOf(line) >= 0) return line;
					n = n.parentNode;
				}
				return null;
			case _:
				return Styles.computed(cast n, property(command));
		}
	}

	static function isLink(n:Null<Node>):Bool
		return is(n, "a") && (cast n : Element).hasAttribute("href");

	static function specifiedValue(n:Node, command:String):Null<String> {
		var el:Element = cast n;
		switch command {
			case "createlink" | "unlink": return isLink(el) ? el.getAttribute("href") : null;
			case "subscript" | "superscript": return is(el, "sup") ? "superscript" : is(el, "sub") ? "subscript" : null;
			case "strikethrough" | "underline":
				var line = command == "underline" ? command : "line-through", v = decoration(el);
				if (v != "") return v.indexOf(line) >= 0 ? line : null;
				return (command == "underline" ? is(el, "u") : any(el, ["s", "strike"])) ? line : null;
			case "backcolor" | "hilitecolor": if (display(el) != "inline") return null;
			case _:
		}
		var v = styleOf(el, property(command));
		if (v != "") return v;
		if (is(el, "font")) {
			switch command {
				case "forecolor": return el.getAttribute("color");
				case "fontname": return el.getAttribute("face");
				case "fontsize":
					var size = el.getAttribute("size");
					return size == null ? null : SIZES[legacyNumber(size)];
				case _:
			}
		}
		if (command == "bold" && any(el, ["b", "strong"])) return "bold";
		if (command == "italic" && any(el, ["i", "em"])) return "italic";
		return null;
	}

	// (the nearest element that specifies one, the node's own or an ancestor's)
	static function specifier(n:Node, command:String):Null<Node> {
		var a:Null<Node> = isElement(n) ? n : n.parentNode;
		while (isElement(a) && specifiedValue(a, command) == null) a = a.parentNode;
		return isElement(a) ? a : null;
	}

	function record(nodes:Array<Node>):Array<Recorded> {
		var out:Array<Recorded> = [];
		for (n in nodes) for (command in INLINE) {
			var a = specifier(n, command);
			out.push({node: n, command: command, value: a == null ? null : specifiedValue(a, command)});
		}
		return out;
	}

	function restore(records:Array<Recorded>)
		for (r in records) {
			var a = specifier(r.node, r.command);
			if (r.value == null) {
				if (a != null) pushDown(r.node, r.command, null);
			} else if (a == null || !same(r.command, specifiedValue(a, r.command), r.value)) force(r.node, r.command, r.value);
		}

	// ---- changing them

	function reorder(n:Null<Node>, command:String, value:String) {
		var c = n;
		while (isModifiable(c) && c.firstChild != null && c.firstChild == c.lastChild && isModifiable(c.firstChild)
			&& (!isSimpleModifiable(c) || !same(command, specifiedValue(c, command), value)))
			c = c.firstChild;
		if (c == n || !isSimpleModifiable(c) || !same(command, specifiedValue(c, command), value) || !similar(command, effectiveValue(c, command), value)) return;
		while (c.firstChild != null) move(c.firstChild, c.parentNode, index(c));
		EditTree.after(c, n);
		move(n, c, -1);
	}

	function clear(el:Element, command:String) {
		if (!isEditable(el) || specifiedValue(el, command) == null) return;
		if (isSimpleModifiable(el)) {
			for (c in children(el)) move(c, el.parentNode, index(el));
			EditTree.remove(el);
			return;
		}
		switch command {
			case "strikethrough" | "underline":
				var line = command == "underline" ? command : "line-through", v = decoration(el);
				if (v.indexOf(line) >= 0) setStyle(el, "text-decoration", StringTools.trim(StringTools.replace(v, line, "")));
			case "createlink" | "unlink": el.removeAttribute("href");
			case _:
				if (property(command) != null) setStyle(el, property(command), "");
				if (is(el, "font")) switch command {
					case "forecolor": el.removeAttribute("color");
					case "fontname": el.removeAttribute("face");
					case "fontsize": el.removeAttribute("size");
					case _:
				}
		}
		if (specifiedValue(el, command) != null) rename(el, "span");
	}

	function pushDown(n:Node, command:String, value:Null<String>) {
		if (!isElement(n.parentNode) || similar(command, effectiveValue(n, command), value)) return;
		var list:Array<Node> = [], a = n.parentNode;
		while (isElement(a) && isEditable(a) && !similar(command, effectiveValue(a, command), value)) {
			list.push(a);
			a = a.parentNode;
		}
		if (list.length == 0) return;
		var top = list[list.length - 1], propagated = specifiedValue(top, command);
		if (propagated == null && value != null) return;
		if (value != null && !similar(command, effectiveValue(top.parentNode, command), value)) return;
		while (list.length > 0) {
			a = list.pop();
			var own = specifiedValue(a, command), inside = children(a);
			if (own != null) {
				propagated = own;
				clear(cast a, command);
			}
			for (c in inside) {
				if (c == n || c == list[list.length - 1]) continue;
				var v = isElement(c) ? specifiedValue(c, command) : null;
				if (v == null || same(command, propagated, v)) force(c, command, propagated);
			}
		}
	}

	function force(n:Node, command:String, value:Null<String>) {
		if (n.parentNode == null || value == null) return;
		var spans = allowed(n, "span");
		if (spans) {
			reorder(n.previousSibling, command, value);
			reorder(n.nextSibling, command, value);
			wrap([n], s -> isSimpleModifiable(s) && same(command, specifiedValue(s, command), value) && similar(command, effectiveValue(s, command), value));
		}
		if (isInvisible(n) || similar(command, effectiveValue(n, command), value)) return;
		if (!spans) {
			forceInside(n, command, value);
			return;
		}
		var to = wrapper(n, command, value);
		n.parentNode.insertBefore(to, n);
		var name = property(command);
		if (name != null && !similar(command, effectiveValue(to, command), value)) setStyle(to, name, value);
		if ((command == "strikethrough" || command == "underline") && effectiveValue(to, command) != value) setStyle(to, "text-decoration", value);
		move(n, to, -1);
		if (!isElement(n) || same(command, effectiveValue(n, command), value) || command == "fontsize" && similar(command, effectiveValue(n, command), value)) return;
		move(n, to.parentNode, index(to));
		EditTree.remove(to);
		forceInside(n, command, value);
	}

	function forceInside(n:Node, command:String, value:String) {
		var inside = children(n).filter(c -> {
			var v = isElement(c) ? specifiedValue(c, command) : null;
			return v == null || same(command, value, v);
		});
		for (c in inside) force(c, command, value);
	}

	function wrapper(n:Node, command:String, value:String):Element {
		function make(tag:String, ?attribute:String, ?v:String) {
			var el = doc.createElement(tag);
			if (attribute != null) el.setAttribute(attribute, v);
			return el;
		}
		switch command {
			case "subscript" | "superscript": return make(value == "subscript" ? "sub" : "sup");
			case "createlink" | "unlink":
				for (a in ancestors(n)) if (is(a, "a")) rename(cast a, "span");
				return make("a", "href", value);
			case "fontsize" if (SIZES.indexOf(value) > 0 && (!css || value == "xxx-large")): return make("font", "size", Std.string(SIZES.indexOf(value)));
			case _:
		}
		return if (css) make("span") else switch command {
			case "bold" if (weight(value) == "700"): make("b");
			case "italic" if (value == "italic"): make("i");
			case "strikethrough": make("strike");
			case "underline": make("u");
			case "forecolor" if (simpleColor(value) != null): make("font", "color", simpleColor(value));
			case "fontname": make("font", "face", value);
			case _: make("span");
		}
	}

	// the selection's value for a command: where there's nothing to format, what typing there takes on
	function setSelection(command:String, value:Null<String>) {
		var r = active();
		if (effective(r, isFormattable).length == 0) {
			if (isToggle(command)) setState(command, activated(command, value));
			if (command == "subscript") setState("superscript", null);
			if (command == "superscript") setState("subscript", null);
			if (value == null) setValue(command, null)
			else if (!isToggle(command)) setValue(command, value);
			return;
		}
		splitEdges();
		for (n in effective(active(), n -> isElement(n) && isEditable(n))) clear(cast n, command);
		for (n in effective(active(), isEditable)) {
			pushDown(n, command, value);
			if (allowed(n, "span")) force(n, command, value);
		}
	}

	// (the text nodes the selection starts and ends in split there)
	function splitEdges() {
		var r = active(), n = r.startContainer, offset = r.startOffset;
		if (isText(n) && isEditable(n) && offset != 0 && offset != length(n)) {
			var rest = (cast n : Text).splitText(offset);
			r = active();
			select(rest, 0, r.endContainer, r.endOffset);
		}
		r = active();
		n = r.endContainer;
		offset = r.endOffset;
		if (isText(n) && isEditable(n) && offset != 0 && offset != length(n)) (cast n : Text).splitText(offset);
	}
}
