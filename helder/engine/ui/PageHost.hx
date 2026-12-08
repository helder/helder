package helder.engine.ui;

import haxe.ds.ObjectMap;
import helder.engine.dom.DocumentHost;
import helder.engine.dom.Node;
import helder.engine.ui.box.BoxTree;
import helder.engine.ui.box.Fragments;

// A Page as its document's script reads it (DocumentHost): each
// node's border boxes from the last layout's fragments, less the page's
// scroll; the window's size, scale and scheme
class PageHost implements DocumentHost {
	public function scrollIntoView(el:helder.engine.dom.Element, block:String, across:String, smooth:Bool)
		page.scrollIntoView(el, block, smooth ? -1 : 0, 0, -1, across);

	// (no window's clipboard: the page's own)
	final own = new helder.engine.ui.ClipboardHost.MemoryClipboard();

	final page:Page;
	public var laidOut:Null<() -> Void> = null;
	public var mediaChanged:Null<() -> Void> = null;
	final made = new ObjectMap<Node, Array<Float>>();
	var madeValid = false;
	var visitedAll = false;
	var madeEpoch = -1;
	var madeRoot = -2;

	public function new(page:Page)
		this.page = page;

	public function elementsAt(x:Float, y:Float):Array<helder.engine.dom.Element> {
		page.settle();
		var e = @:privateAccess Page.elementOf(@:privateAccess page.at(x, y)?.node), out = [];
		while (e != null) {
			out.push(e);
			e = e.parentElement;
		}
		return out;
	}

	public function canvasDrawn(el:helder.engine.dom.Element)
		page.canvasDrawn(cast el);

	public function focusMoved(was:Null<helder.engine.dom.Element>, now:Null<helder.engine.dom.Element>, visible:Bool)
		page.focusMoved(was, now, visible);

	public function navigate(url:String, ?source:helder.engine.dom.Element)
		page.navigate(url, source);

	// (its boxes; laid out before the document last changed, a change not yet laid out: shown, as it will be)
	public function rendered(el:helder.engine.dom.Element):Bool
		return page.view.boxesOf(el).length > 0 || page.view.mutations() != @:privateAccess page.seen;

	public function selectionChanged(anchor:Null<Node>, anchorOffset:Int, focus:Null<Node>, focusOffset:Int)
		page.showSelection(anchor, anchorOffset, focus, focusOffset);

	// (a layout within a layout, or a paint's: what reads then reads the last)
	var flushing = false;

	public function flush() {
		if (flushing || @:privateAccess page.busy) return;
		flushing = true;
		try page.syncView() catch (e:Dynamic) {
			flushing = false;
			throw e;
		}
		flushing = false;
	}

	// (invalidate cached node fragments after a new layout or transform change)
	function syncEpoch() {
		if (!flushing && !@:privateAccess page.busy) page.settle();
		var view = page.view;
		if (madeValid && madeEpoch == view.layoutEpoch && madeRoot == view.root && madeTransforms == view.transformEpoch) return;
		made.clear();
		madeValid = true;
		visitedAll = false;
		madeEpoch = view.layoutEpoch;
		madeRoot = view.root;
		madeTransforms = view.transformEpoch;
		extents.clear();
	}

	function visitAll() {
		if (visitedAll) return;
		visitedAll = true;
		made.clear();
		var view = page.view;
		if (view.root >= 0) visit(view.fragments, view.root, 0, 0, false);
	}

	var madeTransforms = -1;

	// (five numbers a fragment: its place in the document, its size, and its id where something around it moves what it
	// shows: a transform, a scroller, a fixed or sticky box; else -1)
	function boxes(node:Node):Null<Array<Float>> {
		syncEpoch();
		var list = made.get(node);
		if (list != null) return list;
		if (!visitedAll) {
			list = lookup(node);
			if (list != null) return list;
		}
		// (past where a long document is laid out to: laid out whole)
		if (page.view.partial && node.isConnected) {
			page.view.finish();
			syncEpoch();
			list = made.get(node);
			if (list != null) return list;
			if (!visitedAll) list = lookup(node);
		}
		return list;
	}

