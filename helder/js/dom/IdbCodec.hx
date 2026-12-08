package helder.js.dom;

import haxe.Int64;
import haxe.ds.ObjectMap;
import haxe.io.Bytes;
import haxe.io.BytesBuffer;
import haxe.io.FPHelper;
import helder.engine.dom.DOMException;
import helder.js.BigInts;
import helder.js.Buffers;
import helder.js.Builtins;
import helder.js.Collections;
import helder.js.Dates;
import helder.js.Exotics;
import helder.js.Lib.*;
import helder.js.Promises;
import helder.js.Regex;
import helder.js.Symbols;
import helder.js.TypedArrays;
import helder.js.Values;
import helder.js.dom.Bind.wrap;
import helder.web.file.Blob;
import helder.web.file.File;

// Compact binary structured-clone serializer/deserializer for Helder JS values.
// Supports: undefined, null, Boolean, Number, String, BigInt, Date, RegExp,
// ArrayBuffer, TypedArray, DataView, Array, plain Object, Map, Set, boxed primitives,
// and shared / cyclic object references.
@:access(helder.js.TypedArrays)
@:access(helder.js.Buffers)
class IdbCodec {
	static inline var VERSION = 1;

	static inline var TAG_UNDEF = 0;
	static inline var TAG_NULL = 1;
	static inline var TAG_FALSE = 2;
	static inline var TAG_TRUE = 3;
	static inline var TAG_INT32 = 4;
	static inline var TAG_DOUBLE = 5;
	static inline var TAG_STRING = 6;
	static inline var TAG_BIGINT = 7;
	static inline var TAG_DATE = 8;
	static inline var TAG_REGEXP = 9;
	static inline var TAG_ARRAYBUFFER = 10;
	static inline var TAG_TYPEDARRAY = 11;
	static inline var TAG_DATAVIEW = 12;
	static inline var TAG_ARRAY = 13;
	static inline var TAG_OBJECT = 14;
	static inline var TAG_MAP = 15;
	static inline var TAG_SET = 16;
	static inline var TAG_REF = 17;
	static inline var TAG_BOXED_BOOL = 18;
	static inline var TAG_BOXED_NUM = 19;
	static inline var TAG_BOXED_STR = 20;
	// (TAG_BIGINT: 64 bits, as older versions wrote one)
	static inline var TAG_BIGINT_TEXT = 21;

	static inline var TAG_BOXED_BIGINT = 22;
	static inline var TAG_ERROR = 23;
	static inline var TAG_BLOB = 24;
	static inline var TAG_FILE = 25;

	public static function encode(v:Dynamic):Bytes {
		var buf = new BytesBuffer();
		buf.addByte(VERSION);
		var seen = new ObjectMap<Dynamic, Int>();
		var nextId:IdCount = {v: 0};
		writeValue(buf, v, seen, nextId);
		return buf.getBytes();
	}

	public static function decode(b:Bytes):Dynamic {
		if (b == null || b.length < 2) return undef();
		var pos:helder.web.storage.IdbKey.IdbCursor = {i: 0};
		var ver = b.get(pos.i++);
		if (ver != VERSION) throw new DOMException('Unsupported structured clone version: $ver', "DataCloneError");
		var refs:Array<Dynamic> = [];
		return readValue(b, pos, refs);
	}

	static function dataCloneError(msg:String):Dynamic {
		throw new DOMException(msg, "DataCloneError");
	}

	static function writeVarUInt(buf:BytesBuffer, n:Int):Void {
		var v = n;
		while (v >= 0x80) {
			buf.addByte((v & 0x7F) | 0x80);
			v = v >>> 7;
		}
		buf.addByte(v & 0x7F);
	}

	static function readVarUInt(b:Bytes, pos:helder.web.storage.IdbKey.IdbCursor):Int {
		var result = 0;
		var shift = 0;
		while (pos.i < b.length) {
			var byte = b.get(pos.i++);
			result |= (byte & 0x7F) << shift;
			if ((byte & 0x80) == 0) return result;
			shift += 7;
		}
		throw new DOMException("Truncated structured clone data", "DataCloneError");
	}

