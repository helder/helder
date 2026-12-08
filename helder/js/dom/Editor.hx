package helder.js.dom;

import helder.engine.dom.Document;
import helder.engine.dom.Element;
import helder.engine.dom.Names;
import helder.engine.dom.Node;
import helder.engine.dom.Range;
import helder.engine.dom.Text;
import helder.js.dom.EditNodes.*;

typedef Override = {command:String, ?state:Bool, ?value:String}

// execCommand's commands, and their queries, on a document's selection (the
// execCommand specification's, as its reference implementation has them)
@:access(helder.engine.dom.Range)
class Editor extends EditValues {
	static final TOGGLES = ["bold", "italic", "strikethrough", "subscript", "superscript", "underline"];
	static final VALUED = ["fontname", "fontsize", "forecolor", "hilitecolor"];
	static final SECTIONS = ["article", "aside", "blockquote", "footer", "header", "hgroup", "main", "nav", "section"];
	static final FORMATTABLE = ["address", "dd", "div", "dt", "h1", "h2", "h3", "h4", "h5", "h6", "p", "pre"].concat(SECTIONS);
	static final REMOVED = ["abbr", "acronym", "b", "bdi", "bdo", "big", "blink", "cite", "code", "dfn", "em", "font", "i", "ins", "kbd", "mark", "nobr", "q", "s", "samp", "small", "span", "strike", "strong", "sub", "sup", "tt", "u", "var"];

	// ---- the commands

	// (in a plaintext-only host: what it inserts text and line breaks)
	var plain = false;

	public function run(command:String, value:String, plain = false):Bool {
		this.plain = plain;
		// (a command may leave the tree in a state the next step doesn't know: no script sees that)
		var ok = try act(command, value) catch (e:haxe.Exception) {
			release();
			throw e;
		}
		release();
		return ok;
	}

	function act(command:String, value:String):Bool {
		switch command {
			case "bold": setSelection(command, state(command) ? "normal" : "bold");
			case "italic": setSelection(command, state(command) ? "normal" : "italic");
			case "strikethrough": setSelection(command, state(command) ? null : "line-through");
			case "underline": setSelection(command, state(command) ? null : "underline");
			case "subscript" | "superscript":
				var on = state(command);
				setSelection(command, null);
				if (!on) setSelection(command, command);
			case "forecolor" | "backcolor" | "hilitecolor":
				if (~/^([0-9a-fA-F]{3}){1,2}$/.match(value)) value = "#" + value;
				if (EditValues.color(value) == null) return false;
				setSelection(command, value);
			case "fontname": setSelection(command, value);
			case "fontsize":
				var n = EditValues.legacyNumber(value);
				if (n == 0) return false;
				setSelection(command, EditValues.SIZES[n]);
			case "createlink":
				if (value == "") return false;
				for (n in effective(active())) for (a in ancestors(n)) if (EditValues.isLink(a) && isEditable(a)) (cast a : Element).setAttribute("href", value);
				setSelection(command, value);
			case "unlink": unlink();
			case "removeformat": removeFormat();
			case "inserttext": insertText(value);
			case _:
				// (the others keep the overrides where they leave a caret)
				var overrides = currentOverrides();
				var ok = actOnBlocks(command, value);
				var r = active();
				if (r != null && r.collapsed) restoreOverrides(overrides);
				return ok;
		}
		return true;
	}

	function actOnBlocks(command:String, value:String):Bool {
		switch command {
			case "delete": delete();
			case "forwarddelete": forwardDelete();
			case "formatblock": return formatBlock(value);
			case "indent": indent();
			case "outdent": outdent();
			case "inserthorizontalrule": insertRule();
			case "inserthtml": insertHtml(value);
			case "insertimage":
				if (value == "") return false;
				insertImage(value);
			case "insertlinebreak": insertBreak();
			case "insertparagraph": insertParagraph();
			case "insertorderedlist": toggleList("ol");
			case "insertunorderedlist": toggleList("ul");
			case "justifyfull": justify("justify");
			case _: justify(command.substr("justify".length));
		}
		return true;
	}

	// ---- the queries

	// (what's asked of the selection's formattable nodes, or where it starts)
	function formatted():Array<Node>
		return effective(active(), isFormattable);

	public function indeterm(command:String):Bool {
		if (active() == null) return false;
		var found = indetermIn(command);
		release();
		return found;
	}

	function indetermIn(command:String):Bool {
		switch command {
			case "insertorderedlist" | "insertunorderedlist":
				var v = listState();
				return v == "mixed" || v == (command == "insertorderedlist" ? "mixed ol" : "mixed ul");
			case "formatblock":
				var type:Null<String> = null;
				for (n in shown()) {
					var t = formatType(n);
					if (type != null && type != t) return true;
					type = t;
				}
				return false;
			case "justifycenter" | "justifyfull" | "justifyleft" | "justifyright":
				var want = aligned(command), nodes = shown(), n = nodes.filter(n -> alignment(n) == want).length;
				return n > 0 && n < nodes.length;
			case "fontname" | "fontsize" | "forecolor" | "backcolor" | "hilitecolor":
				var nodes = command == "hilitecolor" ? effective(active(), n -> isText(n) && isEditable(n)) : formatted();
				for (i in 1...nodes.length) if (EditValues.effectiveValue(nodes[i], command) != EditValues.effectiveValue(nodes[0], command)) return true;
				return false;
			case _:
				if (!EditValues.isToggle(command)) return false;
				var vs = [for (n in formatted()) EditValues.effectiveValue(n, command)];
				if (vs.indexOf("mixed") >= 0) return true;
				var n = vs.filter(v -> EditValues.activated(command, v)).length;
				return n > 0 && n < vs.length;
		}
	}

	public function queryState(command:String):Bool {
		if (active() == null) return false;
		var on = state(command);
		release();
		return on;
	}

