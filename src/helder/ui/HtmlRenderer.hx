package helder.ui;

import helder.dom.CharacterData;
import helder.dom.Document;
import helder.dom.Element;
import helder.dom.Node;

// helder.view's renderer for helder.dom (helder.dom.Node names it:
// @:rendered): markup's lowercase tags are HTML elements, made in the
// document of the window that shows them. Attributes follow Html's rules
// (className is class, a false flag no attribute), a style object is its
// CSS text, on* listens (onClick: click, on:my-event: my-event), a marker
// is a comment.
#if !macro
@:build(helder.ui.HtmlTags.build())
#end
class HtmlRenderer #if !macro implements helder.view.Renders<Node> #end {
	// (where elements are made, when first asked for, not when statics are
	// set: helder.dom's tables may come after; inserted elsewhere, they are adopted)
	static var made:Null<Document> = null;

	static function doc():Document
		return made ?? (made = new Document().implementation.createHTMLDocument());

	// (an element by a name known only when the program runs: every tag's part and what it needs)
	public static function createElement(tag:String):Node {
		#if !macro
		helder.css.CssUserAgentParts.everything();
		helder.ui.flow.TableFlow.use();
		helder.ui.box.DocumentView.useCounters();
		#end
		return doc().createElement(tag);
	}

	public static inline function createText(text:String):Node
		return doc().createTextNode(text);

	public static inline function createMarker(name:String):Node
		return doc().createComment(name);

	public static inline function setText(node:Node, text:String)
		(cast node : CharacterData).data = text;

	public static inline function holdsText(el:Node):Bool
		return false;

	public static function setProperty(el:Node, name:String, value:Null<Dynamic>) {
		var e:Element = cast el;
		switch name {
			case "textContent":
				e.textContent = value == null ? "" : Std.string(value);
			case "innerHTML":
				e.innerHTML = value == null ? "" : Std.string(value);
			case _:
				var n = Html.attributeName(name), v = Html.attributeValue(n, value);
				if (v == null) e.removeAttribute(n) else e.setAttribute(n, v);
		}
	}

	public static function setStyle(el:Node, value:Dynamic) {
		var e:Element = cast el;
		if (Std.isOfType(value, CompiledStyle)) {
			var c:CompiledStyle = value;
			helder.css.CssInline.remember(c.text, c.sheet);
			e.setAttribute("style", c.text);
			return;
		}
		var s = Html.style(value);
		if (s == "") e.removeAttribute("style") else e.setAttribute("style", s);
	}

	// a style where markup writes it: a literal's declarations compiled at
	// build time; another, made when the program runs, parsed (the parser
	// linked by its use)
	public static macro function styleOf(value:haxe.macro.Expr):haxe.macro.Expr
		return switch value.expr {
			case EConst(CString(s, _)):
				macro new helder.ui.HtmlRenderer.CompiledStyle($v{s}, helder.css.CssTheme.sheet($v{"*{" + s + "}"}));
			case _:
				macro helder.ui.HtmlRenderer.styleValue($value);
		}

	// a style made when the program runs: read by the parser
	public static function styleValue(value:Dynamic):Dynamic {
		helder.css.CssInline.parsing();
		return value;
	}

	public static function listen(el:Node, name:String, handler:Dynamic)
		el.addEventListener(eventName(name), handler);

	// (onClick: click; on:my-event: my-event)
	public static function eventName(name:String):String
		return StringTools.startsWith(name, "on:") ? name.substr(3) : name.substr(2).toLowerCase();

	public static inline function insert(parent:Node, node:Node, before:Null<Node>)
		parent.insertBefore(node, before);

	public static inline function remove(parent:Node, node:Node)
		parent.removeChild(node);

	public static inline function parentOf(node:Node):Null<Node>
		return node.parentNode;

	public static function arrange(parent:Node, nodes:Array<Node>, before:Node)
		for (n in nodes)
			parent.insertBefore(n, before);

	public static inline function isNode(v:Dynamic):Bool
		return Std.isOfType(v, Node);
}

// a literal style's text and its declarations, compiled
class CompiledStyle {
	public final text:String;
	public final sheet:helder.css.CssSheet;

	public function new(text, sheet) {
		this.text = text;
		this.sheet = sheet;
	}
}
