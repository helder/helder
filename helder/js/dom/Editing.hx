package helder.js.dom;

import helder.engine.dom.CharacterData;
import helder.engine.dom.DOMException;
import helder.engine.dom.Document;
import helder.engine.dom.DocumentFragment;
import helder.engine.dom.Element;
import helder.engine.dom.Event;
import helder.engine.dom.InputEvent;
import helder.engine.dom.KeyboardEvent;
import helder.engine.dom.Names;
import helder.engine.dom.Namespaces;
import helder.engine.dom.Node;
import helder.engine.dom.Range;
import helder.engine.dom.Selection;
import helder.engine.dom.Text;
import helder.js.Lib.*;
import helder.js.dom.Bind.*;

private class DocState {
	public var designMode = false;
	public var styleWithCSS = false;
	public var defaultParagraphSeparator = "div";
	public var overrides:Map<String, String> = new Map();
	public var overrideNode:Null<Node> = null;
	public var overrideOffset = -1;
	public var keyHooked = false;

	public function new() {}

	public function clearOverrides() {
		overrides = new Map();
		overrideNode = null;
		overrideOffset = -1;
	}
}

// HTML Editing APIs (W3C execCommand / HTML contenteditable & designMode):
// document.designMode, HTMLElement.contentEditable / isContentEditable,
// document.execCommand / queryCommand{Supported,Enabled,State,Indeterm,Value},
// and interactive keyboard editing for focused contenteditable hosts.
@:access(helder.engine.dom.Document)
@:access(helder.engine.dom.Element)
@:access(helder.engine.dom.Node)
@:access(helder.engine.dom.Range)
@:access(helder.engine.dom.Selection)
class Editing {
	static final states = new haxe.ds.ObjectMap<Document, DocState>();

	static final SUPPORTED:Map<String, Bool> = [
		"bold" => true,
		"italic" => true,
		"underline" => true,
		"strikethrough" => true,
		"subscript" => true,
		"superscript" => true,
		"forecolor" => true,
		"backcolor" => true,
		"hilitecolor" => true,
		"fontname" => true,
		"fontsize" => true,
		"removeformat" => true,
		"inserttext" => true,
		"inserthtml" => true,
		"insertlinebreak" => true,
		"insertparagraph" => true,
		"inserthorizontalrule" => true,
		"insertimage" => true,
		"delete" => true,
		"forwarddelete" => true,
		"formatblock" => true,
		"insertorderedlist" => true,
		"insertunorderedlist" => true,
		"indent" => true,
		"outdent" => true,
		"justifyleft" => true,
		"justifycenter" => true,
		"justifyright" => true,
		"justifyfull" => true,
		"createlink" => true,
		"unlink" => true,
		"selectall" => true,
		"stylewithcss" => true,
		"usecss" => true,
		"defaultparagraphseparator" => true
	];

	static final BLOCK_TAGS:Map<String, Bool> = [
		"address" => true, "article" => true, "aside" => true, "blockquote" => true, "dd" => true,
		"details" => true, "dialog" => true, "div" => true, "dl" => true, "dt" => true, "fieldset" => true,
		"figcaption" => true, "figure" => true, "footer" => true, "form" => true, "h1" => true, "h2" => true,
		"h3" => true, "h4" => true, "h5" => true, "h6" => true, "header" => true, "hgroup" => true, "hr" => true,
		"li" => true, "main" => true, "nav" => true, "ol" => true, "p" => true, "pre" => true, "section" => true,
		"table" => true, "tbody" => true, "td" => true, "tfoot" => true, "th" => true, "thead" => true, "tr" => true,
		"ul" => true
	];

	static final FORMATTABLE_BLOCKS:Map<String, Bool> = [
		"address" => true, "article" => true, "aside" => true, "blockquote" => true, "dd" => true,
		"div" => true, "dl" => true, "dt" => true, "footer" => true, "h1" => true, "h2" => true,
		"h3" => true, "h4" => true, "h5" => true, "h6" => true, "header" => true, "hgroup" => true,
		"main" => true, "nav" => true, "p" => true, "pre" => true, "section" => true
	];

	static final HEADING_TAGS:Map<String, Bool> = [
		"h1" => true, "h2" => true, "h3" => true, "h4" => true, "h5" => true, "h6" => true
	];

	static final FORMAT_REMOVE_TAGS:Map<String, Bool> = [
		"acronym" => true, "b" => true, "bdi" => true, "bdo" => true, "big" => true, "blink" => true,
		"cite" => true, "code" => true, "del" => true, "dfn" => true, "em" => true, "font" => true,
		"i" => true, "ins" => true, "kbd" => true, "mark" => true, "nobr" => true, "q" => true,
		"s" => true, "samp" => true, "small" => true, "span" => true, "strike" => true, "strong" => true,
		"sub" => true, "sup" => true, "tt" => true, "u" => true, "var" => true
	];

	static final VOID_TAGS:Map<String, Bool> = [
		"area" => true, "base" => true, "br" => true, "col" => true, "embed" => true, "hr" => true,
		"img" => true, "input" => true, "link" => true, "meta" => true, "param" => true, "source" => true,
		"track" => true, "wbr" => true
	];

	static final NAMED_COLORS:Map<String, String> = [
		"black" => "rgb(0, 0, 0)",
		"silver" => "rgb(192, 192, 192)",
		"gray" => "rgb(128, 128, 128)",
		"grey" => "rgb(128, 128, 128)",
		"white" => "rgb(255, 255, 255)",
		"maroon" => "rgb(128, 0, 0)",
		"red" => "rgb(255, 0, 0)",
		"purple" => "rgb(128, 0, 128)",
		"fuchsia" => "rgb(255, 0, 255)",
		"magenta" => "rgb(255, 0, 255)",
		"green" => "rgb(0, 128, 0)",
		"lime" => "rgb(0, 255, 0)",
		"olive" => "rgb(128, 128, 0)",
		"yellow" => "rgb(255, 255, 0)",
		"navy" => "rgb(0, 0, 128)",
		"blue" => "rgb(0, 0, 255)",
		"teal" => "rgb(0, 128, 128)",
		"aqua" => "rgb(0, 255, 255)",
		"cyan" => "rgb(0, 255, 255)",
		"orange" => "rgb(255, 165, 0)",
		"pink" => "rgb(255, 192, 203)",
		"brown" => "rgb(165, 42, 42)",
		"transparent" => "rgba(0, 0, 0, 0)"
	];

	static final FONT_SIZE_CSS:Array<String> = [
		"", "x-small", "small", "medium", "large", "x-large", "xx-large", "xxx-large"
	];

	static function stateOf(doc:Document):DocState {
		var s = states.get(doc);
		if (s == null) {
			s = new DocState();
			states.set(doc, s);
		}
		return s;
	}

	public static function isDesignMode(doc:Null<Document>):Bool {
		if (doc == null) return false;
		var s = states.get(doc);
		return s != null && s.designMode;
	}

	public static function isContentEditable(el:Null<Element>):Bool {
		var cur:Null<Node> = el;
		while (cur != null) {
			if (cur.nodeType == Node.ELEMENT_NODE) {
				var e:Element = cast cur;
				var ce = e.getAttribute("contenteditable");
				if (ce != null) {
					switch Names.lower(ce) {
						case "" | "true" | "plaintext-only":
							return true;
						case "false":
							return false;
						case _:
					}
				}
			} else if (cur.nodeType == Node.DOCUMENT_NODE) {
				return isDesignMode(cast cur);
			} else {
				return false;
			}
			cur = cur.parentNode;
		}
		return false;
	}

	public static function isPlaintextOnly(node:Null<Node>):Bool {
		var cur:Null<Node> = node;
		while (cur != null) {
			if (cur.nodeType == Node.ELEMENT_NODE) {
				var e:Element = cast cur;
				var ce = e.getAttribute("contenteditable");
				if (ce != null) {
					switch Names.lower(ce) {
						case "plaintext-only":
							return true;
						case "" | "true" | "false":
							return false;
						case _:
					}
				}
			} else if (cur.nodeType == Node.DOCUMENT_NODE) {
				return false;
			} else {
				return false;
			}
			cur = cur.parentNode;
		}
		return false;
	}

	public static function editingHostOf(node:Null<Node>):Null<Element> {
		if (node == null) return null;
		var doc = node.nodeType == Node.DOCUMENT_NODE ? (cast node : Document) : node.ownerDocument;
		// Check if node is connected to doc without crossing a ShadowRoot
		var root:Node = node;
		while (root.parentNode != null) root = root.parentNode;
		if (root.nodeType == Node.DOCUMENT_NODE && isDesignMode(cast root)) {
			// Still respect explicit contenteditable="false"
			var el:Null<Element> = node.nodeType == Node.ELEMENT_NODE ? cast node : node.parentElement;
			if (el != null && !isContentEditable(el)) return null;
			var d:Document = cast root;
			return d.body ?? d.documentElement;
		}
		var el:Null<Element> = node.nodeType == Node.ELEMENT_NODE ? cast node : node.parentElement;
		if (el == null || !isContentEditable(el)) return null;
		while (el.parentElement != null && isContentEditable(el.parentElement)) {
			el = el.parentElement;
		}
		return el;
	}

	static inline function isEditableNode(node:Null<Node>):Bool {
		if (node == null) return false;
		if (node.nodeType == Node.ELEMENT_NODE) return isContentEditable(cast node);
		return node.parentElement != null && isContentEditable(node.parentElement);
	}

	public static function setup() {
		var d = proto("Document");
		var h = proto("HTMLElement");
		inline function doc(t:Dynamic):Document
			return self(t, Document);
		inline function el(t:Dynamic):Element
			return self(t, Element);

		attr(d, "designMode", t -> isDesignMode(doc(t)) ? "on" : "off", (t, v) -> {
			var dc = doc(t);
			var lo = Names.lower(str(v));
			if (lo == "on") {
				stateOf(dc).designMode = true;
				attachKeyboard(dc);
			} else if (lo == "off") {
				stateOf(dc).designMode = false;
			}
		});

		attr(h, "contentEditable", t -> {
			var v = el(t).getAttribute("contenteditable");
			if (v == null) return "inherit";
			return switch Names.lower(v) {
				case "" | "true": "true";
				case "false": "false";
				case "plaintext-only": "plaintext-only";
				case _: "inherit";
			}
		}, (t, v) -> {
			var e = el(t);
			var s = str(v);
			switch Names.lower(s) {
				case "inherit":
					e.removeAttribute("contenteditable");
				case "true":
					e.setAttribute("contenteditable", "true");
					if (e.doc != null) attachKeyboard(e.doc);
				case "false":
					e.setAttribute("contenteditable", "false");
				case "plaintext-only":
					e.setAttribute("contenteditable", "plaintext-only");
					if (e.doc != null) attachKeyboard(e.doc);
				case _:
					throw new DOMException("The value provided ('" + s + "') is not one of 'true', 'false', 'plaintext-only', or 'inherit'.", "SyntaxError");
			}
		});

		attr(h, "isContentEditable", t -> isContentEditable(el(t)));

		op(d, "execCommand", 1, (t, a) -> {
			var dc = doc(t);
			var cmd = str(a[0]);
			var valArg:Dynamic = arg(a, 2);
			var val = absent(valArg) ? "" : str(valArg);
			return execCommand(dc, cmd, val);
		});
		op(d, "queryCommandSupported", 1, (t, a) -> {
			doc(t);
			return queryCommandSupported(str(a[0]));
		});
		op(d, "queryCommandEnabled", 1, (t, a) -> queryCommandEnabled(doc(t), str(a[0])));
		op(d, "queryCommandState", 1, (t, a) -> queryCommandState(doc(t), str(a[0])));
		op(d, "queryCommandIndeterm", 1, (t, a) -> queryCommandIndeterm(doc(t), str(a[0])));
		op(d, "queryCommandValue", 1, (t, a) -> queryCommandValue(doc(t), str(a[0])));
	}

	public static function attachKeyboard(doc:Document) {
		var st = stateOf(doc);
		if (st.keyHooked) return;
		st.keyHooked = true;
		var handler:Event->Void = ev -> {
			if (!Std.isOfType(ev, KeyboardEvent)) return;
			handleKeyDown(doc, cast ev);
		};
		doc.listen("keydown", handler, handler);
	}