	function state(command:String):Bool {
		var o = stateOverride(command);
		if (o != null) return o;
		return switch command {
			case "insertorderedlist": listState() == "ol";
			case "insertunorderedlist": listState() == "ul";
			case "justifycenter" | "justifyfull" | "justifyleft" | "justifyright":
				var want = aligned(command), nodes = shown();
				nodes.length > 0 && !Lambda.exists(nodes, n -> alignment(n) != want);
			case _ if (EditValues.isToggle(command)):
				var nodes = formatted();
				if (nodes.length == 0) nodes = [active().startContainer];
				!Lambda.exists(nodes, n -> !EditValues.activated(command, EditValues.effectiveValue(n, command)));
			case _: false;
		}
	}

	public function queryValue(command:String):String {
		if (active() == null) return "";
		var v = value(command);
		release();
		return v;
	}

	function value(command:String):String {
		var o = valueOverride(command);
		if (o != null) return command == "fontsize" ? EditValues.legacySize(o) : o;
		return switch command {
			case "formatblock":
				var nodes = shown();
				nodes.length == 0 ? "" : formatType(nodes[0]);
			case "justifycenter" | "justifyfull" | "justifyleft" | "justifyright":
				var nodes = shown();
				nodes.length == 0 ? "left" : alignment(nodes[0]);
			case "fontname" | "fontsize" | "forecolor" | "backcolor" | "hilitecolor":
				var v = EditValues.effectiveValue(formatted()[0] ?? active().startContainer, command);
				command == "fontsize" ? EditValues.legacySize(v) : v ?? "";
			case _: "";
		}
	}

	static function aligned(command:String):String
		return command == "justifyfull" ? "justify" : command.substr("justify".length);

	// (the leaves shown in the selection's blocks)
	function shown():Array<Node>
		return contained(extend(active()), true, n -> n.firstChild == null && isEditable(n) && isVisible(n));

	static function isFormatBlock(n:Node):Bool
		return any(n, FORMATTABLE) && isEditable(n) && !someDescendant(n, isProhibited);

	static function formatType(n:Node):String {
		while (!any(n, FORMATTABLE) && isEditable(n.parentNode) && sameHost(n, n.parentNode)) n = n.parentNode;
		return isFormatBlock(n) ? (cast n : Element).localName : "";
	}

	// ---- overrides

	function currentOverrides():Array<Override> {
		var out:Array<Override> = [];
		var link = valueOverride("createlink");
		if (link != null) out.push({command: "createlink", value: link});
		for (c in TOGGLES) {
			var v = stateOverride(c);
			if (v != null) out.push({command: c, state: v});
		}
		for (c in VALUED) {
			var v = valueOverride(c);
			if (v != null) out.push({command: c, value: v});
		}
		return out;
	}

	// (the states and values in effect on the selection's first formattable node)
	function currentValues():Array<Override> {
		var n = formatted()[0];
		if (n == null) return [];
		var out:Array<Override> = [{command: "createlink", value: EditValues.effectiveValue(n, "createlink")}];
		for (c in TOGGLES) out.push({command: c, state: EditValues.activated(c, EditValues.effectiveValue(n, c))});
		for (c in VALUED) out.push({command: c, value: c == "fontsize" ? EditValues.effectiveValue(n, c) : value(c)});
		return out;
	}

	function restoreOverrides(overrides:Array<Override>) {
		if (overrides.length == 0) return;
		var n = formatted()[0];
		if (n == null) {
			for (o in overrides) {
				if (o.state != null) setState(o.command, o.state);
				if (o.value != null) setValue(o.command, o.value);
			}
			return;
		}
		for (o in overrides) {
			var c = o.command;
			if (o.state != null) {
				if (state(c) == o.state) continue;
				act(c, "");
			} else if (o.value == null) continue;
			else {
				var v = valueOverride(c) ?? EditValues.effectiveValue(n, c);
				if (c == "fontsize" ? EditValues.similar(c, v, o.value) : c == "createlink" ? v == o.value : EditValues.same(c, v, o.value)) continue;
				act(c, c == "fontsize" ? EditValues.legacySize(o.value) : o.value);
			}
			n = formatted()[0] ?? n;
		}
	}

	// ---- inline commands

	function unlink() {
		var r = active(), links = ancestors(r.startContainer).filter(EditValues.isLink), stop = nextAfter(r.endContainer);
		var n:Null<Node> = r.startContainer;
		while (n != null && n != stop) {
			if (EditValues.isLink(n) && (n.contains(r.startContainer) || r.contains(n) || n.contains(r.endContainer))) links.push(n);
			n = next(n);
		}
		for (l in links) clear(cast l, "unlink");
	}

	function removeFormat() {
		inline function removed(n:Null<Node>)
			return any(n, REMOVED) && isEditable(n);
		for (el in effective(active(), n -> removed(n))) {
			while (el.firstChild != null) move(el.firstChild, el.parentNode, index(el));
			EditTree.remove(el);
		}
		splitEdges();
		for (n in effective(active(), isEditable)) while (removed(n.parentNode) && sameHost(n.parentNode, n)) splitParent([n]);
		for (c in EditValues.INLINE) setSelection(c, null);
	}

	// ---- deleting

