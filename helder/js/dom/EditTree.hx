package helder.js.dom;

import helder.engine.dom.Document;
import helder.engine.dom.Element;
import helder.engine.dom.Node;
import helder.engine.dom.Range;
import helder.engine.dom.Text;
import helder.js.dom.EditNodes.*;
import helder.js.dom.EditNodes.Point;

// A document's editing state, and the execCommand specification's tree
// algorithms: a node moved or wrapped or its parent split with the selection
// left where it was, whitespace kept canonical
@:access(helder.engine.dom.Document)
@:access(helder.engine.dom.Range)
class EditTree {
	public final doc:Document;
	public var css = false;
	public var separator = "div";

	// (state and value overrides: what typing at the caret takes on, until it moves)
	final states = new Map<String, Bool>();
	final values = new Map<String, String>();
	var overridden:Null<Range> = null;

	// (kept in place as the selection is, and dropped as the command ends)
	final kept:Array<Range> = [];
	final made:Array<Range> = [];

	public function new(doc:Document)
		this.doc = doc;

	// ---- the active range

	public function active():Null<Range> {
		var sel = doc.getSelection();
		return sel.rangeCount == 0 ? null : sel.getRangeAt(0);
	}

	function caret(node:Node, offset:Int)
		doc.getSelection().collapse(node, offset);

	function select(node:Node, offset:Int, endNode:Node, endOffset:Int)
		doc.getSelection().setBaseAndExtent(node, offset, endNode, endOffset);

	function collapse(toStart:Bool) {
		var r = active();
		if (toStart) caret(r.startContainer, r.startOffset) else caret(r.endContainer, r.endOffset);
	}

	function range(node:Node, offset:Int, ?endNode:Node, ?endOffset:Int):Range {
		var r = new Range(doc);
		r.setStart(node, offset);
		if (endNode != null) r.setEnd(endNode, endOffset);
		made.push(r);
		return r;
	}

	function release() {
		for (r in made) if (r != active()) r.drop();
		made.resize(0);
		kept.resize(0);
	}

	// ---- overrides

	function checkOverrides() {
		var r = active(), o = overridden;
		if (r == null || o != null && o.startContainer == r.startContainer && o.startOffset == r.startOffset && o.endContainer == r.endContainer && o.endOffset == r.endOffset)
			return;
		states.clear();
		values.clear();
		if (o != null) o.drop();
		overridden = r.cloneRange();
	}

	public function stateOverride(command:String):Null<Bool> {
		checkOverrides();
		return states.get(command);
	}

	public function valueOverride(command:String):Null<String> {
		checkOverrides();
		return values.get(command == "backcolor" ? "hilitecolor" : command);
	}

	function setState(command:String, v:Null<Bool>) {
		checkOverrides();
		if (v == null) states.remove(command) else states.set(command, v);
	}

	function setValue(command:String, v:Null<String>) {
		checkOverrides();
		if (command == "backcolor") command = "hilitecolor";
		if (v == null) values.remove(command) else values.set(command, v);
	}

	// ---- moving

	// (-1: at the end)
	function move(node:Node, parent:Node, to:Int) {
		if (to == -1) to = length(parent);
		var from = node.parentNode, at = from == null ? -1 : index(node);
		var sel = active();
		var ranges = kept.copy();
		if (sel != null) ranges.push(sel);
		function moved(n:Node, offset:Int):Point {
			if (n == parent && offset > to) offset++;
			if (from != null && n == from && (offset == at || offset == at + 1)) {
				n = parent;
				offset += to - at;
			}
			if (from != null && n == from && offset > at + 1) offset--;
			return {node: n, offset: offset};
		}
		var points = [for (r in ranges) [moved(r.startContainer, r.startOffset), moved(r.endContainer, r.endOffset)]];
		parent.insertBefore(node, child(parent, to));
		for (i in 0...ranges.length) {
			var s = points[i][0], e = points[i][1], r = ranges[i];
			if (r.startContainer == s.node && r.startOffset == s.offset && r.endContainer == e.node && r.endOffset == e.offset) continue;
			r.setStart(s.node, clamp(s));
			r.setEnd(e.node, clamp(e));
		}
	}

	static function clamp(p:Point):Int
		return p.offset < 0 ? 0 : p.offset > length(p.node) ? length(p.node) : p.offset;

	function rename(el:Element, tag:String):Element {
		if (is(el, tag) || el.parentNode == null) return el;
		var to = doc.createElement(tag);
		el.parentNode.insertBefore(to, el);
		copyAttributes(el, to);
		while (el.firstChild != null) move(el.firstChild, to, -1);
		remove(el);
		return to;
	}

	static function copyAttributes(from:Element, to:Element)
		for (i in 0...from.attributes.length) {
			var a = from.attributes.item(i);
			to.setAttributeNS(a.namespaceURI, a.name, a.value);
		}

	static function remove(n:Node)
		if (n.parentNode != null) n.parentNode.removeChild(n);

	function br():Element
		return doc.createElement("br");

	static function after(n:Node, ref:Node)
		ref.parentNode.insertBefore(n, ref.nextSibling);