	public static function handleKeyDown(doc:Document, ev:KeyboardEvent):Bool {
		if (ev.defaultPrevented || ev.ctrlKey || ev.metaKey || ev.altKey) return false;
		var targetEl:Null<Element> = null;
		if (doc.focused != null && isContentEditable(doc.focused)) {
			targetEl = doc.focused;
		} else if (ev.target != null && Std.isOfType(ev.target, Element) && isContentEditable(cast ev.target)) {
			targetEl = cast ev.target;
		} else if (isDesignMode(doc)) {
			targetEl = doc.body ?? doc.documentElement;
		}
		if (targetEl == null) return false;
		var host = editingHostOf(targetEl);
		if (host == null) return false;

		var key = ev.key;
		var inputType:Null<String> = null;
		var data:Null<String> = null;
		var cmd:Null<String> = null;
		var cmdVal = "";
		if (key == "Backspace") {
			inputType = "deleteContentBackward";
			cmd = "delete";
		} else if (key == "Delete") {
			inputType = "deleteContentForward";
			cmd = "forwarddelete";
		} else if (key == "Enter") {
			if (ev.shiftKey || isPlaintextOnly(host)) {
				inputType = "insertLineBreak";
				cmd = "insertlinebreak";
			} else {
				inputType = "insertParagraph";
				cmd = "insertparagraph";
			}
		} else if (key.length == 1) {
			inputType = "insertText";
			data = key;
			cmd = "inserttext";
			cmdVal = key;
		} else {
			return false;
		}

		// Ensure selection is inside the editing host
		var sel = doc.getSelection();
		if (sel.rangeCount == 0 || editingHostOf(sel.getRangeAt(0).startContainer) != host) {
			sel.collapse(host, Node.childCount(host));
		}

		var before = new InputEvent("beforeinput", {
			bubbles: true,
			cancelable: true,
			composed: true,
			inputType: inputType,
			data: data
		});
		if (!targetEl.dispatchEvent(before)) return false;

		var ok = execCommand(doc, cmd, cmdVal);
		if (ok) {
			var after = new InputEvent("input", {
				bubbles: true,
				cancelable: false,
				composed: true,
				inputType: inputType,
				data: data
			});
			targetEl.dispatchEvent(after);
		}
		return ok;
	}

	public static function queryCommandSupported(commandId:String):Bool {
		return SUPPORTED.exists(Names.lower(commandId));
	}

	static function activeRange(doc:Document):Null<Range> {
		var sel = doc.getSelection();
		return sel.rangeCount > 0 ? sel.getRangeAt(0) : null;
	}

	static function activeEditingHost(doc:Document):Null<Element> {
		var r = activeRange(doc);
		if (r == null) return null;
		var h1 = editingHostOf(r.startContainer);
		if (h1 == null) return null;
		var h2 = editingHostOf(r.endContainer);
		if (h2 == null || h1 != h2) return null;
		return h1;
	}

	public static function queryCommandEnabled(doc:Document, commandId:String):Bool {
		var cmd = Names.lower(commandId);
		if (!SUPPORTED.exists(cmd)) return false;
		switch cmd {
			case "stylewithcss" | "usecss" | "defaultparagraphseparator":
				return true;
			case "selectall":
				return doc.body != null || doc.documentElement != null;
			case _:
				var host = activeEditingHost(doc);
				if (host == null) return false;
				if (isPlaintextOnly(host)) {
					return switch cmd {
						case "inserttext" | "inserthtml" | "insertlinebreak" | "insertparagraph" | "delete" | "forwarddelete": true;
						case _: false;
					}
				}
				return true;
		}
	}

	public static function queryCommandState(doc:Document, commandId:String):Bool {
		var cmd = Names.lower(commandId);
		var st = stateOf(doc);
		if (cmd == "stylewithcss") return st.styleWithCSS;
		if (cmd == "usecss") return !st.styleWithCSS;
		if (!queryCommandEnabled(doc, cmd)) return false;
		var host = activeEditingHost(doc);
		var r = activeRange(doc);
		if (host == null || r == null) return false;

		switch cmd {
			case "bold" | "italic" | "underline" | "strikethrough" | "subscript" | "superscript":
				var nodes = effectiveTextNodes(r, host);
				if (nodes.length == 0) {
					var ov = currentOverride(st, r, cmd);
					if (ov != null) return ov == "true";
					return hasInlineState(r.startContainer, host, cmd);
				}
				for (n in nodes) {
					if (!hasInlineState(n, host, cmd)) return false;
				}
				return true;
			case "insertorderedlist":
				return isInList(r, host, "ol");
			case "insertunorderedlist":
				return isInList(r, host, "ul");
			case "justifyleft" | "justifycenter" | "justifyright" | "justifyfull":
				var want = cmd == "justifyfull" ? "justify" : cmd.substr(7);
				var blocks = blocksInRange(r, host);
				if (blocks.length == 0) return effectiveAlign(r.startContainer, host) == want;
				for (b in blocks) {
					if (effectiveAlign(b, host) != want) return false;
				}
				return true;
			case _:
				return false;
		}
	}

	public static function queryCommandIndeterm(doc:Document, commandId:String):Bool {
		var cmd = Names.lower(commandId);
		if (!queryCommandEnabled(doc, cmd)) return false;
		var host = activeEditingHost(doc);
		var r = activeRange(doc);
		if (host == null || r == null || r.collapsed) return false;

		switch cmd {
			case "bold" | "italic" | "underline" | "strikethrough" | "subscript" | "superscript":
				var nodes = effectiveTextNodes(r, host);
				if (nodes.length <= 1) return false;
				var first = hasInlineState(nodes[0], host, cmd);
				for (i in 1...nodes.length) {
					if (hasInlineState(nodes[i], host, cmd) != first) return true;
				}
				return false;
			case "forecolor" | "backcolor" | "hilitecolor" | "fontname" | "fontsize":
				var nodes = effectiveTextNodes(r, host);
				if (nodes.length <= 1) return false;
				var first = effectiveInlineValue(nodes[0], host, cmd);
				for (i in 1...nodes.length) {
					if (effectiveInlineValue(nodes[i], host, cmd) != first) return true;
				}
				return false;
			case "justifyleft" | "justifycenter" | "justifyright" | "justifyfull":
				var blocks = blocksInRange(r, host);
				if (blocks.length <= 1) return false;
				var first = effectiveAlign(blocks[0], host);
				for (i in 1...blocks.length) {
					if (effectiveAlign(blocks[i], host) != first) return true;
				}
				return false;
			case _:
				return false;
		}
	}

	public static function queryCommandValue(doc:Document, commandId:String):String {
		var cmd = Names.lower(commandId);
		var st = stateOf(doc);
		if (cmd == "defaultparagraphseparator") return st.defaultParagraphSeparator;
		if (!queryCommandEnabled(doc, cmd)) return "";
		var host = activeEditingHost(doc);
		var r = activeRange(doc);
		if (host == null || r == null) return "";

		switch cmd {
			case "forecolor" | "backcolor" | "hilitecolor" | "fontname" | "fontsize":
				var nodes = effectiveTextNodes(r, host);
				if (nodes.length == 0) {
					var ov = currentOverride(st, r, cmd);
					if (ov != null) return ov;
					return effectiveInlineValue(r.startContainer, host, cmd);
				}
				return effectiveInlineValue(nodes[0], host, cmd);
			case "formatblock":
				var blk = nearestFormattableBlock(r.startContainer, host);
				return blk != null ? blk.localName : "";
			case "justifyleft" | "justifycenter" | "justifyright" | "justifyfull":
				var blocks = blocksInRange(r, host);
				return blocks.length == 0 ? effectiveAlign(r.startContainer, host) : effectiveAlign(blocks[0], host);
			case _:
				return "";
		}
	}

	public static function execCommand(doc:Document, commandId:String, value:String = ""):Bool {
		var cmd = Names.lower(commandId);
		if (!SUPPORTED.exists(cmd)) return false;
		var st = stateOf(doc);

		switch cmd {
			case "stylewithcss":
				st.styleWithCSS = parseBoolCommandValue(value);
				return true;
			case "usecss":
				st.styleWithCSS = !parseBoolCommandValue(value);
				return true;
			case "defaultparagraphseparator":
				var lo = Names.lower(value);
				if (lo == "p" || lo == "div") st.defaultParagraphSeparator = lo;
				return true;
			case "selectall":
				return execSelectAll(doc);
			case _:
		}

		if (!queryCommandEnabled(doc, cmd)) return false;
		var host = activeEditingHost(doc);
		var r = activeRange(doc);
		if (host == null || r == null) return false;

		return switch cmd {
			case "bold" | "italic" | "underline" | "strikethrough" | "subscript" | "superscript":
				execInlineToggle(doc, st, host, r, cmd);
			case "forecolor" | "backcolor" | "hilitecolor" | "fontname" | "fontsize":
				execInlineValue(doc, st, host, r, cmd, value);
			case "removeformat":
				execRemoveFormat(doc, st, host, r);
			case "inserttext":
				execInsertText(doc, st, host, r, value);
			case "inserthtml":
				execInsertHTML(doc, st, host, r, value);
			case "insertlinebreak":
				execInsertLineBreak(doc, st, host, r);
			case "insertparagraph":
				execInsertParagraph(doc, st, host, r);
			case "inserthorizontalrule":
				execInsertHorizontalRule(doc, st, host, r);
			case "insertimage":
				execInsertImage(doc, st, host, r, value);
			case "delete":
				execDelete(doc, st, host, r);
			case "forwarddelete":
				execForwardDelete(doc, st, host, r);
			case "formatblock":
				execFormatBlock(doc, st, host, r, value);
			case "insertorderedlist":
				execToggleList(doc, st, host, r, "ol");
			case "insertunorderedlist":
				execToggleList(doc, st, host, r, "ul");
			case "indent":
				execIndent(doc, st, host, r);
			case "outdent":
				execOutdent(doc, st, host, r);
			case "justifyleft":
				execJustify(doc, st, host, r, "left");
			case "justifycenter":
				execJustify(doc, st, host, r, "center");
			case "justifyright":
				execJustify(doc, st, host, r, "right");
			case "justifyfull":
				execJustify(doc, st, host, r, "justify");
			case "createlink":
				execCreateLink(doc, st, host, r, value);
			case "unlink":
				execUnlink(doc, st, host, r);
			case _:
				false;
		}
	}

	static function parseBoolCommandValue(value:String):Bool {
		return Names.lower(value) != "false";
	}

	static function currentOverride(st:DocState, r:Range, cmd:String):Null<String> {
		if (!r.collapsed || st.overrideNode != r.startContainer || st.overrideOffset != r.startOffset) return null;
		return st.overrides.get(cmd);
	}

	static function setOverride(st:DocState, r:Range, cmd:String, val:String) {
		if (st.overrideNode != r.startContainer || st.overrideOffset != r.startOffset) {
			st.overrides = new Map();
			st.overrideNode = r.startContainer;
			st.overrideOffset = r.startOffset;
		}
		st.overrides.set(cmd, val);
	}

	// --- Selection helpers ---

	static function setSelectionRange(doc:Document, sn:Node, so:Int, en:Node, eo:Int) {
		var sel = doc.getSelection();
		var nr = new Range(doc);
		nr.setStart(sn, clampOffset(sn, so));
		nr.setEnd(en, clampOffset(en, eo));
		sel.removeAllRanges();
		sel.addRange(nr);
	}

	static function collapseSelection(doc:Document, node:Node, offset:Int) {
		var sel = doc.getSelection();
		sel.collapse(node, clampOffset(node, offset));
	}

	static function clampOffset(node:Node, offset:Int):Int {
		var max = Range.length(node);
		return offset < 0 ? 0 : offset > max ? max : offset;
	}

	static function execSelectAll(doc:Document):Bool {
		var sel = doc.getSelection();
		var target:Null<Element> = null;
		if (!isDesignMode(doc)) {
			var active = doc.focused ?? doc.activeElement;
			if (active != null) target = editingHostOf(active);
			if (target == null && sel.rangeCount > 0) target = editingHostOf(sel.getRangeAt(0).startContainer);
		}
		if (target == null) target = doc.body ?? doc.documentElement;
		if (target == null) return false;
		sel.selectAllChildren(target);
		return true;
	}

	// --- Inline style inspection & manipulation ---

	static function getInlineProp(el:Element, prop:String):Null<String> {
		var raw = el.getAttribute("style");
		if (raw == null || raw == "") return null;
		var target = Names.lower(prop);
		var found:Null<String> = null;
		for (part in raw.split(";")) {
			var colon = part.indexOf(":");
			if (colon < 0) continue;
			var name = Names.lower(StringTools.trim(part.substr(0, colon)));
			if (name == target) {
				var val = StringTools.trim(part.substr(colon + 1));
				// Strip trailing !important
				var bang = val.indexOf("!");
				if (bang >= 0) val = StringTools.trim(val.substr(0, bang));
				found = val;
			}
		}
		return found;
	}

	static function setInlineProp(el:Element, prop:String, value:Null<String>) {
		var raw = el.getAttribute("style");
		var target = Names.lower(prop);
		var decls:Array<{name:String, val:String}> = [];
		var updated = false;
		if (raw != null && raw != "") {
			for (part in raw.split(";")) {
				var colon = part.indexOf(":");
				if (colon < 0) continue;
				var name = Names.lower(StringTools.trim(part.substr(0, colon)));
				var val = StringTools.trim(part.substr(colon + 1));
				if (name == "" || val == "") continue;
				if (name == target) {
					if (value != null && value != "" && !updated) {
						decls.push({name: target, val: value});
						updated = true;
					}
				} else {
					decls.push({name: name, val: val});
				}
			}
		}
		if (!updated && value != null && value != "") {
			decls.push({name: target, val: value});
		}
		if (decls.length == 0) {
			el.removeAttribute("style");
		} else {
			var buf = new StringBuf();
			for (i in 0...decls.length) {
				if (i > 0) buf.add(" ");
				buf.add(decls[i].name);
				buf.add(": ");
				buf.add(decls[i].val);
				buf.add(";");
			}
			el.setAttribute("style", buf.toString());
		}
	}

	static function hasAnyAttributes(el:Element):Bool {
		return el.attributes.length > 0;
	}

