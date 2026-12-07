package helder.engine.text;

import haxe.io.Bytes;
import helder.engine.text.ColorPaint;
import helder.engine.text.Variations.ItemVariationStore;

// COLR (versions 0 and 1) and CPAL read: a base glyph's paint (ColorPaint),
// version 1's first, else version 0's layers; the palettes, each a colour
// per entry (0xAARRGGBB) with its flags (light, dark). Version 1's variable
// paints apply VarIndexMap + ItemVariationStore deltas when normalized
// variation coordinates are supplied (default values when omitted). The font is
// untrusted: a read past a table is an error ("Colr: ..."), a paint graph is
// at most DEPTH deep, a glyph's reference back into a cycle nothing.
class Colr {
	static inline var DEPTH = 64;

	final data:Bytes;
	final colr:Int;
	final end:Int;
	final version:Int;
	final baseList:Int;
	final layerList:Int;
	final clipList:Int;
	final varIndexMap:Int;
	final varStore:Null<ItemVariationStore>;
	// (paints by offset: a table shared in the graph read once at default coords)
	final read = new Map<Int, ColorPaint>();
	final glyphs = new Map<Int, Null<ColorPaint>>();

	public final palettes:Array<Array<Int>> = [];
	public final paletteFlags:Array<Int> = [];
	public var entries(default, null) = 0;

	public function new(data:Bytes, colr:Int, colrLength:Int, cpal:Int, cpalLength:Int) {
		this.data = data;
		this.colr = colr;
		end = colr + colrLength;
		if (colr < 0 || colrLength < 14 || end > data.length || end < colr) throw "Colr: COLR past the font";
		version = u16(colr);
		baseList = version >= 1 ? offset32(colr, u32(colr + 14)) : 0;
		layerList = version >= 1 ? offset32(colr, u32(colr + 18)) : 0;
		clipList = version >= 1 ? offset32(colr, u32(colr + 22)) : 0;
		varIndexMap = version >= 1 && colr + 30 <= end ? offset32(colr, u32(colr + 26)) : 0;
		var varStoreOff = version >= 1 && colr + 34 <= end ? offset32(colr, u32(colr + 30)) : 0;
		varStore = varStoreOff > 0 && varStoreOff < end ? new ItemVariationStore(data, varStoreOff, end) : null;
		if (cpal != -1) palettesOf(cpal, cpal + cpalLength);
	}

	inline function varDelta(varIndexBase:Int, offset:Int, coords:Null<Array<Float>>):Float {
		if (coords == null || varStore == null || varIndexBase == -1) return 0;
		return varStore.mappedDelta(varIndexMap, varIndexBase + offset, coords);
	}

	// a glyph's paint, null when it has none (optional normalized variation coords)
	public function paint(g:Int, ?coords:Null<Array<Float>>):Null<ColorPaint> {
		if (coords == null || varStore == null) {
			if (glyphs.exists(g)) return glyphs.get(g);
			var p = try base(g, [], null) catch (_:String) null;
			glyphs.set(g, p);
			return p;
		}
		return try base(g, [], coords) catch (_:String) null;
	}

	// a glyph's clip box (version 1's ClipList: xMin, yMin, xMax, yMax), null: none
	public function clipBox(g:Int, ?coords:Null<Array<Float>>):Null<Array<Float>> {
		if (clipList == 0) return null;
		var n = u32(clipList + 1);
		for (i in 0...n) {
			var r = clipList + 5 + 7 * i;
			if (g < u16(r) || g > u16(r + 2)) continue;
			var b = clipList + u24(r + 4);
			var fmt = u8(b);
			var x0:Float = s16(b + 1), y0:Float = s16(b + 3), x1:Float = s16(b + 5), y1:Float = s16(b + 7);
			if (fmt == 2 && coords != null && varStore != null) {
				var vb = u32(b + 9);
				x0 += varDelta(vb, 0, coords);
				y0 += varDelta(vb, 1, coords);
				x1 += varDelta(vb, 2, coords);
				y1 += varDelta(vb, 3, coords);
			}
			return [x0, y0, x1, y1];
		}
		return null;
	}

	function base(g:Int, seen:Array<Int>, coords:Null<Array<Float>>):Null<ColorPaint> {
		// (a glyph that refers back to one being read: nothing there, as Skia draws a cycle)
		if (seen.contains(g)) return null;
		if (seen.length > DEPTH) throw "Colr: glyphs nested too deep";
		if (baseList != 0) {
			var lo = 0, hi = u32(baseList) - 1;
			while (lo <= hi) {
				var mid = (lo + hi) >> 1, r = baseList + 4 + 6 * mid, id = u16(r);
				if (id < g) lo = mid + 1 else if (id > g) hi = mid - 1 else return paintAt(baseList + u32(r + 2), seen.concat([g]), 0, coords);
			}
		}
		return layers0(g);
	}

