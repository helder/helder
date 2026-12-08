package helder.engine.dom;

// The Selection API's selection (W3C): a document's one range, or none,
// and its direction; the anchor and the focus its ends as the direction
// says. The range is the live one given or made (a DOM change moves it).
// Made when first asked for (Document.getSelection); what shows the
// document (its Page) is told of each change and sets its own (a pointer's
// drag) into it (Document.selecting).
@:allow(helder.engine.dom)
class Selection {
	public var rangeCount(get, never):Int;
	public var anchorNode(get, never):Null<Node>;
	public var anchorOffset(get, never):Int;
	public var focusNode(get, never):Null<Node>;
	public var focusOffset(get, never):Int;
	public var isCollapsed(get, never):Bool;
	// "None", "Caret" or "Range"
	public var type(get, never):String;
	// "forward", "backward" or "none"
	public var direction(get, never):String;

	// (a script's object for this one: helder.js's bindings)
	@:noCompletion public var script:Null<Any> = null;

	final doc:Document;
	var range:Null<Range> = null;
	// (composed endpoints when selection crosses a shadow boundary)
	var composedStart:Null<Node> = null;
	var composedStartOffset = 0;
	var composedEnd:Null<Node> = null;
	var composedEndOffset = 0;
	// (1 forwards, -1 backwards, 0 directionless)
	var forwards = 0;
	// (visual caret slot affinity across consecutive visual Selection.modify calls)
	var visualNode:Null<Node> = null;
	var visualOffset = -1;
	var visualSlot = -1;
	// (telling what shows it: its own change not set back)
	var telling = false;

	function new(doc:Document) {
		this.doc = doc;
		doc.selecting = (a, ao, f, fo) -> if (!telling) {
			if (a == null || f == null) removeAllRanges() else setBaseAndExtent(a, ao, f, fo);
		};
	}

	inline function get_rangeCount():Int
		return range == null ? 0 : 1;

	function get_anchorNode():Null<Node>
		return range == null ? null : forwards < 0 ? range.endContainer : range.startContainer;

	function get_anchorOffset():Int
		return range == null ? 0 : forwards < 0 ? range.endOffset : range.startOffset;

	function get_focusNode():Null<Node>
		return range == null ? null : forwards < 0 ? range.startContainer : range.endContainer;

	function get_focusOffset():Int
		return range == null ? 0 : forwards < 0 ? range.startOffset : range.endOffset;

	function get_isCollapsed():Bool
		return range == null || range.collapsed;

	function get_type():String
		return range == null ? "None" : range.collapsed ? "Caret" : "Range";

	function get_direction():String
		return range == null || forwards == 0 ? "none" : forwards > 0 ? "forward" : "backward";

	public function getRangeAt(index:Int):Range {
		if (index != 0 || range == null) throw new DOMException("The index is not in the allowed range.", "IndexSizeError");
		return range;
	}

	// (the range itself, live: none when there is one, or of another document)
	public function addRange(r:Range) {
		if (r.startContainer.shadowIncludingRoot() != doc || range != null) return;
		set(r, 0);
	}

	public function removeRange(r:Range) {
		if (r != range) throw new DOMException("The given range isn't in document.", "NotFoundError");
		set(null, 0);
	}

	public function removeAllRanges()
		set(null, 0);

	public function empty()
		removeAllRanges();

	// collapse (setPosition): a caret at (node, offset); null none
	public function collapse(node:Null<Node>, offset = 0) {
		if (node == null) {
			removeAllRanges();
			return;
		}
		Range.check(node, offset);
		if (node.shadowIncludingRoot() != doc) return;
		var r = new Range(doc);
		r.setStart(node, offset);
		set(r, 0);
	}

	public function setPosition(node:Null<Node>, offset = 0)
		collapse(node, offset);

	public function collapseToStart() {
		if (range == null) throw new DOMException("There is no selection to collapse.", "InvalidStateError");
		collapse(range.startContainer, range.startOffset);
	}