	static function isHtmlEl(n:Null<Node>, ?tag:String):Bool {
		if (n == null || n.nodeType != Node.ELEMENT_NODE) return false;
		var e:Element = cast n;
		if (e.namespaceURI != Namespaces.HTML) return false;
		return tag == null || e.localName == tag;
	}

	static function isBlockElement(n:Null<Node>):Bool {
		if (!isHtmlEl(n)) return false;
		return BLOCK_TAGS.exists((cast n : Element).localName);
	}

	static function isVoidElement(n:Null<Node>):Bool {
		if (!isHtmlEl(n)) return false;
		return VOID_TAGS.exists((cast n : Element).localName);
	}

	static function isBoldWeight(v:String):Bool {
		var lo = Names.lower(StringTools.trim(v));
		if (lo == "bold" || lo == "bolder") return true;
		var num = Std.parseInt(lo);
		return num != null && num >= 600;
	}

	static function hasInlineState(node:Node, host:Element, cmd:String):Bool {
		var cur:Null<Node> = node;
		while (cur != null) {
			if (cur.nodeType == Node.ELEMENT_NODE) {
				var e:Element = cast cur;
				if (e.namespaceURI == Namespaces.HTML) {
					switch cmd {
						case "bold":
							var fw = getInlineProp(e, "font-weight");
							if (fw != null) return isBoldWeight(fw);
							if (e.localName == "b" || e.localName == "strong" || HEADING_TAGS.exists(e.localName)) return true;
						case "italic":
							var fs = getInlineProp(e, "font-style");
							if (fs != null) {
								var lo = Names.lower(fs);
								return lo == "italic" || lo == "oblique";
							}
							if (e.localName == "i" || e.localName == "em" || e.localName == "cite" || e.localName == "var" || e.localName == "dfn") return true;
						case "underline":
							var td = getInlineProp(e, "text-decoration") ?? getInlineProp(e, "text-decoration-line");
							if (td != null) {
								var lo = Names.lower(td);
								if (lo.indexOf("underline") >= 0) return true;
								if (lo == "none") return false;
							}
							if (e.localName == "u" || e.localName == "ins") return true;
						case "strikethrough":
							var td = getInlineProp(e, "text-decoration") ?? getInlineProp(e, "text-decoration-line");
							if (td != null) {
								var lo = Names.lower(td);
								if (lo.indexOf("line-through") >= 0) return true;
								if (lo == "none") return false;
							}
							if (e.localName == "s" || e.localName == "strike" || e.localName == "del") return true;
						case "subscript":
							var va = getInlineProp(e, "vertical-align");
							if (va != null) return Names.lower(va) == "sub";
							if (e.localName == "sub") return true;
						case "superscript":
							var va = getInlineProp(e, "vertical-align");
							if (va != null) return Names.lower(va) == "super";
							if (e.localName == "sup") return true;
						case _:
					}
				}
			}
			if (cur == host) break;
			cur = cur.parentNode;
		}
		return false;
	}

	static function effectiveInlineValue(node:Node, host:Element, cmd:String):String {
		var cur:Null<Node> = node;
		while (cur != null) {
			if (cur.nodeType == Node.ELEMENT_NODE) {
				var e:Element = cast cur;
				if (e.namespaceURI == Namespaces.HTML) {
					switch cmd {
						case "forecolor":
							var c = getInlineProp(e, "color");
							if (c != null) return normalizeColor(c);
							if (e.localName == "font") {
								var attr = e.getAttribute("color");
								if (attr != null && attr != "") return normalizeColor(attr);
							}
						case "backcolor" | "hilitecolor":
							var bg = getInlineProp(e, "background-color");
							if (bg != null) return normalizeColor(bg);
						case "fontname":
							var ff = getInlineProp(e, "font-family");
							if (ff != null) return ff;
							if (e.localName == "font") {
								var attr = e.getAttribute("face");
								if (attr != null && attr != "") return attr;
							}
						case "fontsize":
							var fs = getInlineProp(e, "font-size");
							if (fs != null) return cssFontSizeToLegacy(fs);
							if (e.localName == "font") {
								var attr = e.getAttribute("size");
								if (attr != null && attr != "") return normalizeLegacyFontSize(attr);
							}
						case _:
					}
				}
			}
			if (cur == host) break;
			cur = cur.parentNode;
		}
		return switch cmd {
			case "forecolor": "rgb(0, 0, 0)";
			case "backcolor" | "hilitecolor": "rgba(0, 0, 0, 0)";
			case "fontname": "serif";
			case "fontsize": "3";
			case _: "";
		}
	}

	static function normalizeColor(raw:String):String {
		var s = StringTools.trim(raw);
		if (s == "") return "";
		var lo = Names.lower(s);
		var named = NAMED_COLORS.get(lo);
		if (named != null) return named;
		if (StringTools.startsWith(lo, "#")) {
			var hex = lo.substr(1);
			if (hex.length == 3) {
				var r = Std.parseInt("0x" + hex.charAt(0) + hex.charAt(0));
				var g = Std.parseInt("0x" + hex.charAt(1) + hex.charAt(1));
				var b = Std.parseInt("0x" + hex.charAt(2) + hex.charAt(2));
				if (r != null && g != null && b != null) return 'rgb($r, $g, $b)';
			} else if (hex.length == 6) {
				var r = Std.parseInt("0x" + hex.substr(0, 2));
				var g = Std.parseInt("0x" + hex.substr(2, 2));
				var b = Std.parseInt("0x" + hex.substr(4, 2));
				if (r != null && g != null && b != null) return 'rgb($r, $g, $b)';
			}
		}
		if (StringTools.startsWith(lo, "rgb(") && StringTools.endsWith(lo, ")")) {
			var inner = lo.substr(4, lo.length - 5);
			var parts = inner.split(",");
			if (parts.length == 3) {
				var r = Std.parseInt(StringTools.trim(parts[0]));
				var g = Std.parseInt(StringTools.trim(parts[1]));
				var b = Std.parseInt(StringTools.trim(parts[2]));
				if (r != null && g != null && b != null) return 'rgb($r, $g, $b)';
			}
		}
		if (StringTools.startsWith(lo, "rgba(") && StringTools.endsWith(lo, ")")) {
			var inner = lo.substr(5, lo.length - 6);
			var parts = inner.split(",");
			if (parts.length == 4) {
				var r = Std.parseInt(StringTools.trim(parts[0]));
				var g = Std.parseInt(StringTools.trim(parts[1]));
				var b = Std.parseInt(StringTools.trim(parts[2]));
				var a = Std.parseFloat(StringTools.trim(parts[3]));
				if (r != null && g != null && b != null && !Math.isNaN(a)) {
					return a >= 1.0 ? 'rgb($r, $g, $b)' : 'rgba($r, $g, $b, $a)';
				}
			}
		}
		return s;
	}

	static function normalizeLegacyFontSize(raw:String):String {
		var s = StringTools.trim(raw);
		var lo = Names.lower(s);
		for (i in 1...FONT_SIZE_CSS.length) {
			if (FONT_SIZE_CSS[i] == lo) return Std.string(i);
		}
		if (lo == "xx-small") return "1";
		var n = Std.parseInt(s);
		if (n == null) return "3";
		if (StringTools.startsWith(s, "+")) n = 3 + n;
		else if (StringTools.startsWith(s, "-")) n = 3 + n;
		if (n < 1) n = 1;
		if (n > 7) n = 7;
		return Std.string(n);
	}

	static function cssFontSizeToLegacy(raw:String):String {
		var lo = Names.lower(StringTools.trim(raw));
		for (i in 1...FONT_SIZE_CSS.length) {
			if (FONT_SIZE_CSS[i] == lo) return Std.string(i);
		}
		if (lo == "xx-small") return "1";
		if (StringTools.endsWith(lo, "px")) {
			var px = Std.parseFloat(lo.substr(0, lo.length - 2));
			if (!Math.isNaN(px)) {
				if (px <= 10) return "1";
				if (px <= 13) return "2";
				if (px <= 16) return "3";
				if (px <= 18) return "4";
				if (px <= 24) return "5";
				if (px <= 32) return "6";
				return "7";
			}
		}
		return "3";
	}

	static function legacyFontSizeToCss(raw:String):String {
		var s = StringTools.trim(raw);
		var lo = Names.lower(s);
		if (StringTools.endsWith(lo, "px") || StringTools.endsWith(lo, "em") || StringTools.endsWith(lo, "rem")
			|| StringTools.endsWith(lo, "%") || StringTools.endsWith(lo, "pt")) return s;
		var n = Std.parseInt(normalizeLegacyFontSize(s));
		if (n == null || n < 1 || n > 7) return "medium";
		return FONT_SIZE_CSS[n];
	}

	// --- Range node collection & splitting ---

	static function isAllAsciiWhitespace(s:String):Bool {
		for (i in 0...s.length) {
			var c = s.charCodeAt(i);
			if (c != 32 && c != 9 && c != 10 && c != 13 && c != 12) return false;
		}
		return true;
	}

	static function isCollapsedInterBlockWhitespace(t:Text):Bool {
		if (!isAllAsciiWhitespace(t.data)) return false;
		var prev = t.previousSibling;
		var next = t.nextSibling;
		if ((prev == null || isBlockElement(prev)) && (next == null || isBlockElement(next))) return true;
		if (isBlockElement(prev) || isBlockElement(next)) return true;
		return false;
	}

	static function effectiveTextNodes(r:Range, host:Element):Array<Text> {
		var out:Array<Text> = [];
		if (r.collapsed) return out;
		function walk(n:Node) {
			if (n.nodeType == Node.TEXT_NODE) {
				var t:Text = cast n;
				if (t.length > 0 && isEditableNode(t) && !isCollapsedInterBlockWhitespace(t) && r.intersectsNode(t)) {
					// Check if actual selected character span is non-empty
					var s = (t == r.startContainer) ? r.startOffset : 0;
					var e = (t == r.endContainer) ? r.endOffset : t.length;
					if (e > s) out.push(t);
				}
				return;
			}
			var c = n.firstChild;
			while (c != null) {
				walk(c);
				c = c.nextSibling;
			}
		}
		walk(host);
		return out;
	}

	// Split boundary Text nodes so that r cleanly encloses whole Text nodes.
	// Returns the list of editable Text nodes inside r.
	static function splitAndCollectTextNodes(doc:Document, r:Range, host:Element):Array<Text> {
		if (r.collapsed) return [];
		var sn = r.startContainer;
		var so = r.startOffset;
		var en = r.endContainer;
		var eo = r.endOffset;

		if (sn == en && sn.nodeType == Node.TEXT_NODE) {
			var t:Text = cast sn;
			if (so > 0 && so < t.length) {
				var mid = t.splitText(so);
				eo -= so;
				sn = en = mid;
				so = 0;
			}
			var t2:Text = cast sn;
			if (eo > 0 && eo < t2.length) {
				t2.splitText(eo);
			}
			setSelectionRange(doc, sn, 0, sn, (cast sn : Text).length);
			return [cast sn];
		}

		if (sn.nodeType == Node.TEXT_NODE) {
			var st:Text = cast sn;
			if (so > 0 && so < st.length) {
				sn = st.splitText(so);
				so = 0;
			}
		}
		if (en.nodeType == Node.TEXT_NODE) {
			var et:Text = cast en;
			if (eo > 0 && eo < et.length) {
				et.splitText(eo);
			}
		}
		setSelectionRange(doc, sn, so, en, eo);
		var nr = activeRange(doc);
		return nr != null ? effectiveTextNodes(nr, host) : [];
	}

	// Split an ancestor element around a descendant node so that `target` becomes
	// the sole child chain of a newly isolated clone of `ancestor`.
	static function isolateAncestor(doc:Document, ancestor:Element, target:Node):Element {
		if (target == ancestor) return ancestor;
		var cur = target;
		// Walk from target up to ancestor, splitting each parent along the way
		var chain:Array<Element> = [];
		var p = cur.parentNode;
		while (p != null && p != ancestor) {
			if (p.nodeType == Node.ELEMENT_NODE) chain.push(cast p);
			p = p.parentNode;
		}
		if (p != ancestor) return ancestor;
		chain.push(ancestor);

		// Split from outermost (ancestor) down to innermost
		var i = chain.length - 1;
		var isolated:Element = ancestor;
		while (i >= 0) {
			var el = chain[i];
			var child = i == 0 ? target : chain[i - 1];
			var parent = el.parentNode;
			if (parent == null) break;

			var hasBefore = child.previousSibling != null;
			var hasAfter = child.nextSibling != null;
			if (hasBefore) {
				var beforeClone:Element = cast el.cloneNode(false);
				beforeClone.removeAttribute("id");
				while (el.firstChild != null && el.firstChild != child) {
					beforeClone.appendChild(el.firstChild);
				}
				parent.insertBefore(beforeClone, el);
			}
			if (hasAfter) {
				var afterClone:Element = cast el.cloneNode(false);
				afterClone.removeAttribute("id");
				while (child.nextSibling != null) {
					afterClone.appendChild(child.nextSibling);
				}
				parent.insertBefore(afterClone, el.nextSibling);
			}
			if (i == chain.length - 1) isolated = el;
			i--;
		}
		return isolated;
	}

	static function unwrapElement(el:Element) {
		var parent = el.parentNode;
		if (parent == null) return;
		while (el.firstChild != null) {
			parent.insertBefore(el.firstChild, el);
		}
		parent.removeChild(el);
	}