	function deleteSelection(merge = true, strip = true, forward = true) {
		var r = active();
		canonicalize(r.startContainer, r.startOffset);
		canonicalize(r.endContainer, r.endOffset);
		r = active();
		var start = lastPoint(r.startContainer, r.startOffset), end = firstPoint(r.endContainer, r.endOffset);
		if (compare(end.node, end.offset, start.node, start.offset) <= 0) {
			collapse(forward);
			return;
		}
		var sn = start.node, so = start.offset, en = end.node, eo = end.offset;
		if (isText(sn) && so == 0) {
			so = index(sn);
			sn = sn.parentNode;
		}
		if (isText(en) && eo == length(en)) {
			eo = 1 + index(en);
			en = en.parentNode;
		}
		select(sn, so, en, eo);
		var startBlock = mergeBlock(sn), endBlock = mergeBlock(en);
		var overrides = currentValues();

		if (sn == en && isText(sn) && isEditable(sn)) {
			(cast sn : Text).deleteData(so, eo - so);
			canonicalize(sn, so, false);
			collapse(forward);
			restoreOverrides(overrides);
			return;
		}
		if (isText(sn) && isEditable(sn)) (cast sn : Text).deleteData(so, length(sn) - so);
		for (n in contained(active(), false, n -> (isEditable(n) || isIsland(n)) && !any(n, ["thead", "tbody", "tfoot", "tr", "th", "td"]))) {
			var parent = n.parentNode;
			if (parent == null) continue;
			parent.removeChild(n);
			if (strip || !parent.contains(sn)) while (parent.firstChild == null && isInline(parent) && isEditable(parent)) {
				var up = parent.parentNode;
				up.removeChild(parent);
				parent = up;
			}
			if (isHostOrEditable(parent) && !(isHost(parent) && isInline(parent)) && !someChild(blockOf(parent), isVisible)) parent.appendChild(br());
		}
		if (isText(en) && isEditable(en)) (cast en : Text).deleteData(0, eo);
		r = active();
		canonicalize(r.startContainer, r.startOffset, false);
		r = active();
		canonicalize(r.endContainer, r.endOffset, false);

		if (!merge || startBlock == null || endBlock == null || startBlock == endBlock || !sameHost(startBlock, endBlock)) {
			collapse(forward);
			restoreOverrides(overrides);
			return;
		}
		mergeBlocks(startBlock, endBlock);
		restoreOverrides(overrides);
	}

	static function mergeBlock(n:Node):Null<Node> {
		while (isInline(n) && sameHost(n, n.parentNode)) n = n.parentNode;
		return !isBlock(n) && !isHost(n) || !tagAllowedIn("span", n) || any(n, ["td", "th"]) ? null : n;
	}

	function mergeBlocks(start:Node, end:Node) {
		if (start.firstChild != null && start.firstChild == start.lastChild && isBlockProp(start.firstChild)) start.removeChild(start.firstChild);
		var records;
		if (isAncestor(start, end)) {
			var ref = end;
			while (ref.parentNode != start) ref = ref.parentNode;
			caret(start, index(ref));
			if (end.firstChild == null) {
				while (isEditable(end) && end.parentNode.firstChild == end.parentNode.lastChild && end.parentNode != start) {
					var parent = end.parentNode;
					parent.removeChild(end);
					end = parent;
				}
				if (!isEditable(end)) return;
				if (!isInline(end) && isInline(end.previousSibling) && isInline(end.nextSibling)) EditTree.after(br(), end);
				EditTree.remove(end);
				return;
			}
			if (!isInline(end.firstChild)) return;
			var moved = [end.firstChild];
			while (true) {
				var last = moved[moved.length - 1];
				if (is(last, "br") || !isInline(last.nextSibling)) break;
				moved.push(last.nextSibling);
			}
			records = record(moved);
			while (moved[0].parentNode != start) {
				var parent = moved[0].parentNode;
				splitParent(moved);
				if (moved[0].parentNode == parent) break;
			}
			if (is(moved[0].previousSibling, "br") && isEditable(moved[0].previousSibling)) EditTree.remove(moved[0].previousSibling);
		} else if (isAncestor(end, start)) {
			caret(start, length(start));
			var ref = start;
			while (ref.parentNode != end) ref = ref.parentNode;
			if (isInline(ref.nextSibling) && is(start.lastChild, "br")) EditTree.remove(start.lastChild);
			var moved = [], n = ref.nextSibling;
			while (isInline(n)) {
				moved.push(n);
				if (is(n, "br")) break;
				n = n.nextSibling;
			}
			records = record(moved);
			for (n in moved) move(n, start, -1);
		} else {
			caret(start, length(start));
			if (isInline(end.firstChild) && is(start.lastChild, "br")) EditTree.remove(start.lastChild);
			records = record(children(end));
			while (end.firstChild != null) move(end.firstChild, start, -1);
			while (end.firstChild == null && !isHost(end)) {
				var parent = end.parentNode;
				parent.removeChild(end);
				end = parent;
			}
		}
		// (lists now side by side made one)
		var a:Null<Node> = start;
		while (a != null) {
			var next = a.nextSibling;
			if (isList(a) && is(next, (cast a : Element).localName) && sameHost(start, a) && sameHost(a, next)) {
				while (next.firstChild != null) move(next.firstChild, a, -1);
				EditTree.remove(next);
			} else a = a.parentNode;
		}
		restore(records);
		if (start.firstChild == null) start.appendChild(br());
		EditTree.breaksAtEnd(start);
	}

	// (what's of one piece: the caret left where it was)
	function removeWhole(n:Node) {
		var parent = n.parentNode, at = index(n);
		parent.removeChild(n);
		if (isHostOrEditable(parent) && !someChild(blockOf(parent), isVisible)) parent.appendChild(br());
		caret(parent, at);
		canonicalize(parent, at, false);
	}