	// (version 0: the base glyph's layers, each a glyph in a palette entry's colour)
	function layers0(g:Int):Null<ColorPaint> {
		var n = u16(colr + 2), records = colr + u32(colr + 4), layers = colr + u32(colr + 8), count = u16(colr + 12);
		var lo = 0, hi = n - 1;
		while (lo <= hi) {
			var mid = (lo + hi) >> 1, r = records + 6 * mid, id = u16(r);
			if (id < g) lo = mid + 1 else if (id > g) hi = mid - 1 else {
				var first = u16(r + 2), k = u16(r + 4);
				if (first + k > count) throw "Colr: layers past the table";
				return Layers([for (i in 0...k) Glyph(u16(layers + 4 * (first + i)), Solid(u16(layers + 4 * (first + i) + 2), 1))]);
			}
		}
		return null;
	}

	function paintAt(at:Int, seen:Array<Int>, depth:Int, coords:Null<Array<Float>>):ColorPaint {
		if (depth > DEPTH) throw "Colr: a paint graph too deep";
		if (coords == null) {
			var known = read.get(at);
			if (known != null) return known;
			var p = paintOf(at, seen, depth + 1, null);
			read.set(at, p);
			return p;
		}
		return paintOf(at, seen, depth + 1, coords);
	}

	function child(at:Int, field:Int, seen:Array<Int>, depth:Int, coords:Null<Array<Float>>):ColorPaint
		return paintAt(at + u24(at + field), seen, depth, coords);

