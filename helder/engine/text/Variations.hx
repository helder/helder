package helder.engine.text;

import haxe.io.Bytes;
import haxe.ds.Vector;

// OpenType font variations of TrueType outlines: fvar's axes, avar's
// mappings of the normalized coordinates, and gvar's deltas, as the
// specification (and FreeType, HarfBuzz) applies them: each tuple's scalar
// from its region at the coordinates, its points' deltas (all of them, or
// those it names, the others inferred from their contour's neighbours:
// IUP), summed. A glyph's points are its outline's, or a composite's
// components' offsets, then four phantom points: the first two's x change
// the origin and the advance.
class Variations {
	public final axes:Array<FontAxis> = [];

	final data:Bytes;
	// per axis: avar's segment map (from, to pairs; empty: identity)
	final maps:Array<Array<Float>> = [];
	var axisCount = 0;
	var gvar = -1;
	var sharedTuples = 0;
	var glyphCount = 0;
	var longOffsets = false;
	var dataStart = 0;
	var hvarStore:Null<ItemVariationStore> = null;
	var hvarAdvMap = 0;
	var mvar = -1;
	var mvarRecordSize = 0;
	var mvarRecordCount = 0;
	var mvarStore:Null<ItemVariationStore> = null;

	public function new(data:Bytes, fvar:Int, avar:Int, gvar:Int, hvar = -1, mvar = -1) {
		this.data = data;
		var arrays = u16(data, fvar + 4), count = u16(data, fvar + 8), size = u16(data, fvar + 10);
		for (i in 0...count) {
			var p = fvar + arrays + i * size;
			axes.push({tag: data.getString(p, 4), min: fixed(p + 4), def: fixed(p + 8), max: fixed(p + 12)});
		}
		axisCount = count;
		for (i in 0...count)
			maps.push([]);
		if (avar >= 0 && avar + 8 <= data.length && u16(data, avar) == 1) {
			var n = u16(data, avar + 6), p = avar + 8;
			for (i in 0...n) {
				if (p + 2 > data.length) break;
				var pairs = u16(data, p);
				p += 2;
				var m = i < count ? maps[i] : [];
				for (k in 0...pairs) {
					if (p + 4 > data.length) break;
					m.push(f2dot14(p));
					m.push(f2dot14(p + 2));
					p += 4;
				}
			}
		}
		if (gvar >= 0 && gvar + 20 <= data.length) {
			this.gvar = gvar;
			sharedTuples = gvar + u32(data, gvar + 8);
			glyphCount = u16(data, gvar + 12);
			longOffsets = u16(data, gvar + 14) & 1 != 0;
			dataStart = gvar + u32(data, gvar + 16);
		}
		if (hvar >= 0 && hvar + 20 <= data.length && u16(data, hvar) == 1) {
			var storeOff = u32(data, hvar + 4);
			var advOff = u32(data, hvar + 8);
			if (storeOff > 0 && hvar + storeOff < data.length) {
				hvarStore = new ItemVariationStore(data, hvar + storeOff, data.length);
				hvarAdvMap = advOff > 0 ? hvar + advOff : 0;
			}
		}
		if (mvar >= 0 && mvar + 12 <= data.length && u16(data, mvar) == 1) {
			var recSize = u16(data, mvar + 6);
			var recCount = u16(data, mvar + 8);
			var storeOff = u16(data, mvar + 10);
			if (recSize >= 8 && storeOff > 0 && mvar + storeOff < data.length) {
				this.mvar = mvar;
				mvarRecordSize = recSize;
				mvarRecordCount = recCount;
				mvarStore = new ItemVariationStore(data, mvar + storeOff, data.length);
			}
		}
	}

	public inline function hasHvar():Bool
		return hvarStore != null;

	// Horizontal advance width delta from HVAR (0 when no HVAR table).
	public function advanceDelta(g:Int, coords:Array<Float>):Float {
		if (hvarStore == null) return 0;
		return hvarStore.mappedDelta(hvarAdvMap, g, coords);
	}

