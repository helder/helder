package helder.js.dom;

import helder.engine.dom.DOMException;
import helder.engine.dom.Document;
import helder.engine.dom.Element;
import helder.engine.dom.Event;
import helder.engine.dom.InputEvent;
import helder.engine.dom.KeyboardEvent;
import helder.engine.dom.Names;
import helder.engine.dom.Node;
import helder.js.Lib.*;
import helder.js.dom.Bind.*;

private class DocState {
	public final editor:Editor;
	public var designMode = false;
	public var keyHooked = false;

	public function new(doc:Document)
		editor = new Editor(doc);
}

// HTML Editing APIs (W3C execCommand / HTML contenteditable & designMode):
// document.designMode, HTMLElement.contentEditable / isContentEditable,
// document.execCommand / queryCommand{Supported,Enabled,State,Indeterm,Value}
// (Editor's commands), and interactive keyboard editing for focused
// contenteditable hosts.
@:access(helder.engine.dom.Document)
@:access(helder.engine.dom.Node)
class Editing {
	static final states = new haxe.ds.ObjectMap<Document, DocState>();

	static final COMMANDS = "backcolor bold createlink defaultparagraphseparator delete fontname fontsize forecolor formatblock forwarddelete hilitecolor indent inserthorizontalrule inserthtml insertimage insertlinebreak insertorderedlist insertparagraph inserttext insertunorderedlist italic justifycenter justifyfull justifyleft justifyright outdent removeformat selectall strikethrough stylewithcss subscript superscript underline unlink usecss".split(" ");
	static final PLAIN = "delete forwarddelete inserthtml insertlinebreak insertparagraph inserttext".split(" ");

	static function stateOf(doc:Document):DocState {
		var s = states.get(doc);
		if (s == null) {
			s = new DocState(doc);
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

	// (a printable key inserts itself; false where typed text comes on its own: Page.editor)
	@:noCompletion public static var typedByKeys = true;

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
		} else if (key.length == 1 && typedByKeys) {
			inputType = "insertText";
			data = key;
			cmd = "inserttext";
			cmdVal = key;
		} else {
			return false;
		}

		return edit(targetEl, inputType, data, cmd, cmdVal);
	}

	// a command run as input at targetEl: beforeinput (unless asked already), the edit, input
	@:noCompletion public static function edit(targetEl:Element, inputType:String, data:Null<String>, cmd:String, cmdVal:String, asked = false):Bool {
		var doc = targetEl.ownerDocument, host = editingHostOf(targetEl);
		if (host == null) return false;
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
		if (!asked && !targetEl.dispatchEvent(before)) return false;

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

	public static function queryCommandSupported(commandId:String):Bool
		return COMMANDS.indexOf(Names.lower(commandId)) >= 0;

	// (the host both ends of the selection are in)
	static function activeHost(doc:Document):Null<Element> {
		var r = stateOf(doc).editor.active();
		if (r == null) return null;
		var host = editingHostOf(r.startContainer);
		return host != null && editingHostOf(r.endContainer) == host ? host : null;
	}

	public static function queryCommandEnabled(doc:Document, commandId:String):Bool {
		var cmd = Names.lower(commandId);
		return switch cmd {
			case "stylewithcss" | "usecss" | "defaultparagraphseparator": true;
			case "selectall": doc.documentElement != null;
			case _ if (COMMANDS.indexOf(cmd) < 0): false;
			case _:
				var host = activeHost(doc);
				host != null && (PLAIN.indexOf(cmd) >= 0 || !isPlaintextOnly(host));
		}
	}

	// (what a plaintext-only host has no command for has no state either)
	static function asks(doc:Document, cmd:String):Bool {
		var host = activeHost(doc);
		return COMMANDS.indexOf(cmd) >= 0 && (host == null || !isPlaintextOnly(host));
	}

	public static function queryCommandState(doc:Document, commandId:String):Bool {
		var cmd = Names.lower(commandId), editor = stateOf(doc).editor;
		return cmd == "stylewithcss" ? editor.css : asks(doc, cmd) && editor.queryState(cmd);
	}

	public static function queryCommandIndeterm(doc:Document, commandId:String):Bool {
		var cmd = Names.lower(commandId);
		return asks(doc, cmd) && stateOf(doc).editor.indeterm(cmd);
	}

	public static function queryCommandValue(doc:Document, commandId:String):String {
		var cmd = Names.lower(commandId), editor = stateOf(doc).editor;
		return cmd == "defaultparagraphseparator" ? editor.separator : asks(doc, cmd) ? editor.queryValue(cmd) : "";
	}

	public static function execCommand(doc:Document, commandId:String, value:String = ""):Bool {
		var cmd = Names.lower(commandId), editor = stateOf(doc).editor;
		switch cmd {
			case "stylewithcss": editor.css = Names.lower(value) != "false";
			case "usecss": editor.css = Names.lower(value) == "false";
			case "defaultparagraphseparator":
				var tag = Names.lower(value);
				if (tag != "p" && tag != "div") return false;
				editor.separator = tag;
			case "selectall": return selectAll(doc);
			case _: return queryCommandEnabled(doc, cmd) && editor.run(cmd, value, isPlaintextOnly(activeHost(doc)));
		}
		return true;
	}

	static function selectAll(doc:Document):Bool {
		var sel = doc.getSelection();
		var target:Null<Element> = null;
		if (!isDesignMode(doc)) {
			target = editingHostOf(doc.focused ?? doc.activeElement);
			if (target == null && sel.rangeCount > 0) target = editingHostOf(sel.getRangeAt(0).startContainer);
		}
		if (target == null) target = doc.body ?? doc.documentElement;
		if (target == null) return false;
		sel.selectAllChildren(target);
		return true;
	}
}