	// (compute node's fragment list in O(depth) from Box.cacheFragment without walking the full fragment tree;
	// falls back to visitAll() only for fragmented/multi-box/table-internal cases)
	@:access(helder.engine.ui.box.DocumentView)
	function lookup(node:Node):Null<Array<Float>> {
		var view = page.view;
		if (view.root < 0) return null;
		var bs = view.boxesOf(node);
		if (bs.length == 0) return null;
		var target:Null<helder.engine.ui.box.Box> = null;
		var count = 0;
		for (b in bs) if (b.pseudo == null) {
			target = b;
			count++;
		}
		if (count == 0) return null;
		if (count == 1) {
			var f = view.fragments;
			var id = view.cachedFragment(target);
			if (id >= 0) {
				var x = 0.0, y = 0.0, moved = false, cur = id;
				while (cur >= 0) {
					x += f.x(cur);
					y += f.y(cur);
					if (!moved) {
						var b = f.box(cur);
						if (b != null) {
							if (cur != id && b.style.scrolls) {
								moved = true;
							} else if (f.kind(cur) != Fragments.LINE) {
								var s = b.style;
								if (s.transformed || (b.flags & helder.engine.ui.box.Box.COMPOSITED) != 0 || s.position == "fixed" || s.position == "sticky") moved = true;
							}
						}
					}
					cur = f.parent(cur);
				}
				var list = [x, y, f.width(id), f.height(id), moved ? id : -1.0];
				made.set(node, list);
				return list;
			}
			// (inline / text box: scan only its nearest enclosing block container's fragment subtree)
			if (target.kind == Inline || target.kind == Text) {
				var anc = target.parent;
				var ancId = -1;
				while (anc != null) {
					ancId = view.cachedFragment(anc);
					if (ancId >= 0) break;
					anc = anc.parent;
				}
				if (ancId >= 0) {
					var ax = 0.0, ay = 0.0, amoved = false, cur = ancId;
					while (cur >= 0) {
						ax += f.x(cur);
						ay += f.y(cur);
						if (!amoved) {
							var b = f.box(cur);
							if (b != null) {
								if (b.style.scrolls) amoved = true;
								else if (f.kind(cur) != Fragments.LINE) {
									var s = b.style;
									if (s.transformed || (b.flags & helder.engine.ui.box.Box.COMPOSITED) != 0 || s.position == "fixed" || s.position == "sticky") amoved = true;
								}
							}
						}
						cur = f.parent(cur);
					}
					var out:Array<Float> = [];
					var c = f.first(ancId);
					while (c >= 0) {
						visitBox(f, c, ax, ay, amoved, target, out);
						c = f.next(c);
					}
					if (out.length > 0) {
						made.set(node, out);
						return out;
					}
					return null;
				}
			}
		}
		visitAll();
		return made.get(node);
	}

	function visitBox(f:Fragments, id:Int, x:Float, y:Float, moved:Bool, target:helder.engine.ui.box.Box, out:Array<Float>) {
		x += f.x(id);
		y += f.y(id);
		var kind = f.kind(id), b = f.box(id);
		if (b != null) {
			if (kind != Fragments.LINE) {
				if (!moved) {
					var s = b.style;
					if (s.transformed || (b.flags & helder.engine.ui.box.Box.COMPOSITED) != 0 || s.position == "fixed" || s.position == "sticky") moved = true;
				}
				if (b == target) {
					out.push(x);
					out.push(y);
					out.push(f.width(id));
					out.push(f.height(id));
					out.push(moved ? id : -1.0);
				}
			}
			if (!moved && b.style.scrolls) moved = true;
		}
		var c = f.first(id);
		while (c >= 0) {
			visitBox(f, c, x, y, moved, target, out);
			c = f.next(c);
		}
	}

	public function rects(node:Node):Array<Array<Float>> {
		var list = boxes(node);
		if (list == null) return [];
		var sx = page.scrollX, sy = page.scrollY, len = list.length;
		if (len == 5) {
			return [list[4] >= 0 ? shown(Std.int(list[4])) : [list[0] - sx, list[1] - sy, list[2], list[3]]];
		}
		var i = 0, out = [];
		while (i < len) {
			if (list[i + 4] >= 0) out.push(shown(Std.int(list[i + 4]))) else
			out.push([list[i] - sx, list[i + 1] - sy, list[i + 2], list[i + 3]]);
			i += 5;
		}
		return out;
	}