	// --- Inline toggle & value commands ---

	static function execInlineToggle(doc:Document, st:DocState, host:Element, r:Range, cmd:String):Bool {
		var turnOn = !queryCommandState(doc, cmd);
		if (r.collapsed) {
			setOverride(st, r, cmd, turnOn ? "true" : "false");
			if (turnOn && cmd == "subscript") setOverride(st, r, "superscript", "false");
			if (turnOn && cmd == "superscript") setOverride(st, r, "subscript", "false");
			return true;
		}
		st.clearOverrides();
		var nodes = splitAndCollectTextNodes(doc, r, host);
		if (nodes.length == 0) return true;

		if (turnOn && cmd == "subscript") {
			for (n in nodes) removeInlineFormatting(doc, host, n, "superscript");
		} else if (turnOn && cmd == "superscript") {
			for (n in nodes) removeInlineFormatting(doc, host, n, "subscript");
		}

		if (turnOn) {
			applyInlineFormattingGroup(doc, st, host, nodes, cmd, "");
		} else {
			for (n in nodes) removeInlineFormatting(doc, host, n, cmd);
		}

		setSelectionRange(doc, nodes[0], 0, nodes[nodes.length - 1], nodes[nodes.length - 1].length);
		return true;
	}

	static function execInlineValue(doc:Document, st:DocState, host:Element, r:Range, cmd:String, value:String):Bool {
		var norm = switch cmd {
			case "forecolor" | "backcolor" | "hilitecolor": normalizeColor(value);
			case "fontsize": value;
			case _: value;
		}
		if (norm == "") return false;
		if (r.collapsed) {
			setOverride(st, r, cmd, cmd == "fontsize" ? normalizeLegacyFontSize(norm) : norm);
			return true;
		}
		st.clearOverrides();
		var nodes = splitAndCollectTextNodes(doc, r, host);
		if (nodes.length == 0) return true;
		applyInlineFormattingGroup(doc, st, host, nodes, cmd, norm);
		setSelectionRange(doc, nodes[0], 0, nodes[nodes.length - 1], nodes[nodes.length - 1].length);
		return true;
	}

	static function makeInlineWrapper(doc:Document, st:DocState, cmd:String, val:String):Element {
		if (st.styleWithCSS) {
			var span = doc.createElement("span");
			switch cmd {
				case "bold": setInlineProp(span, "font-weight", "bold");
				case "italic": setInlineProp(span, "font-style", "italic");
				case "underline": setInlineProp(span, "text-decoration", "underline");
				case "strikethrough": setInlineProp(span, "text-decoration", "line-through");
				case "subscript": setInlineProp(span, "vertical-align", "sub");
				case "superscript": setInlineProp(span, "vertical-align", "super");
				case "forecolor": setInlineProp(span, "color", val);
				case "backcolor" | "hilitecolor": setInlineProp(span, "background-color", val);
				case "fontname": setInlineProp(span, "font-family", val);
				case "fontsize": setInlineProp(span, "font-size", legacyFontSizeToCss(val));
				case _:
			}
			return span;
		}
		return switch cmd {
			case "bold": doc.createElement("b");
			case "italic": doc.createElement("i");
			case "underline": doc.createElement("u");
			case "strikethrough": doc.createElement("s");
			case "subscript": doc.createElement("sub");
			case "superscript": doc.createElement("sup");
			case "forecolor":
				var f = doc.createElement("font");
				f.setAttribute("color", val);
				f;
			case "fontname":
				var f = doc.createElement("font");
				f.setAttribute("face", val);
				f;
			case "fontsize":
				var f = doc.createElement("font");
				f.setAttribute("size", normalizeLegacyFontSize(val));
				f;
			case "backcolor" | "hilitecolor":
				var span = doc.createElement("span");
				setInlineProp(span, "background-color", val);
				span;
			case _:
				doc.createElement("span");
		}
	}

	static function applyInlineFormattingGroup(doc:Document, st:DocState, host:Element, nodes:Array<Text>, cmd:String, val:String) {
		var i = 0;
		while (i < nodes.length) {
			var n = nodes[i];
			// Skip if toggle command and already active
			if (val == "" && hasInlineState(n, host, cmd)) {
				i++;
				continue;
			}
			// If value command, skip if already matching effective value
			if (val != "") {
				var wantVal = cmd == "fontsize" ? normalizeLegacyFontSize(val) : val;
				if (effectiveInlineValue(n, host, cmd) == wantVal) {
					i++;
					continue;
				}
				removeInlineValueAncestors(doc, host, n, cmd);
				if (effectiveInlineValue(n, host, cmd) == wantVal) {
					i++;
					continue;
				}
			}
			var parent = n.parentNode;
			if (parent == null) {
				i++;
				continue;
			}
			// If sole child of a <span> in CSS mode (or for backcolor/hilitecolor), reuse the span
			if ((st.styleWithCSS || cmd == "backcolor" || cmd == "hilitecolor") && isHtmlEl(parent, "span") && parent != host && parent.firstChild == n && parent.lastChild == n) {
				var sp:Element = cast parent;
				switch cmd {
					case "bold": setInlineProp(sp, "font-weight", "bold");
					case "italic": setInlineProp(sp, "font-style", "italic");
					case "underline": setInlineProp(sp, "text-decoration", "underline");
					case "strikethrough": setInlineProp(sp, "text-decoration", "line-through");
					case "subscript": setInlineProp(sp, "vertical-align", "sub");
					case "superscript": setInlineProp(sp, "vertical-align", "super");
					case "forecolor": setInlineProp(sp, "color", val);
					case "backcolor" | "hilitecolor": setInlineProp(sp, "background-color", val);
					case "fontname": setInlineProp(sp, "font-family", val);
					case "fontsize": setInlineProp(sp, "font-size", legacyFontSizeToCss(val));
					case _:
				}
				i++;
				continue;
			}
			var wrapper = makeInlineWrapper(doc, st, cmd, val);
			parent.insertBefore(wrapper, n);
			wrapper.appendChild(n);
			// Group consecutive sibling target nodes under the same wrapper
			var j = i + 1;
			while (j < nodes.length && nodes[j].parentNode == parent && nodes[j].previousSibling == wrapper) {
				if (val == "" && hasInlineState(nodes[j], host, cmd)) break;
				wrapper.appendChild(nodes[j]);
				j++;
			}
			i = j;
		}
	}

	static function removeInlineValueAncestors(doc:Document, host:Element, node:Node, cmd:String) {
		var prop = switch cmd {
			case "forecolor": "color";
			case "backcolor" | "hilitecolor": "background-color";
			case "fontname": "font-family";
			case "fontsize": "font-size";
			case _: null;
		}
		var fontAttr = switch cmd {
			case "forecolor": "color";
			case "fontname": "face";
			case "fontsize": "size";
			case _: null;
		}
		var guard = 0;
		while (guard++ < 32) {
			var found:Null<Element> = null;
			var cur = node.parentNode;
			while (cur != null && cur != host) {
				if (isHtmlEl(cur)) {
					var e:Element = cast cur;
					if ((prop != null && getInlineProp(e, prop) != null) || (e.localName == "font" && fontAttr != null && e.hasAttribute(fontAttr))) {
						found = e;
						break;
					}
				}
				cur = cur.parentNode;
			}
			if (found == null) break;
			var iso = isolateAncestor(doc, found, node);
			if (prop != null) setInlineProp(iso, prop, null);
			if (iso.localName == "font" && fontAttr != null) iso.removeAttribute(fontAttr);
			if ((iso.localName == "span" || iso.localName == "font") && !hasAnyAttributes(iso)) unwrapElement(iso);
		}
	}

	static function matchesToggleAncestor(e:Element, cmd:String):Bool {
		if (e.namespaceURI != Namespaces.HTML) return false;
		return switch cmd {
			case "bold": e.localName == "b" || e.localName == "strong" || (getInlineProp(e, "font-weight") != null && isBoldWeight(getInlineProp(e, "font-weight")));
			case "italic": e.localName == "i" || e.localName == "em" || {
				var fs = getInlineProp(e, "font-style");
				fs != null && (Names.lower(fs) == "italic" || Names.lower(fs) == "oblique");
			};
			case "underline": e.localName == "u" || e.localName == "ins" || {
				var td = getInlineProp(e, "text-decoration") ?? getInlineProp(e, "text-decoration-line");
				td != null && Names.lower(td).indexOf("underline") >= 0;
			};
			case "strikethrough": e.localName == "s" || e.localName == "strike" || e.localName == "del" || {
				var td = getInlineProp(e, "text-decoration") ?? getInlineProp(e, "text-decoration-line");
				td != null && Names.lower(td).indexOf("line-through") >= 0;
			};
			case "subscript": e.localName == "sub" || {
				var va = getInlineProp(e, "vertical-align");
				va != null && Names.lower(va) == "sub";
			};
			case "superscript": e.localName == "sup" || {
				var va = getInlineProp(e, "vertical-align");
				va != null && Names.lower(va) == "super";
			};
			case _: false;
		}
	}

	static function removeInlineFormatting(doc:Document, host:Element, node:Node, cmd:String) {
		var guard = 0;
		while (guard++ < 32) {
			var found:Null<Element> = null;
			var cur = node.parentNode;
			while (cur != null && cur != host) {
				if (isHtmlEl(cur) && matchesToggleAncestor(cast cur, cmd)) {
					found = cast cur;
					break;
				}
				cur = cur.parentNode;
			}
			if (found == null) break;
			var iso = isolateAncestor(doc, found, node);
			switch cmd {
				case "bold":
					setInlineProp(iso, "font-weight", null);
					if (iso.localName == "b" || iso.localName == "strong" || (iso.localName == "span" && !hasAnyAttributes(iso))) unwrapElement(iso);
				case "italic":
					setInlineProp(iso, "font-style", null);
					if (iso.localName == "i" || iso.localName == "em" || (iso.localName == "span" && !hasAnyAttributes(iso))) unwrapElement(iso);
				case "underline":
					setInlineProp(iso, "text-decoration", null);
					setInlineProp(iso, "text-decoration-line", null);
					if (iso.localName == "u" || iso.localName == "ins" || (iso.localName == "span" && !hasAnyAttributes(iso))) unwrapElement(iso);
				case "strikethrough":
					setInlineProp(iso, "text-decoration", null);
					setInlineProp(iso, "text-decoration-line", null);
					if (iso.localName == "s" || iso.localName == "strike" || iso.localName == "del" || (iso.localName == "span" && !hasAnyAttributes(iso))) unwrapElement(iso);
				case "subscript":
					setInlineProp(iso, "vertical-align", null);
					if (iso.localName == "sub" || (iso.localName == "span" && !hasAnyAttributes(iso))) unwrapElement(iso);
				case "superscript":
					setInlineProp(iso, "vertical-align", null);
					if (iso.localName == "sup" || (iso.localName == "span" && !hasAnyAttributes(iso))) unwrapElement(iso);
				case _:
			}
		}
	}

	static function execRemoveFormat(doc:Document, st:DocState, host:Element, r:Range):Bool {
		st.clearOverrides();
		if (r.collapsed) return true;
		var nodes = splitAndCollectTextNodes(doc, r, host);
		if (nodes.length == 0) return true;
		for (n in nodes) {
			var guard = 0;
			while (guard++ < 32) {
				var found:Null<Element> = null;
				var cur = n.parentNode;
				while (cur != null && cur != host) {
					if (isHtmlEl(cur)) {
						var e:Element = cast cur;
						if (FORMAT_REMOVE_TAGS.exists(e.localName) || (!isBlockElement(e) && e.hasAttribute("style"))) {
							found = e;
							break;
						}
					}
					cur = cur.parentNode;
				}
				if (found == null) break;
				var iso = isolateAncestor(doc, found, n);
				if (FORMAT_REMOVE_TAGS.exists(iso.localName)) {
					unwrapElement(iso);
				} else {
					iso.removeAttribute("style");
				}
			}
		}
		setSelectionRange(doc, nodes[0], 0, nodes[nodes.length - 1], nodes[nodes.length - 1].length);
		return true;
	}

	// --- Deletion commands ---

	static function nearestBlock(node:Node, host:Element):Null<Element> {
		var cur:Null<Node> = node;
		while (cur != null && cur != host) {
			if (isBlockElement(cur)) return cast cur;
			cur = cur.parentNode;
		}
		return null;
	}

	static function nearestFormattableBlock(node:Node, host:Element):Null<Element> {
		var cur:Null<Node> = node;
		while (cur != null && cur != host) {
			if (isHtmlEl(cur) && FORMATTABLE_BLOCKS.exists((cast cur : Element).localName)) return cast cur;
			cur = cur.parentNode;
		}
		return null;
	}