	public function collapseToEnd() {
		if (range == null) throw new DOMException("There is no selection to collapse.", "InvalidStateError");
		collapse(range.endContainer, range.endOffset);
	}

	// extend: the focus moved to (node, offset), the anchor kept
	public function extend(node:Node, offset = 0) {
		if (node.shadowIncludingRoot() != doc) return;
		if (range == null) throw new DOMException("There is no selection to extend.", "InvalidStateError");
		Range.check(node, offset);
		var a = anchorNode, ao = anchorOffset;
		var r = new Range(doc);
		if (a.root() != node.root()) {
			var cmp = compareShadowIncluding(a, ao, node, offset);
			r.setStart(node, offset);
			r.setEnd(node, offset);
			if (cmp <= 0) setComposed(r, 1, a, ao, node, offset) else setComposed(r, -1, node, offset, a, ao);
		} else if (Range.compare(a, ao, node, offset) <= 0) {
			r.setStart(a, ao);
			r.setEnd(node, offset);
			set(r, 1);
		} else {
			r.setStart(node, offset);
			r.setEnd(a, ao);
			set(r, -1);
		}
	}

	public function setBaseAndExtent(anchorNode:Node, anchorOffset:Int, focusNode:Node, focusOffset:Int) {
		Range.check(anchorNode, anchorOffset);
		Range.check(focusNode, focusOffset);
		if (anchorNode.shadowIncludingRoot() != doc || focusNode.shadowIncludingRoot() != doc) return;
		var cmp = compareShadowIncluding(anchorNode, anchorOffset, focusNode, focusOffset);
		var sn = cmp <= 0 ? anchorNode : focusNode;
		var so = cmp <= 0 ? anchorOffset : focusOffset;
		var en = cmp <= 0 ? focusNode : anchorNode;
		var eo = cmp <= 0 ? focusOffset : anchorOffset;
		var dir = cmp <= 0 ? 1 : -1;
		var r = new Range(doc);
		r.setStart(sn, so);
		r.setEnd(en, eo);
		if (sn.root() != en.root()) setComposed(r, dir, sn, so, en, eo) else set(r, dir);
	}

	public function selectAllChildren(node:Node) {
		if (node.nodeType == Node.DOCUMENT_TYPE_NODE) throw new DOMException("a doctype", "InvalidNodeTypeError");
		if (node.shadowIncludingRoot() != doc) return;
		var count = 0;
		var c = node.firstChild;
		while (c != null) {
			count++;
			c = c.nextSibling;
		}
		var r = new Range(doc);
		r.setStart(node, 0);
		r.setEnd(node, count);
		set(r, 1);
	}

	public function deleteFromDocument()
		if (range != null) range.deleteContents();

	// whether node is in it (allowPartial: any part of it)
	public function containsNode(node:Node, allowPartial = false):Bool {
		if (range == null || node.shadowIncludingRoot() != doc || node.root() != range.root()) return false;
		if (Node.shadows != null && !inFlatTree(node)) return false;
		var n = Range.length(node);
		return allowPartial ? Range.compare(range.startContainer, range.startOffset, node, n) <= 0
			&& Range.compare(range.endContainer, range.endOffset, node, 0) >= 0 : Range.compare(range.startContainer, range.startOffset, node, 0) <= 0
			&& Range.compare(range.endContainer, range.endOffset, node, n) >= 0;
	}