	function paintOf(at:Int, seen:Array<Int>, depth:Int, coords:Null<Array<Float>>):ColorPaint {
		inline function f2(k:Int)
			return s16(at + k) / 16384;
		inline function dv(vb:Int, i:Int):Float
			return varDelta(vb, i, coords);
		inline function dvF2(vb:Int, i:Int):Float
			return varDelta(vb, i, coords) / 16384;
		inline function dvFixed(vb:Int, i:Int):Float
			return varDelta(vb, i, coords) / 65536;
		var fmt = u8(at);
		return switch fmt {
			case 1:
				var n = u8(at + 1), first = u32(at + 2);
				if (layerList == 0 || first + n > u32(layerList)) throw "Colr: layers past the list";
				Layers([for (i in 0...n) paintAt(layerList + u32(layerList + 4 + 4 * (first + i)), seen, depth, coords)]);
			case 2:
				Solid(u16(at + 1), f2(3));
			case 3:
				var vb = u32(at + 5);
				Solid(u16(at + 1), f2(3) + dvF2(vb, 0));
			case 4:
				Linear(line(at + u24(at + 1), false, coords), s16(at + 4), s16(at + 6), s16(at + 8), s16(at + 10), s16(at + 12), s16(at + 14));
			case 5:
				var vb = u32(at + 16);
				Linear(line(at + u24(at + 1), true, coords), s16(at + 4) + dv(vb, 0), s16(at + 6) + dv(vb, 1), s16(at + 8) + dv(vb, 2),
					s16(at + 10) + dv(vb, 3), s16(at + 12) + dv(vb, 4), s16(at + 14) + dv(vb, 5));
			case 6:
				Radial(line(at + u24(at + 1), false, coords), s16(at + 4), s16(at + 6), u16(at + 8), s16(at + 10), s16(at + 12), u16(at + 14));
			case 7:
				var vb = u32(at + 16);
				Radial(line(at + u24(at + 1), true, coords), s16(at + 4) + dv(vb, 0), s16(at + 6) + dv(vb, 1), u16(at + 8) + dv(vb, 2),
					s16(at + 10) + dv(vb, 3), s16(at + 12) + dv(vb, 4), u16(at + 14) + dv(vb, 5));
			case 8:
				// (its angles biased by a half turn: 360 written as 1.0)
				Sweep(line(at + u24(at + 1), false, coords), s16(at + 4), s16(at + 6), (f2(8) + 1) * 180, (f2(10) + 1) * 180);
			case 9:
				var vb = u32(at + 12);
				Sweep(line(at + u24(at + 1), true, coords), s16(at + 4) + dv(vb, 0), s16(at + 6) + dv(vb, 1), (f2(8) + dvF2(vb, 2) + 1) * 180,
					(f2(10) + dvF2(vb, 3) + 1) * 180);
			case 10:
				Glyph(u16(at + 4), child(at, 1, seen, depth, coords));
			// (another glyph's paint, inside its clip box)
			case 11:
				var g = u16(at + 1), p = base(g, seen, coords) ?? Layers([]), box = clipBox(g, coords);
				box == null ? p : Clip(box[0], box[1], box[2], box[3], p);
			case 12:
				var m = at + u24(at + 4);
				inline function fixed(k:Int)
					return u32(m + k) / 65536;
				Transform(fixed(0), fixed(4), fixed(8), fixed(12), fixed(16), fixed(20), child(at, 1, seen, depth, coords));
			case 13:
				var m = at + u24(at + 4), vb = u32(m + 24);
				inline function fixed(k:Int)
					return u32(m + k) / 65536;
				Transform(fixed(0) + dvFixed(vb, 0), fixed(4) + dvFixed(vb, 1), fixed(8) + dvFixed(vb, 2), fixed(12) + dvFixed(vb, 3),
					fixed(16) + dvFixed(vb, 4), fixed(20) + dvFixed(vb, 5), child(at, 1, seen, depth, coords));
			case 14:
				Transform(1, 0, 0, 1, s16(at + 4), s16(at + 6), child(at, 1, seen, depth, coords));
			case 15:
				var vb = u32(at + 8);
				Transform(1, 0, 0, 1, s16(at + 4) + dv(vb, 0), s16(at + 6) + dv(vb, 1), child(at, 1, seen, depth, coords));
			case 16:
				Transform(f2(4), 0, 0, f2(6), 0, 0, child(at, 1, seen, depth, coords));
			case 17:
				var vb = u32(at + 8);
				Transform(f2(4) + dvF2(vb, 0), 0, 0, f2(6) + dvF2(vb, 1), 0, 0, child(at, 1, seen, depth, coords));
			case 18:
				around(s16(at + 8), s16(at + 10), f2(4), 0, 0, f2(6), child(at, 1, seen, depth, coords));
			case 19:
				var vb = u32(at + 12);
				around(s16(at + 8) + dv(vb, 2), s16(at + 10) + dv(vb, 3), f2(4) + dvF2(vb, 0), 0, 0, f2(6) + dvF2(vb, 1),
					child(at, 1, seen, depth, coords));
			case 20:
				Transform(f2(4), 0, 0, f2(4), 0, 0, child(at, 1, seen, depth, coords));
			case 21:
				var vb = u32(at + 6), s = f2(4) + dvF2(vb, 0);
				Transform(s, 0, 0, s, 0, 0, child(at, 1, seen, depth, coords));
			case 22:
				around(s16(at + 6), s16(at + 8), f2(4), 0, 0, f2(4), child(at, 1, seen, depth, coords));
			case 23:
				var vb = u32(at + 10), s = f2(4) + dvF2(vb, 0);
				around(s16(at + 6) + dv(vb, 1), s16(at + 8) + dv(vb, 2), s, 0, 0, s, child(at, 1, seen, depth, coords));
			case 24:
				var a = f2(4) * Math.PI;
				Transform(Math.cos(a), Math.sin(a), -Math.sin(a), Math.cos(a), 0, 0, child(at, 1, seen, depth, coords));
			case 25:
				var vb = u32(at + 6), a = (f2(4) + dvF2(vb, 0)) * Math.PI;
				Transform(Math.cos(a), Math.sin(a), -Math.sin(a), Math.cos(a), 0, 0, child(at, 1, seen, depth, coords));
			case 26:
				var a = f2(4) * Math.PI;
				around(s16(at + 6), s16(at + 8), Math.cos(a), Math.sin(a), -Math.sin(a), Math.cos(a), child(at, 1, seen, depth, coords));
			case 27:
				var vb = u32(at + 10), a = (f2(4) + dvF2(vb, 0)) * Math.PI;
				around(s16(at + 6) + dv(vb, 1), s16(at + 8) + dv(vb, 2), Math.cos(a), Math.sin(a), -Math.sin(a), Math.cos(a),
					child(at, 1, seen, depth, coords));
			case 28:
				Transform(1, Math.tan(f2(6) * Math.PI), -Math.tan(f2(4) * Math.PI), 1, 0, 0, child(at, 1, seen, depth, coords));
			case 29:
				var vb = u32(at + 8);
				Transform(1, Math.tan((f2(6) + dvF2(vb, 1)) * Math.PI), -Math.tan((f2(4) + dvF2(vb, 0)) * Math.PI), 1, 0, 0,
					child(at, 1, seen, depth, coords));
			case 30:
				around(s16(at + 8), s16(at + 10), 1, Math.tan(f2(6) * Math.PI), -Math.tan(f2(4) * Math.PI), 1, child(at, 1, seen, depth, coords));
			case 31:
				var vb = u32(at + 12);
				around(s16(at + 8) + dv(vb, 2), s16(at + 10) + dv(vb, 3), 1, Math.tan((f2(6) + dvF2(vb, 1)) * Math.PI),
					-Math.tan((f2(4) + dvF2(vb, 0)) * Math.PI), 1, child(at, 1, seen, depth, coords));
			case 32:
				Composite(u8(at + 4), child(at, 1, seen, depth, coords), child(at, 5, seen, depth, coords));
			case f: throw 'Colr: no paint format $f';
		}
	}