	// ---- extraneous line breaks

	static function breaksBefore(n:Node) {
		var ref = n.previousSibling;
		if (ref == null) return;
		while (ref.lastChild != null) ref = ref.lastChild;
		while (ref != null && ref != n.parentNode && !isExtraneousBreak(ref) && isInvisible(ref)) ref = previous(ref);
		if (ref != null && isExtraneousBreak(ref) && isEditable(ref)) remove(ref);
	}

	static function breaksAtEnd(n:Node) {
		var ref = n;
		while (ref.lastChild != null) ref = ref.lastChild;
		while (ref != null && ref != n && !isExtraneousBreak(ref) && isInvisible(ref)) ref = previous(ref);
		if (ref == null || !isExtraneousBreak(ref) || !isEditable(ref)) return;
		while (isEditable(ref.parentNode) && isInvisible(ref.parentNode)) ref = ref.parentNode;
		remove(ref);
	}

	// ---- wrapping and splitting

	function wrap(nodes:Array<Node>, ?sibling:Node->Bool, ?make:Void->Null<Node>):Null<Node> {
		if (nodes.length == 0) return null;
		var shown = false;
		for (n in nodes) if (is(n, "br") || isVisible(n)) shown = true;
		var parent = nodes[0].parentNode;
		if (!shown || parent == null) return null;
		nodes = nodes.copy();
		var last = nodes[nodes.length - 1];
		if (isInline(last) && !is(last, "br") && is(last.nextSibling, "br")) nodes.push(last = last.nextSibling);
		while (isInvisible(nodes[0].previousSibling)) nodes.unshift(nodes[0].previousSibling);
		while (isInvisible(last.nextSibling)) nodes.push(last = last.nextSibling);

		var before = nodes[0].previousSibling, next = last.nextSibling;
		inline function joins(n:Null<Node>)
			return sibling != null && n != null && isEditable(n) && sibling(n);
		var to:Null<Node> = joins(before) ? before : joins(next) ? next : make == null ? null : make();
		if (to == null) return null;
		if (to.parentNode == null) {
			parent.insertBefore(to, nodes[0]);
			var r = active();
			if (r != null) {
				var at = index(to);
				if (r.startContainer == parent && r.startOffset == at) r.setStart(parent, at + 1);
				if (r.endContainer == parent && r.endOffset == at) r.setEnd(parent, at + 1);
			}
		}
		var block = !isInline(to);
		var visible = nodes.filter(isVisible), inside = children(to).filter(isVisible);
		if (compare(to, 0, nodes[0], 0) < 0) {
			if (block && isInline(inside[inside.length - 1]) && isInline(visible[0]) && !is(to.lastChild, "br")) to.appendChild(br());
			for (n in nodes) move(n, to, -1);
		} else {
			if (block && isInline(inside[0]) && isInline(visible[visible.length - 1]) && !is(last, "br")) to.insertBefore(br(), to.firstChild);
			var i = nodes.length;
			while (i-- > 0) move(nodes[i], to, 0);
		}
		if (isEditable(parent) && parent.firstChild == null) remove(parent);
		next = to.nextSibling;
		if (joins(next)) {
			if (block && isInline(to.lastChild) && isInline(next.firstChild) && !is(to.lastChild, "br")) to.appendChild(br());
			while (next.firstChild != null) move(next.firstChild, to, -1);
			remove(next);
		}
		breaksBefore(to);
		breaksAtEnd(to);
		return to;
	}

	function splitParent(nodes:Array<Node>) {
		if (nodes.length == 0) return;
		var first = nodes[0], last = nodes[nodes.length - 1], parent = first.parentNode;
		if (!isEditable(parent) || parent.parentNode == null) return;
		var atStart = nodes.indexOf(parent.firstChild) >= 0, atEnd = nodes.indexOf(parent.lastChild) >= 0;
		if (atStart) breaksBefore(parent);
		var follows = atStart && followsBreak(parent), precedes = atEnd && precedesBreak(parent);
		if (!atStart && atEnd) {
			var i = nodes.length;
			while (i-- > 0) move(nodes[i], parent.parentNode, 1 + index(parent));
			if (precedes && !precedesBreak(last)) after(br(), last);
			breaksAtEnd(parent);
			return;
		}
		if (!atStart) {
			var clone:Element = cast parent.cloneNode(false);
			(cast parent : Element).removeAttribute("id");
			parent.parentNode.insertBefore(clone, parent);
			while (first.previousSibling != null) move(parent.firstChild, clone, -1);
		}
		for (n in nodes) move(n, parent.parentNode, index(parent));
		if (follows && !followsBreak(first)) first.parentNode.insertBefore(br(), first);
		if (isInline(last) && !is(last, "br") && is(parent.firstChild, "br") && !isInline(parent)) remove(parent.firstChild);
		if (parent.firstChild == null) {
			remove(parent);
			if (precedes && !precedesBreak(last)) after(br(), last);
		} else breaksBefore(parent);
		if (last.nextSibling == null && last.parentNode != null) breaksAtEnd(last.parentNode);
	}