	public function getComposedRanges(shadowRoots:Array<ShadowRoot>):Array<Range.StaticRange> {
		if (range == null) return [];
		var sn:Node, so:Int, en:Node, eo:Int;
		if (composedStart != null && composedEnd != null) {
			if (composedStart.shadowIncludingRoot() != doc || composedEnd.shadowIncludingRoot() != doc) return [];
			sn = composedStart;
			so = composedStartOffset;
			en = composedEnd;
			eo = composedEndOffset;
		} else {
			if (range.startContainer.shadowIncludingRoot() != doc) return [];
			sn = range.startContainer;
			so = range.startOffset;
			en = range.endContainer;
			eo = range.endOffset;
		}
		while (true) {
			var r = sn.root();
			if (r.nodeType == Node.DOCUMENT_FRAGMENT_NODE && (cast r : DocumentFragment).isShadow) {
				var sr:ShadowRoot = cast r;
				if (isShadowAncestorOfAny(sr, shadowRoots)) break;
				var host = sr.host;
				if (host == null || host.parentNode == null) break;
				so = Node.index(host);
				sn = host.parentNode;
			} else break;
		}
		while (true) {
			var r = en.root();
			if (r.nodeType == Node.DOCUMENT_FRAGMENT_NODE && (cast r : DocumentFragment).isShadow) {
				var sr:ShadowRoot = cast r;
				if (isShadowAncestorOfAny(sr, shadowRoots)) break;
				var host = sr.host;
				if (host == null || host.parentNode == null) break;
				eo = Node.index(host) + 1;
				en = host.parentNode;
			} else break;
		}
		return [new Range.StaticRange(sn, so, en, eo)];
	}

	static function isShadowAncestorOfAny(sr:ShadowRoot, roots:Array<ShadowRoot>):Bool {
		for (target in roots) if (Node.shadowIncludingAncestor(sr, target)) return true;
		return false;
	}

	function inFlatTree(node:Node):Bool {
		var cur:Null<Node> = node;
		while (cur != null && cur != doc) {
			cur = Slots.flatParent(cur);
		}
		return cur == doc;
	}

	// compare two boundary points in shadow-including tree order
	static function compareShadowIncluding(a:Node, ao:Int, b:Node, bo:Int):Int {
		if (a.root() == b.root()) return Range.compare(a, ao, b, bo);
		if (Node.shadowIncludingAncestor(a, b)) {
			var child = b;
			while (true) {
				var p = child.shadowIncludingParent();
				if (p == a) break;
				child = p;
			}
			if (child.nodeType == Node.DOCUMENT_FRAGMENT_NODE && (cast child : DocumentFragment).isShadow) return 1;
			return Node.index(child) < ao ? 1 : -1;
		}
		if (Node.shadowIncludingAncestor(b, a)) return -compareShadowIncluding(b, bo, a, ao);
		var chainA:Array<Node> = [];
		var n:Null<Node> = a;
		while (n != null) {
			chainA.push(n);
			n = n.shadowIncludingParent();
		}
		var chainB:Array<Node> = [];
		n = b;
		while (n != null) {
			chainB.push(n);
			n = n.shadowIncludingParent();
		}
		var ia = chainA.length - 1, ib = chainB.length - 1;
		while (ia > 0 && ib > 0 && chainA[ia - 1] == chainB[ib - 1]) {
			ia--;
			ib--;
		}
		var ca = chainA[ia - 1], cb = chainB[ib - 1];
		if (ca.nodeType == Node.DOCUMENT_FRAGMENT_NODE && (cast ca : DocumentFragment).isShadow) return -1;
		if (cb.nodeType == Node.DOCUMENT_FRAGMENT_NODE && (cast cb : DocumentFragment).isShadow) return 1;
		return Node.index(ca) < Node.index(cb) ? -1 : 1;
	}

	public function toString():String
		return range == null ? "" : range.toString();