	function delete() {
		var r = active();
		if (!r.collapsed) {
			deleteSelection();
			return;
		}
		canonicalize(r.startContainer, r.startOffset);
		r = active();
		var n = r.startContainer, offset = r.startOffset;
		while (true) {
			var c = child(n, offset - 1);
			if (c != null && (isAtom(c) || isIsland(c)) && isVisible(c)) {
				removeWhole(c);
				return;
			}
			if (offset == 0 && isEditable(n.previousSibling) && isInvisible(n.previousSibling)) EditTree.remove(n.previousSibling);
			else if (c != null && isEditable(c) && isInvisible(c)) {
				n.removeChild(c);
				offset--;
			} else if (offset == 0 && isInline(n) || isInvisible(n)) {
				offset = index(n);
				n = n.parentNode;
			} else if (is(c, "a") && isEditable(c)) {
				unwrap(c);
				return;
			} else if (isInline(c) && !any(c, ["br", "img"])) {
				n = c;
				offset = length(c);
			} else break;
		}
		if (isText(n) && offset != 0 || isBlock(n) && any(child(n, offset - 1), ["br", "hr", "img"])) {
			select(n, offset - (isText(n) ? back(cast n, offset) : 1), n, offset);
			deleteSelection();
			return;
		}
		if (isInline(n)) return;
		if (isItem(n) && n.parentNode.firstChild == n && offset == 0) {
			for (a in ancestors(n)) if (is(a, "li")) normalizeSublists(a);
			var records = record([n]);
			splitParent([n]);
			restore(records);
			if (any(n, ["dd", "dt"]) && homeless(n)) n = rename(cast n, separator);
			fixAncestors(n);
			return;
		}
		var sn = n, so = offset;
		while (true) {
			var c = child(sn, so - 1);
			if (so == 0) {
				if (isHost(sn)) return;
				so = index(sn);
				sn = sn.parentNode;
			} else if (c != null && isEditable(c) && isInvisible(c)) {
				sn.removeChild(c);
				so--;
			} else break;
		}
		if (offset == 0) {
			var a:Null<Node> = n;
			while (a != null && !(isIndentation(a) && isEditable(a) && sameHost(a, n))) a = a.parentNode;
			if (a != null) {
				for (c in contained(extend(range(n, 0)), false, c -> isEditable(c) && !someDescendant(c, isEditable))) outdentNode(c);
				return;
			}
		}
		var at = child(sn, so), before = child(sn, so - 1);
		if (is(at, "table")) return;
		if (is(before, "table")) {
			select(sn, so - 1, sn, so);
			return;
		}
		if (offset == 0 && (is(before, "hr") || is(before, "br") && (is(before.previousSibling, "br") || !isInline(before.previousSibling)))) {
			select(sn, so - 1, sn, so);
			deleteSelection();
			caret(n, offset);
			return;
		}
		if (isItem(at) && isInline(at.firstChild) && before != null) {
			if (isInline(before.lastChild) && !is(before.lastChild, "br")) before.appendChild(br());
			if (isInline(before.lastChild)) before.appendChild(br());
		}
		if (isItem(at) && isItem(at.previousSibling)) {
			var original = range(r.startContainer, r.startOffset);
			kept.push(original);
			sn = before;
			select(sn, length(sn), sn.nextSibling, 0);
			deleteSelection();
			kept.remove(original);
			caret(original.startContainer, original.startOffset);
			return;
		}
		while (child(sn, so - 1) != null) {
			var c = child(sn, so - 1);
			if (isEditable(c) && isInvisible(c)) {
				sn.removeChild(c);
				so--;
			} else {
				sn = c;
				so = length(c);
			}
		}
		select(sn, so, n, offset);
		deleteSelection(true, true, false);
	}

	function forwardDelete() {
		var r = active();
		if (!r.collapsed) {
			deleteSelection();
			return;
		}
		canonicalize(r.startContainer, r.startOffset);
		r = active();
		var n = r.startContainer, offset = r.startOffset;
		while (true) {
			var c = child(n, offset);
			if (c != null && (isAtom(c) || isIsland(c)) && isVisible(c)) {
				removeWhole(c);
				return;
			}
			if (offset == length(n) && isEditable(n.nextSibling) && isInvisible(n.nextSibling)) EditTree.remove(n.nextSibling);
			else if (c != null && isEditable(c) && isInvisible(c)) n.removeChild(c);
			else if (offset == length(n) && isInline(n) || isInvisible(n)) {
				offset = 1 + index(n);
				n = n.parentNode;
			} else if (isInline(c) && !any(c, ["br", "img"]) && !isBlockProp(c)) {
				n = c;
				offset = 0;
			} else break;
		}
		if (isText(n) && offset != length(n)) {
			select(n, offset, n, offset + ahead(cast n, offset));
			deleteSelection();
			return;
		}
		if (isInline(n)) return;
		var c = child(n, offset);
		if (any(c, ["br", "hr", "img"]) && !isBlockProp(c)) {
			select(n, offset, n, offset + 1);
			deleteSelection();
			return;
		}
		var en = n, eo = offset;
		if (c != null && isBlockProp(c)) eo++;
		while (true) {
			var c = child(en, eo);
			if (eo == length(en)) {
				if (isHost(en)) return;
				eo = 1 + index(en);
				en = en.parentNode;
			} else if (c != null && isEditable(c) && isInvisible(c)) en.removeChild(c);
			else break;
		}
		var at = child(en, eo);
		if (is(child(en, eo - 1), "table")) return;
		if (is(at, "table")) {
			select(en, eo, en, eo + 1);
			return;
		}
		if (offset == length(n) && any(at, ["br", "hr"])) {
			select(en, eo, en, eo + 1);
			deleteSelection();
			caret(n, offset);
			return;
		}
		while (child(en, eo) != null) {
			var c = child(en, eo);
			if (isEditable(c) && isInvisible(c)) en.removeChild(c);
			else {
				en = c;
				eo = 0;
			}
		}
		select(n, offset, en, eo);
		deleteSelection();
	}

	// (the code units a Backspace and a Delete take: a surrogate pair's two, a character's marks with it)
	static function back(t:Text, offset:Int):Int
		return offset > 1 && isLow(t.data.charCodeAt(offset - 1)) && isHigh(t.data.charCodeAt(offset - 2)) ? 2 : 1;

	static function ahead(t:Text, offset:Int):Int {
		var data = t.data, end = offset + 1;
		if (end < data.length && isHigh(data.charCodeAt(offset)) && isLow(data.charCodeAt(end))) end++;
		while (end < data.length && isMark(data.charCodeAt(end))) end++;
		return end - offset;
	}

	static inline function isHigh(c:Int):Bool
		return c >= 0xD800 && c < 0xDC00;

	static inline function isLow(c:Int):Bool
		return c >= 0xDC00 && c < 0xE000;