	// Font-wide metric delta from MVAR for a 4-char tag (e.g. "hasc", "hdsc", "hlgp").
	public function metricDelta(tag:String, coords:Array<Float>):Float {
		if (mvarStore == null || mvarRecordCount == 0 || tag.length != 4) return 0;
		var base = mvar + 12;
		for (i in 0...mvarRecordCount) {
			var r = base + i * mvarRecordSize;
			if (r + 8 > data.length) break;
			if (data.getString(r, 4) == tag) {
				var outer = u16(data, r + 4);
				var inner = u16(data, r + 6);
				return mvarStore.delta(outer, inner, coords);
			}
		}
		return 0;
	}

	// user values by axis tag (each axis's default when not given; clamped) as
	// normalized coordinates (-1 to 1), through avar, in F2DOT14's steps
	public function normalize(values:Map<String, Float>):Array<Float> {
		return [
			for (i in 0...axes.length) {
				var a = axes[i];
				var v = values.exists(a.tag) ? values.get(a.tag) : a.def;
				v = v < a.min ? a.min : v > a.max ? a.max : v;
				var n = v < a.def ? (a.def == a.min ? 0 : (v - a.def) / (a.def - a.min)) : v > a.def ? (a.max == a.def ? 0 : (v - a.def) / (a.max - a.def)) : 0.0;
				n = Math.fround(n * 16384) / 16384;
				var m = maps[i];
				if (m.length >= 4) {
					// (piecewise linear between the map's points)
					var k = 0;
					while (k + 2 < m.length && n > m[k + 2])
						k += 2;
					if (k + 2 >= m.length) n = m[k + 1] else {
						var x0 = m[k], y0 = m[k + 1], x1 = m[k + 2], y1 = m[k + 3];
						n = n <= x0 ? y0 : x1 == x0 ? y1 : y0 + (n - x0) * (y1 - y0) / (x1 - x0);
					}
					n = Math.fround(n * 16384) / 16384;
				}
				n;
			}
		];
	}