	static function deleteNonCollapsed(doc:Document, host:Element, r:Range):Bool {
		var startBlock = nearestBlock(r.startContainer, host);
		var endBlock = nearestBlock(r.endContainer, host);
		var mergeBlocks = startBlock != null && endBlock != null && startBlock != endBlock && host.contains(startBlock) && host.contains(endBlock);

		r.deleteContents();
		var nr = activeRange(doc) ?? r;
		var caretNode = nr.startContainer;
		var caretOffset = nr.startOffset;

		if (mergeBlocks && startBlock.parentNode != null && endBlock.parentNode != null && !startBlock.contains(endBlock) && !endBlock.contains(startBlock)) {
			// Remember insertion point at end of startBlock
			var mergeNode:Node = startBlock;
			var mergeOffset = Node.childCount(startBlock);
			if (startBlock.lastChild != null && startBlock.lastChild.nodeType == Node.TEXT_NODE) {
				mergeNode = startBlock.lastChild;
				mergeOffset = (cast mergeNode : Text).length;
			}
			// Remove trailing placeholder <br> in startBlock if present
			if (isHtmlEl(startBlock.lastChild, "br")) {
				startBlock.removeChild(startBlock.lastChild);
				mergeNode = startBlock;
				mergeOffset = Node.childCount(startBlock);
			}
			while (endBlock.firstChild != null) {
				var moved = endBlock.firstChild;
				startBlock.appendChild(moved);
			}
			var ep = endBlock.parentNode;
			if (ep != null) ep.removeChild(endBlock);
			caretNode = mergeNode;
			caretOffset = mergeOffset;
		}

		// Clean up empty inline ancestors left at caret
		while (caretNode != host && isHtmlEl(caretNode) && !isBlockElement(caretNode) && !isVoidElement(caretNode) && caretNode.firstChild == null) {
			var p = caretNode.parentNode;
			if (p == null) break;
			var idx = Node.index(caretNode);
			p.removeChild(caretNode);
			caretNode = p;
			caretOffset = idx;
		}

		collapseSelection(doc, caretNode, caretOffset);
		return true;
	}

	static function execDelete(doc:Document, st:DocState, host:Element, r:Range):Bool {
		var keepOv = preserveOverrides(st, r);
		if (!r.collapsed) {
			st.clearOverrides();
			return deleteNonCollapsed(doc, host, r);
		}
		var ok = execDeleteCollapsed(doc, st, host, r);
		syncOverridesToCaret(st, doc, keepOv);
		return ok;
	}

	static function execDeleteCollapsed(doc:Document, st:DocState, host:Element, r:Range):Bool {

		var node = r.startContainer;
		var offset = r.startOffset;

		// Case 1: Inside a Text node with offset > 0
		if (node.nodeType == Node.TEXT_NODE && offset > 0) {
			var t:Text = cast node;
			var delLen = 1;
			if (offset >= 2) {
				var lo = t.data.charCodeAt(offset - 1);
				var hi = t.data.charCodeAt(offset - 2);
				if (lo >= 0xDC00 && lo <= 0xDFFF && hi >= 0xD800 && hi <= 0xDBFF) delLen = 2;
			}
			t.deleteData(offset - delLen, delLen);
			collapseSelection(doc, t, offset - delLen);
			return true;
		}

		// Case 2: Element container with offset > 0 -> look at child just before offset
		if (node.nodeType == Node.ELEMENT_NODE && offset > 0) {
			var prev = childAt(node, offset - 1);
			if (prev != null) {
				if (prev.nodeType == Node.TEXT_NODE) {
					var t:Text = cast prev;
					if (t.length > 0) {
						t.deleteData(t.length - 1, 1);
						collapseSelection(doc, t, t.length);
						return true;
					}
					node.removeChild(t);
					collapseSelection(doc, node, offset - 1);
					return true;
				}
				if (isVoidElement(prev)) {
					node.removeChild(prev);
					collapseSelection(doc, node, offset - 1);
					return true;
				}
				if (!isBlockElement(prev)) {
					var lastText = lastDescendantText(prev);
					if (lastText != null && lastText.length > 0) {
						lastText.deleteData(lastText.length - 1, 1);
						collapseSelection(doc, lastText, lastText.length);
						return true;
					}
					node.removeChild(prev);
					collapseSelection(doc, node, offset - 1);
					return true;
				}
			}
		}

		// Case 3: At start of node/block -> look backward within host
		var curBlock = nearestBlock(node, host);
		var prevNode = previousEditableLeaf(node, host);
		if (prevNode == null) {
			// If inside a <li> at very start of host, convert <li> to default paragraph
			if (curBlock != null && curBlock.localName == "li") {
				return execOutdent(doc, st, host, r);
			}
			return true;
		}

		var prevBlock = nearestBlock(prevNode, host);
		if (curBlock != null && curBlock != prevBlock && prevBlock != null && host.contains(prevBlock) && !prevBlock.contains(curBlock) && !curBlock.contains(prevBlock)) {
			// Merge curBlock into end of prevBlock
			var mergeNode:Node = prevBlock;
			var mergeOffset = Node.childCount(prevBlock);
			if (isHtmlEl(prevBlock.lastChild, "br")) {
				prevBlock.removeChild(prevBlock.lastChild);
				mergeOffset = Node.childCount(prevBlock);
			} else if (prevBlock.lastChild != null && prevBlock.lastChild.nodeType == Node.TEXT_NODE) {
				mergeNode = prevBlock.lastChild;
				mergeOffset = (cast mergeNode : Text).length;
			}
			while (curBlock.firstChild != null) {
				prevBlock.appendChild(curBlock.firstChild);
			}
			if (curBlock.parentNode != null) curBlock.parentNode.removeChild(curBlock);
			collapseSelection(doc, mergeNode, mergeOffset);
			return true;
		}

		if (prevNode.nodeType == Node.TEXT_NODE) {
			var t:Text = cast prevNode;
			if (t.length > 0) {
				t.deleteData(t.length - 1, 1);
				collapseSelection(doc, t, t.length);
				return true;
			}
		} else if (isVoidElement(prevNode) && prevNode.parentNode != null) {
			var p = prevNode.parentNode;
			var idx = Node.index(prevNode);
			p.removeChild(prevNode);
			collapseSelection(doc, p, idx);
			return true;
		}
		return true;
	}

	static function execForwardDelete(doc:Document, st:DocState, host:Element, r:Range):Bool {
		var keepOv = preserveOverrides(st, r);
		if (!r.collapsed) {
			st.clearOverrides();
			return deleteNonCollapsed(doc, host, r);
		}
		var ok = execForwardDeleteCollapsed(doc, st, host, r);
		syncOverridesToCaret(st, doc, keepOv);
		return ok;
	}

	static function execForwardDeleteCollapsed(doc:Document, st:DocState, host:Element, r:Range):Bool {

		var node = r.startContainer;
		var offset = r.startOffset;

		// Case 1: Inside a Text node with offset < length
		if (node.nodeType == Node.TEXT_NODE) {
			var t:Text = cast node;
			if (offset < t.length) {
				var delLen = 1;
				if (offset + 1 < t.length) {
					var hi = t.data.charCodeAt(offset);
					var lo = t.data.charCodeAt(offset + 1);
					if (hi >= 0xD800 && hi <= 0xDBFF && lo >= 0xDC00 && lo <= 0xDFFF) delLen = 2;
				}
				// Also consume trailing combining marks in the same grapheme cluster
				while (offset + delLen < t.length && isCombiningMark(t.data.charCodeAt(offset + delLen))) {
					delLen++;
				}
				t.deleteData(offset, delLen);
				collapseSelection(doc, t, offset);
				return true;
			}
		}

		// Case 2: Element container with offset < childCount -> look at child at offset
		if (node.nodeType == Node.ELEMENT_NODE) {
			var next = childAt(node, offset);
			if (next != null) {
				if (next.nodeType == Node.TEXT_NODE) {
					var t:Text = cast next;
					if (t.length > 0) {
						t.deleteData(0, 1);
						collapseSelection(doc, t, 0);
						return true;
					}
					node.removeChild(t);
					collapseSelection(doc, node, offset);
					return true;
				}
				if (isVoidElement(next)) {
					node.removeChild(next);
					collapseSelection(doc, node, offset);
					return true;
				}
				if (!isBlockElement(next)) {
					var firstText = firstDescendantText(next);
					if (firstText != null && firstText.length > 0) {
						firstText.deleteData(0, 1);
						collapseSelection(doc, firstText, 0);
						return true;
					}
					node.removeChild(next);
					collapseSelection(doc, node, offset);
					return true;
				}
			}
		}

		// Case 3: At end of node/block -> look forward within host
		var curBlock = nearestBlock(node, host);
		var nextNode = nextEditableLeaf(node, host);
		if (nextNode == null) return true;

		var nextBlock = nearestBlock(nextNode, host);
		if (curBlock != null && nextBlock != null && curBlock != nextBlock && host.contains(nextBlock) && !curBlock.contains(nextBlock) && !nextBlock.contains(curBlock)) {
			var mergeNode:Node = curBlock;
			var mergeOffset = Node.childCount(curBlock);
			if (curBlock.lastChild != null && curBlock.lastChild.nodeType == Node.TEXT_NODE) {
				mergeNode = curBlock.lastChild;
				mergeOffset = (cast mergeNode : Text).length;
			}
			while (nextBlock.firstChild != null) {
				curBlock.appendChild(nextBlock.firstChild);
			}
			if (nextBlock.parentNode != null) nextBlock.parentNode.removeChild(nextBlock);
			collapseSelection(doc, mergeNode, mergeOffset);
			return true;
		}

		if (nextNode.nodeType == Node.TEXT_NODE) {
			var t:Text = cast nextNode;
			if (t.length > 0) {
				t.deleteData(0, 1);
				collapseSelection(doc, node, offset);
				return true;
			}
		} else if (isVoidElement(nextNode) && nextNode.parentNode != null) {
			nextNode.parentNode.removeChild(nextNode);
			collapseSelection(doc, node, offset);
			return true;
		}
		return true;
	}

	static function childAt(parent:Node, index:Int):Null<Node> {
		if (index < 0) return null;
		var i = 0;
		var c = parent.firstChild;
		while (c != null) {
			if (i == index) return c;
			i++;
			c = c.nextSibling;
		}
		return null;
	}

	static function firstDescendantText(root:Node):Null<Text> {
		var c = root.firstChild;
		while (c != null) {
			if (c.nodeType == Node.TEXT_NODE && (cast c : Text).length > 0) return cast c;
			var found = firstDescendantText(c);
			if (found != null) return found;
			c = c.nextSibling;
		}
		return null;
	}

	static function lastDescendantText(root:Node):Null<Text> {
		var c = root.lastChild;
		while (c != null) {
			if (c.nodeType == Node.TEXT_NODE && (cast c : Text).length > 0) return cast c;
			var found = lastDescendantText(c);
			if (found != null) return found;
			c = c.previousSibling;
		}
		return null;
	}

	static function previousEditableLeaf(from:Node, host:Element):Null<Node> {
		var cur:Null<Node> = from;
		while (cur != null && cur != host) {
			var prev = cur.previousSibling;
			while (prev != null) {
				if (prev.nodeType == Node.TEXT_NODE && (cast prev : Text).length > 0 && isEditableNode(prev)) return prev;
				if (isVoidElement(prev) && isEditableNode(prev)) return prev;
				var desc = lastEditableLeaf(prev);
				if (desc != null) return desc;
				prev = prev.previousSibling;
			}
			cur = cur.parentNode;
		}
		return null;
	}

	static function lastEditableLeaf(root:Node):Null<Node> {
		var c = root.lastChild;
		while (c != null) {
			if (c.nodeType == Node.TEXT_NODE && (cast c : Text).length > 0 && isEditableNode(c)) return c;
			if (isVoidElement(c) && isEditableNode(c)) return c;
			var desc = lastEditableLeaf(c);
			if (desc != null) return desc;
			c = c.previousSibling;
		}
		return null;
	}

	static function nextEditableLeaf(from:Node, host:Element):Null<Node> {
		var cur:Null<Node> = from;
		while (cur != null && cur != host) {
			var next = cur.nextSibling;
			while (next != null) {
				if (next.nodeType == Node.TEXT_NODE && (cast next : Text).length > 0 && isEditableNode(next)) return next;
				if (isVoidElement(next) && isEditableNode(next)) return next;
				var desc = firstEditableLeaf(next);
				if (desc != null) return desc;
				next = next.nextSibling;
			}
			cur = cur.parentNode;
		}
		return null;
	}

	static function firstEditableLeaf(root:Node):Null<Node> {
		var c = root.firstChild;
		while (c != null) {
			if (c.nodeType == Node.TEXT_NODE && (cast c : Text).length > 0 && isEditableNode(c)) return c;
			if (isVoidElement(c) && isEditableNode(c)) return c;
			var desc = firstEditableLeaf(c);
			if (desc != null) return desc;
			c = c.nextSibling;
		}
		return null;
	}

	// --- Insertion commands ---

	static function hasActiveOverrides(st:DocState, r:Range):Bool {
		if (st.overrideNode != r.startContainer || st.overrideOffset != r.startOffset) return false;
		for (_ in st.overrides.keys()) return true;
		return false;
	}

	static function preserveOverrides(st:DocState, r:Range):Bool {
		return r.collapsed && hasActiveOverrides(st, r);
	}

	static function syncOverridesToCaret(st:DocState, doc:Document, keep:Bool) {
		if (!keep) {
			st.clearOverrides();
			return;
		}
		var nr = activeRange(doc);
		if (nr != null && nr.collapsed) {
			st.overrideNode = nr.startContainer;
			st.overrideOffset = nr.startOffset;
		} else {
			st.clearOverrides();
		}
	}