	function visit(f:Fragments, id:Int, x:Float, y:Float, moved:Bool) {
		x += f.x(id);
		y += f.y(id);
		var kind = f.kind(id), b = f.box(id);
		if (b != null) {
			if (kind != Fragments.LINE) {
				if (!moved) {
					var s = b.style;
					if (s.transformed || (b.flags & helder.engine.ui.box.Box.COMPOSITED) != 0 || s.position == "fixed" || s.position == "sticky") moved = true;
				}
				var n = BoxTree.nodeOf(b);
				if (n != null && b.pseudo == null) {
					var list = made.get(n);
					if (list == null) {
						made.set(n, [x, y, f.width(id), f.height(id), moved ? id : -1]);
					} else {
						list.push(x);
						list.push(y);
						list.push(f.width(id));
						list.push(f.height(id));
						list.push(moved ? id : -1);
					}
				}
			}
			if (!moved && b.style.scrolls) moved = true;
		}
		var c = f.first(id);
		while (c >= 0) {
			visit(f, c, x, y, moved);
			c = f.next(c);
		}
	}

	// (a fragment's bounds as shown, in the viewport: its transform and those around it, its scrollers' offsets, what a
	// fixed or sticky box is moved by)
	@:access(helder.engine.ui.box.DocumentView)
	function shown(id:Int):Array<Float> {
		var view = page.view, f = view.fragments;
		var x0 = 0.0, y0 = 0.0, x1 = f.width(id), y1 = f.height(id), at = id, fixed = false;
		while (at >= 0) {
			var b = f.kind(at) == Fragments.LINE ? null : f.box(at);
			if (b != null) {
				if (at != id && b.style.scrolls && b.parent != null && b.parent.parent != null) {
					var o = view.scrolls.get(helder.engine.ui.box.Box.scrollKey(b));
					if (o != null) {
						x0 -= o[0];
						x1 -= o[0];
						y0 -= o[1];
						y1 -= o[1];
					}
				}
				if (b.style.transformed) {
					var m = helder.engine.ui.box.Transforms.matrix(b.style, 0, 0, f.width(at), f.height(at));
					if (m != null) {
						inline function px(x:Float, y:Float) return m.a * x + m.c * y + m.e;
						inline function py(x:Float, y:Float) return m.b * x + m.d * y + m.f;
						var ax = px(x0, y0), bx = px(x1, y0), cx = px(x0, y1), dx = px(x1, y1);
						var ay = py(x0, y0), by = py(x1, y0), cy = py(x0, y1), dy = py(x1, y1);
						x0 = Math.min(Math.min(ax, bx), Math.min(cx, dx));
						x1 = Math.max(Math.max(ax, bx), Math.max(cx, dx));
						y0 = Math.min(Math.min(ay, by), Math.min(cy, dy));
						y1 = Math.max(Math.max(ay, by), Math.max(cy, dy));
					}
					fixed = false;
				}
				if (b.style.position == "fixed") fixed = true;
				else if (b.style.position == "sticky") {
					var k = view.sticks.get(b);
					if (k != null) {
						var m = helder.engine.ui.box.Mover.sticky(k.data, k.port), o = m.scroller == null ? view.viewport : view.scrolls.get(m.scroller) ?? [0.0, 0.0];
						var by = [0.0, 0.0];
						m.offset(o[0], o[1], by);
						x0 += by[0];
						x1 += by[0];
						y0 += by[1];
						y1 += by[1];
					}
				}
			}
			var x = f.x(at), y = f.y(at);
			x0 += x;
			x1 += x;
			y0 += y;
			y1 += y;
			at = f.parent(at);
		}
		if (!fixed) {
			x0 -= page.scrollX;
			x1 -= page.scrollX;
			y0 -= page.scrollY;
			y1 -= page.scrollY;
		}
		return [x0, y0, x1 - x0, y1 - y0];
	}

	final extents = new Map<Int, Array<Float>>();

	// (how far what a fragment holds reaches from its place, what it or a child clips or scrolls aside)
	function extent(id:Int):Array<Float> {
		var e = extents.get(id);
		if (e != null) return e;
		var f = page.view.fragments, c = f.first(id);
		e = [0.0, 0.0];
		while (c >= 0) {
			var b = f.box(c), w = f.width(c), h = f.height(c), line = f.kind(c) == Fragments.LINE;
			if (line || b == null || b.style.position != "fixed") {
				if (line) w = 0;
				if (line || b == null || b.style.overflowX == "visible" && b.style.overflowY == "visible") {
					var i = extent(c);
					w = Math.max(w, i[0]);
					h = Math.max(h, i[1]);
				}
				e[0] = Math.max(e[0], f.x(c) + w);
				e[1] = Math.max(e[1], f.y(c) + h);
			}
			c = f.next(c);
		}
		extents.set(id, e);
		return e;
	}