	// (a transform about (cx, cy): moved there, transformed, moved back)
	static function around(cx:Float, cy:Float, xx:Float, yx:Float, xy:Float, yy:Float, p:ColorPaint):ColorPaint
		return Transform(xx, yx, xy, yy, cx - xx * cx - xy * cy, cy - yx * cx - yy * cy, p);

	// a ColorLine (VarColorLine: each stop followed by its variation index)
	function line(at:Int, variable:Bool, coords:Null<Array<Float>>):ColorLine {
		var n = u16(at + 1), size = variable ? 10 : 6;
		return {extend: u8(at) > 2 ? 0 : u8(at), stops: [for (i in 0...n) {
			var s = at + 3 + size * i;
			var off = s16(s) / 16384;
			var alpha = s16(s + 4) / 16384;
			if (variable && coords != null && varStore != null) {
				var vb = u32(s + 6);
				off += varDelta(vb, 0, coords) / 16384;
				alpha += varDelta(vb, 1, coords) / 16384;
			}
			{offset: off, entry: u16(s + 2), alpha: alpha};
		}]};
	}

	function palettesOf(cpal:Int, cpalEnd:Int) {
		if (cpal < 0 || cpalEnd > data.length || cpal + 12 > cpalEnd) throw "Colr: CPAL past the font";
		var version = get16(cpal), n = get16(cpal + 2), count = get16(cpal + 4), records = get16(cpal + 6), first = cpal + get32(cpal + 8);
		if (cpal + 12 + 2 * count > cpalEnd || first < cpal) throw "Colr: CPAL's palettes past it";
		entries = n;
		var types = version >= 1 && cpal + 16 + 2 * count <= cpalEnd ? get32(cpal + 12 + 2 * count) : 0;
		for (p in 0...count) {
			var start = get16(cpal + 12 + 2 * p);
			if (start + n > records || first + 4 * (start + n) > cpalEnd) throw "Colr: a palette past its records";
			palettes.push([for (i in 0...n) {
				var c = first + 4 * (start + i);
				// (BGRA)
				data.get(c + 3) << 24 | data.get(c + 2) << 16 | data.get(c + 1) << 8 | data.get(c);
			}]);
			paletteFlags.push(types > 0 && cpal + types + 4 * p + 4 <= cpalEnd ? get32(cpal + types + 4 * p) : 0);
		}
	}

	// ---- reads within COLR (else an error)

	inline function need(at:Int, n:Int)
		if (at < colr || at + n > end) throw "Colr: a read past COLR";

	function offset32(from:Int, o:Int):Int
		return o == 0 ? 0 : from + o;

	function u8(at:Int):Int {
		need(at, 1);
		return data.get(at);
	}

	function u16(at:Int):Int {
		need(at, 2);
		return data.get(at) << 8 | data.get(at + 1);
	}

	function s16(at:Int):Int {
		var v = u16(at);
		return v >= 0x8000 ? v - 0x10000 : v;
	}

	function u24(at:Int):Int {
		need(at, 3);
		return data.get(at) << 16 | data.get(at + 1) << 8 | data.get(at + 2);
	}

	function u32(at:Int):Int {
		need(at, 4);
		return data.get(at) << 24 | data.get(at + 1) << 16 | data.get(at + 2) << 8 | data.get(at + 3);
	}

	// (CPAL's, its own bounds checked by palettesOf)
	inline function get16(at:Int):Int
		return data.get(at) << 8 | data.get(at + 1);

	inline function get32(at:Int):Int
		return data.get(at) << 24 | data.get(at + 1) << 16 | data.get(at + 2) << 8 | data.get(at + 3);
}
