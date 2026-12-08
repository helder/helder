package helder.web.storage;

import haxe.io.Bytes;
import haxe.io.BytesBuffer;
import haxe.io.FPHelper;

enum IdbKeyVal {
	KNumber(v:Float);
	KDate(ms:Float);
	KString(s:String);
	KBinary(b:Bytes);
	KArray(items:Array<IdbKeyVal>);
}

// W3C IndexedDB key validation, comparison, and byte-lexicographically
// order-preserving binary encoding/decoding.
//
// Invariant: for all valid keys a, b:
//   sign(IdbKey.compareBytes(IdbKey.encode(a), IdbKey.encode(b))) == IdbKey.compare(a, b)
class IdbKey {
	public static inline var TAG_END = 0x00;
	public static inline var TAG_NUMBER = 0x10;
	public static inline var TAG_DATE = 0x20;
	public static inline var TAG_STRING = 0x30;
	public static inline var TAG_BINARY = 0x40;
	public static inline var TAG_ARRAY = 0x50;

	public static function isValid(k:Null<IdbKeyVal>):Bool {
		if (k == null) return false;
		return switch k {
			case KNumber(v): !Math.isNaN(v);
			case KDate(ms): !Math.isNaN(ms);
			case KString(s): s != null;
			case KBinary(b): b != null;
			case KArray(items):
				if (items == null) return false;
				for (item in items) if (!isValid(item)) return false;
				true;
		};
	}

	static inline function typeRank(k:IdbKeyVal):Int
		return switch k {
			case KNumber(_): 0;
			case KDate(_): 1;
			case KString(_): 2;
			case KBinary(_): 3;
			case KArray(_): 4;
		};

	// W3C IndexedDB "compare two keys" algorithm: returns -1, 0, or 1.
	public static function compare(a:IdbKeyVal, b:IdbKeyVal):Int {
		var ra = typeRank(a), rb = typeRank(b);
		if (ra != rb) return ra < rb ? -1 : 1;
		return switch [a, b] {
			case [KNumber(x), KNumber(y)] | [KDate(x), KDate(y)]:
				x < y ? -1 : x > y ? 1 : 0;
			case [KString(x), KString(y)]:
				var minLen = x.length < y.length ? x.length : y.length;
				for (i in 0...minLen) {
					var ca = StringTools.fastCodeAt(x, i);
					var cb = StringTools.fastCodeAt(y, i);
					if (ca != cb) return ca < cb ? -1 : 1;
				}
				x.length < y.length ? -1 : x.length > y.length ? 1 : 0;
			case [KBinary(x), KBinary(y)]:
				compareBytes(x, y);
			case [KArray(x), KArray(y)]:
				var minLen = x.length < y.length ? x.length : y.length;
				for (i in 0...minLen) {
					var c = compare(x[i], y[i]);
					if (c != 0) return c;
				}
				x.length < y.length ? -1 : x.length > y.length ? 1 : 0;
			case _: 0;
		};
	}

	// Unsigned lexicographic byte comparison: returns -1, 0, or 1.
	public static function compareBytes(a:Bytes, b:Bytes):Int {
		var minLen = a.length < b.length ? a.length : b.length;
		for (i in 0...minLen) {
			var ba = a.get(i), bb = b.get(i);
			if (ba != bb) return ba < bb ? -1 : 1;
		}
		return a.length < b.length ? -1 : a.length > b.length ? 1 : 0;
	}

	public static function encode(k:IdbKeyVal):Bytes {
		var buf = new BytesBuffer();
		writeKey(buf, k);
		return buf.getBytes();
	}

	static function writeKey(buf:BytesBuffer, k:IdbKeyVal):Void {
		switch k {
			case KNumber(v):
				if (Math.isNaN(v)) throw "Invalid IndexedDB key: NaN";
				buf.addByte(TAG_NUMBER);
				writeOrderedFloat64(buf, v);
			case KDate(ms):
				if (Math.isNaN(ms)) throw "Invalid IndexedDB key: Invalid Date";
				buf.addByte(TAG_DATE);
				writeOrderedFloat64(buf, ms);
			case KString(s):
				buf.addByte(TAG_STRING);
				// Order-preserving CESU-8 over UTF-16 code units:
				//   0x0000        -> 0x00 0x01
				//   0x0001..0x007F -> 1 byte (0x01..0x7F)
				//   0x0080..0x07FF -> 2 bytes (0xC2..0xDF, 0x80..0xBF)
				//   0x0800..0xFFFF -> 3 bytes (0xE0..0xEF, 0x80..0xBF, 0x80..0xBF)
				//   terminator    -> 0x00 0x00
				for (i in 0...s.length) {
					var c = StringTools.fastCodeAt(s, i);
					if (c == 0) {
						buf.addByte(0x00);
						buf.addByte(0x01);
					} else if (c < 0x80) {
						buf.addByte(c);
					} else if (c < 0x800) {
						buf.addByte(0xC0 | (c >> 6));
						buf.addByte(0x80 | (c & 0x3F));
					} else {
						buf.addByte(0xE0 | (c >> 12));
						buf.addByte(0x80 | ((c >> 6) & 0x3F));
						buf.addByte(0x80 | (c & 0x3F));
					}
				}
				buf.addByte(0x00);
				buf.addByte(0x00);
			case KBinary(b):
				buf.addByte(TAG_BINARY);
				for (i in 0...b.length) {
					var v = b.get(i);
					if (v == 0) {
						buf.addByte(0x00);
						buf.addByte(0x01);
					} else {
						buf.addByte(v);
					}
				}
				buf.addByte(0x00);
				buf.addByte(0x00);
			case KArray(items):
				buf.addByte(TAG_ARRAY);
				for (item in items) writeKey(buf, item);
				buf.addByte(TAG_END);
		}
	}