	static function writeInt32(buf:BytesBuffer, v:Int):Void {
		buf.addByte(v & 0xFF);
		buf.addByte((v >>> 8) & 0xFF);
		buf.addByte((v >>> 16) & 0xFF);
		buf.addByte((v >>> 24) & 0xFF);
	}

	static function readInt32(b:Bytes, pos:helder.web.storage.IdbKey.IdbCursor):Int {
		var i = pos.i;
		if (i + 4 > b.length) throw new DOMException("Truncated structured clone int32", "DataCloneError");
		pos.i = i + 4;
		return b.get(i) | (b.get(i + 1) << 8) | (b.get(i + 2) << 16) | (b.get(i + 3) << 24);
	}

	static function writeDouble(buf:BytesBuffer, v:Float):Void {
		var bits = FPHelper.doubleToI64(v);
		writeInt32(buf, bits.low);
		writeInt32(buf, bits.high);
	}

	static function readDouble(b:Bytes, pos:helder.web.storage.IdbKey.IdbCursor):Float {
		var lo = readInt32(b, pos);
		var hi = readInt32(b, pos);
		return FPHelper.i64ToDouble(lo, hi);
	}

	static function writeString(buf:BytesBuffer, s:String):Void {
		var raw = Bytes.ofString(s);
		writeVarUInt(buf, raw.length);
		if (raw.length > 0) buf.addBytes(raw, 0, raw.length);
	}

	static function readString(b:Bytes, pos:helder.web.storage.IdbKey.IdbCursor):String {
		var len = readVarUInt(b, pos);
		if (pos.i + len > b.length) throw new DOMException("Truncated structured clone string", "DataCloneError");
		var s = len == 0 ? "" : b.getString(pos.i, len);
		pos.i += len;
		return s;
	}

