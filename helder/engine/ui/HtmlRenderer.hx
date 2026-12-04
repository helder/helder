package helder.engine.ui;

import helder.engine.dom.CharacterData;
import helder.engine.dom.Document;
import helder.engine.dom.Element;
import helder.engine.dom.Node;

// helder.view's renderer for helder.engine.dom (helder.engine.dom.Node names it:
// @:rendered): markup's lowercase tags are HTML elements, made in the
// document of the window that shows them. Attributes follow Html's rules
// (className is class, a false flag no attribute), a style object is its
// CSS text, on* listens (onClick: click, on:my-event: my-event), a marker
// is a comment.
#if !macro
@:build(helder.engine.ui.HtmlTags.build())
#end
class HtmlRenderer #if !macro implements helder.view.Renders<Node> #end {
	// (where elements are made, when first asked for, not when statics are
	// set: helder.engine.dom's tables may come after; inserted elsewhere, they are adopted)
	static var made:Null<Document> = null;

	static function doc():Document
		return made ?? (made = new Document().implementation.createHTMLDocument());

	// (an element by a name known only when the program runs: every tag's part and what it needs)
	@:world.opens("an element by a name made when the program runs")
	public static function createElement(tag:String):Node {
		#if !macro
		HtmlOpen.use();
		helder.engine.css.CssUserAgentParts.everything();
		helder.engine.ui.flow.TableFlow.use();
		helder.engine.ui.box.DocumentView.useCounters();
		#end
		return Html.isSvgTag(tag) ? doc().createElementNS(Html.SVG_NS, Html.localName(tag)) : doc().createElement(tag);
	}

	public static inline function createText(text:String):Node
		return doc().createTextNode(text);

	public static inline function createMarker(name:String):Node
		return doc().createComment(name);

	public static inline function setText(node:Node, text:String)
		(cast node : CharacterData).data = text;

	public static inline function holdsText(el:Node):Bool
		return false;

	// (a literal name resolved where markup writes it: innerHTML, which
	// opens the world, linked only where written; a name known when the
	// program runs, every one)
	// (each at the markup's position: World's report names it)
	public static macro function setProperty(el:haxe.macro.Expr, name:haxe.macro.Expr, value:haxe.macro.Expr):haxe.macro.Expr {
		var at = haxe.macro.Context.currentPos();
		return switch literal(name).expr {
			case EConst(CString("innerHTML", _)): macro @:pos(at) helder.engine.ui.HtmlRenderer.setInner($el, $value);
			case EConst(CString("textContent", _)): macro @:pos(at) helder.engine.ui.HtmlRenderer.setTextContent($el, $value);
			case EConst(CString("style", _)): macro @:pos(at) helder.engine.ui.HtmlRenderer.setStyleNamed($el, "style", $value);
			case EConst(CString("value", _)): macro @:pos(at) helder.engine.ui.HtmlRenderer.setValue($el, "value", $value);
			case EConst(CString("checked", _)): macro @:pos(at) helder.engine.ui.HtmlRenderer.setChecked($el, "checked", $value);
			case EConst(CString(_, _)): macro @:pos(at) helder.engine.ui.HtmlRenderer.setAttribute($el, $name, $value);
			case _: macro @:pos(at) helder.engine.ui.HtmlRenderer.setNamed($el, $name, $value);
		}
	}

	// (the function setting a property named by a literal: Renders' setter)
	public static macro function setter(name:haxe.macro.Expr):haxe.macro.Expr {
		var at = haxe.macro.Context.currentPos();
		return switch literal(name).expr {
			case EConst(CString("innerHTML", _)): macro @:pos(at) helder.engine.ui.HtmlRenderer.setInner;
			case EConst(CString("textContent", _)): macro @:pos(at) helder.engine.ui.HtmlRenderer.setTextContent;
			case EConst(CString("style", _)): macro @:pos(at) helder.engine.ui.HtmlRenderer.setStyleNamed;
			case EConst(CString("value", _)): macro @:pos(at) helder.engine.ui.HtmlRenderer.setValue;
			case EConst(CString("checked", _)): macro @:pos(at) helder.engine.ui.HtmlRenderer.setChecked;
			case EConst(CString(_, _)): macro @:pos(at) helder.engine.ui.HtmlRenderer.setAttribute;
			case _: macro @:pos(at) helder.engine.ui.HtmlRenderer.setNamed;
		}
	}

	// (what setter resolves, by name, for TypeScript's markup: Renders' setterTable)
	public static macro function setterTable():haxe.macro.Expr
		return macro [
			{name: "innerHTML", fn: "helder.engine.ui.HtmlRenderer.setInner"},
			{name: "textContent", fn: "helder.engine.ui.HtmlRenderer.setTextContent"},
			{name: "style", fn: "helder.engine.ui.HtmlRenderer.setStyleNamed"},
			{name: "value", fn: "helder.engine.ui.HtmlRenderer.setValue"},
			{name: "checked", fn: "helder.engine.ui.HtmlRenderer.setChecked"},
			{name: "*", fn: "helder.engine.ui.HtmlRenderer.setAttribute", any: true}
		];

	#if macro
	// (a name, its metadata (markup's @:lenient) taken off)
	static function literal(e:haxe.macro.Expr):haxe.macro.Expr
		return switch e.expr {
			case EMeta(_, x) | EParenthesis(x): literal(x);
			case _: e;
		}
	#end

	@:world.opens("a property named when the program runs")
	@:noCompletion public static function setNamed(el:Node, name:String, value:Null<Dynamic>)
		switch name {
			case "textContent": setTextContent(el, value);
			case "innerHTML": setInner(el, value);
			case "style": setStyleNamed(el, name, value);
			case "value": setValue(el, name, value);
			case "checked": setChecked(el, name, value);
			case _: setAttribute(el, name, value);
		}

	@:noCompletion public static function setValue(el:Node, name:String, value:Null<Dynamic>) {
		if (Std.isOfType(el, helder.engine.dom.HTMLInputElement)) {
			var input:helder.engine.dom.HTMLInputElement = cast el;
			var s = value == null ? "" : Std.string(value);
			if (input.value != s) input.value = s;
		} else if (Std.isOfType(el, helder.engine.dom.HTMLTextAreaElement)) {
			var area:helder.engine.dom.HTMLTextAreaElement = cast el;
			var s = value == null ? "" : Std.string(value);
			if (area.value != s) area.value = s;
		} else if (Std.isOfType(el, helder.engine.dom.HTMLSelectElement)) {
			var sel:helder.engine.dom.HTMLSelectElement = cast el;
			var s = value == null ? "" : Std.string(value);
			if (sel.value != s) sel.value = s;
		} else {
			setAttribute(el, name, value);
		}
	}

	@:noCompletion public static function setChecked(el:Node, name:String, value:Null<Dynamic>) {
		if (Std.isOfType(el, helder.engine.dom.HTMLInputElement)) {
			var input:helder.engine.dom.HTMLInputElement = cast el;
			var b = value == true || (value != null && value != false && value != "");
			if (input.checked != b) input.checked = b;
		} else {
			setAttribute(el, name, value);
		}
	}

	// (a style bound by name: one made when the program runs)
	@:world.opens("a style made when the program runs")
	@:noCompletion public static function setStyleNamed(el:Node, name:String, value:Null<Dynamic>)
		setStyle(el, styleValue(value));

	@:noCompletion public static function setTextContent(el:Node, value:Null<Dynamic>)
		(cast el : Element).textContent = value == null ? "" : Std.string(value);

	@:world.opens("innerHTML of a run-time string")
	@:noCompletion public static function setInner(el:Node, value:Null<Dynamic>) {
		#if !macro HtmlOpen.use(); #end
		(cast el : Element).innerHTML = value == null ? "" : Std.string(value);
	}

	@:noCompletion public static function setAttribute(el:Node, name:String, value:Null<Dynamic>) {
		var e:Element = cast el;
		var n = Html.attributeName(name), v = Html.attributeValue(n, value);
		if (v == null) e.removeAttribute(n) else e.setAttribute(n, v);
	}

	public static function setStyle(el:Node, value:Dynamic) {
		var e:Element = cast el;
		if (Std.isOfType(value, LiteralStyle)) {
			e.setAttribute("style", (value : LiteralStyle).text);
			return;
		}
		var s = Html.style(value);
		if (s == "") e.removeAttribute("style") else e.setAttribute("style", s);
	}

	// a style where markup writes it: a literal compiled at build time
	// (CompiledSheet's, for CompiledStyles), its text the attribute; one a
	// closed world can't hold, or one made when the program runs, read by
	// the cascade (the world opened)
	public static macro function styleOf(value:haxe.macro.Expr):haxe.macro.Expr
		return switch value.expr {
			case EConst(CString(s, _)):
				var info = haxe.macro.Context.getPosInfos(value.pos), file = info.file;
				// (what helder doesn't support: the build's errors, at their place in the literal)
				var text = ".s{" + s + "}";
				var errors = [for (d in helder.engine.css.CssSupport.check(helder.core.css.Css.sheet(text), file, text, false)) d];
				for (k in 0...errors.length) {
					var d = errors[k], at = info.min + 1 + d.start - 3;
					var pos = haxe.macro.Context.makePosition({file: file, min: at, max: at + d.end - d.start});
					if (k < errors.length - 1) haxe.macro.Context.reportError('style: ${d.message}', pos) else haxe.macro.Context.error('style: ${d.message}', pos);
				}
				var sheet = helder.engine.css.CssSheet.parse("*{" + s + "}", Author);
				var c = helder.engine.ui.CompiledSheet.compile(sheet);
				if (c.why != null) {
					macro @:pos(value.pos) helder.engine.ui.HtmlRenderer.styleCascaded($value);
				} else {
					var data = helder.engine.css.CssSheetData.encode(sheet, false);
					macro {
						$b{helder.engine.ui.CompiledValues.links(c.kinds)};
						helder.engine.ui.HtmlRenderer.literal($v{s}, $v{c.data}, $v{data});
					}
				}
			case _:
				macro @:pos(value.pos) helder.engine.ui.HtmlRenderer.styleValue($value);
		}

	#if !macro
	@:noCompletion public static function literal(text:String, compiled:String, data:String):LiteralStyle {
		CompiledStyles.literal(text, compiled);
		helder.engine.css.CssInline.compiled(text, data);
		return new LiteralStyle(text);
	}
	#end

	// (a literal style no Style holds: read by the cascade)
	@:world.opens("a style only the cascade holds")
	@:noCompletion public static function styleCascaded(value:Dynamic):Dynamic
		return styleValue(value);

	// a style made when the program runs: read by the cascade
	@:world.opens("a style made when the program runs")
	public static function styleValue(value:Dynamic):Dynamic {
		#if !macro
		HtmlOpen.use();
		helder.engine.css.CssInline.parsing();
		#end
		return value;
	}

	public static function listen(el:Node, name:String, handler:Dynamic)
		el.addEventListener(eventName(name), handler);

	// (onClick: click, onDoubleClick: dblclick; on:my-event: my-event)
	public static function eventName(name:String):String
		return StringTools.startsWith(name, "on:") ? name.substr(3) : name == "onDoubleClick" ? "dblclick" : name.substr(2).toLowerCase();

	public static inline function insert(parent:Node, node:Node, before:Null<Node>)
		parent.insertBefore(node, before);

	public static inline function remove(parent:Node, node:Node)
		parent.removeChild(node);

	public static inline function parentOf(node:Node):Null<Node>
		return node.parentNode;

	// (from the end, each before the one after it: those in place already left there, a list grown at its end
	// moving none of its rows)
	public static function arrange(parent:Node, nodes:Array<Node>, before:Node) {
		var next = before, k = nodes.length;
		while (--k >= 0) {
			var n = nodes[k];
			if (n.parentNode != parent || n.nextSibling != next) parent.insertBefore(n, next);
			next = n;
		}
	}

	public static inline function isNode(v:Dynamic):Bool
		return Std.isOfType(v, Node);
}

// a literal style's text, its declarations compiled (CompiledStyles')
class LiteralStyle {
	public final text:String;

	public function new(text)
		this.text = text;
}