	static function writeOrderedFloat64(buf:BytesBuffer, v:Float):Void {
		// Canonicalize -0.0 to +0.0
		if (v == 0.0) v = 0.0;
		var bits = FPHelper.doubleToI64(v);
		var hi = bits.high;
		var lo = bits.low;
		if ((hi & 0x80000000) != 0) {
			hi = ~hi;
			lo = ~lo;
		} else {
			hi = hi ^ 0x80000000;
		}
		buf.addByte((hi >>> 24) & 0xFF);
		buf.addByte((hi >>> 16) & 0xFF);
		buf.addByte((hi >>> 8) & 0xFF);
		buf.addByte(hi & 0xFF);
		buf.addByte((lo >>> 24) & 0xFF);
		buf.addByte((lo >>> 16) & 0xFF);
		buf.addByte((lo >>> 8) & 0xFF);
		buf.addByte(lo & 0xFF);
	}

	public static function decode(b:Bytes):IdbKeyVal {
		var pos:IdbCursor = {i: 0};
		return readKey(b, pos);
	}

	static function readKey(b:Bytes, pos:IdbCursor):IdbKeyVal {
		if (pos.i >= b.length) throw "Truncated IndexedDB key";
		var tag = b.get(pos.i++);
		return switch tag {
			case TAG_NUMBER: KNumber(readOrderedFloat64(b, pos));
			case TAG_DATE: KDate(readOrderedFloat64(b, pos));
			case TAG_STRING: KString(readOrderedString(b, pos));
			case TAG_BINARY: KBinary(readOrderedBinary(b, pos));
			case TAG_ARRAY:
				var items:Array<IdbKeyVal> = [];
				while (pos.i < b.length) {
					if (b.get(pos.i) == TAG_END) {
						pos.i++;
						break;
					}
					items.push(readKey(b, pos));
				}
				KArray(items);
			case _:
				throw 'Unknown IndexedDB key tag: $tag';
		};
	}

	static function readOrderedFloat64(b:Bytes, pos:IdbCursor):Float {
		var i = pos.i;
		if (i + 8 > b.length) throw "Truncated IndexedDB float key";
		var hi = (b.get(i) << 24) | (b.get(i + 1) << 16) | (b.get(i + 2) << 8) | b.get(i + 3);
		var lo = (b.get(i + 4) << 24) | (b.get(i + 5) << 16) | (b.get(i + 6) << 8) | b.get(i + 7);
		pos.i = i + 8;
		if ((hi & 0x80000000) != 0) {
			hi = hi ^ 0x80000000;
		} else {
			hi = ~hi;
			lo = ~lo;
		}
		return FPHelper.i64ToDouble(lo, hi);
	}

	static function readOrderedString(b:Bytes, pos:IdbCursor):String {
		var sb = new StringBuf();
		while (pos.i < b.length) {
			var c0 = b.get(pos.i++);
			if (c0 == 0x00) {
				if (pos.i >= b.length) break;
				var c1 = b.get(pos.i++);
				if (c1 == 0x00) break;
				sb.addChar(0);
			} else if (c0 < 0x80) {
				sb.addChar(c0);
			} else if ((c0 & 0xE0) == 0xC0) {
				var c1 = b.get(pos.i++);
				sb.addChar(((c0 & 0x1F) << 6) | (c1 & 0x3F));
			} else {
				var c1 = b.get(pos.i++);
				var c2 = b.get(pos.i++);
				sb.addChar(((c0 & 0x0F) << 12) | ((c1 & 0x3F) << 6) | (c2 & 0x3F));
			}
		}
		return sb.toString();
	}

	static function readOrderedBinary(b:Bytes, pos:IdbCursor):Bytes {
		var buf = new BytesBuffer();
		while (pos.i < b.length) {
			var c0 = b.get(pos.i++);
			if (c0 == 0x00) {
				if (pos.i >= b.length) break;
				var c1 = b.get(pos.i++);
				if (c1 == 0x00) break;
				buf.addByte(0);
			} else {
				buf.addByte(c0);
			}
		}
		return buf.getBytes();
	}
}

@:structInit
class IdbCursor {
	public var i:Int;
}