	public function modify(alter:String, direction:String, granularity:String) {
		if (range == null) return;
		var alt = Names.lower(alter);
		if (alt != "move" && alt != "extend") return;
		var dir = Names.lower(direction);
		if (dir != "forward" && dir != "backward" && dir != "left" && dir != "right") return;
		var gran = Names.lower(granularity);
		if (gran != "character" && gran != "word" && gran != "sentence" && gran != "line"
			&& gran != "paragraph" && gran != "lineboundary" && gran != "sentenceboundary"
			&& gran != "paragraphboundary" && gran != "documentboundary") return;

		var fn = focusNode, fo = focusOffset;
		if (fn == null) return;
		var scope = editingScope(fn);
		var nextVisSlot = -1;
		var target = movePosition(fn, fo, dir, gran, scope, slot -> nextVisSlot = slot);
		if (alt == "move") {
			var r = new Range(doc);
			r.setStart(target.node, target.offset);
			set(r, 0);
		} else {
			extend(target.node, target.offset);
		}
		if (nextVisSlot >= 0) {
			visualNode = target.node;
			visualOffset = target.offset;
			visualSlot = nextVisSlot;
		}
	}

	static function isEditable(el:Element):Bool {
		var v = el.getAttribute("contenteditable");
		if (v == null) return false;
		var l = Names.lower(v);
		return l == "" || l == "true" || l == "plaintext-only";
	}

	static function isExplicitlyNonEditable(el:Element):Bool {
		var v = el.getAttribute("contenteditable");
		return v != null && Names.lower(v) == "false";
	}

	// Highest contiguous contenteditable ancestor (editing host), or body/root if not editable
	function editingScope(node:Node):Node {
		var cur:Null<Node> = node.nodeType == Node.ELEMENT_NODE ? node : node.parentNode;
		var host:Null<Element> = null;
		while (cur != null && cur.nodeType == Node.ELEMENT_NODE) {
			var el:Element = cast cur;
			if (isExplicitlyNonEditable(el)) break;
			if (isEditable(el)) host = el;
			else if (host != null) break;
			cur = cur.parentNode;
		}
		if (host != null) return host;
		var r = node.root();
		if (r == doc && doc.body != null && doc.body.contains(node)) return doc.body;
		return r;
	}

	static function isBlockElement(n:Node):Bool {
		if (n.nodeType != Node.ELEMENT_NODE) return false;
		return switch (cast n : Element).localName {
			case "div" | "p" | "pre" | "blockquote" | "h1" | "h2" | "h3" | "h4" | "h5" | "h6"
				| "li" | "ul" | "ol" | "dl" | "dt" | "dd" | "table" | "tr" | "td" | "th"
				| "section" | "article" | "aside" | "header" | "footer" | "main" | "nav" | "body" | "hr": true;
			case _: false;
		}
	}

	static function isBr(n:Node):Bool
		return n.nodeType == Node.ELEMENT_NODE && (cast n : Element).localName == "br";