	static function effectiveWhiteSpace(node:Node, host:Element):String {
		var cur:Null<Node> = node;
		while (cur != null) {
			if (isHtmlEl(cur)) {
				var e:Element = cast cur;
				var ws = getInlineProp(e, "white-space");
				if (ws != null && ws != "") return Names.lower(ws);
				if (e.localName == "pre" || e.localName == "xmp" || e.localName == "plaintext") return "pre";
			}
			if (cur == host) break;
			cur = cur.parentNode;
		}
		return isPlaintextOnly(host) ? "plaintext-only" : "normal";
	}

	static function prefersLineFeed(node:Node, host:Element):Bool {
		if (!isPlaintextOnly(host)) return false;
		var ws = effectiveWhiteSpace(node, host);
		return ws == "pre" || ws == "pre-line" || ws == "pre-wrap" || ws == "break-spaces" || ws == "plaintext-only";
	}

	static function collapsesSpaces(node:Node, host:Element):Bool {
		var ws = effectiveWhiteSpace(node, host);
		return ws == "normal" || ws == "nowrap" || ws == "pre-line";
	}

	static function hasVisibleContentAfterInBlock(node:Node, host:Element):Bool {
		var block = nearestBlock(node, host);
		var stop:Node = block != null ? block : host;
		var cur:Null<Node> = node;
		while (cur != null && cur != stop) {
			var sib = cur.nextSibling;
			while (sib != null) {
				if (sib.nodeType == Node.TEXT_NODE) {
					if ((cast sib : Text).length > 0) return true;
				} else if (isHtmlEl(sib, "br")) {
					return true;
				} else if (isBlockElement(sib)) {
					return false;
				} else if (isVoidElement(sib)) {
					return true;
				} else if (firstDescendantText(sib) != null) {
					return true;
				}
				sib = sib.nextSibling;
			}
			cur = cur.parentNode;
		}
		return false;
	}

	static function pruneEmptyTextChildren(el:Node) {
		var c = el.firstChild;
		while (c != null) {
			var next = c.nextSibling;
			if (c.nodeType == Node.TEXT_NODE && (cast c : Text).length == 0) {
				el.removeChild(c);
			}
			c = next;
		}
	}

	static function inlineRunSiblings(anchor:Node, host:Element):Array<Node> {
		// Find direct child of host containing `anchor`
		var direct:Null<Node> = anchor;
		while (direct != null && direct.parentNode != host) {
			direct = direct.parentNode;
		}
		if (direct == null) return [];
		if (isBlockElement(direct) || !isEditableNode(direct)) return [];
		var first = direct;
		while (first.previousSibling != null && !isBlockElement(first.previousSibling) && isEditableNode(first.previousSibling)) {
			first = first.previousSibling;
		}
		var last = direct;
		while (last.nextSibling != null && !isBlockElement(last.nextSibling) && isEditableNode(last.nextSibling)) {
			last = last.nextSibling;
		}
		var out:Array<Node> = [];
		var cur:Null<Node> = first;
		while (cur != null) {
			out.push(cur);
			if (cur == last) break;
			cur = cur.nextSibling;
		}
		return out;
	}

	static function htmlFragmentToPlainText(frag:DocumentFragment):String {
		var buf = new StringBuf();
		var needsLineBreak = false;
		var hasOutput = false;
		function walk(node:Node, inPre:Bool) {
			var c = node.firstChild;
			while (c != null) {
				if (c.nodeType == Node.TEXT_NODE) {
					var raw = (cast c : Text).data;
					var s = raw;
					if (!inPre) {
						// Collapse ASCII whitespace runs to single space
						var sb = new StringBuf();
						var prevWs = false;
						for (i in 0...raw.length) {
							var ch = raw.charCodeAt(i);
							if (ch == 0x20 || ch == 0x09 || ch == 0x0A || ch == 0x0D || ch == 0x0C) {
								if (!prevWs) {
									sb.addChar(0x20);
									prevWs = true;
								}
							} else {
								sb.addChar(ch);
								prevWs = false;
							}
						}
						s = sb.toString();
					}
					if (s.length > 0) {
						if (needsLineBreak && hasOutput) {
							buf.addChar(0x0A);
							needsLineBreak = false;
						}
						buf.add(s);
						hasOutput = true;
					}
				} else if (isHtmlEl(c)) {
					var el:Element = cast c;
					var tag = el.localName;
					if (tag == "script" || tag == "style" || tag == "noscript" || tag == "noframes" || tag == "head" || tag == "title" || tag == "template") {
						c = c.nextSibling;
						continue;
					}
					if (tag == "br") {
						buf.addChar(0x0A);
						needsLineBreak = false;
						hasOutput = true;
					} else {
						var childBlock = isBlockElement(el);
						var childPre = inPre || tag == "pre" || tag == "xmp" || tag == "plaintext";
						if (childBlock && hasOutput) needsLineBreak = true;
						walk(el, childPre);
						if (childBlock && hasOutput) needsLineBreak = true;
					}
				}
				c = c.nextSibling;
			}
		}
		walk(frag, false);
		return buf.toString();
	}

	static function canonicalizeInsertedSpaces(text:String, prevChar:Int, nextChar:Int):String {
		if (text.indexOf(" ") < 0) return text;
		var out = new StringBuf();
		var n = text.length;
		for (i in 0...n) {
			var ch = text.charCodeAt(i);
			if (ch == 0x20) {
				var left = i == 0 ? prevChar : text.charCodeAt(i - 1);
				var right = i + 1 < n ? text.charCodeAt(i + 1) : nextChar;
				var leftIsSpace = left == 0x20 || left == 0x09 || left == 0x0A || left == 0x0D;
				var rightIsSpace = right == 0x20 || right == 0x09 || right == 0x0A || right == 0x0D;
				if (leftIsSpace || rightIsSpace || left == -1 || right == -1) {
					// Avoid converting if we already put nbsp on the left and right isn't a space
					if (i > 0 && text.charCodeAt(i - 1) == 0x20 && !rightIsSpace && right != -1) {
						out.addChar(0x20);
					} else {
						out.addChar(0x00A0);
					}
				} else {
					out.addChar(0x20);
				}
			} else {
				out.addChar(ch);
			}
		}
		return out.toString();
	}

	static function insertNodeAtCaret(doc:Document, r:Range, newNode:Node) {
		var container = r.startContainer;
		var offset = r.startOffset;
		if (container.nodeType == Node.TEXT_NODE) {
			var t:Text = cast container;
			var parent = t.parentNode;
			if (parent == null) return;
			if (offset == 0) {
				parent.insertBefore(newNode, t);
			} else if (offset >= t.length) {
				parent.insertBefore(newNode, t.nextSibling);
			} else {
				var right = t.splitText(offset);
				parent.insertBefore(newNode, right);
			}
		} else {
			var ref = childAt(container, offset);
			container.insertBefore(newNode, ref);
		}
	}

	static function execInsertText(doc:Document, st:DocState, host:Element, r:Range, value:String):Bool {
		var useOverrides = r.collapsed && hasActiveOverrides(st, r);
		var savedOverrides = useOverrides ? [for (k => v in st.overrides) k => v] : null;
		st.clearOverrides();

		if (!r.collapsed) deleteNonCollapsed(doc, host, r);
		if (value == "") return true;

		var plain = isPlaintextOnly(host);
		var normalized = StringTools.replace(StringTools.replace(value, "\r\n", "\n"), "\r", "\n");
		var lines = normalized.split("\n");
		for (li in 0...lines.length) {
			if (li > 0) {
				var nr = activeRange(doc);
				if (nr != null) {
					if (plain) execInsertLineBreak(doc, st, host, nr, lines[li] != "");
					else execInsertParagraph(doc, st, host, nr);
				}
			}
			var chunk = lines[li];
			if (chunk == "") continue;
			var nr = activeRange(doc);
			if (nr == null) break;

			// Remove a sole placeholder <br> at the caret in an otherwise empty block/host
			if (nr.startContainer.nodeType == Node.ELEMENT_NODE && nr.startOffset == 0) {
				var sole = childAt(nr.startContainer, 0);
				if (sole != null && sole.nextSibling == null && isHtmlEl(sole, "br")) {
					nr.startContainer.removeChild(sole);
				}
			}

			var doCollapse = collapsesSpaces(nr.startContainer, host);
			if (doCollapse && chunk.indexOf(" ") >= 0) {
				var prevCh = -1;
				var nextCh = -1;
				if (nr.startContainer.nodeType == Node.TEXT_NODE) {
					var t:Text = cast nr.startContainer;
					if (nr.startOffset > 0) prevCh = t.data.charCodeAt(nr.startOffset - 1);
					if (nr.startOffset < t.length) nextCh = t.data.charCodeAt(nr.startOffset);
				}
				chunk = canonicalizeInsertedSpaces(chunk, prevCh, nextCh);
			}

			if (savedOverrides != null) {
				var textNode = doc.createTextNode(chunk);
				var wrapped:Node = textNode;
				for (k => v in savedOverrides) {
					if (v == "true" || (k != "bold" && k != "italic" && k != "underline" && k != "strikethrough" && k != "subscript" && k != "superscript")) {
						var w = makeInlineWrapper(doc, st, k, v == "true" ? "" : v);
						w.appendChild(wrapped);
						wrapped = w;
					}
				}
				insertNodeAtCaret(doc, nr, wrapped);
				collapseSelection(doc, textNode, textNode.length);
				savedOverrides = null;
			} else if (nr.startContainer.nodeType == Node.TEXT_NODE) {
				var t:Text = cast nr.startContainer;
				var pos = nr.startOffset;
				t.insertData(pos, chunk);
				collapseSelection(doc, t, pos + chunk.length);
			} else {
				var t = doc.createTextNode(chunk);
				insertNodeAtCaret(doc, nr, t);
				collapseSelection(doc, t, t.length);
			}
		}
		return true;
	}

	static function execInsertHTML(doc:Document, st:DocState, host:Element, r:Range, value:String):Bool {
		var keepOv = preserveOverrides(st, r);
		if (!r.collapsed) {
			keepOv = false;
			st.clearOverrides();
			deleteNonCollapsed(doc, host, r);
		}
		var nr = activeRange(doc);
		if (nr == null) return false;

		var frag:DocumentFragment = nr.createContextualFragment(value);
		if (isPlaintextOnly(host)) {
			var plainText = htmlFragmentToPlainText(frag);
			if (plainText == "") {
				syncOverridesToCaret(st, doc, keepOv);
				return true;
			}
			var ok = execInsertText(doc, st, host, nr, plainText);
			return ok;
		}
		if (frag.firstChild == null) {
			syncOverridesToCaret(st, doc, keepOv);
			return true;
		}

		var container = nr.startContainer;
		var offset = nr.startOffset;
		var parent:Null<Node>;
		var ref:Null<Node>;
		if (container.nodeType == Node.TEXT_NODE) {
			var t:Text = cast container;
			parent = t.parentNode;
			if (parent == null) return false;
			if (offset == 0) {
				ref = t;
			} else if (offset >= t.length) {
				ref = t.nextSibling;
			} else {
				ref = t.splitText(offset);
			}
		} else {
			parent = container;
			ref = childAt(container, offset);
		}

		var lastInserted:Null<Node> = null;
		while (frag.firstChild != null) {
			var child = frag.firstChild;
			parent.insertBefore(child, ref);
			lastInserted = child;
		}
		if (lastInserted != null) {
			if (lastInserted.nodeType == Node.TEXT_NODE) {
				collapseSelection(doc, lastInserted, (cast lastInserted : Text).length);
			} else if (lastInserted.parentNode != null) {
				collapseSelection(doc, lastInserted.parentNode, Node.index(lastInserted) + 1);
			}
		}
		syncOverridesToCaret(st, doc, keepOv);
		return true;
	}

	static function execInsertLineBreak(doc:Document, st:DocState, host:Element, r:Range, willFollowWithText:Bool = false):Bool {
		st.clearOverrides();
		if (!r.collapsed) deleteNonCollapsed(doc, host, r);
		var nr = activeRange(doc);
		if (nr == null) return false;

		if (prefersLineFeed(nr.startContainer, host)) {
			if (nr.startContainer.nodeType == Node.TEXT_NODE) {
				var t:Text = cast nr.startContainer;
				var pos = nr.startOffset;
				t.insertData(pos, "\n");
				collapseSelection(doc, t, pos + 1);
				var atEndOfText = pos + 1 >= t.length;
				if (!willFollowWithText && atEndOfText && !hasVisibleContentAfterInBlock(t, host) && t.parentNode != null) {
					var pad = doc.createElement("br");
					t.parentNode.insertBefore(pad, t.nextSibling);
				}
			} else {
				var t = doc.createTextNode("\n");
				insertNodeAtCaret(doc, nr, t);
				collapseSelection(doc, t, 1);
				if (!willFollowWithText && !hasVisibleContentAfterInBlock(t, host) && t.parentNode != null) {
					var pad = doc.createElement("br");
					t.parentNode.insertBefore(pad, t.nextSibling);
				}
			}
			return true;
		}

		var br = doc.createElement("br");
		insertNodeAtCaret(doc, nr, br);
		if (isPlaintextOnly(host) && !willFollowWithText && !hasVisibleContentAfterInBlock(br, host) && br.parentNode != null) {
			var pad = doc.createElement("br");
			br.parentNode.insertBefore(pad, br.nextSibling);
		}
		if (br.parentNode != null) {
			collapseSelection(doc, br.parentNode, Node.index(br) + 1);
		}
		return true;
	}