	// glyph g's deltas at coords, added to dx, dy: its n points (the
	// phantom points included, last); xs, ys and ends (each contour's last
	// point) for the inferred deltas of the outline's points (null for a
	// composite, or when only the phantom points are wanted)
	public function deltas(g:Int, coords:Array<Float>, n:Int, xs:Null<Vector<Float>>, ys:Null<Vector<Float>>, ends:Null<Array<Int>>,
			dx:Vector<Float>, dy:Vector<Float>) {
		if (gvar < 0 || g >= glyphCount) return;
		var off = offset(g), end = offset(g + 1);
		if (end <= off) return;
		var p = dataStart + off;
		var header = u16(data, p), count = header & 0x0FFF;
		var s = p + u16(data, p + 2), h = p + 4;
		var shared:Null<Array<Int>> = null;
		if (header & 0x8000 != 0) {
			shared = points(s);
			s = next;
		}
		var peak = new Vector<Float>(axisCount), start = new Vector<Float>(axisCount), stop = new Vector<Float>(axisCount);
		for (t in 0...count) {
			var size = u16(data, h), index = u16(data, h + 2);
			h += 4;
			if (index & 0x8000 != 0) {
				for (i in 0...axisCount)
					peak[i] = f2dot14(h + 2 * i);
				h += 2 * axisCount;
			} else {
				var q = sharedTuples + (index & 0x0FFF) * axisCount * 2;
				for (i in 0...axisCount)
					peak[i] = f2dot14(q + 2 * i);
			}
			var intermediate = index & 0x4000 != 0;
			if (intermediate) {
				for (i in 0...axisCount) {
					start[i] = f2dot14(h + 2 * i);
					stop[i] = f2dot14(h + 2 * (axisCount + i));
				}
				h += 4 * axisCount;
			}
			var at = s;
			s += size;
			var scalar = 1.0;
			for (i in 0...axisCount) {
				var pk = peak[i], v = i < coords.length ? coords[i] : 0.0;
				if (pk == 0 || v == pk) continue;
				if (intermediate) {
					var a = start[i], b = stop[i];
					// (an invalid region: no effect on this axis, as FreeType)
					if (a > pk || pk > b || (a < 0 && b > 0 && pk != 0)) continue;
					if (v < a || v > b) {
						scalar = 0;
						break;
					}
					scalar *= v < pk ? (v - a) / (pk - a) : (b - v) / (b - pk);
				} else {
					if (v == 0 || v < Math.min(0, pk) || v > Math.max(0, pk)) {
						scalar = 0;
						break;
					}
					scalar *= v / pk;
				}
			}
			if (scalar == 0) continue;
			var pts = shared;
			if (index & 0x2000 != 0) {
				pts = points(at);
				at = next;
			}
			var m = pts == null ? n : pts.length;
			var xd = values(at, m);
			var yd = values(next, m);
			if (pts == null) {
				for (i in 0...(m < n ? m : n)) {
					dx[i] += xd[i] * scalar;
					dy[i] += yd[i] * scalar;
				}
				continue;
			}
			// (the points it names; the outline's others inferred)
			var tx = new Vector<Float>(n), ty = new Vector<Float>(n), touched = new Vector<Bool>(n);
			for (i in 0...n) {
				tx[i] = ty[i] = 0;
				touched[i] = false;
			}
			for (k in 0...m) {
				var i = pts[k];
				if (i >= n) continue;
				tx[i] = xd[k];
				ty[i] = yd[k];
				touched[i] = true;
			}
			if (xs != null && ends != null) {
				var first = 0;
				for (e in ends) {
					infer(first, e, xs, tx, touched);
					infer(first, e, ys, ty, touched);
					first = e + 1;
				}
			}
			for (i in 0...n) {
				dx[i] += tx[i] * scalar;
				dy[i] += ty[i] * scalar;
			}
		}
	}

	// IUP: a contour's (first...last) untouched points' deltas on one axis
	// from the touched points before and after each (cyclically): beyond
	// both, the nearer's; between, interpolated; one touched point, its delta
	static function infer(first:Int, last:Int, cs:Vector<Float>, ds:Vector<Float>, touched:Vector<Bool>) {
		var any = -1;
		for (i in first...last + 1)
			if (touched[i]) {
				any = i;
				break;
			}
		if (any < 0) return;
		var i = any;
		do {
			// the next touched point after i
			var j = i == last ? first : i + 1;
			while (!touched[j])
				j = j == last ? first : j + 1;
			if (j == i) {
				// (one touched point: its delta everywhere)
				for (k in first...last + 1)
					if (!touched[k]) ds[k] = ds[i];
				return;
			}
			var c1 = cs[i], c2 = cs[j], d1 = ds[i], d2 = ds[j];
			var k = i == last ? first : i + 1;
			while (k != j) {
				var c = cs[k];
				ds[k] = if (c1 == c2) d1 == d2 ? d1 : 0 else if (c <= Math.min(c1, c2)) c1 < c2 ? d1 : d2 else if (c >= Math.max(c1, c2)) c1 > c2 ? d1 : d2 else d1
					+ (c - c1) * (d2 - d1) / (c2 - c1);
				k = k == last ? first : k + 1;
			}
			i = j;
		} while (i != any);
	}

	inline function offset(g:Int):Int
		return longOffsets ? u32(data, gvar + 20 + 4 * g) : 2 * u16(data, gvar + 20 + 2 * g);

	// (where the last packed run ended)
	var next = 0;