	static function isMark(c:Int):Bool
		return c >= 0x0300 && c <= 0x036F || c >= 0x0591 && c <= 0x05BD || c == 0x05C1 || c == 0x05C2 || c >= 0x064B && c <= 0x065F
			|| c >= 0x1AB0 && c <= 0x1AFF || c >= 0x1DC0 && c <= 0x1DFF || c >= 0x20D0 && c <= 0x20FF || c >= 0xFE00 && c <= 0xFE0F || c >= 0xFE20 && c <= 0xFE2F;

	// ---- blocks

	function fixAncestors(n:Null<Node>) {
		if (n == null || !isEditable(n)) return;
		if (homeless(n)) {
			if (any(n, ["dd", "dt"])) {
				wrap([n], s -> is(s, "dl") && (cast s : Element).attributes.length == 0, () -> doc.createElement("dl"));
				return;
			}
			if (!isProhibited(n) || !tagAllowedIn("p", hostOf(n))) return;
			n = rename(cast n, separator);
			// (the separator itself not allowed there: left as it is)
			if (!homeless(n)) fixAncestors(n);
			for (c in children(n).filter(isProhibited)) {
				var records = record([c]);
				splitParent([c]);
				restore(records);
			}
			return;
		}
		var records = record([n]);
		while (!allowedIn(n, n.parentNode)) {
			var parent = n.parentNode;
			splitParent([n]);
			if (n.parentNode == parent) break;
		}
		restore(records);
	}

	function normalizeSublists(n:Null<Node>) {
		if (!is(n, "li") || !isEditable(n) || !isEditable(n.parentNode)) return;
		var fresh:Null<Node> = null;
		while (someChild(n, isList)) {
			var c = n.lastChild;
			if (isList(c) || fresh == null && isText(c) && allSpaces((cast c : Text).data)) {
				fresh = null;
				move(c, n.parentNode, 1 + index(n));
			} else {
				if (fresh == null) EditTree.after(fresh = doc.createElement("li"), n);
				move(c, fresh, 0);
			}
		}
	}

	// (the li elements a range is in, outermost first, their lists taken out of them)
	function normalizeItems(r:Range) {
		var common = r.commonAncestorContainer, items = [];
		var n:Null<Node> = r.endContainer;
		while (n != null && n != common) {
			if (is(n, "li")) items.unshift(n);
			n = n.parentNode;
		}
		n = r.startContainer;
		while (n != null) {
			if (is(n, "li")) items.unshift(n);
			n = n.parentNode;
		}
		for (i in items) normalizeSublists(i);
	}

	// (nodes that follow each other taken from a list's front)
	static function run_(nodes:Array<Node>, ?f:(Node, Node) -> Bool):Array<Node> {
		var out = [nodes.shift()];
		while (nodes.length > 0 && nodes[0] == out[out.length - 1].nextSibling && (f == null || f(nodes[0], out[out.length - 1]))) out.push(nodes.shift());
		return out;
	}

	function listState():String {
		var nodes = contained(extend(active()), false, isListed);
		if (nodes.length == 0) return "none";
		function has(n:Node, tag:String):Bool
			return is(n, tag) || is(n.parentNode, tag) || is(n.parentNode, "li") && is(n.parentNode.parentNode, tag);
		function inside(n:Node, tag:String):Bool
			return is(n, tag) || someDescendant(n, d -> is(d, tag));
		for (tag in ["ol", "ul"]) {
			var other = tag == "ol" ? "ul" : "ol";
			if (!Lambda.exists(nodes, n -> !has(n, tag) || inside(n, other))) return tag;
		}
		var ol = Lambda.exists(nodes, n -> has(n, "ol") || inside(n, "ol")), ul = Lambda.exists(nodes, n -> has(n, "ul") || inside(n, "ul"));
		return ol && ul ? "mixed" : ol ? "mixed ol" : ul ? "mixed ul" : "none";
	}

	static function isListed(n:Node):Bool
		return isEditable(n) && !isIndentation(n) && (isList(n) || isList(n.parentNode) || allowed(n, "li"));

	function toggleList(tag:String) {
		var enable = listState() != tag, other = tag == "ol" ? "ul" : "ol";
		var selected = active();
		if (!enable) normalizeItems(selected);
		if (selected.collapsed) showLine(selected.startContainer);
		var extended = extend(active());
		if (enable) for (l in contained(extended, true, n -> is(n, other) && isEditable(n) && active().intersectsNode(n))) {
			if (is(l.previousSibling, tag) && isEditable(l.previousSibling) || is(l.nextSibling, tag) && isEditable(l.nextSibling)) {
				var inside = children(l), records = record(inside);
				splitParent(inside);
				wrap(inside, n -> is(n, tag));
				restore(records);
			} else rename(cast l, tag);
		}
		var nodes = contained(extended, false, isListed);
		if (!enable) {
			while (nodes.length > 0) {
				if (is(nodes[0], tag)) {
					outdentNode(nodes.shift());
					continue;
				}
				liftOut(run_(nodes, (n, _) -> !is(n, tag)));
			}
			return;
		}
		nodes = nodes.filter(n -> !isList(n) || isList(n.parentNode));
		while (nodes.length > 0) {
			var items:Array<Node> = [];
			while (nodes.length > 0 && (items.length == 0 || nodes[0] == items[items.length - 1].nextSibling)) {
				if (any(nodes[0], ["p", "div"])) items.push(rename(cast nodes.shift(), "li"));
				else if (any(nodes[0], ["li", "ol", "ul"])) items.push(nodes.shift());
				else {
					var li = wrap(run_(nodes, (n, last) -> isInline(n) && isInline(last) && !is(last, "br")), null, () -> doc.createElement("li"));
					if (li != null) items.push(li);
				}
			}
			if (items.length == 0) continue;
			var parent = items[0].parentNode;
			if (is(parent, tag) || !Lambda.exists(items, n -> !isList(n))) continue;
			if (is(parent, other)) {
				var records = record(items);
				splitParent(items);
				wrap(items, n -> is(n, tag), () -> doc.createElement(tag));
				restore(records);
				continue;
			}
			fixAncestors(wrap(items, n -> is(n, tag), () -> {
				var list = parent.previousSibling;
				if (!isSimpleIndentation(parent) || !isEditable(parent) || !is(list, tag) || !isEditable(list)) return doc.createElement(tag);
				normalizeSublists(list.lastChild);
				if (!is(list.lastChild, tag) || !isEditable(list.lastChild)) list.appendChild(doc.createElement(tag));
				return list.lastChild;
			}));
		}
	}