	static function execInsertParagraph(doc:Document, st:DocState, host:Element, r:Range):Bool {
		st.clearOverrides();
		if (!r.collapsed) deleteNonCollapsed(doc, host, r);
		var nr = activeRange(doc);
		if (nr == null) return false;

		var block = nearestBlock(nr.startContainer, host);
		var sep = st.defaultParagraphSeparator;

		if (block != null && block != host) {
			var parent = block.parentNode;
			if (parent == null) return false;

			// Extract everything from caret to end of block
			var tailRange = new Range(doc);
			tailRange.setStart(nr.startContainer, nr.startOffset);
			tailRange.setEnd(block, Node.childCount(block));
			var tailFrag = tailRange.extractContents();

			var newTag = (HEADING_TAGS.exists(block.localName) && tailFrag.firstChild == null) ? sep : block.localName;
			var newBlock:Element = if (newTag == block.localName) {
				var cloned:Element = cast block.cloneNode(false);
				cloned.removeAttribute("id");
				cloned;
			} else {
				doc.createElement(newTag);
			};
			while (tailFrag.firstChild != null) {
				newBlock.appendChild(tailFrag.firstChild);
			}
			pruneEmptyTextChildren(block);
			pruneEmptyTextChildren(newBlock);
			if (block.firstChild == null) block.appendChild(doc.createElement("br"));
			if (newBlock.firstChild == null) newBlock.appendChild(doc.createElement("br"));

			parent.insertBefore(newBlock, block.nextSibling);
			var firstText = firstDescendantText(newBlock);
			if (firstText != null) {
				collapseSelection(doc, firstText, 0);
			} else {
				collapseSelection(doc, newBlock, 0);
			}
			return true;
		}

		// Directly inside host: split ONLY the contiguous inline run around the caret into two <sep> blocks
		var runStartNode:Node = host;
		var runStartOffset = 0;
		var runEndNode:Node = host;
		var runEndOffset = Node.childCount(host);
		var sibs = nr.startContainer == host
			? (nr.startOffset < Node.childCount(host) ? inlineRunSiblings(childAt(host, nr.startOffset), host)
				: (nr.startOffset > 0 ? inlineRunSiblings(childAt(host, nr.startOffset - 1), host) : []))
			: inlineRunSiblings(nr.startContainer, host);
		var insertBeforeNode:Null<Node> = null;
		if (sibs.length > 0) {
			runStartOffset = Node.index(sibs[0]);
			runEndOffset = Node.index(sibs[sibs.length - 1]) + 1;
			insertBeforeNode = sibs[sibs.length - 1].nextSibling;
		} else if (nr.startContainer == host) {
			runStartOffset = nr.startOffset;
			runEndOffset = nr.startOffset;
			insertBeforeNode = childAt(host, nr.startOffset);
		}

		var beforeRange = new Range(doc);
		beforeRange.setStart(runStartNode, runStartOffset);
		beforeRange.setEnd(nr.startContainer, nr.startOffset);
		var beforeFrag = beforeRange.extractContents();

		// Recompute end offset of remaining inline run up to insertBeforeNode
		var afterEndOffset = insertBeforeNode != null ? Node.index(insertBeforeNode) : Node.childCount(host);
		var afterRange = new Range(doc);
		afterRange.setStart(host, runStartOffset);
		afterRange.setEnd(host, afterEndOffset);
		var afterFrag = afterRange.extractContents();

		var b1 = doc.createElement(sep);
		while (beforeFrag.firstChild != null) b1.appendChild(beforeFrag.firstChild);
		pruneEmptyTextChildren(b1);
		if (b1.firstChild == null) b1.appendChild(doc.createElement("br"));

		var b2 = doc.createElement(sep);
		while (afterFrag.firstChild != null) b2.appendChild(afterFrag.firstChild);
		pruneEmptyTextChildren(b2);
		if (b2.firstChild == null) b2.appendChild(doc.createElement("br"));

		host.insertBefore(b1, insertBeforeNode);
		host.insertBefore(b2, insertBeforeNode);
		var firstText = firstDescendantText(b2);
		if (firstText != null) {
			collapseSelection(doc, firstText, 0);
		} else {
			collapseSelection(doc, b2, 0);
		}
		return true;
	}

	static function isCombiningMark(c:Int):Bool {
		return (c >= 0x0300 && c <= 0x036F)
			|| (c >= 0x0591 && c <= 0x05BD) || c == 0x05BF || c == 0x05C1 || c == 0x05C2 || c == 0x05C4 || c == 0x05C5 || c == 0x05C7
			|| (c >= 0x064B && c <= 0x065F) || c == 0x0670
			|| (c >= 0x1AB0 && c <= 0x1AFF)
			|| (c >= 0x1DC0 && c <= 0x1DFF)
			|| (c >= 0x20D0 && c <= 0x20FF)
			|| (c >= 0xFE20 && c <= 0xFE2F);
	}

	static function execInsertHorizontalRule(doc:Document, st:DocState, host:Element, r:Range):Bool {
		st.clearOverrides();
		if (!r.collapsed) deleteNonCollapsed(doc, host, r);
		var nr = activeRange(doc);
		if (nr == null) return false;

		var hr = doc.createElement("hr");
		insertNodeAtCaret(doc, nr, hr);

		// Split inline and <p> ancestors up to editing host so <hr> sits at block level
		var guard = 0;
		while (guard++ < 32 && hr.parentNode != null && hr.parentNode != host && isHtmlEl(hr.parentNode)) {
			var p:Element = cast hr.parentNode;
			if (isBlockElement(p) && p.localName != "p") break;
			var gp = p.parentNode;
			if (gp == null) break;

			var hasBefore = hr.previousSibling != null;
			var hasAfter = hr.nextSibling != null;
			if (hasAfter) {
				var afterClone:Element = cast p.cloneNode(false);
				afterClone.removeAttribute("id");
				while (hr.nextSibling != null) afterClone.appendChild(hr.nextSibling);
				gp.insertBefore(afterClone, p.nextSibling);
			}
			gp.insertBefore(hr, p.nextSibling);
			if (!hasBefore && p.firstChild == null) gp.removeChild(p);
		}

		if (hr.parentNode != null) {
			collapseSelection(doc, hr.parentNode, Node.index(hr) + 1);
		}
		return true;
	}

	static function execInsertImage(doc:Document, st:DocState, host:Element, r:Range, url:String):Bool {
		if (url == "") return false;
		st.clearOverrides();
		if (!r.collapsed) deleteNonCollapsed(doc, host, r);
		var nr = activeRange(doc);
		if (nr == null) return false;

		var img = doc.createElement("img");
		img.setAttribute("src", url);
		insertNodeAtCaret(doc, nr, img);
		if (img.parentNode != null) {
			collapseSelection(doc, img.parentNode, Node.index(img) + 1);
		}
		return true;
	}

	// --- Block, list & alignment commands ---

	static function blocksInRange(r:Range, host:Element):Array<Element> {
		var out:Array<Element> = [];
		function addUnique(e:Element) {
			if (out.indexOf(e) < 0) out.push(e);
		}
		if (r.collapsed) {
			var b = nearestBlock(r.startContainer, host);
			if (b != null) addUnique(b);
			return out;
		}
		var texts = effectiveTextNodes(r, host);
		for (t in texts) {
			var b = nearestBlock(t, host);
			if (b != null) addUnique(b);
		}
		if (out.length == 0) {
			var b1 = nearestBlock(r.startContainer, host);
			if (b1 != null) addUnique(b1);
			var b2 = nearestBlock(r.endContainer, host);
			if (b2 != null) addUnique(b2);
		}
		return out;
	}

	static function execFormatBlock(doc:Document, st:DocState, host:Element, r:Range, value:String):Bool {
		var tag = Names.lower(StringTools.trim(value));
		if (StringTools.startsWith(tag, "<") && StringTools.endsWith(tag, ">") && tag.length >= 2) {
			tag = tag.substr(1, tag.length - 2);
		}
		if (!FORMATTABLE_BLOCKS.exists(tag)) return false;
		var keepOv = preserveOverrides(st, r);

		var sn = r.startContainer, so = r.startOffset, en = r.endContainer, eo = r.endOffset;
		var blocks = blocksInRange(r, host);
		if (blocks.length == 0) {
			var sibs = sn == host
				? (so < Node.childCount(host) ? inlineRunSiblings(childAt(host, so), host)
					: (so > 0 ? inlineRunSiblings(childAt(host, so - 1), host) : []))
				: inlineRunSiblings(sn, host);
			var wrapper = doc.createElement(tag);
			if (sibs.length > 0) {
				var firstIdx = Node.index(sibs[0]);
				host.insertBefore(wrapper, sibs[0]);
				for (s in sibs) wrapper.appendChild(s);
				if (sn == host) {
					sn = wrapper;
					so = so - firstIdx;
					if (so < 0) so = 0;
				}
				if (en == host) {
					en = wrapper;
					eo = eo - firstIdx;
					if (eo < 0) eo = 0;
				}
			} else {
				host.appendChild(wrapper);
				if (sn == host) sn = wrapper;
				if (en == host) en = wrapper;
			}
			setSelectionRange(doc, sn, so, en, eo);
			syncOverridesToCaret(st, doc, keepOv);
			return true;
		}

		for (b in blocks) {
			if (b == host || b.parentNode == null) continue;
			if (b.localName == tag) continue;
			var replacement = doc.createElement(tag);
			while (b.firstChild != null) replacement.appendChild(b.firstChild);
			b.parentNode.insertBefore(replacement, b);
			b.parentNode.removeChild(b);
			if (sn == b) sn = replacement;
			if (en == b) en = replacement;
		}
		setSelectionRange(doc, sn, so, en, eo);
		syncOverridesToCaret(st, doc, keepOv);
		return true;
	}

	static function nearestList(node:Node, host:Element):Null<Element> {
		var cur:Null<Node> = node;
		while (cur != null && cur != host) {
			if (isHtmlEl(cur)) {
				var e:Element = cast cur;
				if (e.localName == "ol" || e.localName == "ul") return e;
			}
			cur = cur.parentNode;
		}
		return null;
	}

	static function isInList(r:Range, host:Element, listTag:String):Bool {
		var blocks = blocksInRange(r, host);
		if (blocks.length == 0) {
			var l = nearestList(r.startContainer, host);
			return l != null && l.localName == listTag;
		}
		for (b in blocks) {
			var l = nearestList(b, host);
			if (l == null || l.localName != listTag) return false;
		}
		return true;
	}

	static function execToggleList(doc:Document, st:DocState, host:Element, r:Range, listTag:String):Bool {
		st.clearOverrides();
		var sn = r.startContainer, so = r.startOffset, en = r.endContainer, eo = r.endOffset;
		var sep = st.defaultParagraphSeparator;
		var blocks = blocksInRange(r, host);

		if (blocks.length == 0) {
			var sibs = sn == host
				? (so < Node.childCount(host) ? inlineRunSiblings(childAt(host, so), host)
					: (so > 0 ? inlineRunSiblings(childAt(host, so - 1), host) : []))
				: inlineRunSiblings(sn, host);
			var list = doc.createElement(listTag);
			var li = doc.createElement("li");
			if (sibs.length > 0) {
				var firstIdx = Node.index(sibs[0]);
				host.insertBefore(list, sibs[0]);
				for (s in sibs) li.appendChild(s);
				if (sn == host) {
					sn = li;
					so = so - firstIdx;
					if (so < 0) so = 0;
				}
				if (en == host) {
					en = li;
					eo = eo - firstIdx;
					if (eo < 0) eo = 0;
				}
			} else {
				host.appendChild(list);
				if (sn == host) sn = li;
				if (en == host) en = li;
			}
			if (li.firstChild == null) li.appendChild(doc.createElement("br"));
			list.appendChild(li);
			setSelectionRange(doc, sn, so, en, eo);
			return true;
		}

		// Check if all blocks are already <li> inside a list of type `listTag`
		var allInSameList = true;
		var allInOtherList = true;
		for (b in blocks) {
			var l = nearestList(b, host);
			if (l == null || l.localName != listTag) allInSameList = false;
			if (l == null || l.localName == listTag) allInOtherList = false;
		}

		if (allInSameList) {
			// Unwrap selected <li> items out of their list into <sep>
			for (b in blocks) {
				var li = b.localName == "li" ? b : nearestBlock(b, host);
				if (li == null || li.localName != "li") continue;
				var list = li.parentNode;
				if (list == null || !isHtmlEl(list) || list.parentNode == null) continue;
				var listEl:Element = cast list;
				var iso = isolateAncestor(doc, listEl, li);
				var p = doc.createElement(sep);
				while (li.firstChild != null) p.appendChild(li.firstChild);
				iso.parentNode.insertBefore(p, iso);
				iso.parentNode.removeChild(iso);
				if (sn == li) sn = p;
				if (en == li) en = p;
			}
		} else if (allInOtherList) {
			// Convert opposite list type to listTag
			var converted:Array<Element> = [];
			for (b in blocks) {
				var l = nearestList(b, host);
				if (l != null && converted.indexOf(l) < 0 && l.parentNode != null) {
					converted.push(l);
					var newList = doc.createElement(listTag);
					while (l.firstChild != null) newList.appendChild(l.firstChild);
					l.parentNode.insertBefore(newList, l);
					l.parentNode.removeChild(l);
				}
			}
		} else {
			// Wrap selected blocks in <listTag><li>...</li></listTag>
			var list = doc.createElement(listTag);
			var inserted = false;
			for (b in blocks) {
				if (b == host || b.parentNode == null) continue;
				if (!inserted) {
					b.parentNode.insertBefore(list, b);
					inserted = true;
				}
				var li = doc.createElement("li");
				while (b.firstChild != null) li.appendChild(b.firstChild);
				list.appendChild(li);
				b.parentNode.removeChild(b);
				if (sn == b) sn = li;
				if (en == b) en = li;
			}
		}

		setSelectionRange(doc, sn, so, en, eo);
		return true;
	}