	// packed point numbers at p (null: all of them); next after them
	function points(p:Int):Null<Array<Int>> {
		var count = data.get(p++);
		if (count & 0x80 != 0) count = ((count & 0x7F) << 8) | data.get(p++);
		if (count == 0) {
			next = p;
			return null;
		}
		var out = [], last = 0;
		while (out.length < count) {
			var c = data.get(p++), words = c & 0x80 != 0, run = (c & 0x7F) + 1;
			for (k in 0...run) {
				if (out.length >= count) break;
				last += words ? u16(data, p) : data.get(p);
				p += words ? 2 : 1;
				out.push(last);
			}
		}
		next = p;
		return out;
	}

	// count packed deltas at p; next after them
	function values(p:Int, count:Int):Vector<Float> {
		var out = new Vector<Float>(count), i = 0;
		while (i < count) {
			var c = data.get(p++), run = (c & 0x3F) + 1;
			for (k in 0...run) {
				if (i >= count) break;
				if (c & 0x80 != 0) out[i++] = 0 else if (c & 0x40 != 0) {
					out[i++] = s16(data, p);
					p += 2;
				} else {
					var b = data.get(p++);
					out[i++] = b >= 128 ? b - 256 : b;
				}
			}
		}
		next = p;
		return out;
	}

	inline function fixed(p:Int):Float
		return u32(data, p) / 65536;

	inline function f2dot14(p:Int):Float
		return s16(data, p) / 16384;

	static inline function u16(b:Bytes, p:Int):Int
		return (b.get(p) << 8) | b.get(p + 1);

	static inline function s16(b:Bytes, p:Int):Int {
		var v = u16(b, p);
		return v >= 0x8000 ? v - 0x10000 : v;
	}

	static inline function u32(b:Bytes, p:Int):Int
		return (b.get(p) << 24) | (b.get(p + 1) << 16) | (b.get(p + 2) << 8) | b.get(p + 3);
}

// OpenType ItemVariationStore (format 1) + DeltaSetIndexMap (formats 0 and 1):
// shared by HVAR, MVAR, and COLR v1 variable paint tables.
class ItemVariationStore {
	final data:Bytes;
	final store:Int;
	final end:Int;
	final regionList:Int;
	final regionAxes:Int;
	final regionCount:Int;
	final dataCount:Int;

	public function new(data:Bytes, store:Int, end:Int) {
		this.data = data;
		this.store = store;
		this.end = end > data.length ? data.length : end;
		if (store < 0 || store + 8 > this.end || u16(store) != 1) {
			regionList = 0;
			regionAxes = 0;
			regionCount = 0;
			dataCount = 0;
			return;
		}
		var rOff = u32(store + 2);
		var rl = store + rOff;
		// (an Offset32 past 2^31 reads negative: past any font)
		if (rOff <= 0 || rl + 4 > this.end) {
			regionList = 0;
			regionAxes = 0;
			regionCount = 0;
			dataCount = 0;
			return;
		}
		regionList = rl;
		regionAxes = u16(rl);
		regionCount = u16(rl + 2);
		dataCount = u16(store + 6);
	}

	// Evaluates the raw (unrounded) variation delta for (outer, inner) at normalized coords.
	public function delta(outer:Int, inner:Int, coords:Array<Float>):Float {
		if (regionList == 0 || outer < 0 || outer >= dataCount || inner < 0) return 0;
		var offPos = store + 8 + outer * 4;
		if (offPos + 4 > end) return 0;
		var ivdOff = u32(offPos);
		if (ivdOff <= 0) return 0;
		var ivd = store + ivdOff;
		if (ivd + 6 > end) return 0;
		var itemCount = u16(ivd);
		if (inner >= itemCount) return 0;
		var wordDeltaCount = u16(ivd + 2);
		var longWords = (wordDeltaCount & 0x8000) != 0;
		var wordCount = wordDeltaCount & 0x7FFF;
		var regCount = u16(ivd + 4);
		if (wordCount > regCount) return 0;
		var regIdxBase = ivd + 6;
		var deltaBase = regIdxBase + regCount * 2;
		var rowSize = longWords ? (wordCount * 4 + (regCount - wordCount) * 2) : (wordCount * 2 + (regCount - wordCount));
		var row = deltaBase + inner * rowSize;
		if (row + rowSize > end) return 0;
		var sum = 0.0;
		var p = row;
		for (k in 0...regCount) {
			var d:Float;
			if (longWords) {
				if (k < wordCount) {
					d = s32(p);
					p += 4;
				} else {
					d = s16(p);
					p += 2;
				}
			} else {
				if (k < wordCount) {
					d = s16(p);
					p += 2;
				} else {
					var b = data.get(p++);
					d = b >= 128 ? b - 256 : b;
				}
			}
			if (d == 0) continue;
			var rIdx = u16(regIdxBase + k * 2);
			var s = regionScalar(rIdx, coords);
			if (s != 0) sum += d * s;
		}
		return sum;
	}