	// (an empty block, a line of its own: a br to show it)
	function showLine(n:Node) {
		if (!isHostOrEditable(n) || !isBlock(n) || someChild(n, isVisible)) return;
		n.appendChild(br());
		caret(n, 0);
	}

	// (list items out of their list, what they look like kept)
	function liftOut(items:Array<Node>) {
		var records = record(items);
		splitParent(items);
		for (n in items) fixAncestors(n);
		restore(records);
	}

	function indentNodes(nodes:Array<Node>) {
		if (nodes.length == 0) return;
		var parent = nodes[0].parentNode;
		if (isList(parent)) {
			var tag = (cast parent : Element).localName;
			wrap(nodes, n -> is(n, tag), () -> doc.createElement(tag));
		} else fixAncestors(wrap(nodes, isSimpleIndentation, () -> doc.createElement("blockquote")));
	}

	function outdentNode(n:Node) {
		if (!isEditable(n)) return;
		if (isSimpleIndentation(n)) {
			unwrap(n);
			return;
		}
		if (isIndentation(n)) {
			var el:Element = cast n;
			el.removeAttribute("dir");
			for (p in ["margin", "padding", "border"]) setStyle(el, p, "");
			rename(el, "div");
			return;
		}
		var list:Array<Node> = [], a:Null<Node> = null;
		function climb(to:Node->Bool):Bool {
			list = [];
			a = n.parentNode;
			while (isElement(a) && isEditable(a) && !to(a) && !isList(a)) {
				list.push(a);
				a = a.parentNode;
			}
			return isEditable(a) && to(a);
		}
		if (!climb(isSimpleIndentation) && !climb(isIndentation)) {
			if (!isList(n)) return;
			var el:Element = cast n;
			for (name in ["reversed", "start", "type"]) el.removeAttribute(name);
			var inside = children(n);
			if (el.attributes.length > 0 && !isList(n.parentNode)) rename(el, "div");
			else {
				var records = record(inside);
				unwrap(n);
				restore(records);
			}
			for (c in inside) fixAncestors(c);
			return;
		}
		list.push(a);
		var original = a;
		while (list.length > 0) {
			a = list.pop();
			var target = n.parentNode == a ? n : list[list.length - 1];
			if (isInline(target) && !is(target, "br") && is(target.nextSibling, "br")) EditTree.remove(target.nextSibling);
			var all = children(a), i = all.indexOf(target);
			indentNodes(all.slice(0, i));
			indentNodes(all.slice(i + 1));
		}
		outdentNode(original);
	}

	function indent() {
		normalizeItems(active());
		var nodes = contained(extend(active()), false, n -> isEditable(n) && (allowed(n, "div") || allowed(n, "ol")));
		var first = Lambda.find(nodes, isVisible);
		if (is(first, "li") && isList(first.parentNode)) {
			var sib = first.previousSibling;
			while (isInvisible(sib)) sib = sib.previousSibling;
			normalizeSublists(sib);
		}
		while (nodes.length > 0) indentNodes(run_(nodes));
	}

	function outdent() {
		normalizeItems(active());
		var nodes = contained(extend(active()), false, n -> isEditable(n) && (isList(n) || is(n, "li") && isList(n.parentNode) || !someDescendant(n, isEditable)));
		while (nodes.length > 0) {
			if (isList(nodes[0]) || !isList(nodes[0].parentNode)) outdentNode(nodes.shift());
			else liftOut(run_(nodes, (n, _) -> !isList(n)));
		}
	}

	function justify(to:String) {
		for (n in contained(extend(active()), true, n -> isElement(n) && isEditable(n) && ((cast n : Element).hasAttribute("align") || is(n, "center") || styleOf(n, "text-align") != ""))) {
			var el:Element = cast n;
			el.removeAttribute("align");
			setStyle(el, "text-align", "");
			if (any(el, ["div", "span", "center"]) && el.attributes.length == 0) unwrap(el);
			else if (is(el, "center")) rename(el, "div");
		}
		var nodes = contained(extend(active()), false, n -> isEditable(n) && allowed(n, "div") && alignment(n) != to);
		while (nodes.length > 0) wrap(run_(nodes), n -> isAligned(n, to), () -> {
			var div = doc.createElement("div");
			div.setAttribute("style", "text-align: " + to + ";");
			return div;
		});
	}

	// (a div that only aligns, so)
	static function isAligned(n:Node, to:String):Bool {
		if (!is(n, "div")) return false;
		var el:Element = cast n;
		for (i in 0...el.attributes.length) {
			var a = el.attributes.item(i);
			if (!(a.name == "align" && Names.lower(a.value) == to) && !(a.name == "style" && styleNames(el).length == 1 && styleOf(el, "text-align") == to)) return false;
		}
		return true;
	}

	function formatBlock(tag:String):Bool {
		if (StringTools.startsWith(tag, "<") && StringTools.endsWith(tag, ">")) tag = tag.substring(1, tag.length - 1);
		tag = Names.lower(tag);
		if (FORMATTABLE.indexOf(tag) < 0) return false;
		if (!tagAllowedIn(tag, hostOf(active().startContainer))) return true;
		var nodes = contained(extend(active()), false, n -> isEditable(n) && (isNonListSingleLine(n) || allowed(n, "p") || any(n, ["dd", "dt"]) || any(n, SECTIONS)) && !someDescendant(n, isProhibited));
		var records = record(nodes);
		for (n in nodes) while (Lambda.exists(ancestors(n), a -> isFormatBlock(a) && sameHost(a, n))) splitParent([n]);
		restore(records);
		while (nodes.length > 0) {
			var line;
			if (isSingleLine(nodes[0]) && !any(nodes[0], ["listing", "xmp"]) || any(nodes[0], SECTIONS)) {
				var n = nodes.shift();
				line = children(n);
				records = record(line);
				unwrap(n);
				restore(records);
			} else line = run_(nodes, (n, last) -> !isSingleLine(n) && !is(last, "br"));
			fixAncestors(wrap(line, n -> tag != "div" && tag != "p" && SECTIONS.indexOf(tag) < 0 && is(n, tag) && (cast n : Element).attributes.length == 0, () -> doc.createElement(tag)));
		}
		return true;
	}

