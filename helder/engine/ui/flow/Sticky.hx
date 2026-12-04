package helder.engine.ui.flow;

import helder.engine.ui.box.Box;
import helder.engine.ui.box.Fragments;

// Sticky positioning (CSS Positioned Layout 3 §3.4) at a scroll of 0, after
// layout: a sticky box's border box is moved, within its containing
// block (its margin box kept in it), as far as its insets ask it to be
// from its scrollport's edges: the nearest ancestor that clips (its
// padding box less its padding), else the viewport. Outer sticky boxes first, inner ones
// then from where those put them. On pages (no scrollport) a sticky box
// stays where flow put it, positioned all the same. What moves it as its
// scroller scrolls is kept (kept: per box, per axis, as main's Mover had it:
// its place before it stuck, its size, its scrollport, its containing block
// less its margins, its insets; the scrollport's box, null the viewport's):
// at another offset it is where at (helder.engine.ui.box.Mover).
class Sticky {
	public static function apply(f:Fragments, root:Int, width:Float, height:Float, ?kept:haxe.ds.ObjectMap<Box, {data:Array<Float>, port:Null<Box>}>) {
		if (root < 0) return;
		var stack = [root], kids = [];
		while (stack.length > 0) {
			var id = stack.pop();
			var kind = f.kind(id);
			if (kind == Fragments.TEXT) continue;
			if (kind == Fragments.BOX && f.box(id).style.position == "sticky") stick(f, id, width, height, kept);
			var c = f.first(id);
			if (c < 0) continue;
			kids.resize(0);
			while (c >= 0) {
				if (f.kind(c) != Fragments.TEXT) kids.push(c);
				c = f.next(c);
			}
			var k = kids.length;
			while (k-- > 0) stack.push(kids[k]);
		}
	}

	static function stick(f:Fragments, id:Int, width:Float, height:Float, kept:Null<haxe.ds.ObjectMap<Box, {data:Array<Float>, port:Null<Box>}>>) {
		var b = f.box(id), s = b.style;
		var at = f.absolute(id), w = f.width(id), h = f.height(id);
		// (the scrollport: the nearest ancestor that clips, its padding box; else the viewport)
		var px = 0.0, py = 0.0, pw = width, ph = height, port:Null<Box> = null;
		var p = f.parent(id);
		while (p >= 0) {
			var pb = f.box(p);
			if (f.kind(p) == Fragments.BOX && pb.style.clips) {
				// (its padding box less its padding, as main's Mover had it and browsers do)
				var m = pb.style.model(), o = f.absolute(p), wid = f.width(p);
				var pl = BlockFlow.res(m.padding[3], wid), pt = BlockFlow.res(m.padding[0], wid);
				px = o.x + m.border[3] + pl;
				py = o.y + m.border[0] + pt;
				pw = wid - m.border[1] - m.border[3] - pl - BlockFlow.res(m.padding[1], wid);
				ph = f.height(p) - m.border[0] - m.border[2] - pt - BlockFlow.res(m.padding[2], wid);
				port = pb;
				break;
			}
			p = f.parent(p);
		}
		// (its containing block: its parent's content box)
		var parent = f.parent(id);
		if (parent < 0) return;
		var pm = f.box(parent).style.model(), po = f.absolute(parent), pwid = f.width(parent);
		var cx0 = po.x + pm.border[3] + BlockFlow.res(pm.padding[3], pwid), cy0 = po.y + pm.border[0] + BlockFlow.res(pm.padding[0], pwid);
		var cx1 = po.x + pwid - pm.border[1] - BlockFlow.res(pm.padding[1], pwid);
		var cy1 = po.y + f.height(parent) - pm.border[2] - BlockFlow.res(pm.padding[2], pwid);
		var m = s.model();
		var mt = BlockFlow.res(m.margin[0], pwid), mb = BlockFlow.res(m.margin[2], pwid);
		var ml = BlockFlow.res(m.margin[3], pwid), mr = BlockFlow.res(m.margin[1], pwid);
		var top = BlockFlow.auto(s.inset(0), ph), bottom = BlockFlow.auto(s.inset(2), ph);
		var left = BlockFlow.auto(s.inset(3), pw), right = BlockFlow.auto(s.inset(1), pw);
		var data = [
			at.x, w, px, px + pw, cx0 + ml, cx1 - mr, left, right,
			at.y, h, py, py + ph, cy0 + mt, cy1 - mb, top, bottom
		];
		var dx = stuck(data, 0, 0), dy = stuck(data, 1, 0);
		if (kept != null) kept.set(b, {data: data, port: port});
		if (dx != 0 || dy != 0) f.moveTo(id, f.x(id) + dx, f.y(id) + dy);
	}

	// (its move along an axis (0: x) from where flow put it, its scrollport scrolled by scroll there: as far as its
	// insets ask it to be from the scrollport's edges, within its containing block)
	public static function stuck(a:Array<Float>, axis:Int, scroll:Float):Float {
		var k = axis * 8, pos = a[k], size = a[k + 1], v0 = a[k + 2] + scroll, v1 = a[k + 3] + scroll, c0 = a[k + 4], c1 = a[k + 5];
		var start = a[k + 6], end = a[k + 7], d = 0.0;
		if (!Math.isNaN(start) && pos + d < v0 + start) d = Math.min(v0 + start - pos, Math.max(0, c1 - (pos + size)));
		if (!Math.isNaN(end) && pos + d + size > v1 - end) d = Math.max(v1 - end - (pos + size), Math.min(0, c0 - pos));
		return d;
	}
}