	static function isWordChar(c:Int):Bool
		return (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95 || c >= 0xC0;

	static function isSpace(c:Int):Bool
		return c == 32 || c == 9 || c == 10 || c == 13 || c == 12 || c == 0xA0;

	static function isRtlChar(c:Int):Bool
		return (c >= 0x0590 && c <= 0x05FF) || (c >= 0x0600 && c <= 0x06FF) || (c >= 0x0750 && c <= 0x077F)
			|| (c >= 0x08A0 && c <= 0x08FF) || (c >= 0xFB50 && c <= 0xFDFF) || (c >= 0xFE70 && c <= 0xFEFF);

	static function isLtrChar(c:Int):Bool
		return (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || (c >= 0x00C0 && c <= 0x02AF)
			|| (c >= 0x0370 && c <= 0x058F) || (c >= 0x1E00 && c <= 0x1FFF);

	// Resolve paragraph base direction ("ltr" or "rtl") from nearest dir attribute
	static function baseDir(node:Node, text:String):Bool {
		var cur:Null<Node> = node.nodeType == Node.ELEMENT_NODE ? node : node.parentNode;
		while (cur != null && cur.nodeType == Node.ELEMENT_NODE) {
			var d = (cast cur : Element).getAttribute("dir");
			if (d != null) {
				var l = Names.lower(d);
				if (l == "rtl") return true;
				if (l == "ltr") return false;
				if (l == "auto") {
					for (i in 0...text.length) {
						var c = StringTools.fastCodeAt(text, i);
						if (isRtlChar(c)) return true;
						if (isLtrChar(c)) return false;
					}
					return false;
				}
			}
			cur = cur.parentNode;
		}
		return false;
	}

	// Visual character step within a single Text node for "left" / "right"
	function visualCharStep(node:Node, text:String, offset:Int, right:Bool):Null<{offset:Int, slot:Int}> {
		var len = text.length;
		if (len == 0) return null;
		var paraRtl = baseDir(node, text);
		// Classify each char: 1 = LTR, -1 = RTL, 0 = neutral
		var cls = new Array<Int>();
		for (i in 0...len) {
			var c = StringTools.fastCodeAt(text, i);
			cls.push(isRtlChar(c) ? -1 : isLtrChar(c) ? 1 : 0);
		}
		// Resolve neutrals: between same strong dirs -> that dir; else paragraph dir
		var paraDir = paraRtl ? -1 : 1;
		var i = 0;
		while (i < len) {
			if (cls[i] == 0) {
				var j = i;
				while (j < len && cls[j] == 0) j++;
				var prev = i > 0 ? cls[i - 1] : paraDir;
				var next = j < len ? cls[j] : paraDir;
				var resolved = prev == next ? prev : paraDir;
				for (k in i...j) cls[k] = resolved;
				i = j;
			} else i++;
		}
		// Group into directional runs
		var runs:Array<VisualRun> = [];
		i = 0;
		while (i < len) {
			var d = cls[i];
			var j = i + 1;
			while (j < len && cls[j] == d) j++;
			runs.push({start: i, end: j, rtl: d < 0});
			i = j;
		}
		// Order runs visually left-to-right
		if (paraRtl) runs.reverse();

		// Build visual character list: each entry is {idx, rtl}
		var chars:Array<VisualChar> = [];
		for (r in runs) {
			if (r.rtl) {
				var k = r.end - 1;
				while (k >= r.start) {
					chars.push({idx: k, rtl: true});
					k--;
				}
			} else {
				for (k in r.start...r.end) chars.push({idx: k, rtl: false});
			}
		}

		// Use cached visual slot affinity when continuing from previous visual modify
		var slot = -1;
		if (node == visualNode && offset == visualOffset && visualSlot >= 0 && visualSlot <= chars.length) {
			slot = visualSlot;
		} else {
			for (p in 0...chars.length + 1) {
				var matchLeft = p > 0 && ((chars[p - 1].rtl ? chars[p - 1].idx : chars[p - 1].idx + 1) == offset);
				var matchRight = p < chars.length && ((chars[p].rtl ? chars[p].idx + 1 : chars[p].idx) == offset);
				if (matchLeft && matchRight) {
					slot = p;
					break;
				}
				if (right && matchRight) {
					slot = p;
					break;
				}
				if (!right && matchLeft) {
					slot = p;
					break;
				}
			}
			if (slot < 0) {
				for (p in 0...chars.length + 1) {
					var matchLeft = p > 0 && ((chars[p - 1].rtl ? chars[p - 1].idx : chars[p - 1].idx + 1) == offset);
					var matchRight = p < chars.length && ((chars[p].rtl ? chars[p].idx + 1 : chars[p].idx) == offset);
					if (matchLeft || matchRight) {
						slot = p;
						break;
					}
				}
			}
		}
		if (slot < 0) return null;
		var nextSlot = right ? slot + 1 : slot - 1;
		if (nextSlot < 0 || nextSlot > chars.length) return null;
		var nextOffset = if (right) {
			var ch = chars[slot];
			ch.rtl ? ch.idx : ch.idx + 1;
		} else {
			var ch = chars[slot - 1];
			ch.rtl ? ch.idx + 1 : ch.idx;
		};
		return {offset: nextOffset, slot: nextSlot};
	}

	static function collectTexts(root:Node):Array<Text> {
		var out:Array<Text> = [];
		var n:Null<Node> = Node.following(root, root);
		while (n != null) {
			if (n.nodeType == Node.TEXT_NODE) out.push(cast n);
			n = Node.following(n, root);
		}
		return out;
	}

	static function firstTextIn(node:Node):Null<Text> {
		var n:Null<Node> = node;
		while (n != null) {
			if (n.nodeType == Node.TEXT_NODE) return cast n;
			n = Node.following(n, node);
		}
		return null;
	}

	static function lastTextIn(node:Node):Null<Text> {
		var last:Null<Text> = null;
		var n:Null<Node> = node;
		while (n != null) {
			if (n.nodeType == Node.TEXT_NODE) last = cast n;
			n = Node.following(n, node);
		}
		return last;
	}

	// Next text node in `scope` strictly after `node` (skipping <br> if requested)
	static function nextText(node:Node, scope:Node):Null<Text> {
		var n:Null<Node> = Node.following(node, scope);
		while (n != null) {
			if (n.nodeType == Node.TEXT_NODE) return cast n;
			n = Node.following(n, scope);
		}
		return null;
	}

	static function prevText(node:Node, scope:Node):Null<Text> {
		var texts = collectTexts(scope);
		var idx = -1;
		for (i in 0...texts.length) if (texts[i] == node) {
			idx = i;
			break;
		}
		return idx > 0 ? texts[idx - 1] : null;
	}

	static function nearestBlock(node:Node, scope:Node):Node {
		var cur:Null<Node> = node;
		while (cur != null && cur != scope) {
			if (isBlockElement(cur)) return cur;
			cur = cur.parentNode;
		}
		return scope;
	}

	static function childAt(node:Node, index:Int):Null<Node> {
		var c = node.firstChild;
		var i = 0;
		while (c != null && i < index) {
			c = c.nextSibling;
			i++;
		}
		return c;
	}

	// Normalize an element position (el, offset) to a Text position when possible
	static function normalizeToText(node:Node, offset:Int, forward:Bool, scope:Node):TextPlace {
		if (node.nodeType == Node.TEXT_NODE) return {node: node, offset: offset, skippedBr: false};
		var child = childAt(node, offset);
		var skippedBr = false;
		if (forward) {
			while (child != null) {
				if (isBr(child)) {
					skippedBr = true;
					child = child.nextSibling;
					continue;
				}
				var t = firstTextIn(child);
				if (t != null) return {node: t, offset: 0, skippedBr: skippedBr};
				child = child.nextSibling;
			}
			var nt = nextText(node, scope);
			if (nt != null) return {node: nt, offset: 0, skippedBr: skippedBr};
		} else {
			var prev = offset > 0 ? childAt(node, offset - 1) : null;
			while (prev != null) {
				if (isBr(prev)) {
					skippedBr = true;
					prev = prev.previousSibling;
					continue;
				}
				var t = lastTextIn(prev);
				if (t != null) return {node: t, offset: t.data.length, skippedBr: skippedBr};
				prev = prev.previousSibling;
			}
		}
		return {node: node, offset: offset, skippedBr: false};
	}

	function movePosition(node:Node, offset:Int, dir:String, gran:String, scope:Node, setVisSlot:Int->Void):{node:Node, offset:Int} {
		var isVisual = dir == "left" || dir == "right";
		var textForDir = node.nodeType == Node.TEXT_NODE ? (cast node : Text).data : "";
		var paraRtl = isVisual && baseDir(node, textForDir);
		var forward = isVisual ? (paraRtl ? dir == "left" : dir == "right") : dir == "forward";

		if (gran == "character") {
			if (isVisual && node.nodeType == Node.TEXT_NODE) {
				var txt:Text = cast node;
				var stepped = visualCharStep(txt, txt.data, offset, dir == "right");
				if (stepped != null) {
					setVisSlot(stepped.slot);
					return {node: txt, offset: stepped.offset};
				}
			}
			if (node.nodeType != Node.TEXT_NODE) {
				var norm = normalizeToText(node, offset, forward, scope);
				if (norm.skippedBr) return {node: norm.node, offset: norm.offset};
				node = norm.node;
				offset = norm.offset;
			}
			if (node.nodeType == Node.TEXT_NODE) {
				var txt:Text = cast node;
				var len = txt.data.length;
				if (forward) {
					if (offset < len) return {node: txt, offset: offset + 1};
					// At end of text node: advance to next text node
					var nt = nextText(txt, scope);
					if (nt != null) {
						// If there is a <br> between txt and nt, jumping <br> lands at offset 0 of nt
						var between:Null<Node> = Node.following(txt, scope);
						var sawBr = false;
						while (between != null && between != nt) {
							if (isBr(between)) {
								sawBr = true;
								break;
							}
							between = Node.following(between, scope);
						}
						if (sawBr || nt.data.length == 0) return {node: nt, offset: 0};
						return {node: nt, offset: 1};
					}
					return {node: txt, offset: len};
				} else {
					if (offset > 0) return {node: txt, offset: offset - 1};
					var pt = prevText(txt, scope);
					if (pt != null) {
						var between:Null<Node> = Node.following(pt, scope);
						var sawBr = false;
						while (between != null && between != txt) {
							if (isBr(between)) {
								sawBr = true;
								break;
							}
							between = Node.following(between, scope);
						}
						if (sawBr || pt.data.length == 0) return {node: pt, offset: pt.data.length};
						return {node: pt, offset: pt.data.length - 1};
					}
					return {node: txt, offset: 0};
				}
			}
			return {node: node, offset: offset};
		}

		if (gran == "word") {
			if (node.nodeType != Node.TEXT_NODE) {
				var norm = normalizeToText(node, offset, forward, scope);
				node = norm.node;
				offset = norm.offset;
			}
			if (node.nodeType == Node.TEXT_NODE) {
				var txt:Text = cast node;
				var s = txt.data;
				var len = s.length;
				if (forward) {
					var i = offset;
					while (i < len && !isWordChar(StringTools.fastCodeAt(s, i))) i++;
					while (i < len && isWordChar(StringTools.fastCodeAt(s, i))) i++;
					if (i > offset) return {node: txt, offset: i};
					var nt = nextText(txt, scope);
					while (nt != null) {
						var ns = nt.data;
						var j = 0;
						while (j < ns.length && !isWordChar(StringTools.fastCodeAt(ns, j))) j++;
						while (j < ns.length && isWordChar(StringTools.fastCodeAt(ns, j))) j++;
						if (j > 0) return {node: nt, offset: j};
						nt = nextText(nt, scope);
					}
					return {node: txt, offset: len};
				} else {
					var i = offset;
					while (i > 0 && !isWordChar(StringTools.fastCodeAt(s, i - 1))) i--;
					while (i > 0 && isWordChar(StringTools.fastCodeAt(s, i - 1))) i--;
					if (i < offset) return {node: txt, offset: i};
					var pt = prevText(txt, scope);
					while (pt != null) {
						var ps = pt.data;
						var j = ps.length;
						while (j > 0 && !isWordChar(StringTools.fastCodeAt(ps, j - 1))) j--;
						while (j > 0 && isWordChar(StringTools.fastCodeAt(ps, j - 1))) j--;
						if (j < ps.length) return {node: pt, offset: j};
						pt = prevText(pt, scope);
					}
					return {node: txt, offset: 0};
				}
			}
			return {node: node, offset: offset};
		}

		if (gran == "lineboundary") {
			if (node.nodeType != Node.TEXT_NODE) {
				var norm = normalizeToText(node, offset, forward, scope);
				node = norm.node;
				offset = norm.offset;
			}
			if (node.nodeType == Node.TEXT_NODE) {
				var txt:Text = cast node;
				var block = nearestBlock(txt, scope);
				var s = txt.data;
				if (forward) {
					var nl = s.indexOf("\n", offset);
					if (nl >= 0) return {node: txt, offset: nl};
					// Walk forward in block until <br>, block element, or end of block
					var cur:Text = txt;
					var n:Null<Node> = Node.following(txt, block);
					while (n != null) {
						if (isBr(n) || isBlockElement(n)) break;
						if (n.nodeType == Node.TEXT_NODE) {
							var nt:Text = cast n;
							var nl2 = nt.data.indexOf("\n");
							if (nl2 >= 0) return {node: nt, offset: nl2};
							cur = nt;
						}
						n = Node.following(n, block);
					}
					return {node: cur, offset: cur.data.length};
				} else {
					var nl = s.lastIndexOf("\n", offset > 0 ? offset - 1 : 0);
					if (offset > 0 && nl >= 0) return {node: txt, offset: nl + 1};
					// Walk backward in block until <br> or start of block
					var texts = collectTexts(block);
					var idx = texts.indexOf(txt);
					var cur:Text = txt;
					var i = idx - 1;
					while (i >= 0) {
						var pt = texts[i];
						// Check if there is a <br> or block boundary between pt and cur
						var between:Null<Node> = Node.following(pt, block);
						var broke = false;
						while (between != null && between != cur) {
							if (isBr(between) || isBlockElement(between)) {
								broke = true;
								break;
							}
							between = Node.following(between, block);
						}
						if (broke) break;
						var nl2 = pt.data.lastIndexOf("\n");
						if (nl2 >= 0) return {node: pt, offset: nl2 + 1};
						cur = pt;
						i--;
					}
					return {node: cur, offset: 0};
				}
			}
			return {node: node, offset: offset};
		}

		if (gran == "paragraphboundary" || gran == "paragraph" || gran == "documentboundary" || gran == "sentenceboundary" || gran == "sentence" || gran == "line") {
			var container = gran == "documentboundary" ? scope : nearestBlock(node, scope);
			var texts = collectTexts(container);
			if (texts.length == 0) return {node: container, offset: forward ? Node.childCount(container) : 0};
			if (forward) {
				var last = texts[texts.length - 1];
				return {node: last, offset: last.data.length};
			} else {
				return {node: texts[0], offset: 0};
			}
		}

		return {node: node, offset: offset};
	}

	// (hook for scheduling document selectionchange task)
	public static var onChange:Null<Document->Void> = null;

	function setComposed(r:Range, direction:Int, sn:Node, so:Int, en:Node, eo:Int) {
		composedStart = sn;
		composedStartOffset = so;
		composedEnd = en;
		composedEndOffset = eo;
		setRange(r, direction);
	}

	// (its range and direction set, what shows the document told)
	function set(r:Null<Range>, direction:Int) {
		composedStart = null;
		composedEnd = null;
		setRange(r, direction);
	}

	function setRange(r:Null<Range>, direction:Int) {
		visualNode = null;
		visualOffset = -1;
		visualSlot = -1;
		var changed = (range == null) != (r == null)
			|| (r != null && (range.startContainer != r.startContainer || range.startOffset != r.startOffset
				|| range.endContainer != r.endContainer || range.endOffset != r.endOffset));
		// (one no script has seen: live for nobody now)
		if (range != null && range != r && range.script == null) range.drop();
		range = r;
		forwards = direction;
		if (changed && onChange != null) onChange(doc);
		if (doc.host == null) return;
		telling = true;
		doc.host.selectionChanged(anchorNode, anchorOffset, focusNode, focusOffset);
		telling = false;
	}
}

@:structInit
private class VisualRun {
	public var start:Int;
	public var end:Int;
	public var rtl:Bool;
}

@:structInit
private class VisualChar {
	public var idx:Int;
	public var rtl:Bool;
}

@:structInit private class TextPlace {
	public var node:Node;
	public var offset:Int;
	public var skippedBr:Bool;
}