	static function writeValue(buf:BytesBuffer, v:Dynamic, seen:ObjectMap<Dynamic, Int>, nextId:IdCount):Void {
		if (same(v, undef())) {
			buf.addByte(TAG_UNDEF);
			return;
		}
		if (v == null) {
			buf.addByte(TAG_NULL);
			return;
		}
		if (Std.isOfType(v, Bool)) {
			buf.addByte((v : Bool) ? TAG_TRUE : TAG_FALSE);
			return;
		}
		if (Std.isOfType(v, Float)) {
			var n:Float = v;
			if (!Math.isNaN(n) && Math.isFinite(n) && n >= -2147483648.0 && n <= 2147483647.0) {
				var i = Std.int(n);
				if (i == n && !(n == 0 && 1 / n < 0)) {
					buf.addByte(TAG_INT32);
					writeInt32(buf, i);
					return;
				}
			}
			buf.addByte(TAG_DOUBLE);
			writeDouble(buf, n);
			return;
		}
		if (Std.isOfType(v, String)) {
			buf.addByte(TAG_STRING);
			writeString(buf, (v : String));
			return;
		}
		if (Std.isOfType(v, Symbols.JsSymbol)) {
			dataCloneError("Symbol could not be cloned.");
		}
		if (Std.isOfType(v, BigInts.JsBigInt)) {
			var bi:BigInts.JsBigInt = cast v;
			buf.addByte(TAG_BIGINT_TEXT);
			writeString(buf, bi.toString());
			return;
		}
		if (!isObject(v)) {
			dataCloneError("Value could not be cloned.");
		}
		if (seen.exists(v)) {
			buf.addByte(TAG_REF);
			writeVarUInt(buf, seen.get(v));
			return;
		}
		if (Exotics.is(v)) dataCloneError("Proxy object could not be cloned.");
		if (Std.isOfType(v, JsFunction)) dataCloneError("Function could not be cloned.");
		if (Std.isOfType(v, Promises.JsPromise)) dataCloneError("Promise could not be cloned.");

		if (Std.isOfType(v, Buffers.JsBuffer)) {
			var b:Buffers.JsBuffer = cast v;
			if (b.data == null) dataCloneError("Cannot clone a detached ArrayBuffer.");
			seen.set(v, nextId.v++);
			buf.addByte(TAG_ARRAYBUFFER);
			writeVarUInt(buf, b.data.length);
			if (b.data.length > 0) buf.addBytes(b.data, 0, b.data.length);
			return;
		}
		if (Std.isOfType(v, TypedArrays.JsTypedArray)) {
			var ta:TypedArrays.JsTypedArray = cast v;
			if (ta.buffer.data == null) dataCloneError("Cannot clone a detached TypedArray.");
			seen.set(v, nextId.v++);
			buf.addByte(TAG_TYPEDARRAY);
			buf.addByte(ta.kind);
			writeVarUInt(buf, ta.offset);
			writeVarUInt(buf, ta.length());
			writeValue(buf, ta.buffer, seen, nextId);
			return;
		}
		if (Std.isOfType(v, Buffers.JsDataView)) {
			var dv:Buffers.JsDataView = cast v;
			if (dv.buffer.data == null) dataCloneError("Cannot clone a detached DataView.");
			seen.set(v, nextId.v++);
			buf.addByte(TAG_DATAVIEW);
			writeVarUInt(buf, dv.offset);
			writeVarUInt(buf, dv.length());
			writeValue(buf, dv.buffer, seen, nextId);
			return;
		}
		if (Std.isOfType(v, Dates.JsDate)) {
			seen.set(v, nextId.v++);
			buf.addByte(TAG_DATE);
			writeDouble(buf, (v : Dates.JsDate).time);
			return;
		}
		if (Regex.isRegExp(v)) {
			var rx:Regex.JsRegExp = cast v;
			seen.set(v, nextId.v++);
			buf.addByte(TAG_REGEXP);
			writeString(buf, rx.source);
			writeString(buf, rx.flags);
			return;
		}
		if (Std.isOfType(v, JsMap)) {
			var m:JsMap = cast v;
			if (m.weak) dataCloneError("WeakMap/WeakSet could not be cloned.");
			seen.set(v, nextId.v++);
			if (m.isSet) {
				buf.addByte(TAG_SET);
				writeVarUInt(buf, m.count);
				for (i in 0...m.keys.length) if (m.active[i]) writeValue(buf, m.keys[i], seen, nextId);
			} else {
				buf.addByte(TAG_MAP);
				writeVarUInt(buf, m.count);
				for (i in 0...m.keys.length) if (m.active[i]) {
					writeValue(buf, m.keys[i], seen, nextId);
					writeValue(buf, m.values[i], seen, nextId);
				}
			}
			return;
		}
		if (Std.isOfType(v, JsArray)) {
			var a:JsArray = cast v;
			seen.set(v, nextId.v++);
			var ks = keys(a);
			buf.addByte(TAG_ARRAY);
			writeVarUInt(buf, Std.int(a.length));
			writeVarUInt(buf, ks.length);
			for (k in ks) {
				writeString(buf, k);
				writeValue(buf, get(a, k), seen, nextId);
			}
			return;
		}
		var o:JsObject = v;
		if (o.hasOwn(Objects.PRIMITIVE)) {
			var prim:Dynamic = o.getOwn(Objects.PRIMITIVE);
			if (Std.isOfType(prim, Symbols.JsSymbol)) dataCloneError("Symbol object could not be cloned.");
			seen.set(v, nextId.v++);
			if (Std.isOfType(prim, Bool)) {
				buf.addByte(TAG_BOXED_BOOL);
				buf.addByte((prim : Bool) ? 1 : 0);
			} else if (Std.isOfType(prim, Float)) {
				buf.addByte(TAG_BOXED_NUM);
				writeDouble(buf, (prim : Float));
			} else if (Std.isOfType(prim, String)) {
				buf.addByte(TAG_BOXED_STR);
				writeString(buf, (prim : String));
			} else if (Std.isOfType(prim, BigInts.JsBigInt)) {
				buf.addByte(TAG_BOXED_BIGINT);
				writeValue(buf, prim, seen, nextId);
			} else {
				dataCloneError("Boxed primitive could not be cloned.");
			}
			return;
		}
		if (Std.isOfType(v, Bind.JsDom)) {
			var blob:Dynamic = (v : Bind.JsDom).target;
			if (!Std.isOfType(blob, Blob)) dataCloneError("The object could not be cloned.");
			seen.set(v, nextId.v++);
			buf.addByte(Std.isOfType(blob, File) ? TAG_FILE : TAG_BLOB);
			writeString(buf, (blob : Blob).type);
			writeVarUInt(buf, (blob : Blob).data.length);
			buf.add((blob : Blob).data);
			if (Std.isOfType(blob, File)) {
				writeString(buf, (blob : File).name);
				writeDouble(buf, (blob : File).lastModified);
			}
			return;
		}
		seen.set(v, nextId.v++);
		if (Std.isOfType(v, JsError)) {
			buf.addByte(TAG_ERROR);
			var name:Dynamic = get(o, "name");
			writeString(buf, Seed.text(name));
			for (k in ["message", "stack", "cause"]) writeValue(buf, o.hasOwn(k) ? get(o, k) : undef(), seen, nextId);
			return;
		}
		var ks = keys(o);
		buf.addByte(TAG_OBJECT);
		writeVarUInt(buf, ks.length);
		for (k in ks) {
			writeString(buf, k);
			writeValue(buf, get(o, k), seen, nextId);
		}
	}