	// (an element taken out, its children left in its place)
	function unwrap(n:Node)
		if (n.firstChild != null) splitParent(children(n)) else remove(n);

	// ---- block-extending a range

	function extend(r:Range):Range {
		var n = r.startContainer, offset = r.startOffset;
		var li = item(n);
		if (li != null) {
			offset = index(li);
			n = li.parentNode;
		}
		if (!isBlockStart(n, offset)) do {
			if (offset == 0) {
				offset = index(n);
				n = n.parentNode;
			} else offset--;
		} while (!isBoundary(n, offset));
		while (offset == 0 && n.parentNode != null) {
			offset = index(n);
			n = n.parentNode;
		}
		var e = r.endContainer, end = r.endOffset;
		li = item(e);
		if (li != null) {
			end = 1 + index(li);
			e = li.parentNode;
		}
		if (!isBlockEnd(e, end)) do {
			if (end == length(e)) {
				end = 1 + index(e);
				e = e.parentNode;
			} else end++;
		} while (!isBoundary(e, end));
		while (end == length(e) && e.parentNode != null) {
			end = 1 + index(e);
			e = e.parentNode;
		}
		return range(n, offset, e, end);
	}

	// (the nearest li: one with a parent)
	static function item(n:Null<Node>):Null<Node> {
		while (n != null && !is(n, "li")) n = n.parentNode;
		return n == null || n.parentNode == null ? null : n;
	}

	// ---- whitespace

	static inline var NBSP = " ";

	static function spaces(n:Int, start:Bool, end:Bool):String {
		if (n == 0) return "";
		if (n == 1) return start || end ? NBSP : " ";
		var buf = new StringBuf();
		while (n > 3) {
			buf.add(start ? NBSP + " " : " " + NBSP);
			n -= 2;
		}
		buf.add(if (n == 3) start ? (end ? NBSP + " " + NBSP : NBSP + NBSP + " ") : (end ? " " + NBSP + NBSP : " " + NBSP + " ")
			else start ? (end ? NBSP + NBSP : NBSP + " ") : (end || buf.length > 0 ? " " + NBSP : NBSP + " "));
		return buf.toString();
	}

	static function spaceAt(n:Node, i:Int):Int {
		var c = (cast n : Text).data.charCodeAt(i);
		return c == 0x20 || c == 0xA0 ? c : 0;
	}

	function canonicalize(node:Node, offset:Int, fix = true) {
		if (!isHostOrEditable(node)) return;
		while (true) {
			var c = child(node, offset - 1);
			if (c != null && sameHost(node, c)) {
				node = c;
				offset = length(c);
			} else if (offset == 0 && !followsBreak(node) && sameHost(node, node.parentNode)) {
				offset = index(node);
				node = node.parentNode;
			} else if (isText(node) && offset != 0 && spaceAt(node, offset - 1) != 0 && !keepsSpaces(node)) offset--;
			else break;
		}
		var end = node, endOffset = offset, count = 0;
		var collapsing = offset == 0 && followsBreak(node);
		while (true) {
			var c = child(end, endOffset);
			if (c != null && sameHost(end, c)) {
				end = c;
				endOffset = 0;
			} else if (endOffset == length(end) && !precedesBreak(end) && sameHost(end, end.parentNode)) {
				endOffset = 1 + index(end);
				end = end.parentNode;
			} else if (isText(end) && endOffset != length(end) && spaceAt(end, endOffset) != 0 && !keepsSpaces(end)) {
				var space = spaceAt(end, endOffset) == 0x20;
				if (fix && collapsing && space) {
					(cast end : Text).deleteData(endOffset, 1);
					continue;
				}
				collapsing = space;
				endOffset++;
				count++;
			} else break;
		}
		if (fix) while (compare(node, offset, end, endOffset) < 0) {
			var c = child(end, endOffset - 1);
			if (c != null && sameHost(end, c)) {
				end = c;
				endOffset = length(c);
			} else if (endOffset == 0 && sameHost(end, end.parentNode)) {
				endOffset = index(end);
				end = end.parentNode;
			} else if (isText(end) && endOffset != 0 && endOffset == length(end) && spaceAt(end, endOffset - 1) == 0x20 && !keepsSpaces(end) && precedesBreak(end)) {
				endOffset--;
				count--;
				(cast end : Text).deleteData(endOffset, 1);
			} else break;
		}
		var to = spaces(count, offset == 0 && followsBreak(node), endOffset == length(end) && precedesBreak(end));
		var i = 0;
		while (compare(node, offset, end, endOffset) < 0) {
			var c = child(node, offset);
			if (c != null) {
				node = c;
				offset = 0;
			} else if (!isText(node) || offset == length(node)) {
				offset = 1 + index(node);
				node = node.parentNode;
			} else {
				var t:Text = cast node, char = to.charAt(i++);
				if (char != "" && char != t.data.charAt(offset)) {
					t.insertData(offset, char);
					t.deleteData(offset + 1, 1);
				}
				offset++;
			}
		}
	}
}