	function firstBox(el:helder.engine.dom.Element):Null<helder.engine.ui.box.Box> {
		for (b in page.view.boxesOf(el)) if (b.pseudo == null && page.view.fragmentOf(b) >= 0) return b;
		return null;
	}

	public function layout(el:helder.engine.dom.Element):Null<Array<Float>> {
		var list = boxes(el);
		if (list == null) return null;
		var x0 = list[0], y0 = list[1], x1 = x0 + list[2], y1 = y0 + list[3], i = 5;
		while (i < list.length) {
			x0 = Math.min(x0, list[i]);
			y0 = Math.min(y0, list[i + 1]);
			x1 = Math.max(x1, list[i] + list[i + 2]);
			y1 = Math.max(y1, list[i + 1] + list[i + 3]);
			i += 5;
		}
		var b = firstBox(el), w = x1 - x0, h = y1 - y0;
		if (b == null) return [x0, y0, w, h, 0, 0, 0, 0, w, h];
		var m = b.style.model();
		inline function pad(k:Int) return helder.engine.ui.box.Len.Lens.resolve(m.padding[k], w, 0);
		return [x0, y0, w, h, m.border[0], m.border[1], m.border[2], m.border[3],
			Math.max(0, w - m.border[1] - m.border[3] - pad(1) - pad(3)), Math.max(0, h - m.border[0] - m.border[2] - pad(0) - pad(2))];
	}

	public function scrollArea(el:Null<helder.engine.dom.Element>):Null<Array<Float>> {
		if (el == null) {
			if (page.view.partial) page.view.finish();
			@:privateAccess page.measure();
			var w = page.width - page.view.gutter;
			return [w, page.height, Math.max(w, @:privateAccess page.docWidth), Math.max(page.height, @:privateAccess page.docHeight), page.scrollX, page.scrollY, 1];
		}
		if (boxes(el) == null) return null;
		var b = firstBox(el);
		if (b == null) return null;
		var id = page.view.fragmentOf(b), f = page.view.fragments, m = b.style.model(), e = extent(id);
		var w = f.width(id) - m.border[1] - m.border[3], h = f.height(id) - m.border[0] - m.border[2];
		var o = b.style.scrolls ? page.view.scrolls.get(helder.engine.ui.box.Box.scrollKey(b)) : null;
		// (a scroll container's padding after its content too)
		var end = b.style.overflowY != "visible" ? helder.engine.ui.box.Len.Lens.resolve(m.padding[2], w, 0) : 0.0;
		return [w, h, Math.max(w, e[0] - m.border[3]), Math.max(h, e[1] - m.border[0] + (e[1] > 0 ? end : 0)), o == null ? 0.0 : o[0], o == null ? 0.0 : o[1], b.style.scrolls ? 1 : 0];
	}

	public function scrollTo(el:Null<helder.engine.dom.Element>, x:Float, y:Float, smooth:Bool) {
		var a = scrollArea(el);
		if (a == null || a[6] == 0) return;
		x = Math.max(0, Math.min(x, a[2] - a[0]));
		y = Math.max(0, Math.min(y, a[3] - a[1]));
		var b = el == null ? null : firstBox(el);
		if (b != null) {
			// (an axis that does not scroll by the wheel is still a script's: but visible's)
			if (b.style.overflowX == "visible") x = a[4];
			if (b.style.overflowY == "visible") y = a[5];
		}
		@:privateAccess page.scriptScroll(b, a[4], a[5], x, y, a[2] - a[0], a[3] - a[1], smooth);
	}