	static function readValue(b:Bytes, pos:helder.web.storage.IdbKey.IdbCursor, refs:Array<Dynamic>):Dynamic {
		if (pos.i >= b.length) throw new DOMException("Truncated structured clone value", "DataCloneError");
		var tag = b.get(pos.i++);
		return switch tag {
			case TAG_UNDEF: undef();
			case TAG_NULL: null;
			case TAG_FALSE: false;
			case TAG_TRUE: true;
			case TAG_INT32: (readInt32(b, pos) : Float);
			case TAG_DOUBLE: readDouble(b, pos);
			case TAG_STRING: readString(b, pos);
			case TAG_BIGINT:
				Builtins.installBigInt();
				var lo = readInt32(b, pos);
				BigInts.ofInt64(Int64.make(readInt32(b, pos), lo));
			case TAG_BIGINT_TEXT:
				Builtins.installBigInt();
				BigInts.parse(readString(b, pos));
			case TAG_DATE:
				Builtins.installDate();
				var d = Dates.make(readDouble(b, pos));
				refs.push(d);
				d;
			case TAG_REGEXP:
				Builtins.installRegExp();
				var src = readString(b, pos);
				var flg = readString(b, pos);
				var rx = Regex.compile(src, flg);
				refs.push(rx);
				rx;
			case TAG_ARRAYBUFFER:
				Builtins.installBuffers();
				var len = readVarUInt(b, pos);
				if (pos.i + len > b.length) throw new DOMException("Truncated ArrayBuffer", "DataCloneError");
				var copy = Bytes.alloc(len);
				if (len > 0) copy.blit(0, b, pos.i, len);
				pos.i += len;
				var ab = new Buffers.JsBuffer(Buffers.BufferProto, copy, len, false);
				refs.push(ab);
				ab;
			case TAG_TYPEDARRAY:
				Builtins.installTypedArrays();
				var id = refs.length;
				refs.push(null);
				var kind = b.get(pos.i++);
				var offset = readVarUInt(b, pos);
				var count = readVarUInt(b, pos);
				var ab:Buffers.JsBuffer = readValue(b, pos, refs);
				var ta = new TypedArrays.JsTypedArray(TypedArrays.protos[kind], kind, ab, offset, count);
				refs[id] = ta;
				ta;
			case TAG_DATAVIEW:
				Builtins.installBuffers();
				var id = refs.length;
				refs.push(null);
				var offset = readVarUInt(b, pos);
				var size = readVarUInt(b, pos);
				var ab:Buffers.JsBuffer = readValue(b, pos, refs);
				var dv = new Buffers.JsDataView(Buffers.ViewProto, ab, offset, size);
				refs[id] = dv;
				dv;
			case TAG_ARRAY:
				var len = readVarUInt(b, pos);
				var count = readVarUInt(b, pos);
				var arr = new JsArray(Builtins.ArrayProto);
				arr.length = len;
				refs.push(arr);
				for (_ in 0...count) {
					var k = readString(b, pos);
					var val = readValue(b, pos, refs);
					defineOwn(arr, k, val);
				}
				arr;
			case TAG_OBJECT:
				var count = readVarUInt(b, pos);
				var obj = new JsObject(Builtins.ObjectProto);
				refs.push(obj);
				for (_ in 0...count) {
					var k = readString(b, pos);
					var val = readValue(b, pos, refs);
					obj.setOwn(k, val);
				}
				obj;
			case TAG_MAP:
				var count = readVarUInt(b, pos);
				var m = new JsMap(Builtins.MapProto, false);
				refs.push(m);
				for (_ in 0...count) {
					var k = readValue(b, pos, refs);
					var val = readValue(b, pos, refs);
					Collections.mapPut(m, k, val);
				}
				m;
			case TAG_SET:
				var count = readVarUInt(b, pos);
				var s = new JsMap(Builtins.SetProto, true);
				refs.push(s);
				for (_ in 0...count) {
					var val = readValue(b, pos, refs);
					Collections.mapPut(s, val, val);
				}
				s;
			case TAG_REF:
				var refId = readVarUInt(b, pos);
				if (refId < 0 || refId >= refs.length) throw new DOMException("Invalid structured clone reference", "DataCloneError");
				refs[refId];
			case TAG_BOXED_BOOL:
				var o = new JsObject(Builtins.BooleanProto);
				o.setOwn(Objects.PRIMITIVE, b.get(pos.i++) != 0, Attr.HIDDEN);
				refs.push(o);
				o;
			case TAG_BOXED_NUM:
				var o = new JsObject(Builtins.NumberProto);
				o.setOwn(Objects.PRIMITIVE, readDouble(b, pos), Attr.HIDDEN);
				refs.push(o);
				o;
			case TAG_BOXED_STR:
				var s = readString(b, pos);
				var o = new JsObject(Builtins.StringProto);
				o.setOwn(Objects.PRIMITIVE, s, Attr.HIDDEN);
				o.setOwn("length", (s.length : Float), Attr.HIDDEN | Attr.READONLY | Attr.LOCKED);
				refs.push(o);
				o;
			case TAG_BOXED_BIGINT:
				var o = new JsObject(null), at = refs.push(o) - 1;
				refs[at] = construct(Builtins.globals.get("Object"), [readValue(b, pos, refs)], Builtins.globals.get("Object"));
				refs[at];
			case TAG_BLOB | TAG_FILE:
				var type = readString(b, pos), length = readVarUInt(b, pos), data = b.sub(pos.i, length);
				pos.i += length;
				Builtins.installFile();
				var blob:Dynamic = wrap(tag == TAG_BLOB ? new Blob([data], {type: type}) : new File([data], readString(b, pos), {type: type, lastModified: readDouble(b, pos)}));
				refs.push(blob);
				blob;
			case TAG_ERROR:
				var name = readString(b, pos);
				var e:JsObject = Builtins.makeError(["EvalError", "RangeError", "ReferenceError", "SyntaxError", "TypeError", "URIError"].contains(name) ? name : "Error", "");
				refs.push(e);
				for (k in ["message", "stack", "cause"]) {
					var v:Dynamic = readValue(b, pos, refs);
					if (same(v, undef())) e.removeOwn(k) else e.setOwn(k, v, Attr.HIDDEN);
				}
				e;
			case _:
				throw new DOMException('Unknown structured clone tag: $tag', "DataCloneError");
		};
	}
}

@:structInit private class IdCount {
	public var v:Int;
}