	static function execIndent(doc:Document, st:DocState, host:Element, r:Range):Bool {
		st.clearOverrides();
		var sn = r.startContainer, so = r.startOffset, en = r.endContainer, eo = r.endOffset;
		var blocks = blocksInRange(r, host);
		if (blocks.length == 0) {
			var sibs = sn == host
				? (so < Node.childCount(host) ? inlineRunSiblings(childAt(host, so), host)
					: (so > 0 ? inlineRunSiblings(childAt(host, so - 1), host) : []))
				: inlineRunSiblings(sn, host);
			var bq = doc.createElement("blockquote");
			if (sibs.length > 0) {
				var firstIdx = Node.index(sibs[0]);
				host.insertBefore(bq, sibs[0]);
				for (s in sibs) bq.appendChild(s);
				if (sn == host) {
					sn = bq;
					so = so - firstIdx;
					if (so < 0) so = 0;
				}
				if (en == host) {
					en = bq;
					eo = eo - firstIdx;
					if (eo < 0) eo = 0;
				}
			} else {
				host.appendChild(bq);
				if (sn == host) sn = bq;
				if (en == host) en = bq;
			}
			setSelectionRange(doc, sn, so, en, eo);
			return true;
		}
		var bq:Null<Element> = null;
		for (b in blocks) {
			if (b == host || b.parentNode == null) continue;
			if (b.localName == "li" && isHtmlEl(b.parentNode)) {
				var parentList:Element = cast b.parentNode;
				var subList = doc.createElement(parentList.localName);
				parentList.insertBefore(subList, b);
				subList.appendChild(b);
			} else {
				if (bq == null || bq.parentNode != b.parentNode) {
					bq = doc.createElement("blockquote");
					b.parentNode.insertBefore(bq, b);
				}
				bq.appendChild(b);
			}
		}
		setSelectionRange(doc, sn, so, en, eo);
		return true;
	}

	static function execOutdent(doc:Document, st:DocState, host:Element, r:Range):Bool {
		st.clearOverrides();
		var sn = r.startContainer, so = r.startOffset, en = r.endContainer, eo = r.endOffset;
		var blocks = blocksInRange(r, host);
		for (b in blocks) {
			if (b == host || b.parentNode == null) continue;
			// Check for enclosing <blockquote>
			var bq:Null<Element> = null;
			var cur:Null<Node> = b;
			while (cur != null && cur != host) {
				if (isHtmlEl(cur, "blockquote")) {
					bq = cast cur;
					break;
				}
				cur = cur.parentNode;
			}
			if (bq != null && bq.parentNode != null) {
				var iso = isolateAncestor(doc, bq, b);
				unwrapElement(iso);
				continue;
			}
			// Check for <li> inside a list
			if (b.localName == "li" && isHtmlEl(b.parentNode)) {
				var list:Element = cast b.parentNode;
				if (list.parentNode == null) continue;
				var iso = isolateAncestor(doc, list, b);
				if (isHtmlEl(iso.parentNode, "ol") || isHtmlEl(iso.parentNode, "ul")) {
					// Nested list: lift <li> into outer list
					iso.parentNode.insertBefore(b, iso);
					iso.parentNode.removeChild(iso);
				} else {
					// Top-level list: convert <li> to default paragraph
					var p = doc.createElement(st.defaultParagraphSeparator);
					while (b.firstChild != null) p.appendChild(b.firstChild);
					iso.parentNode.insertBefore(p, iso);
					iso.parentNode.removeChild(iso);
					if (sn == b) sn = p;
					if (en == b) en = p;
				}
			}
		}
		setSelectionRange(doc, sn, so, en, eo);
		return true;
	}

	static function isRtlDirection(node:Node):Bool {
		var cur:Null<Node> = node;
		while (cur != null) {
			if (isHtmlEl(cur)) {
				var e:Element = cast cur;
				var dirProp = getInlineProp(e, "direction");
				if (dirProp != null) {
					var lo = Names.lower(dirProp);
					if (lo == "rtl") return true;
					if (lo == "ltr") return false;
				}
				var dirAttr = e.getAttribute("dir");
				if (dirAttr != null) {
					var lo = Names.lower(dirAttr);
					if (lo == "rtl") return true;
					if (lo == "ltr") return false;
				}
			}
			cur = cur.parentNode;
		}
		return false;
	}

	static function effectiveAlign(node:Node, host:Element):String {
		var cur:Null<Node> = node;
		while (cur != null) {
			if (isHtmlEl(cur)) {
				var e:Element = cast cur;
				var ta = getInlineProp(e, "text-align");
				if (ta != null) {
					var lo = Names.lower(ta);
					if (lo == "start") return isRtlDirection(node) ? "right" : "left";
					if (lo == "end") return isRtlDirection(node) ? "left" : "right";
					if (lo == "-webkit-center" || lo == "-moz-center") return "center";
					if (lo == "-webkit-left" || lo == "-moz-left") return "left";
					if (lo == "-webkit-right" || lo == "-moz-right") return "right";
					if (lo == "left" || lo == "center" || lo == "right" || lo == "justify") return lo;
				}
				var align = e.getAttribute("align");
				if (align != null) {
					var lo = Names.lower(align);
					if (lo == "middle") return "center";
					if (lo == "left" || lo == "center" || lo == "right" || lo == "justify") return lo;
				}
				if (e.localName == "center") return "center";
			}
			if (cur == host) break;
			cur = cur.parentNode;
		}
		return isRtlDirection(node) ? "right" : "left";
	}

	static function execJustify(doc:Document, st:DocState, host:Element, r:Range, align:String):Bool {
		var keepOv = preserveOverrides(st, r);
		var sn = r.startContainer, so = r.startOffset, en = r.endContainer, eo = r.endOffset;
		var blocks = blocksInRange(r, host);
		if (blocks.length == 0) {
			if (effectiveAlign(r.startContainer, host) == align) {
				syncOverridesToCaret(st, doc, keepOv);
				return true;
			}
			var sibs = sn == host
				? (so < Node.childCount(host) ? inlineRunSiblings(childAt(host, so), host)
					: (so > 0 ? inlineRunSiblings(childAt(host, so - 1), host) : []))
				: inlineRunSiblings(sn, host);
			var wrapper = doc.createElement("div");
			setInlineProp(wrapper, "text-align", align);
			if (sibs.length > 0) {
				var firstIdx = Node.index(sibs[0]);
				host.insertBefore(wrapper, sibs[0]);
				for (s in sibs) wrapper.appendChild(s);
				if (sn == host) {
					sn = wrapper;
					so = so - firstIdx;
					if (so < 0) so = 0;
				}
				if (en == host) {
					en = wrapper;
					eo = eo - firstIdx;
					if (eo < 0) eo = 0;
				}
			} else {
				host.appendChild(wrapper);
				if (sn == host) sn = wrapper;
				if (en == host) en = wrapper;
			}
			setSelectionRange(doc, sn, so, en, eo);
			syncOverridesToCaret(st, doc, keepOv);
			return true;
		}
		// Clear align / text-align on selected blocks (and unwrap attribute-less <center>/<div>)
		var toWrap:Array<Element> = [];
		for (b in blocks) {
			if (b == host || !isEditableNode(b) || b.parentNode == null) continue;
			if (b.hasAttribute("align")) b.removeAttribute("align");
			if (getInlineProp(b, "text-align") != null) setInlineProp(b, "text-align", null);
			// If wrapped directly in an editable <center> with no other children outside blocks, unwrap/convert it
			if (isHtmlEl(b.parentNode, "center") && b.parentNode != host && isEditableNode(b.parentNode)) {
				var ctr:Element = cast b.parentNode;
				var allSelected = true;
				var ch = ctr.firstChild;
				while (ch != null) {
					if (isHtmlEl(ch) && blocks.indexOf(cast ch) < 0) {
						allSelected = false;
						break;
					}
					ch = ch.nextSibling;
				}
				if (allSelected && !hasAnyAttributes(ctr)) {
					unwrapElement(ctr);
				}
			}
			if (effectiveAlign(b, host) != align) {
				toWrap.push(b);
			}
		}

		// Wrap consecutive sibling blocks whose alignment != target in <div style="text-align: align">
		var i = 0;
		while (i < toWrap.length) {
			var first = toWrap[i];
			var parent = first.parentNode;
			if (parent == null) {
				i++;
				continue;
			}
			// For table cells/rows/li, set inline style directly since <div> cannot wrap them as siblings
			var tag = first.localName;
			if (tag == "td" || tag == "th" || tag == "tr" || tag == "li" || tag == "dt" || tag == "dd") {
				setInlineProp(first, "text-align", align);
				i++;
				continue;
			}
			var j = i + 1;
			while (j < toWrap.length && toWrap[j].parentNode == parent && toWrap[j].previousSibling == toWrap[j - 1]) {
				var nt = toWrap[j].localName;
				if (nt == "td" || nt == "th" || nt == "tr" || nt == "li" || nt == "dt" || nt == "dd") break;
				j++;
			}
			// If single <div> with no conflicting attributes, set text-align directly on it
			if (j - i == 1 && tag == "div" && !hasAnyAttributes(first)) {
				setInlineProp(first, "text-align", align);
			} else {
				var div = doc.createElement("div");
				setInlineProp(div, "text-align", align);
				parent.insertBefore(div, first);
				for (k in i...j) div.appendChild(toWrap[k]);
			}
			i = j;
		}
		setSelectionRange(doc, sn, so, en, eo);
		syncOverridesToCaret(st, doc, keepOv);
		return true;
	}

	// --- Links ---

	static function execCreateLink(doc:Document, st:DocState, host:Element, r:Range, url:String):Bool {
		if (url == "") return false;
		st.clearOverrides();

		if (r.collapsed) {
			// Per W3C Editing spec: collapsed createLink updates enclosing <a> href or is a no-op
			var cur:Null<Node> = r.startContainer;
			while (cur != null && cur != host) {
				if (isHtmlEl(cur, "a")) {
					(cast cur : Element).setAttribute("href", url);
					return true;
				}
				cur = cur.parentNode;
			}
			return true;
		}

		var nodes = splitAndCollectTextNodes(doc, r, host);
		if (nodes.length == 0) return true;

		// Unlink any existing <a> ancestors for these nodes first
		for (n in nodes) unwrapAnchorAncestors(doc, host, n);

		var i = 0;
		while (i < nodes.length) {
			var n = nodes[i];
			var parent = n.parentNode;
			if (parent == null) {
				i++;
				continue;
			}
			var a = doc.createElement("a");
			a.setAttribute("href", url);
			parent.insertBefore(a, n);
			a.appendChild(n);
			var j = i + 1;
			while (j < nodes.length && nodes[j].parentNode == parent && nodes[j].previousSibling == a) {
				a.appendChild(nodes[j]);
				j++;
			}
			i = j;
		}
		setSelectionRange(doc, nodes[0], 0, nodes[nodes.length - 1], nodes[nodes.length - 1].length);
		return true;
	}

	static function unwrapAnchorAncestors(doc:Document, host:Element, node:Node) {
		var guard = 0;
		while (guard++ < 16) {
			var found:Null<Element> = null;
			var cur = node.parentNode;
			while (cur != null && cur != host) {
				if (isHtmlEl(cur, "a")) {
					found = cast cur;
					break;
				}
				cur = cur.parentNode;
			}
			if (found == null) break;
			unwrapElement(found);
		}
	}

	static function execUnlink(doc:Document, st:DocState, host:Element, r:Range):Bool {
		st.clearOverrides();
		var sn = r.startContainer, so = r.startOffset, en = r.endContainer, eo = r.endOffset;
		if (r.collapsed) {
			unwrapAnchorAncestors(doc, host, r.startContainer);
			setSelectionRange(doc, sn, so, en, eo);
			return true;
		}
		var nodes = effectiveTextNodes(r, host);
		for (n in nodes) unwrapAnchorAncestors(doc, host, n);
		// Also check if selection directly contains any <a> elements
		var anchors:Array<Element> = [];
		function findAnchors(n:Node) {
			if (isHtmlEl(n, "a") && r.intersectsNode(n)) anchors.push(cast n);
			var c = n.firstChild;
			while (c != null) {
				findAnchors(c);
				c = c.nextSibling;
			}
		}
		findAnchors(host);
		for (a in anchors) {
			if (a.parentNode != null) unwrapElement(a);
		}
		setSelectionRange(doc, sn, so, en, eo);
		return true;
	}
}