	public function rangeRects(range:helder.engine.dom.Range):Array<Array<Float>> {
		var sn = range.startContainer, so = range.startOffset, en = range.endContainer, eo = range.endOffset;
		// (one node selected whole)
		if (sn == en && sn.nodeType != Node.TEXT_NODE && eo == so + 1) {
			var c = sn.childNodes.item(so);
			if (c != null && c.nodeType == Node.ELEMENT_NODE) return rects(c);
		}
		// (a boundary among children: the text from there on, the text before there)
		var from = sn.nodeType == Node.TEXT_NODE ? sn : textAfter(sn.childNodes.item(so) ?? beyond(sn)), to = en.nodeType == Node.TEXT_NODE ? en : textBefore(en, eo);
		if (from == null || to == null) return [];
		var a = sn.nodeType == Node.TEXT_NODE ? so : 0, b = en.nodeType == Node.TEXT_NODE ? eo : (cast to : helder.engine.dom.CharacterData).data.length;
		if (from == to && a == b) {
			var c = page.view.caret(from, a);
			return c == null ? [] : [[c.x - page.scrollX, c.y - page.scrollY, 0, c.height]];
		}
		return [for (r in page.view.selection({node: from, offset: a}, {node: to, offset: b})) [r.x - page.scrollX, r.y - page.scrollY, r.width, r.height]];
	}

	// (the node after n and what is in it)
	static function beyond(n:Null<Node>):Null<Node> {
		while (n != null && n.nextSibling == null) n = n.parentNode;
		return n == null ? null : n.nextSibling;
	}

	static function textAfter(n:Null<Node>):Null<Node> {
		while (n != null) {
			if (n.nodeType == Node.TEXT_NODE) return n;
			n = n.firstChild ?? beyond(n);
		}
		return null;
	}

	static function textBefore(n:Node, offset:Int):Null<Node> {
		var c:Null<Node> = offset > 0 ? n.childNodes.item(offset - 1) : null;
		// (nothing before it inside: before n)
		if (c == null) c = before(n);
		while (c != null) {
			if (c.nodeType == Node.TEXT_NODE) return c;
			c = c.lastChild ?? before(c);
		}
		return null;
	}

	static function before(n:Null<Node>):Null<Node> {
		while (n != null && n.previousSibling == null) n = n.parentNode;
		return n == null ? null : n.previousSibling;
	}

	public function caretAt(x:Float, y:Float):Null<{node:Node, offset:Int, rect:Array<Float>}> {
		var p = page.view.position(x + page.scrollX, y + page.scrollY), c = p == null ? null : page.view.caret(p.node, p.offset);
		return p == null ? null : {node: p.node, offset: p.offset, rect: c == null ? [x, y, 0, 0] : [c.x - page.scrollX, c.y - page.scrollY, 0, c.height]};
	}

	public function computed(el:helder.engine.dom.Element, property:String):Null<String> {
		// (its box's style: what shows, a transition's values in it; else the cascade's)
		var s:Null<helder.engine.ui.box.BoxStyle> = null;
		for (b in page.view.boxesOf(el)) if (b.pseudo == null) {
			s = b.style;
			break;
		}
		if (s == null && page.view.styles != null) s = page.view.styles.cached(el);
		var css = s == null ? null : s.css;
		if (css != null) return css.text(property);
		// (a compiled style: what paint reads of it)
		if (s == null) return null;
		inline function colour(c:Int):String
			return 'rgba(${(c >> 16) & 0xFF}, ${(c >> 8) & 0xFF}, ${c & 0xFF}, ${Math.round(((c >>> 24) & 0xFF) / 255 * 1000) / 1000})';
		return switch property {
			case "opacity": Std.string(s.opacity);
			case "background-color": colour(s.backgroundColor);
			case "color": colour(s.text.color());
			case "box-shadow": s.shadows == null ? "none" : [for (b in s.shadows) colour(b.color) + " " + [for (l in b.lengths) Std.string(Math.round(l * 100) / 100) + "px"].join(" ")].join(", ");
			case "transform": s.transformed ? [for (t in s.rare.transform) term(t)].join(" ") : "none";
			case _: null;
		}
	}

	static function term(t:helder.engine.css.CssTerm):String {
		inline function n(v:Float)
			return Std.string(Math.round(v * 10000) / 10000);
		return switch t {
			case Func(name, args): name + "(" + [for (a in args) term(a)].join(", ") + ")";
			case Number(v, _): n(v);
			case Dimension(v, unit): n(v) + unit;
			case Percentage(v): n(v) + "%";
			case Keyword(k): k;
			case _: Std.string(t);
		}
	}

	public function writeText(text:String)
		(page.clipboard ?? own).write(text);

	public function readText(answer:Null<String>->Void)
		(page.clipboard ?? own).read(answer);

	public function viewport()
		return {width: page.width, height: page.height, scale: page.scale, dark: page.dark, prefs: page.prefs, scrollX: page.scrollX, scrollY: page.scrollY, gutter: page.view.gutter};
}