	// Evaluates the variation delta for `index` through a DeltaSetIndexMap at
	// `mapOffset` (if `mapOffset <= 0`, uses direct mapping outer=0, inner=index).
	public function mappedDelta(mapOffset:Int, index:Int, coords:Array<Float>):Float {
		if (regionList == 0 || index < 0) return 0;
		if (mapOffset <= 0) return delta(0, index, coords);
		if (mapOffset + 4 > end) return 0;
		var format = data.get(mapOffset);
		var entryFormat = data.get(mapOffset + 1);
		var innerBits = (entryFormat & 0x0F) + 1;
		var entrySize = ((entryFormat >> 4) & 0x03) + 1;
		var mapCount:Int;
		var dataPos:Int;
		if (format == 0) {
			mapCount = u16(mapOffset + 2);
			dataPos = mapOffset + 4;
		} else if (format == 1) {
			if (mapOffset + 6 > end) return 0;
			mapCount = u32(mapOffset + 2);
			dataPos = mapOffset + 6;
		} else return 0;
		if (mapCount <= 0) return 0;
		var idx = index >= mapCount ? mapCount - 1 : index;
		var p = dataPos + idx * entrySize;
		if (p + entrySize > end) return 0;
		var v = 0;
		for (b in 0...entrySize)
			v = (v << 8) | data.get(p + b);
		var outer = v >>> innerBits;
		var inner = v & ((1 << innerBits) - 1);
		return delta(outer, inner, coords);
	}

	function regionScalar(regionIndex:Int, coords:Array<Float>):Float {
		if (regionIndex < 0 || regionIndex >= regionCount) return 0;
		var base = regionList + 4 + regionIndex * regionAxes * 6;
		if (base + regionAxes * 6 > end) return 0;
		var scalar = 1.0;
		for (i in 0...regionAxes) {
			var p = base + i * 6;
			var start = s16(p) / 16384;
			var peak = s16(p + 2) / 16384;
			var stop = s16(p + 4) / 16384;
			var v = i < coords.length ? coords[i] : 0.0;
			if (start > peak || peak > stop || (start < 0 && stop > 0 && peak != 0)) continue;
			if (peak == 0 || v == peak) continue;
			if (v <= start || v >= stop) return 0;
			scalar *= v < peak ? (v - start) / (peak - start) : (stop - v) / (stop - peak);
		}
		return scalar;
	}

	inline function u16(p:Int):Int
		return (data.get(p) << 8) | data.get(p + 1);

	inline function s16(p:Int):Int {
		var v = u16(p);
		return v >= 0x8000 ? v - 0x10000 : v;
	}

	inline function u32(p:Int):Int
		return (data.get(p) << 24) | (data.get(p + 1) << 16) | (data.get(p + 2) << 8) | data.get(p + 3);

	inline function s32(p:Int):Int
		return u32(p);
}

@:structInit
class FontAxis {
	public var tag:String;
	public var min:Float;
	public var def:Float;
	public var max:Float;
}