	// ---- inserting

	// (a caret at a text node's edge, out of it: where what's inserted won't split it)
	function outOfText() {
		var r = active(), n = r.startContainer;
		if (isText(n) && r.startOffset == 0) caret(n.parentNode, index(n));
		else if (isText(n) && r.startOffset == length(n)) caret(n.parentNode, 1 + index(n));
	}

	function canInsert():Bool
		return isHostOrEditable(active().startContainer);

	function insertRule() {
		var r = active(), sn = r.startContainer, so = r.startOffset, en = r.endContainer, eo = r.endOffset;
		while (so == 0 && sn.parentNode != null && !isHost(sn)) {
			so = index(sn);
			sn = sn.parentNode;
		}
		while (eo == length(en) && en.parentNode != null && !isHost(en)) {
			eo = 1 + index(en);
			en = en.parentNode;
		}
		select(sn, so, en, eo);
		deleteSelection(false);
		if (!canInsert()) return;
		outOfText();
		var hr = doc.createElement("hr");
		active().insertNode(hr);
		fixAncestors(hr);
		caret(hr.parentNode, 1 + index(hr));
	}

	function insertHtml(html:String) {
		deleteSelection();
		if (!canInsert()) return;
		var r = active(), frag = r.createContextualFragment(html), last = frag.lastChild;
		if (last == null) return;
		if (plain) {
			insertText(plainText(frag));
			return;
		}
		var inserted = descendants(frag), n = r.startContainer;
		if (isBlock(n)) for (c in children(n).slice(r.startOffset)) if (isBlockProp(c) && isEditable(c)) n.removeChild(c);
		active().insertNode(frag);
		n = active().startContainer;
		if (isBlock(n) && !someChild(n, isVisible)) n.appendChild(br());
		caret(last.parentNode, 1 + index(last));
		for (n in inserted) fixAncestors(n);
	}

	static function plainText(frag:Node):String {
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
				} else if (isHtml(c)) {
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
						var childBlock = isProhibited(el);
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

	function insertImage(src:String) {
		deleteSelection();
		if (!canInsert()) return;
		var r = active(), n = r.startContainer;
		if (isBlock(n) && r.startOffset == 0 && is(n.firstChild, "br") && n.firstChild == n.lastChild) n.removeChild(n.firstChild);
		var img = doc.createElement("img");
		img.setAttribute("src", src);
		outOfText();
		active().insertNode(img);
		// (out of what formats the text it's in)
		while (isInline(img.parentNode) && isEditable(img.parentNode) && !is(img.parentNode, "a")) splitParent([img]);
		caret(img.parentNode, 1 + index(img));
	}

	// (plaintext-only: a line feed where those are kept, a br the last line shows by)
	function breakPlain(last:Bool) {
		var n = active().startContainer;
		outOfText();
		var node:Node = keepsLines(n) ? doc.createTextNode("\n") : br();
		active().insertNode(node);
		if (last && !besideBreak(node, true)) EditTree.after(br(), node);
		if (isText(node)) joinText(cast node) else caret(node.parentNode, 1 + index(node));
	}

	// (a text node into the ones beside it, the caret after what it had)
	function joinText(t:Text) {
		var before = t.previousSibling, after = t.nextSibling, at = length(t);
		if (isText(before)) {
			at += length(before);
			(cast before : Text).appendData(t.data);
			EditTree.remove(t);
			t = cast before;
		}
		if (isText(after)) {
			t.appendData((cast after : Text).data);
			EditTree.remove(after);
		}
		caret(t, at);
	}

	function insertBreak() {
		deleteSelection(true, false);
		if (!canInsert()) return;
		if (plain) {
			breakPlain(true);
			return;
		}
		var n = active().startContainer;
		if (!tagAllowedIn("br", isElement(n) ? n : n.parentNode)) return;
		outOfText();
		var el = br();
		active().insertNode(el);
		if (isCollapsedBreak(el)) EditTree.after(br(), el);
		caret(el.parentNode, 1 + index(el));
	}

	function insertParagraph() {
		// (an editing host that can't have one: its lines are by br)
		var host = hostOf(active().startContainer);
		if (host != null && (any(host, ["dt", "dd", "li"]) || !tagAllowedIn(separator, host)) && !plain) {
			insertBreak();
			return;
		}
		deleteSelection();
		if (!canInsert()) return;
		var r = active(), n = r.startContainer, offset = r.startOffset;
		if (isText(n) && offset != 0 && offset != length(n)) (cast n : Text).splitText(offset);
		if (isText(n) && offset == length(n)) {
			offset = 1 + index(n);
			n = n.parentNode;
		}
		if (!isElement(n)) {
			offset = index(n);
			n = n.parentNode;
		}
		caret(n, offset);
		var line = n;
		while (!isSingleLine(line) && isEditable(line.parentNode) && sameHost(n, line.parentNode)) line = line.parentNode;
		if (any(line, ["p", "div"]) && isEditable(line) && sameHost(n, line.parentNode)) {
			var outer = line;
			while (!isItem(outer) && isEditable(outer.parentNode)) outer = outer.parentNode;
			if (isItem(outer)) line = outer;
		}
		if (!isSingleLine(line) || !isEditable(line) || !sameHost(line, n)) {
			var first = contained(extend(active()), false, n -> isEditable(n) && allowed(n, "p"))[0];
			if (first == null) {
				if (!tagAllowedIn(separator, active().startContainer)) return;
				var el = doc.createElement(separator);
				active().insertNode(el);
				el.appendChild(br());
				caret(el, 0);
				return;
			}
			var nodes = [first];
			while (first.nextSibling != null && allowed(first.nextSibling, "p")) nodes.push(first = first.nextSibling);
			line = wrap(nodes, null, () -> doc.createElement(separator));
			if (line == null) return;
		}
		if (any(line, ["address", "listing", "pre"])) {
			var el = br();
			active().insertNode(el);
			var after = next(el);
			if (after == null || !isAncestor(line, after)) EditTree.after(br(), el);
			caret(n, offset + 1);
			return;
		}
		if (isItem(line) && (line.firstChild == null || line.firstChild == line.lastChild && is(line.firstChild, "br"))) {
			splitParent([line]);
			if (line.firstChild == null) line.appendChild(br());
			if (any(line, ["dd", "dt"]) && homeless(line)) line = rename(cast line, separator);
			fixAncestors(line);
			return;
		}
		splitLine(cast line);
	}

	function splitLine(line:Element) {
		// (formatting goes on in the new line, a link at whose edge the caret is doesn't)
		var caretAt = active(), r = range(caretAt.startContainer, caretAt.startOffset, line, length(line));
		for (a in ancestorsIn(r.startContainer, line)) if (is(a, "a")) {
			var edge = range(a, 0, r.startContainer, r.startOffset);
			if (!Lambda.exists(contained(edge, true), isLeaf)) r.setStart(a.parentNode, index(a));
			else {
				edge = range(r.startContainer, r.startOffset, a, length(a));
				var rest = contained(edge, true, isLeaf);
				if (rest.length == 0 || rest.length == 1 && isExtraneousBreak(rest[0])) {
					for (n in rest) EditTree.remove(n);
					r.setStart(a.parentNode, 1 + index(a));
				} else continue;
			}
			break;
		}
		var rest = contained(r, true, isLeaf), atEnd = rest.length == 0 || rest.length == 1 && is(rest[0], "br");
		var tag = line.localName;
		if (atEnd) {
			if (isHeading(line)) tag = separator;
			else if (tag == "dt") tag = "dd";
			else if (tag == "dd") tag = "dt";
		}
		var fresh = doc.createElement(tag);
		EditTree.copyAttributes(line, fresh);
		fresh.removeAttribute("id");
		EditTree.after(fresh, line);
		var whole = contained(r, true), frag = r.extractContents();
		for (d in descendants(frag)) if (isElement(d) && whole.indexOf(d) < 0) (cast d : Element).removeAttribute("id");
		fresh.appendChild(frag);
		var from = innermost(line), to = innermost(fresh);
		fill(from);
		fill(to);
		canonicalize(from, length(from), false);
		canonicalize(to, 0, false);
		var p = lastPoint(to, 0);
		caret(p.node, p.offset);
	}

	static function ancestorsIn(n:Node, top:Node):Array<Node>
		return ancestors(n).concat([n]).filter(a -> isAncestor(top, a));

	// (a node that shows by itself, if it does)
	static function isLeaf(n:Node):Bool
		return n.firstChild == null && (isText(n) ? length(n) > 0 : !isElement(n) ? false : is(n, "br") || isBlock(n) || isAtom(n));

	// (an empty line shown by a br, in what formats it)
	function fill(line:Node) {
		var leaves = descendants(line).filter(isLeaf);
		if (leaves.length > 1 || leaves.length == 1 && !is(leaves[0], "br")) return;
		var to = line;
		while (isElement(to.firstChild) && !is(to.firstChild, "br")) to = to.firstChild;
		if (leaves.length == 1 && to.contains(leaves[0])) return;
		to.appendChild(leaves[0] ?? br());
	}

	static function innermost(n:Node):Node {
		while (n.lastChild != null && isProhibited(n.lastChild)) n = n.lastChild;
		return n;
	}

	function insertText(text:String) {
		deleteSelection(true, false);
		if (!canInsert()) return;
		text = StringTools.replace(StringTools.replace(text, "\r\n", "\n"), "\r", "\n");
		var i = 0;
		while (i < text.length) {
			var from = i++;
			if (text.charAt(from) == "\n") {
				if (plain) breakPlain(i == text.length) else act("insertparagraph", "");
				continue;
			}
			// (a word at once, the spaces between one by one)
			if (!isSpace(text, from)) while (i < text.length && !isSpace(text, i)) i++;
			insertRun(text.substring(from, i));
		}
	}

	static function isSpace(text:String, i:Int):Bool {
		var c = text.charCodeAt(i);
		return c == 0x20 || c == 0xA0 || c == 0x09 || c == 0x0A || c == 0x0C;
	}

	function insertRun(char:String) {
		var r = active(), n = r.startContainer, offset = r.startOffset;
		if (isText(child(n, offset - 1))) {
			n = child(n, offset - 1);
			offset = length(n);
		} else if (isText(child(n, offset))) {
			n = child(n, offset);
			offset = 0;
		}
		var overrides = currentOverrides();
		caret(n, offset);
		canonicalize(n, offset);
		n = active().startContainer;
		offset = active().startOffset;
		// (the br an empty line showed by)
		var after = isText(n) ? offset == length(n) ? n.nextSibling : null : child(n, offset);
		var shown = isCollapsedBreak(after) && !isExtraneousBreak(after) ? after : null;
		if (isText(n)) (cast n : Text).insertData(offset, char);
		else {
			active().insertNode(n = doc.createTextNode(char));
			offset = 0;
		}
		if (shown != null && isEditable(shown)) EditTree.remove(shown);
		select(n, offset, n, offset + char.length);
		restoreOverrides(overrides);
		r = active();
		canonicalize(r.startContainer, r.startOffset, false);
		r = active();
		canonicalize(r.endContainer, r.endOffset, false);
		collapse(false);
	}
}
