package helder.js.wasm;

import haxe.ds.Vector;
import haxe.io.Bytes;
import haxe.io.FPHelper;
import helder.js.wasm.WasmIr;
import helder.js.wasm.WasmTypes;
import hxmc.I64;

@:structInit
private class ControlFrame {
	public var kind:Int; // 0=func, 1=block, 2=loop, 3=if, 4=try, 5=catch, 6=try_table
	public var params:Array<Int>;
	public var results:Array<Int>;
	public var stackHeight:Int; // operand stack height at block entry (after popping params)
	public var loopPc:Int; // valid for loop
	public var set:Int; // how many locals without a default were set at block entry
	public var unreachable:Bool = false;
	public var ifBranchPc:Int = -1; // OP_BR_IF_Z pc to patch to else/end
	public var elseJumpPc:Int = -1; // OP_JMP pc at end of then-branch to patch to end
	public var hasElse:Bool = false;
	public var endPatches:Array<Int> = []; // OP_JMP / OP_BR_IF / OP_BR_IF_Z pcs to patch to end
	// slotIdx == -1 means defaultTarget
	public var brTablePatches:Array<{btIdx:Int, slotIdx:Int}> = [];
	public var catchPatches:Array<CatchClause> = [];
	public var region:Null<TryRegion> = null;
}

// Single-pass WebAssembly 1.0 + 2.0 binary decoder, strict validator, and
// Stitch-inspired flat-slot IR lowerer.
class WasmDecoder {
	final bytes:Bytes;
	final len:Int;
	var pos:Int = 0;
	final mod:WasmModule;
	// (the types being decoded: a recursive group's, from types.length on)
	var group = 0;

	public function new(bytes:Bytes, mod:WasmModule) {
		this.mod = mod;
		this.bytes = bytes;
		this.len = bytes != null ? bytes.length : 0;
	}

	public static function decode(bytes:Bytes):WasmModule {
		try {
			return new WasmDecoder(bytes, new WasmModule()).parseModule();
		} catch (e:WasmError) {
			throw e;
		} catch (_:haxe.io.Error) {
			throw new WasmError("compile", "unexpected end");
		}
	}

	inline function fail(msg:String):Dynamic {
		throw new WasmError("compile", msg);
	}

	inline function eof():Bool
		return pos >= len;

	inline function readU8():Int {
		if (pos >= len) fail("unexpected end of wasm binary");
		return bytes.get(pos++);
	}

	function readBytes(n:Int):Bytes {
		if (n < 0 || pos + n > len) fail("unexpected end of wasm binary");
		var out = bytes.sub(pos, n);
		pos += n;
		return out;
	}

	function readU32():Int {
		var res = 0;
		var shift = 0;
		for (i in 0...5) {
			var b = readU8();
			if (i == 4 && (b & 0xF0) != 0) fail("integer representation too long");
			res |= (b & 0x7F) << shift;
			if ((b & 0x80) == 0) return res;
			shift += 7;
		}
		fail("integer representation too long");
		return 0;
	}

	function readS32():Int {
		var res = 0;
		var shift = 0;
		var b = 0;
		for (i in 0...5) {
			b = readU8();
			if (i == 4) {
				var sign = b & 0x08;
				if (sign == 0 && (b & 0xF0) != 0) fail("integer too large");
				if (sign != 0 && (b & 0xF0) != 0x70) fail("integer too large");
			}
			res |= (b & 0x7F) << shift;
			shift += 7;
			if ((b & 0x80) == 0) {
				if (shift < 32 && (b & 0x40) != 0) res |= (~0 << shift);
				return res;
			}
		}
		fail("integer representation too long");
		return 0;
	}

	function readS33():Int {
		// Signed 33-bit blocktype index (must be non-negative if >= 0)
		var res = 0;
		var shift = 0;
		for (i in 0...5) {
			var b = readU8();
			if (i == 4 && (b & 0x80) != 0) fail("integer representation too long");
			res |= (b & 0x7F) << shift;
			shift += 7;
			if ((b & 0x80) == 0) {
				if (shift < 32 && (b & 0x40) != 0) res |= (~0 << shift);
				return res;
			}
		}
		fail("integer representation too long");
		return 0;
	}

	function readS64():I64 {
		var res:I64 = (0 : I64);
		var shift = 0;
		for (i in 0...10) {
			var b = readU8();
			if (i == 9) {
				if ((b & 0x80) != 0) fail("integer representation too long");
				var sign = b & 0x01;
				if (sign == 0 && (b & 0xFE) != 0) fail("integer too large");
				if (sign != 0 && (b & 0xFE) != 0x7E) fail("integer too large");
			}
			var chunk:I64 = ((b & 0x7F) : I64);
			res = res | (chunk << shift);
			shift += 7;
			if ((b & 0x80) == 0) {
				if (shift < 64 && (b & 0x40) != 0) {
					res = res | (((-1 : I64)) << shift);
				}
				return res;
			}
		}
		fail("integer representation too long");
		return (0 : I64);
	}

	function readU64():I64 {
		var res:I64 = (0 : I64);
		var shift = 0;
		for (i in 0...10) {
			var b = readU8();
			if (i == 9 && b >= 2) fail("integer representation too long");
			res = res | (((b & 0x7F) : I64) << shift);
			if ((b & 0x80) == 0) return res;
			shift += 7;
		}
		fail("integer representation too long");
		return (0 : I64);
	}

	function readF32Bits():Int {
		if (pos + 4 > len) fail("unexpected end");
		var b0 = bytes.get(pos);
		var b1 = bytes.get(pos + 1);
		var b2 = bytes.get(pos + 2);
		var b3 = bytes.get(pos + 3);
		pos += 4;
		return b0 | (b1 << 8) | (b2 << 16) | (b3 << 24);
	}

	function readF64():Float {
		if (pos + 8 > len) fail("unexpected end");
		var lo = bytes.get(pos) | (bytes.get(pos + 1) << 8) | (bytes.get(pos + 2) << 16) | (bytes.get(pos + 3) << 24);
		var hi = bytes.get(pos + 4) | (bytes.get(pos + 5) << 8) | (bytes.get(pos + 6) << 16) | (bytes.get(pos + 7) << 24);
		pos += 8;
		return FPHelper.i64ToDouble(lo, hi);
	}

	function readName():String {
		var n = readU32();
		if (n < 0 || pos + n > len) fail("unexpected end in name");
		// Validate UTF-8
		var end = pos + n;
		var i = pos;
		while (i < end) {
			var c = bytes.get(i);
			if (c < 0x80) {
				i++;
			} else if ((c & 0xE0) == 0xC0) {
				if (i + 1 >= end) fail("invalid utf-8");
				var c1 = bytes.get(i + 1);
				if ((c1 & 0xC0) != 0x80 || c < 0xC2) fail("invalid utf-8");
				i += 2;
			} else if ((c & 0xF0) == 0xE0) {
				if (i + 2 >= end) fail("invalid utf-8");
				var c1 = bytes.get(i + 1), c2 = bytes.get(i + 2);
				if ((c1 & 0xC0) != 0x80 || (c2 & 0xC0) != 0x80) fail("invalid utf-8");
				var cp = ((c & 0x0F) << 12) | ((c1 & 0x3F) << 6) | (c2 & 0x3F);
				if (cp < 0x800 || (cp >= 0xD800 && cp <= 0xDFFF)) fail("invalid utf-8");
				i += 3;
			} else if ((c & 0xF8) == 0xF0) {
				if (i + 3 >= end) fail("invalid utf-8");
				var c1 = bytes.get(i + 1), c2 = bytes.get(i + 2), c3 = bytes.get(i + 3);
				if ((c1 & 0xC0) != 0x80 || (c2 & 0xC0) != 0x80 || (c3 & 0xC0) != 0x80) fail("invalid utf-8");
				var cp = ((c & 0x07) << 18) | ((c1 & 0x3F) << 12) | ((c2 & 0x3F) << 6) | (c3 & 0x3F);
				if (cp < 0x10000 || cp > 0x10FFFF) fail("invalid utf-8");
				i += 4;
			} else {
				fail("invalid utf-8");
			}
		}
		var s = bytes.getString(pos, n);
		pos = end;
		return s;
	}

	function readValType():Int {
		if (pos < len && bytes.get(pos) >= WasmTypes.V128 && bytes.get(pos) <= WasmTypes.I32) return bytes.get(pos++);
		return readRefType();
	}

	function readRefType():Int {
		var b = readU8();
		if (b == 0x63) return readHeapType();
		if (b == 0x64) return readHeapType() | WasmTypes.NONNULL;
		if (b < WasmTypes.EXN || b > WasmTypes.NOEXN) fail("malformed value type: " + b);
		return b;
	}

	// (as its nullable reference)
	function readHeapType():Int {
		if (pos < len && bytes.get(pos) >= WasmTypes.EXN && bytes.get(pos) <= WasmTypes.NOEXN) return readU8();
		var n = readS33();
		if (bytes.get(pos - 1) & 0x40 != 0) fail("malformed heap type");
		return typeRef(n);
	}

	function typeRef(n:Int):Int {
		var own = n - mod.types.length;
		if (n < 0 || own >= group) fail("unknown type " + n);
		return own >= 0 ? own << 10 | WasmTypes.CONCRETE | WasmTypes.OWN : mod.types[n].ref() & ~WasmTypes.NONNULL;
	}

	function readFuncType():FuncType {
		var n = readU32();
		if (n < 0 || n >= mod.types.length || mod.types[n].kind != WasmTypes.FUNC) fail("unknown function type " + n);
		return mod.types[n];
	}

	function readTypes():Void {
		var recursive = pos < len && bytes.get(pos) == 0x4E;
		if (recursive) pos++;
		group = recursive ? readU32() : 1;
		if (group < 0 || group > len) fail("malformed recursive type");
		var types = WasmGc.canonical([for (i in 0...group) readSubType(i)]);
		group = 0;
		for (t in types) mod.types.push(t);
		for (t in types) if (t.sup >= 0 && !WasmGc.extend(t, WasmGc.def(t.sup >> 10))) fail("sub type does not match its super type");
	}

	function readSubType(place:Int):FuncType {
		var sup = -1, open = false, b = readU8();
		if (b == 0x50 || b == 0x4F) {
			open = b == 0x50;
			var n = readU32();
			if (n > 1 || n < 0) fail("sub type has more than one super type");
			if (n == 1) {
				var at = readU32();
				if (at >= mod.types.length + place) fail("unknown type " + at);
				sup = typeRef(at);
			}
			b = readU8();
		}
		var t:FuncType = {params: [], results: [], sup: sup, open: open};
		inline function field() {
			var b = pos < len ? bytes.get(pos) : 0;
			t.fields.push(b == WasmTypes.I8 || b == WasmTypes.I16 ? readU8() : readValType());
			t.muts.push(readMut());
		}
		switch b {
			case 0x60:
				t.params = [for (_ in 0...readU32()) readValType()];
				t.results = [for (_ in 0...readU32()) readValType()];
			case 0x5F:
				t.kind = WasmTypes.STRUCTURE;
				for (_ in 0...readU32()) field();
			case 0x5E:
				t.kind = WasmTypes.ARRAY;
				field();
			case _: fail("malformed type 0x" + StringTools.hex(b, 2));
		}
		return t;
	}

	function readMut():Bool {
		var mut = readU8();
		if (mut > 1) fail("malformed mutability");
		return mut == 1;
	}

	function readTag():FuncType {
		if (readU8() != 0) fail("malformed tag attribute");
		var t = readFuncType();
		if (t.results.length != 0) fail("non-empty tag result type");
		return t;
	}

	function readLimits(maxAllowed:Int, isMem:Bool = false):Limits {
		var flags = readU8();
		if (flags != 0 && flags != 1 && flags != 4 && flags != 5) fail("malformed limits flags");
		var is64 = (flags & 4) != 0;
		var hasMax = (flags & 1) != 0;
		if (is64) {
			var maxLim:I64 = isMem ? ((1 : I64) << 48) : ((1 : I64) << 32);
			var min64 = readU64();
			if (min64 < (0 : I64) || min64 > maxLim) fail("limits min out of range");
			var maxVal:Null<Int> = null;
			if (hasMax) {
				var m64 = readU64();
				if (m64 < (0 : I64) || m64 < min64 || m64 > maxLim) fail("limits max out of range");
				maxVal = m64 > (0x7FFFFFFF : I64) ? 0x7FFFFFFF : m64.toInt();
			}
			var minVal = min64 > (0x7FFFFFFF : I64) ? 0x7FFFFFFF : min64.toInt();
			return {min: minVal, max: maxVal, is64: true};
		}
		var min = readU32();
		if (min < 0 || min > maxAllowed) fail("limits min out of range");
		var max:Null<Int> = null;
		if (hasMax) {
			var m = readU32();
			if (m < min || m > maxAllowed) fail("limits max out of range");
			max = m;
		}
		return {min: min, max: max, is64: false};
	}

	function readTableType():TableType {
		var et = readRefType();
		var lim = readLimits(0x7FFFFFFF);
		return {elemType: et, limits: lim};
	}

	function readGlobalType():GlobalType {
		var vt = readValType();
		return {valType: vt, mutable: readMut()};
	}

	function readConstExpr(mod:WasmModule, expectedType:Int):ConstExpr {
		var start = pos, type = -1;
		var expr:ConstExpr = {op: 0, i64Val: (0 : I64), f64Val: 0.0, index: 0, refType: 0};
		switch readU8() {
			case 0x41: // i32.const
				type = WasmTypes.I32;
				expr.i64Val = (readS32() : I64);
			case 0x42: // i64.const
				type = WasmTypes.I64;
				expr.op = 1;
				expr.i64Val = readS64();
			case 0x43: // f32.const
				type = WasmTypes.F32;
				var bits = readF32Bits();
				expr.op = 2;
				expr.i64Val = WasmExec.u32ToI64(bits);
				expr.f64Val = FPHelper.i32ToFloat(bits);
			case 0x44: // f64.const
				type = WasmTypes.F64;
				expr.op = 3;
				expr.f64Val = readF64();
			case 0x23: // global.get
				expr.index = readU32();
				expr.op = 4;
				type = constGlobal(expr.index);
			case 0xD0: // ref.null
				type = expr.refType = readHeapType();
				expr.op = 5;
			case 0xD2: // ref.func
				expr.index = readU32();
				if (expr.index < 0 || expr.index >= mod.totalFuncs()) fail("unknown function in ref.func");
				mod.funcRefDeclared.set(expr.index, true);
				type = mod.funcTypeOf(expr.index).ref();
				expr.op = 6;
			case _:
		}
		if (type >= 0 && pos < len && bytes.get(pos) == 0x0B) {
			pos++;
			if (!WasmGc.matches(type, expectedType)) fail("type mismatch in const expr");
			return expr;
		}
		// (more than one instruction: a function's body, of the constant ones)
		var fn = new WasmFunc({params: [], results: [expectedType]}, [], bytes, start, len - start);
		pos = start + lowerAndValidate(mod, fn, true);
		expr.op = 8;
		expr.code = fn;
		return expr;
	}

	function constGlobal(index:Int):Int {
		var g = mod.globalTypeOf(index);
		if (g == null || g.mutable) fail("constant expression required");
		return g.valType;
	}

	function parseModule():WasmModule {
		if (len < 8) fail("unexpected end of magic header");
		if (bytes.get(0) != 0x00 || bytes.get(1) != 0x61 || bytes.get(2) != 0x73 || bytes.get(3) != 0x6D) {
			fail("magic header not detected");
		}
		if (bytes.get(4) != 0x01 || bytes.get(5) != 0x00 || bytes.get(6) != 0x00 || bytes.get(7) != 0x00) {
			fail("unknown binary version");
		}
		pos = 8;

		var lastOrder = 0;
		var hasCode = false;
		var hasData = false;

		// Section canonical order: tags (13) before globals, the data count (12) before code
		inline function sectionOrder(id:Int):Int
			return id > 13 ? -1 : [0, 1, 2, 3, 4, 5, 7, 8, 9, 10, 12, 13, 11, 6][id];

		while (!eof()) {
			var id = readU8();
			var secSize = readU32();
			if (secSize < 0 || pos + secSize > len) fail("section size out of bounds");
			var secEnd = pos + secSize;

			if (id == 0) {
				var name = readName();
				var cbytes = bytes.sub(pos, secEnd - pos);
				mod.customs.push({name: name, bytes: cbytes});
				pos = secEnd;
				continue;
			}

			var ord = sectionOrder(id);
			if (ord < 0) fail("malformed section id: " + id);
			if (ord <= lastOrder) fail("junk after last section / out-of-order section " + id);
			lastOrder = ord;

			switch id {
				case 1: // Type
					var count = readU32();
					for (_ in 0...count) readTypes();
				case 2: // Import
					var count = readU32();
					for (_ in 0...count) {
						var m = readName();
						var n = readName();
						var kind = readU8();
						switch kind {
							case 0:
								var tidx = readU32();
								if (tidx < 0 || tidx >= mod.types.length || mod.types[tidx].kind != WasmTypes.FUNC) fail("unknown type in import");
								mod.imports.push({module: m, name: n, kind: 0, typeIdx: tidx});
								mod.numImportedFuncs++;
							case 1:
								var tt = readTableType();
								mod.imports.push({module: m, name: n, kind: 1, typeIdx: -1, tableType: tt});
								mod.numImportedTables++;
							case 2:
								var ml = readLimits(WasmTypes.MAX_MEM_PAGES, true);
								mod.imports.push({module: m, name: n, kind: 2, typeIdx: -1, memLimits: ml});
								mod.numImportedMems++;
							case 3:
								var gt = readGlobalType();
								mod.imports.push({module: m, name: n, kind: 3, typeIdx: -1, globalType: gt});
								mod.numImportedGlobals++;
							case 4:
								mod.imports.push({module: m, name: n, kind: 4, typeIdx: mod.tags.length});
								mod.tags.push(readTag());
							case _:
								fail("malformed import kind");
						}
					}
				case 3: // Function
					var count = readU32();
					for (_ in 0...count) {
						var tidx = readU32();
						if (tidx < 0 || tidx >= mod.types.length || mod.types[tidx].kind != WasmTypes.FUNC) fail("unknown type in function section");
						mod.funcTypeIdxs.push(tidx);
					}
				case 4: // Table
					var count = readU32();
					for (_ in 0...count) {
						var full = pos + 1 < len && bytes.get(pos) == 0x40;
						if (full && bytes.get(pos + 1) != 0) fail("malformed table");
						if (full) pos += 2;
						var tt = readTableType();
						if (full) tt.init = readConstExpr(mod, tt.elemType);
						else if (tt.elemType & WasmTypes.NONNULL != 0) fail("a table of non-null references needs an initial value");
						mod.tables.push(tt);
					}
				case 13: // Tag
					for (_ in 0...readU32()) mod.tags.push(readTag());
				case 5: // Memory
					var count = readU32();
					for (_ in 0...count) mod.memories.push(readLimits(WasmTypes.MAX_MEM_PAGES, true));
				case 6: // Global
					var count = readU32();
					for (_ in 0...count) {
						var gt = readGlobalType();
						var init = readConstExpr(mod, gt.valType);
						mod.globals.push({type: gt, init: init});
					}
				case 7: // Export
					var count = readU32();
					var seen = new Map<String, Bool>();
					for (_ in 0...count) {
						var name = readName();
						if (seen.exists(name)) fail("duplicate export name: " + name);
						seen.set(name, true);
						var kind = readU8();
						var idx = readU32();
						switch kind {
							case 0:
								if (idx < 0 || idx >= mod.totalFuncs()) fail("unknown exported function");
								mod.funcRefDeclared.set(idx, true);
							case 1: if (idx < 0 || idx >= mod.totalTables()) fail("unknown exported table");
							case 2: if (idx < 0 || idx >= mod.totalMems()) fail("unknown exported memory");
							case 3: if (idx < 0 || idx >= mod.totalGlobals()) fail("unknown exported global");
							case 4: if (idx < 0 || idx >= mod.tags.length) fail("unknown exported tag");
							case _: fail("malformed export kind");
						}
						mod.exports.push({name: name, kind: kind, index: idx});
					}
				case 8: // Start
					var fidx = readU32();
					var ft = mod.funcTypeOf(fidx);
					if (ft == null || ft.params.length != 0 || ft.results.length != 0) fail("invalid start function");
					mod.startFunc = fidx;
				case 9: // Element
					var count = readU32();
					for (_ in 0...count) mod.elems.push(readElemSeg(mod));
				case 12: // DataCount
					mod.dataCount = readU32();
				case 10: // Code
					hasCode = true;
					var count = readU32();
					if (count != mod.funcTypeIdxs.length) fail("function and code section have inconsistent lengths");
					for (i in 0...count) {
						var bodySize = readU32();
						if (bodySize < 0 || pos + bodySize > secEnd) fail("code body size out of bounds");
						var bodyEnd = pos + bodySize;
						var declCount = readU32();
						var locals:Array<Int> = [];
						for (_ in 0...declCount) {
							var n = readU32();
							var vt = readValType();
							if (n < 0 || locals.length + n > 50000) fail("too many locals");
							for (_ in 0...n) locals.push(vt);
						}
						var tidx = mod.funcTypeIdxs[i];
						var fn = new WasmFunc(mod.types[tidx], locals, bytes, pos, bodyEnd - pos);
						mod.funcs.push(fn);
						pos = bodyEnd;
					}
				case 11: // Data
					hasData = true;
					var count = readU32();
					if (mod.dataCount >= 0 && count != mod.dataCount) fail("data count and data section have inconsistent lengths");
					for (_ in 0...count) mod.datas.push(readDataSeg(mod));
				case _:
			}

			if (pos != secEnd) fail("section size mismatch for section " + id);
		}

		if (mod.funcTypeIdxs.length > 0 && !hasCode) fail("function and code section have inconsistent lengths");
		if (mod.dataCount > 0 && !hasData) fail("data count and data section have inconsistent lengths");

		// Validate & lower every defined function body into Stitch-style flat-slot IR
		for (fn in mod.funcs) {
			lowerAndValidate(mod, fn);
		}

		return mod;
	}

	function readElemSeg(mod:WasmModule):ElemSeg {
		var flags = readU32();
		if (flags < 0 || flags > 7) fail("malformed element segment flags");
		var mode = (flags & 1) == 0 ? 0 : ((flags & 2) == 0 ? 1 : 2);
		var tableIdx = 0;
		var offset:Null<ConstExpr> = null;
		if (mode == 0) {
			if ((flags & 2) != 0) tableIdx = readU32();
			if (tableIdx < 0 || tableIdx >= mod.totalTables()) fail("unknown table in element segment");
			var tt0 = mod.tableTypeOf(tableIdx);
			offset = readConstExpr(mod, (tt0 != null && tt0.limits.is64 == true) ? WasmTypes.I64 : WasmTypes.I32);
		}
		var hasExprs = (flags & 4) != 0;
		var elemType = hasExprs || (flags & 3) != 0 ? WasmTypes.FUNCREF : WasmTypes.FUNCREF | WasmTypes.NONNULL;
		if ((flags & 3) != 0) {
			if (hasExprs) {
				elemType = readRefType();
			} else {
				var ek = readU8();
				if (ek != 0x00) fail("expected elemkind 0x00");
				elemType |= WasmTypes.NONNULL;
			}
		}
		if (mode == 0) {
			var tt = mod.tableTypeOf(tableIdx);
			if (tt == null || !WasmGc.matches(elemType, tt.elemType)) fail("element segment type mismatch with table");
		}
		var n = readU32();
		var init:Array<ConstExpr> = [];
		for (_ in 0...n) {
			if (hasExprs) {
				init.push(readConstExpr(mod, elemType));
			} else {
				var fidx = readU32();
				if (fidx < 0 || fidx >= mod.totalFuncs()) fail("unknown function in elem segment");
				mod.funcRefDeclared.set(fidx, true);
				init.push({op: 6, i64Val: (0 : I64), f64Val: 0.0, index: fidx, refType: WasmTypes.FUNCREF});
			}
		}
		return {mode: mode, tableIdx: tableIdx, elemType: elemType, offset: offset, init: init};
	}

	function readDataSeg(mod:WasmModule):DataSeg {
		var flags = readU32();
		if (flags == 0) {
			if (mod.totalMems() < 1) fail("unknown memory 0 in data segment");
			var ml0 = mod.memLimitsOf(0);
			var off = readConstExpr(mod, (ml0 != null && ml0.is64 == true) ? WasmTypes.I64 : WasmTypes.I32);
			var n = readU32();
			return {mode: 0, memIdx: 0, offset: off, bytes: readBytes(n)};
		} else if (flags == 1) {
			var n = readU32();
			return {mode: 1, memIdx: 0, bytes: readBytes(n)};
		} else if (flags == 2) {
			var memIdx = readU32();
			if (memIdx < 0 || memIdx >= mod.totalMems()) fail("unknown memory in data segment");
			var ml = mod.memLimitsOf(memIdx);
			var off = readConstExpr(mod, (ml != null && ml.is64 == true) ? WasmTypes.I64 : WasmTypes.I32);
			var n = readU32();
			return {mode: 0, memIdx: memIdx, offset: off, bytes: readBytes(n)};
		} else {
			fail("malformed data segment flags");
			return null;
		}
	}

	// =========================================================================
	// Single-pass Wasm Validator + Stitch-style Flat-Slot IR Lowerer
	// =========================================================================

	// (sets fn.ir; a constant expression's length)
	static function lowerAndValidate(mod:WasmModule, fn:WasmFunc, constant = false):Int {
		var d = new WasmDecoder(fn.bodyBytes, mod);
		d.pos = fn.bodyOff;
		var endPos = fn.bodyOff + fn.bodyLen;

		var ft = fn.type;
		var localTypes:Array<Int> = [];
		for (p in ft.params) localTypes.push(p);
		for (l in fn.locals) localTypes.push(l);
		var localCount = localTypes.length;

		// Type stack (values > 0 are ValType; -1 is polymorphic Unknown after unreachable/br)
		var valStack:Array<Int> = [];
		var maxSlots = localCount;
		var ctrlStack:Array<ControlFrame> = [];

		// Emitted IR stream (4 ints per op)
		var code:Array<Int> = [];
		var i64Consts:Array<I64> = [];
		var f64Consts:Array<Float> = [];
		var memOffsets:Array<I64> = [];
		var memIdxs:Array<Int> = [];
		var v128Consts:Array<I64> = [];
		var brTables:Array<BrTableInfo> = [];
		var hasRefs = false;
		var hasCalls = false;
		var hasGlobals = false;
		var hasMemGrow = false;
		var hasSimd = false;

		for (t in localTypes) {
			if (WasmTypes.isRefType(t)) hasRefs = true;
			if (t == WasmTypes.V128) hasSimd = true;
		}
		for (t in ft.results) if (t == WasmTypes.V128) hasSimd = true;

		var tries:Array<TryRegion> = [];
		var tryCount = 0;
		// (the locals without a default set so far, in order: a block's are forgotten at its end)
		var sets:Array<Int> = [];
		for (i in 0...ft.params.length) if (localTypes[i] & WasmTypes.NONNULL != 0) sets.push(i);

		inline function curPc():Int return code.length >> 2;

		inline function emit(op:Int, dst:Int, a:Int, b:Int):Int {
			var pc = code.length >> 2;
			code.push(op);
			code.push(dst);
			code.push(a);
			code.push(b);
			return pc;
		}

		inline function patchA(pc:Int, target:Int):Void {
			code[(pc << 2) + 2] = target;
		}

		inline function topFrame():ControlFrame return ctrlStack[ctrlStack.length - 1];

		function room(slot:Int):Void
			if (slot + 1 > maxSlots) maxSlots = slot + 1;

		function pushVal(t:Int):Int {
			var slot = localCount + valStack.length;
			valStack.push(t);
			if (t == WasmTypes.V128) hasSimd = true;
			else if (WasmTypes.isRefType(t)) hasRefs = true;
			if (slot + 1 > maxSlots) maxSlots = slot + 1;
			return slot;
		}

		function popVal():Int {
			var f = topFrame();
			if (valStack.length == f.stackHeight) {
				if (f.unreachable) return -1;
				d.fail("type mismatch: stack underflow");
			}
			return valStack.pop();
		}

		function popExpect(expected:Int):Int {
			var actual = popVal();
			if (actual == -1 || expected == -1) return expected;
			if (!WasmGc.matches(actual, expected)) d.fail('type mismatch: expected ${WasmTypes.valTypeName(expected)}, got ${WasmTypes.valTypeName(actual)}');
			return actual;
		}

		function popAll(types:Array<Int>):Void {
			var i = types.length;
			while (--i >= 0) popExpect(types[i]);
		}

		inline function curSlot():Int return localCount + valStack.length;

		function setUnreachable():Void {
			var f = topFrame();
			valStack.resize(f.stackHeight);
			f.unreachable = true;
		}

		function labelTypes(f:ControlFrame):Array<Int> {
			return f.kind == 2 ? f.params : f.results;
		}

		function emitBranchCopy(target:ControlFrame):{dst:Int, src:Int, count:Int} {
			var lt = labelTypes(target);
			var arity = lt.length;
			if (arity == 0) return {dst: -1, src: -1, count: 0};
			var srcBase = localCount + valStack.length - arity;
			var dstBase = localCount + target.stackHeight;
			if (srcBase != dstBase && !topFrame().unreachable) {
				emit(WasmIr.OP_MOV_RANGE, dstBase, srcBase, arity);
			}
			return {dst: dstBase, src: srcBase, count: arity};
		}

		function readBlockType():{params:Array<Int>, results:Array<Int>} {
			var peek = d.pos < d.len ? d.bytes.get(d.pos) : -1;
			if (peek == WasmTypes.VOID) {
				d.pos++;
				return {params: [], results: []};
			}
			if (peek >= 0x63 && peek < 0x80) return {params: [], results: [d.readValType()]};
			var bt = d.readFuncType();
			return {params: bt.params, results: bt.results};
		}

		inline function memAddrType(memIdx:Int):Int {
			var ml = mod.memLimitsOf(memIdx);
			return (ml != null && ml.is64 == true) ? WasmTypes.I64 : WasmTypes.I32;
		}

		inline function tableAddrType(tblIdx:Int):Int {
			var tt = mod.tableTypeOf(tblIdx);
			return (tt != null && tt.limits.is64 == true) ? WasmTypes.I64 : WasmTypes.I32;
		}

		function readMemArg(naturalAlignLog2:Int):Int {
			var rawAlign = d.readU32();
			var memIdx = 0;
			var align = rawAlign;
			if ((rawAlign & 0x40) != 0) {
				align = rawAlign & 0x3F;
				memIdx = d.readU32();
				if (memIdx != 0) hasMemGrow = true;
			}
			if (memIdx < 0 || memIdx >= mod.totalMems()) d.fail("unknown memory " + memIdx);
			if (align > naturalAlignLog2) d.fail("alignment must not be larger than natural");
			var ml = mod.memLimitsOf(memIdx);
			var is64 = ml != null && ml.is64 == true;
			if (is64) hasMemGrow = true;
			var offset:I64 = is64 ? d.readU64() : WasmExec.u32ToI64(d.readU32());
			var idx = memOffsets.length;
			memOffsets.push(offset);
			memIdxs.push(memIdx);
			return idx;
		}

		// Push function control frame
		var lastLabelPc = 0;
		ctrlStack.push({
			kind: 0,
			params: [],
			results: ft.results,
			stackHeight: 0,
			loopPc: 0,
			set: sets.length
		});

		function label(depth:Int):ControlFrame {
			if (depth < 0 || depth >= ctrlStack.length) d.fail("unknown label");
			return ctrlStack[ctrlStack.length - 1 - depth];
		}

		function enter(kind:Int, bt:{params:Array<Int>, results:Array<Int>}, ifBr = -1):ControlFrame {
			popAll(bt.params);
			var height = valStack.length;
			for (p in bt.params) pushVal(p);
			lastLabelPc = curPc();
			var f:ControlFrame = {
				kind: kind,
				params: bt.params,
				results: bt.results,
				stackHeight: height,
				loopPc: curPc(),
				set: sets.length,
				ifBranchPc: ifBr
			};
			ctrlStack.push(f);
			return f;
		}

		// (jumps to target where the condition is not zero, its values kept otherwise)
		function branchIf(target:ControlFrame, condSlot:Int):Void {
			var lt = labelTypes(target);
			popAll(lt);
			for (t in lt) pushVal(t);
			if (topFrame().unreachable) return;
			if (lt.length == 0 || valStack.length - lt.length == target.stackHeight) {
				if (target.kind == 2) emit(WasmIr.OP_BR_IF, condSlot, target.loopPc, 0)
				else target.endPatches.push(emit(WasmIr.OP_BR_IF, condSlot, 0, 0));
				return;
			}
			var skipPc = emit(WasmIr.OP_BR_IF_Z, condSlot, 0, 0);
			emitBranchCopy(target);
			if (target.kind == 2) emit(WasmIr.OP_JMP, 0, target.loopPc, 0)
			else target.endPatches.push(emit(WasmIr.OP_JMP, 0, 0, 0));
			patchA(skipPc, curPc());
			lastLabelPc = curPc();
		}

		// (the reference at ref tested into a register above the stack: ref.test of type, or null where it is -1)
		function testRef(ref:Int, type:Int, not:Bool):Int {
			var cond = curSlot() + 2;
			room(cond);
			if (topFrame().unreachable) return cond;
			if (type < 0) emit(WasmIr.OP_REF_IS_NULL, cond, ref, 0);
			else {
				emit(WasmIr.OP_MOV, cond, ref, 0);
				emit(WasmIr.OP_GC, cond, 20, type);
			}
			if (not) emit(WasmIr.OP_I32_EQZ, cond, cond, 0);
			return cond;
		}

		// (0xFB's: operands popped, the result over them; -1: none)
		function emitRef(op:Int, operands:Array<Int>, result:Int, x = 0, b = 0):Void {
			hasRefs = true;
			popAll(operands);
			var at = curSlot();
			room(at);
			if (result >= 0) pushVal(result);
			if (!topFrame().unreachable) emit(WasmIr.OP_GC, at, x << 8 | op, b);
		}

		function readDef(kind:Int):FuncType {
			var n = d.readU32();
			if (n < 0 || n >= mod.types.length || mod.types[n].kind != kind) d.fail("unknown type " + n);
			return mod.types[n];
		}

		function unpacked(t:Int):Int
			return t == WasmTypes.I8 || t == WasmTypes.I16 ? WasmTypes.I32 : t;

		function readField(t:FuncType):Int {
			var i = d.readU32();
			if (i < 0 || i >= t.fields.length) d.fail("unknown field " + i);
			return i;
		}

		function checkGet(t:Int, extended:Bool):Void
			if ((t == WasmTypes.I8 || t == WasmTypes.I16) != extended) d.fail("field packing mismatch");

		function popRef():Int {
			hasRefs = true;
			var t = popVal();
			if (t != -1 && !WasmTypes.isRefType(t)) d.fail("type mismatch: reference expected");
			return t;
		}

		function mark():Void {
			hasCalls = true;
			if (tryCount > 0 && !topFrame().unreachable) emit(WasmIr.OP_MARK, 0, 0, 0);
		}

		function region(f:ControlFrame, catches:Array<CatchClause>):TryRegion {
			hasRefs = true;
			return f.region = {id: tryCount++, start: curPc(), end: 0, depth: ctrlStack.length - 1, catches: catches};
		}

		function close(f:ControlFrame):Void {
			f.region.end = curPc();
			tries.push(f.region);
		}

		// Helper for binary ops: pop b (top), pop a (below), push res into a's slot!
		function emitBin(op:Int, ta:Int, tb:Int, tr:Int):Void {
			var sb = curSlot() - 1;
			popExpect(tb);
			var sa = curSlot() - 1;
			popExpect(ta);
			var dst = pushVal(tr);
			if (!topFrame().unreachable) {
				// Stitch-style immediate fusion for hottest i32 ops (never across a control label)!
				if ((op == WasmIr.OP_I32_ADD || op == WasmIr.OP_I32_SUB || op == WasmIr.OP_I32_LT_S)
					&& curPc() > lastLabelPc
					&& code.length >= 4
					&& code[code.length - 4] == WasmIr.OP_I32_CONST
					&& code[code.length - 3] == sb
					&& sb != sa) {
					var imm = code[code.length - 2];
					code.resize(code.length - 4);
					var fused = op == WasmIr.OP_I32_ADD ? WasmIr.OP_I32_ADD_IMM : (op == WasmIr.OP_I32_SUB ? WasmIr.OP_I32_SUB_IMM : WasmIr.OP_I32_LT_S_IMM);
					emit(fused, dst, sa, imm);
				} else {
					emit(op, dst, sa, sb);
				}
			}
		}

		function emitUn(op:Int, ta:Int, tr:Int):Void {
			var sa = curSlot() - 1;
			popExpect(ta);
			var dst = pushVal(tr);
			if (!topFrame().unreachable) emit(op, dst, sa, 0);
		}

		function emitLoad(op:Int, alignLog2:Int, tr:Int):Void {
			var midx = readMemArg(alignLog2);
			var sa = curSlot() - 1;
			popExpect(memAddrType(memIdxs[midx]));
			var dst = pushVal(tr);
			if (!topFrame().unreachable) emit(op, dst, sa, midx);
		}

		function emitStore(op:Int, alignLog2:Int, tv:Int):Void {
			var midx = readMemArg(alignLog2);
			var sv = curSlot() - 1;
			popExpect(tv);
			var sa = curSlot() - 1;
			popExpect(memAddrType(memIdxs[midx]));
			if (!topFrame().unreachable) emit(op, sv, sa, midx);
		}

		while (d.pos < endPos) {
			var op = d.readU8();
			if (constant) switch op {
				case 0x0B | 0x23 | 0x41 | 0x42 | 0x43 | 0x44 | 0x6A | 0x6B | 0x6C | 0x7C | 0x7D | 0x7E | 0xD0 | 0xD2 | 0xFB | 0xFD:
				case _: d.fail("constant expression required");
			}
			switch op {
				case 0x00: // unreachable
					if (!topFrame().unreachable) emit(WasmIr.OP_UNREACHABLE, 0, 0, 0);
					setUnreachable();
				case 0x01: // nop
				case 0x02 | 0x03 | 0x04: // block, loop, if
					var bt = readBlockType();
					var condSlot = -1;
					if (op == 0x04) {
						condSlot = curSlot() - 1;
						popExpect(WasmTypes.I32);
					}
					popAll(bt.params);
					for (p in bt.params) pushVal(p);
					var ifBr = op == 0x04 && !topFrame().unreachable ? emit(WasmIr.OP_BR_IF_Z, condSlot, 0, 0) : -1;
					enter(op - 1, bt, ifBr);
				case 0x06: // try
					region(enter(4, readBlockType()), []);
				case 0x07 | 0x19: // catch, catch_all
					var f = topFrame();
					if (f.kind != 4 && f.kind != 5 || f.kind == 5 && f.region.catches[f.region.catches.length - 1].tag < 0) d.fail("unexpected catch");
					var tag = op == 0x19 ? -1 : d.readU32();
					if (op == 0x07 && (tag < 0 || tag >= mod.tags.length)) d.fail("unknown tag");
					popAll(f.results);
					if (valStack.length != f.stackHeight) d.fail("type mismatch at catch");
					if (!f.unreachable) f.endPatches.push(emit(WasmIr.OP_JMP, 0, 0, 0));
					if (f.kind == 4) close(f);
					f.kind = 5;
					f.unreachable = false;
					sets.resize(f.set);
					lastLabelPc = curPc();
					f.region.catches.push({tag: tag, ref: false, dst: curSlot(), pc: curPc()});
					if (tag >= 0) for (p in mod.tags[tag].params) pushVal(p);
				case 0x08: // throw
					var tag = d.readU32();
					if (tag < 0 || tag >= mod.tags.length) d.fail("unknown tag");
					hasRefs = true;
					popAll(mod.tags[tag].params);
					mark();
					if (!topFrame().unreachable) emit(WasmIr.OP_THROW, curSlot(), tag, 0);
					setUnreachable();
				case 0x09: // rethrow
					var f = label(d.readU32());
					if (f.kind != 5) d.fail("rethrow outside of a catch");
					mark();
					if (!topFrame().unreachable) emit(WasmIr.OP_RETHROW, 0, f.region.id, 0);
					setUnreachable();
				case 0x0A: // throw_ref
					popExpect(WasmTypes.EXN);
					hasRefs = true;
					mark();
					if (!topFrame().unreachable) emit(WasmIr.OP_THROW_REF, curSlot(), 0, 0);
					setUnreachable();
				case 0x1F: // try_table
					var bt = readBlockType();
					var catches:Array<CatchClause> = [];
					for (_ in 0...d.readU32()) {
						var kind = d.readU8(), tag = kind < 2 ? d.readU32() : -1;
						if (kind > 3 || kind < 2 && (tag < 0 || tag >= mod.tags.length)) d.fail("malformed catch");
						var target = label(d.readU32()), ref = kind & 1 == 1;
						var given = tag < 0 ? [] : mod.tags[tag].params.copy();
						if (ref) given.push(WasmTypes.EXN | WasmTypes.NONNULL);
						if (!WasmGc.all(given, labelTypes(target))) d.fail("type mismatch in catch");
						for (t in given) if (t == WasmTypes.V128) hasSimd = true;
						var c:CatchClause = {tag: tag, ref: ref, dst: localCount + target.stackHeight, pc: target.loopPc};
						room(c.dst + given.length);
						if (target.kind != 2) target.catchPatches.push(c);
						catches.push(c);
					}
					region(enter(6, bt), catches);
				case 0x05: // else
					var f = topFrame();
					if (f.kind != 3 || f.hasElse) d.fail("unexpected else");
					var i = f.results.length - 1;
					while (i >= 0) {
						popExpect(f.results[i]);
						i--;
					}
					if (valStack.length != f.stackHeight) d.fail("type mismatch at else");
					if (!f.unreachable) f.elseJumpPc = emit(WasmIr.OP_JMP, 0, 0, 0);
					if (f.ifBranchPc >= 0) patchA(f.ifBranchPc, curPc());
					lastLabelPc = curPc();
					f.ifBranchPc = -1;
					f.hasElse = true;
					f.unreachable = false;
					sets.resize(f.set);
					for (p in f.params) pushVal(p);
				case 0x0B | 0x18: // end, delegate
					if (ctrlStack.length == 0) d.fail("unexpected end");
					var f = topFrame();
					if (op == 0x18 && f.kind != 4) d.fail("unexpected delegate");
					if (f.kind == 3 && !f.hasElse) {
						// if without else: params must equal results
						if (f.params.length != f.results.length) d.fail("type mismatch in if without else");
						if (!WasmGc.all(f.params, f.results)) d.fail("type mismatch in if without else");
					}
					var i = f.results.length - 1;
					while (i >= 0) {
						popExpect(f.results[i]);
						i--;
					}
					if (valStack.length != f.stackHeight) d.fail("type mismatch at end of block");
					if (f.kind == 4 || f.kind == 6) close(f);
					if (op == 0x18) {
						var to = d.readU32();
						if (to < 0 || to >= ctrlStack.length - 1) d.fail("unknown label");
						f.region.delegate = ctrlStack.length - 2 - to;
					}
					ctrlStack.pop();
					sets.resize(f.set);
					var endPc = curPc();
					for (c in f.catchPatches) c.pc = endPc;
					lastLabelPc = endPc;
					if (f.ifBranchPc >= 0) patchA(f.ifBranchPc, endPc);
					if (f.elseJumpPc >= 0) patchA(f.elseJumpPc, endPc);
					for (p in f.endPatches) patchA(p, endPc);
					for (bp in f.brTablePatches) {
						var bt = brTables[bp.btIdx];
						if (bp.slotIdx < 0) bt.defaultTarget = endPc else bt.targets[bp.slotIdx] = endPc;
					}
					if (f.kind == 0) {
						if (!f.unreachable || f.endPatches.length > 0 || f.brTablePatches.length > 0 || f.catchPatches.length > 0) {
							emit(WasmIr.OP_RETURN, localCount, f.results.length, 0);
						}
						if (!constant && d.pos != endPos) d.fail("trailing bytes after function end");
						break;
					} else {
						for (r in f.results) pushVal(r);
					}
				case 0x0C: // br
					var depth = d.readU32();
					if (depth < 0 || depth >= ctrlStack.length) d.fail("unknown label");
					var target = ctrlStack[ctrlStack.length - 1 - depth];
					var lt = labelTypes(target);
					if (!topFrame().unreachable) emitBranchCopy(target);
					var i = lt.length - 1;
					while (i >= 0) {
						popExpect(lt[i]);
						i--;
					}
					if (!topFrame().unreachable) {
						if (target.kind == 2) emit(WasmIr.OP_JMP, 0, target.loopPc, 0)
						else target.endPatches.push(emit(WasmIr.OP_JMP, 0, 0, 0));
					}
					setUnreachable();
				case 0x0D: // br_if
					var target = label(d.readU32());
					var condSlot = curSlot() - 1;
					popExpect(WasmTypes.I32);
					branchIf(target, condSlot);
				case 0x0E: // br_table
					var n = d.readU32();
					var labels = [for (_ in 0...n) d.readU32()];
					var defLabel = d.readU32();
					if (defLabel < 0 || defLabel >= ctrlStack.length) d.fail("unknown default label in br_table");
					var defTarget = ctrlStack[ctrlStack.length - 1 - defLabel];
					var defTypes = labelTypes(defTarget);
					var idxSlot = curSlot() - 1;
					popExpect(WasmTypes.I32);
					for (lbl in labels) {
						if (lbl < 0 || lbl >= ctrlStack.length) d.fail("unknown label in br_table");
						var t = ctrlStack[ctrlStack.length - 1 - lbl];
						var lt = labelTypes(t);
						if (lt.length != defTypes.length) d.fail("br_table label arity mismatch");
						for (i in 0...lt.length) {
							var at = valStack.length - lt.length + i, has = at < topFrame().stackHeight ? -1 : valStack[at];
							if (has == -1 ? !topFrame().unreachable : !WasmGc.matches(has, lt[i])) d.fail("type mismatch in br_table");
						}
					}
					var arity = defTypes.length;
					var srcBase = localCount + valStack.length - arity;
					var i = defTypes.length - 1;
					while (i >= 0) {
						popExpect(defTypes[i]);
						i--;
					}
					if (!topFrame().unreachable) {
						var btIdx = brTables.length;
						var targets:Array<Int> = [];
						var copyDsts:Array<Int> = [];
						var copySrcs:Array<Int> = [];
						var copyCounts:Array<Int> = [];
						for (k in 0...labels.length) {
							var t = ctrlStack[ctrlStack.length - 1 - labels[k]];
							targets.push(t.kind == 2 ? t.loopPc : 0);
							if (t.kind != 2) t.brTablePatches.push({btIdx: btIdx, slotIdx: k});
							var dst = arity > 0 ? (localCount + t.stackHeight) : -1;
							copyDsts.push(dst);
							copySrcs.push(srcBase);
							copyCounts.push(arity);
						}
						var defDst = arity > 0 ? (localCount + defTarget.stackHeight) : -1;
						var btInfo:BrTableInfo = {
							targets: targets,
							defaultTarget: defTarget.kind == 2 ? defTarget.loopPc : 0,
							copyDsts: copyDsts,
							copySrcs: copySrcs,
							copyCounts: copyCounts,
							defaultDst: defDst,
							defaultSrc: srcBase,
							defaultCount: arity
						};
						brTables.push(btInfo);
						if (defTarget.kind != 2) defTarget.brTablePatches.push({btIdx: btIdx, slotIdx: -1});
						emit(WasmIr.OP_BR_TABLE, idxSlot, btIdx, 0);
					}
					setUnreachable();
				case 0x0F: // return
					var fnFrame = ctrlStack[0];
					var rTypes = fnFrame.results;
					var srcBase = localCount + valStack.length - rTypes.length;
					var i = rTypes.length - 1;
					while (i >= 0) {
						popExpect(rTypes[i]);
						i--;
					}
					if (!topFrame().unreachable) emit(WasmIr.OP_RETURN, srcBase, rTypes.length, 0);
					setUnreachable();
				case 0x10: // call
					hasCalls = true;
					var fidx = d.readU32();
					var callee = mod.funcTypeOf(fidx);
					if (callee == null) d.fail("unknown function in call");
					mark();
					var i = callee.params.length - 1;
					while (i >= 0) {
						popExpect(callee.params[i]);
						i--;
					}
					var argBase = curSlot();
					for (r in callee.results) pushVal(r);
					if (!topFrame().unreachable) emit(WasmIr.OP_CALL, argBase, fidx, argBase);
				case 0x11: // call_indirect
					hasCalls = true;
					hasRefs = true;
					var tidx = d.readU32();
					var tblIdx = d.readU32();
					if (tidx < 0 || tidx >= mod.types.length || mod.types[tidx].kind != WasmTypes.FUNC) d.fail("unknown type in call_indirect");
					mark();
					var tt = mod.tableTypeOf(tblIdx);
					if (tt == null || !WasmGc.matches(tt.elemType, WasmTypes.FUNCREF)) d.fail("invalid table in call_indirect");
					var idxSlot = curSlot() - 1;
					popExpect(tableAddrType(tblIdx));
					var callee = mod.types[tidx];
					var i = callee.params.length - 1;
					while (i >= 0) {
						popExpect(callee.params[i]);
						i--;
					}
					var argBase = curSlot();
					for (r in callee.results) pushVal(r);
					if (!topFrame().unreachable) emit(WasmIr.OP_CALL_INDIRECT, argBase, tidx, (tblIdx << 16) | (idxSlot & 0xFFFF));
				case 0x14: // call_ref
					hasRefs = true;
					var callee = d.readFuncType();
					popExpect(callee.ref() & ~WasmTypes.NONNULL);
					var refSlot = curSlot();
					popAll(callee.params);
					mark();
					var argBase = curSlot();
					for (r in callee.results) pushVal(r);
					if (!topFrame().unreachable) emit(WasmIr.OP_CALL_REF, argBase, refSlot, 0);
				case 0x1A: // drop
					popVal();
				case 0x1B | 0x1C: // select / select t*
					var explicitType = -1;
					if (op == 0x1C) {
						var nt = d.readU32();
						if (nt != 1) d.fail("select arity must be 1");
						explicitType = d.readValType();
					}
					var condSlot = curSlot() - 1;
					popExpect(WasmTypes.I32);
					var s2 = curSlot() - 1;
					var t2 = popVal();
					var s1 = curSlot() - 1;
					var t1 = popVal();
					var resType = explicitType >= 0 ? explicitType : (t1 == -1 ? t2 : t1);
					if (explicitType >= 0) {
						if (t1 != -1 && !WasmGc.matches(t1, explicitType)) d.fail("select type mismatch");
						if (t2 != -1 && !WasmGc.matches(t2, explicitType)) d.fail("select type mismatch");
					} else {
						if (t1 != -1 && !WasmTypes.isNumType(t1) && t1 != WasmTypes.V128) d.fail("untyped select requires numeric type");
						if (t2 != -1 && !WasmTypes.isNumType(t2) && t2 != WasmTypes.V128) d.fail("untyped select requires numeric type");
						if (t1 != -1 && t2 != -1 && t1 != t2) d.fail("select type mismatch");
					}
					var dst = pushVal(resType);
					if (!topFrame().unreachable) emit(WasmIr.OP_SELECT, dst, (s1 << 16) | (s2 & 0xFFFF), condSlot);
				case 0x20: // local.get
					var idx = d.readU32();
					if (idx < 0 || idx >= localCount) d.fail("unknown local");
					if (idx >= ft.params.length && localTypes[idx] & WasmTypes.NONNULL != 0 && localTypes[idx] > 0 && sets.indexOf(idx) < 0) d.fail("uninitialized local");
					var dst = pushVal(localTypes[idx]);
					if (!topFrame().unreachable) emit(WasmIr.OP_MOV, dst, idx, 0);
				case 0x21: // local.set
					var idx = d.readU32();
					if (idx < 0 || idx >= localCount) d.fail("unknown local");
					var src = curSlot() - 1;
					popExpect(localTypes[idx]);
					if (localTypes[idx] & WasmTypes.NONNULL != 0 && sets.indexOf(idx) < 0) sets.push(idx);
					if (!topFrame().unreachable) emit(WasmIr.OP_MOV, idx, src, 0);
				case 0x22: // local.tee
					var idx = d.readU32();
					if (idx < 0 || idx >= localCount) d.fail("unknown local");
					var src = curSlot() - 1;
					popExpect(localTypes[idx]);
					if (localTypes[idx] & WasmTypes.NONNULL != 0 && sets.indexOf(idx) < 0) sets.push(idx);
					pushVal(localTypes[idx]);
					if (!topFrame().unreachable) emit(WasmIr.OP_MOV, idx, src, 0);
				case 0x23: // global.get
					hasGlobals = true;
					var idx = d.readU32();
					var gt = mod.globalTypeOf(idx);
					if (gt == null) d.fail("unknown global");
					if (constant) d.constGlobal(idx);
					var dst = pushVal(gt.valType);
					if (!topFrame().unreachable) emit(WasmIr.OP_GLOBAL_GET, dst, idx, 0);
				case 0x24: // global.set
					hasGlobals = true;
					var idx = d.readU32();
					var gt = mod.globalTypeOf(idx);
					if (gt == null || !gt.mutable) d.fail("immutable or unknown global");
					var src = curSlot() - 1;
					popExpect(gt.valType);
					if (!topFrame().unreachable) emit(WasmIr.OP_GLOBAL_SET, src, idx, 0);
				case 0x25: // table.get
					hasRefs = true;
					var tidx = d.readU32();
					var tt = mod.tableTypeOf(tidx);
					if (tt == null) d.fail("unknown table");
					var sa = curSlot() - 1;
					popExpect(tableAddrType(tidx));
					var dst = pushVal(tt.elemType);
					if (!topFrame().unreachable) emit(WasmIr.OP_TABLE_GET, dst, sa, tidx);
				case 0x26: // table.set
					hasRefs = true;
					var tidx = d.readU32();
					var tt = mod.tableTypeOf(tidx);
					if (tt == null) d.fail("unknown table");
					var sv = curSlot() - 1;
					popExpect(tt.elemType);
					var sa = curSlot() - 1;
					popExpect(tableAddrType(tidx));
					if (!topFrame().unreachable) emit(WasmIr.OP_TABLE_SET, sa, sv, tidx);

				// Memory loads & stores
				case 0x28: emitLoad(WasmIr.OP_I32_LOAD, 2, WasmTypes.I32);
				case 0x29: emitLoad(WasmIr.OP_I64_LOAD, 3, WasmTypes.I64);
				case 0x2A: emitLoad(WasmIr.OP_F32_LOAD, 2, WasmTypes.F32);
				case 0x2B: emitLoad(WasmIr.OP_F64_LOAD, 3, WasmTypes.F64);
				case 0x2C: emitLoad(WasmIr.OP_I32_LOAD8_S, 0, WasmTypes.I32);
				case 0x2D: emitLoad(WasmIr.OP_I32_LOAD8_U, 0, WasmTypes.I32);
				case 0x2E: emitLoad(WasmIr.OP_I32_LOAD16_S, 1, WasmTypes.I32);
				case 0x2F: emitLoad(WasmIr.OP_I32_LOAD16_U, 1, WasmTypes.I32);
				case 0x30: emitLoad(WasmIr.OP_I64_LOAD8_S, 0, WasmTypes.I64);
				case 0x31: emitLoad(WasmIr.OP_I64_LOAD8_U, 0, WasmTypes.I64);
				case 0x32: emitLoad(WasmIr.OP_I64_LOAD16_S, 1, WasmTypes.I64);
				case 0x33: emitLoad(WasmIr.OP_I64_LOAD16_U, 1, WasmTypes.I64);
				case 0x34: emitLoad(WasmIr.OP_I64_LOAD32_S, 2, WasmTypes.I64);
				case 0x35: emitLoad(WasmIr.OP_I64_LOAD32_U, 2, WasmTypes.I64);
				case 0x36: emitStore(WasmIr.OP_I32_STORE, 2, WasmTypes.I32);
				case 0x37: emitStore(WasmIr.OP_I64_STORE, 3, WasmTypes.I64);
				case 0x38: emitStore(WasmIr.OP_F32_STORE, 2, WasmTypes.F32);
				case 0x39: emitStore(WasmIr.OP_F64_STORE, 3, WasmTypes.F64);
				case 0x3A: emitStore(WasmIr.OP_I32_STORE8, 0, WasmTypes.I32);
				case 0x3B: emitStore(WasmIr.OP_I32_STORE16, 1, WasmTypes.I32);
				case 0x3C: emitStore(WasmIr.OP_I64_STORE8, 0, WasmTypes.I64);
				case 0x3D: emitStore(WasmIr.OP_I64_STORE16, 1, WasmTypes.I64);
				case 0x3E: emitStore(WasmIr.OP_I64_STORE32, 2, WasmTypes.I64);
				case 0x3F: // memory.size
					var memIdx = d.readU32();
					if (memIdx < 0 || memIdx >= mod.totalMems()) d.fail("unknown memory " + memIdx);
					var at = memAddrType(memIdx);
					if (memIdx != 0 || at == WasmTypes.I64) hasMemGrow = true;
					var dst = pushVal(at);
					if (!topFrame().unreachable) emit(WasmIr.OP_MEM_SIZE, dst, memIdx, 0);
				case 0x40: // memory.grow
					hasMemGrow = true;
					var memIdx = d.readU32();
					if (memIdx < 0 || memIdx >= mod.totalMems()) d.fail("unknown memory " + memIdx);
					var at = memAddrType(memIdx);
					var sa = curSlot() - 1;
					popExpect(at);
					var dst = pushVal(at);
					if (!topFrame().unreachable) emit(WasmIr.OP_MEM_GROW, dst, sa, memIdx);

				// Constants
				case 0x41: // i32.const
					var v = d.readS32();
					var dst = pushVal(WasmTypes.I32);
					if (!topFrame().unreachable) emit(WasmIr.OP_I32_CONST, dst, v, 0);
				case 0x42: // i64.const
					var v = d.readS64();
					var dst = pushVal(WasmTypes.I64);
					if (!topFrame().unreachable) {
						var ci = i64Consts.length;
						i64Consts.push(v);
						emit(WasmIr.OP_I64_CONST, dst, ci, 0);
					}
				case 0x43: // f32.const
					var bits = d.readF32Bits();
					var dst = pushVal(WasmTypes.F32);
					if (!topFrame().unreachable) emit(WasmIr.OP_F32_CONST, dst, bits, 0);
				case 0x44: // f64.const
					var f = d.readF64();
					var dst = pushVal(WasmTypes.F64);
					if (!topFrame().unreachable) {
						var ci = f64Consts.length;
						f64Consts.push(f);
						emit(WasmIr.OP_F64_CONST, dst, ci, 0);
					}

				// i32 comparisons
				case 0x45: emitUn(WasmIr.OP_I32_EQZ, WasmTypes.I32, WasmTypes.I32);
				case 0x46: emitBin(WasmIr.OP_I32_EQ, WasmTypes.I32, WasmTypes.I32, WasmTypes.I32);
				case 0x47: emitBin(WasmIr.OP_I32_NE, WasmTypes.I32, WasmTypes.I32, WasmTypes.I32);
				case 0x48: emitBin(WasmIr.OP_I32_LT_S, WasmTypes.I32, WasmTypes.I32, WasmTypes.I32);
				case 0x49: emitBin(WasmIr.OP_I32_LT_U, WasmTypes.I32, WasmTypes.I32, WasmTypes.I32);
				case 0x4A: emitBin(WasmIr.OP_I32_GT_S, WasmTypes.I32, WasmTypes.I32, WasmTypes.I32);
				case 0x4B: emitBin(WasmIr.OP_I32_GT_U, WasmTypes.I32, WasmTypes.I32, WasmTypes.I32);
				case 0x4C: emitBin(WasmIr.OP_I32_LE_S, WasmTypes.I32, WasmTypes.I32, WasmTypes.I32);
				case 0x4D: emitBin(WasmIr.OP_I32_LE_U, WasmTypes.I32, WasmTypes.I32, WasmTypes.I32);
				case 0x4E: emitBin(WasmIr.OP_I32_GE_S, WasmTypes.I32, WasmTypes.I32, WasmTypes.I32);
				case 0x4F: emitBin(WasmIr.OP_I32_GE_U, WasmTypes.I32, WasmTypes.I32, WasmTypes.I32);

				// i64 comparisons
				case 0x50: emitUn(WasmIr.OP_I64_EQZ, WasmTypes.I64, WasmTypes.I32);
				case 0x51: emitBin(WasmIr.OP_I64_EQ, WasmTypes.I64, WasmTypes.I64, WasmTypes.I32);
				case 0x52: emitBin(WasmIr.OP_I64_NE, WasmTypes.I64, WasmTypes.I64, WasmTypes.I32);
				case 0x53: emitBin(WasmIr.OP_I64_LT_S, WasmTypes.I64, WasmTypes.I64, WasmTypes.I32);
				case 0x54: emitBin(WasmIr.OP_I64_LT_U, WasmTypes.I64, WasmTypes.I64, WasmTypes.I32);
				case 0x55: emitBin(WasmIr.OP_I64_GT_S, WasmTypes.I64, WasmTypes.I64, WasmTypes.I32);
				case 0x56: emitBin(WasmIr.OP_I64_GT_U, WasmTypes.I64, WasmTypes.I64, WasmTypes.I32);
				case 0x57: emitBin(WasmIr.OP_I64_LE_S, WasmTypes.I64, WasmTypes.I64, WasmTypes.I32);
				case 0x58: emitBin(WasmIr.OP_I64_LE_U, WasmTypes.I64, WasmTypes.I64, WasmTypes.I32);
				case 0x59: emitBin(WasmIr.OP_I64_GE_S, WasmTypes.I64, WasmTypes.I64, WasmTypes.I32);
				case 0x5A: emitBin(WasmIr.OP_I64_GE_U, WasmTypes.I64, WasmTypes.I64, WasmTypes.I32);

				// f32 comparisons
				case 0x5B: emitBin(WasmIr.OP_F32_EQ, WasmTypes.F32, WasmTypes.F32, WasmTypes.I32);
				case 0x5C: emitBin(WasmIr.OP_F32_NE, WasmTypes.F32, WasmTypes.F32, WasmTypes.I32);
				case 0x5D: emitBin(WasmIr.OP_F32_LT, WasmTypes.F32, WasmTypes.F32, WasmTypes.I32);
				case 0x5E: emitBin(WasmIr.OP_F32_GT, WasmTypes.F32, WasmTypes.F32, WasmTypes.I32);
				case 0x5F: emitBin(WasmIr.OP_F32_LE, WasmTypes.F32, WasmTypes.F32, WasmTypes.I32);
				case 0x60: emitBin(WasmIr.OP_F32_GE, WasmTypes.F32, WasmTypes.F32, WasmTypes.I32);

				// f64 comparisons
				case 0x61: emitBin(WasmIr.OP_F64_EQ, WasmTypes.F64, WasmTypes.F64, WasmTypes.I32);
				case 0x62: emitBin(WasmIr.OP_F64_NE, WasmTypes.F64, WasmTypes.F64, WasmTypes.I32);
				case 0x63: emitBin(WasmIr.OP_F64_LT, WasmTypes.F64, WasmTypes.F64, WasmTypes.I32);
				case 0x64: emitBin(WasmIr.OP_F64_GT, WasmTypes.F64, WasmTypes.F64, WasmTypes.I32);
				case 0x65: emitBin(WasmIr.OP_F64_LE, WasmTypes.F64, WasmTypes.F64, WasmTypes.I32);
				case 0x66: emitBin(WasmIr.OP_F64_GE, WasmTypes.F64, WasmTypes.F64, WasmTypes.I32);

				// i32 arithmetic & bitwise
				case 0x67: emitUn(WasmIr.OP_I32_CLZ, WasmTypes.I32, WasmTypes.I32);
				case 0x68: emitUn(WasmIr.OP_I32_CTZ, WasmTypes.I32, WasmTypes.I32);
				case 0x69: emitUn(WasmIr.OP_I32_POPCNT, WasmTypes.I32, WasmTypes.I32);
				case 0x6A: emitBin(WasmIr.OP_I32_ADD, WasmTypes.I32, WasmTypes.I32, WasmTypes.I32);
				case 0x6B: emitBin(WasmIr.OP_I32_SUB, WasmTypes.I32, WasmTypes.I32, WasmTypes.I32);
				case 0x6C: emitBin(WasmIr.OP_I32_MUL, WasmTypes.I32, WasmTypes.I32, WasmTypes.I32);
				case 0x6D: emitBin(WasmIr.OP_I32_DIV_S, WasmTypes.I32, WasmTypes.I32, WasmTypes.I32);
				case 0x6E: emitBin(WasmIr.OP_I32_DIV_U, WasmTypes.I32, WasmTypes.I32, WasmTypes.I32);
				case 0x6F: emitBin(WasmIr.OP_I32_REM_S, WasmTypes.I32, WasmTypes.I32, WasmTypes.I32);
				case 0x70: emitBin(WasmIr.OP_I32_REM_U, WasmTypes.I32, WasmTypes.I32, WasmTypes.I32);
				case 0x71: emitBin(WasmIr.OP_I32_AND, WasmTypes.I32, WasmTypes.I32, WasmTypes.I32);
				case 0x72: emitBin(WasmIr.OP_I32_OR, WasmTypes.I32, WasmTypes.I32, WasmTypes.I32);
				case 0x73: emitBin(WasmIr.OP_I32_XOR, WasmTypes.I32, WasmTypes.I32, WasmTypes.I32);
				case 0x74: emitBin(WasmIr.OP_I32_SHL, WasmTypes.I32, WasmTypes.I32, WasmTypes.I32);
				case 0x75: emitBin(WasmIr.OP_I32_SHR_S, WasmTypes.I32, WasmTypes.I32, WasmTypes.I32);
				case 0x76: emitBin(WasmIr.OP_I32_SHR_U, WasmTypes.I32, WasmTypes.I32, WasmTypes.I32);
				case 0x77: emitBin(WasmIr.OP_I32_ROTL, WasmTypes.I32, WasmTypes.I32, WasmTypes.I32);
				case 0x78: emitBin(WasmIr.OP_I32_ROTR, WasmTypes.I32, WasmTypes.I32, WasmTypes.I32);

				// i64 arithmetic & bitwise
				case 0x79: emitUn(WasmIr.OP_I64_CLZ, WasmTypes.I64, WasmTypes.I64);
				case 0x7A: emitUn(WasmIr.OP_I64_CTZ, WasmTypes.I64, WasmTypes.I64);
				case 0x7B: emitUn(WasmIr.OP_I64_POPCNT, WasmTypes.I64, WasmTypes.I64);
				case 0x7C: emitBin(WasmIr.OP_I64_ADD, WasmTypes.I64, WasmTypes.I64, WasmTypes.I64);
				case 0x7D: emitBin(WasmIr.OP_I64_SUB, WasmTypes.I64, WasmTypes.I64, WasmTypes.I64);
				case 0x7E: emitBin(WasmIr.OP_I64_MUL, WasmTypes.I64, WasmTypes.I64, WasmTypes.I64);
				case 0x7F: emitBin(WasmIr.OP_I64_DIV_S, WasmTypes.I64, WasmTypes.I64, WasmTypes.I64);
				case 0x80: emitBin(WasmIr.OP_I64_DIV_U, WasmTypes.I64, WasmTypes.I64, WasmTypes.I64);
				case 0x81: emitBin(WasmIr.OP_I64_REM_S, WasmTypes.I64, WasmTypes.I64, WasmTypes.I64);
				case 0x82: emitBin(WasmIr.OP_I64_REM_U, WasmTypes.I64, WasmTypes.I64, WasmTypes.I64);
				case 0x83: emitBin(WasmIr.OP_I64_AND, WasmTypes.I64, WasmTypes.I64, WasmTypes.I64);
				case 0x84: emitBin(WasmIr.OP_I64_OR, WasmTypes.I64, WasmTypes.I64, WasmTypes.I64);
				case 0x85: emitBin(WasmIr.OP_I64_XOR, WasmTypes.I64, WasmTypes.I64, WasmTypes.I64);
				case 0x86: emitBin(WasmIr.OP_I64_SHL, WasmTypes.I64, WasmTypes.I64, WasmTypes.I64);
				case 0x87: emitBin(WasmIr.OP_I64_SHR_S, WasmTypes.I64, WasmTypes.I64, WasmTypes.I64);
				case 0x88: emitBin(WasmIr.OP_I64_SHR_U, WasmTypes.I64, WasmTypes.I64, WasmTypes.I64);
				case 0x89: emitBin(WasmIr.OP_I64_ROTL, WasmTypes.I64, WasmTypes.I64, WasmTypes.I64);
				case 0x8A: emitBin(WasmIr.OP_I64_ROTR, WasmTypes.I64, WasmTypes.I64, WasmTypes.I64);

				// f32 ops
				case 0x8B: emitUn(WasmIr.OP_F32_ABS, WasmTypes.F32, WasmTypes.F32);
				case 0x8C: emitUn(WasmIr.OP_F32_NEG, WasmTypes.F32, WasmTypes.F32);
				case 0x8D: emitUn(WasmIr.OP_F32_CEIL, WasmTypes.F32, WasmTypes.F32);
				case 0x8E: emitUn(WasmIr.OP_F32_FLOOR, WasmTypes.F32, WasmTypes.F32);
				case 0x8F: emitUn(WasmIr.OP_F32_TRUNC, WasmTypes.F32, WasmTypes.F32);
				case 0x90: emitUn(WasmIr.OP_F32_NEAREST, WasmTypes.F32, WasmTypes.F32);
				case 0x91: emitUn(WasmIr.OP_F32_SQRT, WasmTypes.F32, WasmTypes.F32);
				case 0x92: emitBin(WasmIr.OP_F32_ADD, WasmTypes.F32, WasmTypes.F32, WasmTypes.F32);
				case 0x93: emitBin(WasmIr.OP_F32_SUB, WasmTypes.F32, WasmTypes.F32, WasmTypes.F32);
				case 0x94: emitBin(WasmIr.OP_F32_MUL, WasmTypes.F32, WasmTypes.F32, WasmTypes.F32);
				case 0x95: emitBin(WasmIr.OP_F32_DIV, WasmTypes.F32, WasmTypes.F32, WasmTypes.F32);
				case 0x96: emitBin(WasmIr.OP_F32_MIN, WasmTypes.F32, WasmTypes.F32, WasmTypes.F32);
				case 0x97: emitBin(WasmIr.OP_F32_MAX, WasmTypes.F32, WasmTypes.F32, WasmTypes.F32);
				case 0x98: emitBin(WasmIr.OP_F32_COPYSIGN, WasmTypes.F32, WasmTypes.F32, WasmTypes.F32);

				// f64 ops
				case 0x99: emitUn(WasmIr.OP_F64_ABS, WasmTypes.F64, WasmTypes.F64);
				case 0x9A: emitUn(WasmIr.OP_F64_NEG, WasmTypes.F64, WasmTypes.F64);
				case 0x9B: emitUn(WasmIr.OP_F64_CEIL, WasmTypes.F64, WasmTypes.F64);
				case 0x9C: emitUn(WasmIr.OP_F64_FLOOR, WasmTypes.F64, WasmTypes.F64);
				case 0x9D: emitUn(WasmIr.OP_F64_TRUNC, WasmTypes.F64, WasmTypes.F64);
				case 0x9E: emitUn(WasmIr.OP_F64_NEAREST, WasmTypes.F64, WasmTypes.F64);
				case 0x9F: emitUn(WasmIr.OP_F64_SQRT, WasmTypes.F64, WasmTypes.F64);
				case 0xA0: emitBin(WasmIr.OP_F64_ADD, WasmTypes.F64, WasmTypes.F64, WasmTypes.F64);
				case 0xA1: emitBin(WasmIr.OP_F64_SUB, WasmTypes.F64, WasmTypes.F64, WasmTypes.F64);
				case 0xA2: emitBin(WasmIr.OP_F64_MUL, WasmTypes.F64, WasmTypes.F64, WasmTypes.F64);
				case 0xA3: emitBin(WasmIr.OP_F64_DIV, WasmTypes.F64, WasmTypes.F64, WasmTypes.F64);
				case 0xA4: emitBin(WasmIr.OP_F64_MIN, WasmTypes.F64, WasmTypes.F64, WasmTypes.F64);
				case 0xA5: emitBin(WasmIr.OP_F64_MAX, WasmTypes.F64, WasmTypes.F64, WasmTypes.F64);
				case 0xA6: emitBin(WasmIr.OP_F64_COPYSIGN, WasmTypes.F64, WasmTypes.F64, WasmTypes.F64);

				// Conversions & reinterprets
				case 0xA7: emitUn(WasmIr.OP_I32_WRAP_I64, WasmTypes.I64, WasmTypes.I32);
				case 0xA8: emitUn(WasmIr.OP_I32_TRUNC_F32_S, WasmTypes.F32, WasmTypes.I32);
				case 0xA9: emitUn(WasmIr.OP_I32_TRUNC_F32_U, WasmTypes.F32, WasmTypes.I32);
				case 0xAA: emitUn(WasmIr.OP_I32_TRUNC_F64_S, WasmTypes.F64, WasmTypes.I32);
				case 0xAB: emitUn(WasmIr.OP_I32_TRUNC_F64_U, WasmTypes.F64, WasmTypes.I32);
				case 0xAC: emitUn(WasmIr.OP_I64_EXTEND_I32_S, WasmTypes.I32, WasmTypes.I64);
				case 0xAD: emitUn(WasmIr.OP_I64_EXTEND_I32_U, WasmTypes.I32, WasmTypes.I64);
				case 0xAE: emitUn(WasmIr.OP_I64_TRUNC_F32_S, WasmTypes.F32, WasmTypes.I64);
				case 0xAF: emitUn(WasmIr.OP_I64_TRUNC_F32_U, WasmTypes.F32, WasmTypes.I64);
				case 0xB0: emitUn(WasmIr.OP_I64_TRUNC_F64_S, WasmTypes.F64, WasmTypes.I64);
				case 0xB1: emitUn(WasmIr.OP_I64_TRUNC_F64_U, WasmTypes.F64, WasmTypes.I64);
				case 0xB2: emitUn(WasmIr.OP_F32_CONVERT_I32_S, WasmTypes.I32, WasmTypes.F32);
				case 0xB3: emitUn(WasmIr.OP_F32_CONVERT_I32_U, WasmTypes.I32, WasmTypes.F32);
				case 0xB4: emitUn(WasmIr.OP_F32_CONVERT_I64_S, WasmTypes.I64, WasmTypes.F32);
				case 0xB5: emitUn(WasmIr.OP_F32_CONVERT_I64_U, WasmTypes.I64, WasmTypes.F32);
				case 0xB6: emitUn(WasmIr.OP_F32_DEMOTE_F64, WasmTypes.F64, WasmTypes.F32);
				case 0xB7: emitUn(WasmIr.OP_F64_CONVERT_I32_S, WasmTypes.I32, WasmTypes.F64);
				case 0xB8: emitUn(WasmIr.OP_F64_CONVERT_I32_U, WasmTypes.I32, WasmTypes.F64);
				case 0xB9: emitUn(WasmIr.OP_F64_CONVERT_I64_S, WasmTypes.I64, WasmTypes.F64);
				case 0xBA: emitUn(WasmIr.OP_F64_CONVERT_I64_U, WasmTypes.I64, WasmTypes.F64);
				case 0xBB: emitUn(WasmIr.OP_F64_PROMOTE_F32, WasmTypes.F32, WasmTypes.F64);
				case 0xBC: emitUn(WasmIr.OP_I32_REINTERPRET_F32, WasmTypes.F32, WasmTypes.I32);
				case 0xBD: emitUn(WasmIr.OP_I64_REINTERPRET_F64, WasmTypes.F64, WasmTypes.I64);
				case 0xBE: emitUn(WasmIr.OP_F32_REINTERPRET_I32, WasmTypes.I32, WasmTypes.F32);
				case 0xBF: emitUn(WasmIr.OP_F64_REINTERPRET_I64, WasmTypes.I64, WasmTypes.F64);

				// Sign-extension ops
				case 0xC0: emitUn(WasmIr.OP_I32_EXTEND8_S, WasmTypes.I32, WasmTypes.I32);
				case 0xC1: emitUn(WasmIr.OP_I32_EXTEND16_S, WasmTypes.I32, WasmTypes.I32);
				case 0xC2: emitUn(WasmIr.OP_I64_EXTEND8_S, WasmTypes.I64, WasmTypes.I64);
				case 0xC3: emitUn(WasmIr.OP_I64_EXTEND16_S, WasmTypes.I64, WasmTypes.I64);
				case 0xC4: emitUn(WasmIr.OP_I64_EXTEND32_S, WasmTypes.I64, WasmTypes.I64);

				// Reference ops
				case 0xD0: // ref.null
					hasRefs = true;
					var rt = d.readHeapType();
					var dst = pushVal(rt);
					if (!topFrame().unreachable) emit(WasmIr.OP_REF_NULL, dst, rt, 0);
				case 0xD1: // ref.is_null
					hasRefs = true;
					var sa = curSlot() - 1;
					popRef();
					var dst = pushVal(WasmTypes.I32);
					if (!topFrame().unreachable) emit(WasmIr.OP_REF_IS_NULL, dst, sa, 0);
				case 0xD2: // ref.func
					hasRefs = true;
					var fidx = d.readU32();
					if (fidx < 0 || fidx >= mod.totalFuncs()) d.fail("unknown function in ref.func");
					if (constant) mod.funcRefDeclared.set(fidx, true);
					if (!mod.funcRefDeclared.exists(fidx)) d.fail("undeclared function reference");
					var dst = pushVal(mod.funcTypeOf(fidx).ref());
					if (!topFrame().unreachable) emit(WasmIr.OP_REF_FUNC, dst, fidx, 0);

				case 0xD3: // ref.eq
					emitRef(WasmTypes.REF_EQ, [WasmTypes.EQREF, WasmTypes.EQREF], WasmTypes.I32);
				case 0xD4: // ref.as_non_null
					var t = popRef();
					emitRef(WasmTypes.REF_AS_NON_NULL, [], t == -1 ? t : t | WasmTypes.NONNULL);
					if (t == -1) pushVal(t);
				case 0xD5: // br_on_null
					var target = label(d.readU32()), t = popRef();
					branchIf(target, testRef(curSlot(), -1, false));
					pushVal(t == -1 ? t : t | WasmTypes.NONNULL);
				case 0xD6: // br_on_non_null
					var target = label(d.readU32()), t = popRef(), cond = testRef(curSlot(), -1, true);
					if (labelTypes(target).length == 0) d.fail("type mismatch in br_on_non_null");
					pushVal(t == -1 ? t : t | WasmTypes.NONNULL);
					branchIf(target, cond);
					popVal();

				// 0xFB prefix: structs, arrays, i31, casts
				case 0xFB:
					var sub = d.readU32();
					if (constant && !(sub < 2 || sub > 5 && sub < 9 || sub > 25 && sub < 29)) d.fail("constant expression required");
					switch sub {
						case 0 | 1: // struct.new, new_default
							var t = readDef(WasmTypes.STRUCTURE);
							if (sub == 1) for (f in t.fields) if (f & WasmTypes.NONNULL != 0) d.fail("field type is not defaultable");
							for (f in t.fields) if (f == WasmTypes.V128) hasSimd = true;
							emitRef(sub, sub == 1 ? [] : t.fields.map(unpacked), t.ref(), 0, t.id);
						case 2 | 3 | 4: // struct.get
							var t = readDef(WasmTypes.STRUCTURE), i = readField(t);
							checkGet(t.fields[i], sub != 2);
							emitRef(sub, [t.ref() & ~WasmTypes.NONNULL], unpacked(t.fields[i]), i);
						case 5: // struct.set
							var t = readDef(WasmTypes.STRUCTURE), i = readField(t);
							if (!t.muts[i]) d.fail("field is immutable");
							emitRef(sub, [t.ref() & ~WasmTypes.NONNULL, unpacked(t.fields[i])], -1, i);
						case 20 | 21 | 22 | 23: // ref.test, ref.cast
							var t = d.readHeapType() | (sub & 1 == 0 ? WasmTypes.NONNULL : 0);
							emitRef(sub & ~1, [WasmGc.top(t)], sub < 22 ? WasmTypes.I32 : t, 0, t);
						case 24 | 25: // br_on_cast, br_on_cast_fail
							var flags = d.readU8(), target = label(d.readU32());
							if (flags > 3) d.fail("malformed br_on_cast flags");
							var from = d.readHeapType() | (flags & 1 == 0 ? WasmTypes.NONNULL : 0);
							var to = d.readHeapType() | (flags & 2 == 0 ? WasmTypes.NONNULL : 0);
							if (!WasmGc.matches(to, from)) d.fail("type mismatch in br_on_cast");
							if (labelTypes(target).length == 0) d.fail("type mismatch in br_on_cast");
							popExpect(from);
							hasRefs = true;
							var rest = to & WasmTypes.NONNULL == 0 ? from | WasmTypes.NONNULL : from;
							var cond = testRef(curSlot(), to, sub == 25);
							pushVal(sub == 24 ? to : rest);
							branchIf(target, cond);
							popVal();
							pushVal(sub == 24 ? rest : to);
						case 15: // array.len
							emitRef(sub, [WasmTypes.ARRAYREF], WasmTypes.I32);
						case 26 | 27: // any.convert_extern, extern.convert_any
							var t = popRef(), from = sub == 26 ? WasmTypes.EXTERNREF : WasmTypes.ANYREF;
							if (t != -1 && WasmGc.top(t) != from) d.fail("type mismatch in extern conversion");
							emitRef(sub, [], (sub == 26 ? WasmTypes.ANYREF : WasmTypes.EXTERNREF) | (t == -1 ? WasmTypes.NONNULL : t & WasmTypes.NONNULL));
						case 28: // ref.i31
							emitRef(sub, [WasmTypes.I32], WasmTypes.I31 | WasmTypes.NONNULL);
						case 29 | 30: // i31.get
							emitRef(sub, [WasmTypes.I31], WasmTypes.I32);
						case 6 | 7 | 8 | 9 | 10 | 11 | 12 | 13 | 14 | 16 | 17 | 18 | 19:
							var t = readDef(WasmTypes.ARRAY), f = t.fields[0], v = unpacked(f);
							var ref = t.ref() & ~WasmTypes.NONNULL, i32 = WasmTypes.I32;
							if (f == WasmTypes.V128) hasSimd = true;
							if ((sub == 14 || sub > 15) && !t.muts[0]) d.fail("array is immutable");
							// (the data and element segments')
							function segment():Int {
								var x = d.readU32(), data = sub == 9 || sub == 18;
								if (x < 0 || x >= (data ? mod.dataCount : mod.elems.length)) d.fail("unknown segment");
								if (data ? WasmTypes.isRefType(f) : !WasmGc.matches(mod.elems[x].elemType, f)) d.fail("array segment type mismatch");
								return x;
							}
							switch sub {
								case 6: emitRef(sub, [v, i32], t.ref(), 0, t.id);
								case 7:
									if (f & WasmTypes.NONNULL != 0) d.fail("array type is not defaultable");
									emitRef(sub, [i32], t.ref(), 0, t.id);
								case 8:
									var n = d.readU32();
									if (n < 0 || n > 10000) d.fail("array.new_fixed is too long");
									emitRef(sub, [for (_ in 0...n) v], t.ref(), n, t.id);
								case 9 | 10: emitRef(sub, [i32, i32], t.ref(), segment(), t.id);
								case 11 | 12 | 13:
									checkGet(f, sub != 11);
									emitRef(sub, [ref, i32], v);
								case 14: emitRef(sub, [ref, i32, v], -1);
								case 16: emitRef(sub, [ref, i32, v, i32], -1);
								case 17:
									var from = readDef(WasmTypes.ARRAY);
									if (f != from.fields[0] && !WasmGc.matches(from.fields[0], f)) d.fail("array types do not match");
									emitRef(sub, [ref, i32, from.ref() & ~WasmTypes.NONNULL, i32, i32], -1);
								case _: emitRef(sub, [ref, i32, i32, i32], -1, segment());
							}
						case _:
							d.fail("unknown 0xFB sub-opcode: " + sub);
					}

				// 0xFC prefix: saturating truncs + bulk memory + table ops
				case 0xFC:
					var sub = d.readU32();
					switch sub {
						case 0: emitUn(WasmIr.OP_I32_TRUNC_SAT_F32_S, WasmTypes.F32, WasmTypes.I32);
						case 1: emitUn(WasmIr.OP_I32_TRUNC_SAT_F32_U, WasmTypes.F32, WasmTypes.I32);
						case 2: emitUn(WasmIr.OP_I32_TRUNC_SAT_F64_S, WasmTypes.F64, WasmTypes.I32);
						case 3: emitUn(WasmIr.OP_I32_TRUNC_SAT_F64_U, WasmTypes.F64, WasmTypes.I32);
						case 4: emitUn(WasmIr.OP_I64_TRUNC_SAT_F32_S, WasmTypes.F32, WasmTypes.I64);
						case 5: emitUn(WasmIr.OP_I64_TRUNC_SAT_F32_U, WasmTypes.F32, WasmTypes.I64);
						case 6: emitUn(WasmIr.OP_I64_TRUNC_SAT_F64_S, WasmTypes.F64, WasmTypes.I64);
						case 7: emitUn(WasmIr.OP_I64_TRUNC_SAT_F64_U, WasmTypes.F64, WasmTypes.I64);
						case 8: // memory.init
							hasMemGrow = true;
							var dataIdx = d.readU32();
							var memIdx = d.readU32();
							if (memIdx < 0 || memIdx >= mod.totalMems()) d.fail("unknown memory " + memIdx);
							if (mod.dataCount < 0 || dataIdx < 0 || dataIdx >= mod.dataCount) d.fail("unknown data segment");
							var sn = curSlot() - 1; popExpect(WasmTypes.I32);
							var ss = curSlot() - 1; popExpect(WasmTypes.I32);
							var sd = curSlot() - 1; popExpect(memAddrType(memIdx));
							if (!topFrame().unreachable) emit(WasmIr.OP_MEM_INIT, (memIdx << 16) | (dataIdx & 0xFFFF), (sd << 16) | (ss & 0xFFFF), sn);
						case 9: // data.drop
							hasMemGrow = true;
							var dataIdx = d.readU32();
							if (mod.dataCount < 0 || dataIdx < 0 || dataIdx >= mod.dataCount) d.fail("unknown data segment");
							if (!topFrame().unreachable) emit(WasmIr.OP_DATA_DROP, 0, dataIdx, 0);
						case 10: // memory.copy
							hasMemGrow = true;
							var dstMem = d.readU32();
							var srcMem = d.readU32();
							if (dstMem < 0 || dstMem >= mod.totalMems() || srcMem < 0 || srcMem >= mod.totalMems()) d.fail("unknown memory");
							var dt = memAddrType(dstMem);
							var st = memAddrType(srcMem);
							var nt = (dt == WasmTypes.I64 && st == WasmTypes.I64) ? WasmTypes.I64 : WasmTypes.I32;
							var sn = curSlot() - 1; popExpect(nt);
							var ss = curSlot() - 1; popExpect(st);
							var sd = curSlot() - 1; popExpect(dt);
							if (!topFrame().unreachable) emit(WasmIr.OP_MEM_COPY, (dstMem << 16) | (srcMem & 0xFFFF), (sd << 16) | (ss & 0xFFFF), sn);
						case 11: // memory.fill
							hasMemGrow = true;
							var memIdx = d.readU32();
							if (memIdx < 0 || memIdx >= mod.totalMems()) d.fail("unknown memory " + memIdx);
							var mt = memAddrType(memIdx);
							var sn = curSlot() - 1; popExpect(mt);
							var sv = curSlot() - 1; popExpect(WasmTypes.I32);
							var sd = curSlot() - 1; popExpect(mt);
							if (!topFrame().unreachable) emit(WasmIr.OP_MEM_FILL, memIdx, (sd << 16) | (sv & 0xFFFF), sn);
						case 12: // table.init
							hasRefs = true;
							var elemIdx = d.readU32();
							var tblIdx = d.readU32();
							var tt = mod.tableTypeOf(tblIdx);
							if (tt == null || elemIdx < 0 || elemIdx >= mod.elems.length || !WasmGc.matches(mod.elems[elemIdx].elemType, tt.elemType)) {
								d.fail("invalid table.init");
							}
							var sn = curSlot() - 1; popExpect(WasmTypes.I32);
							var ss = curSlot() - 1; popExpect(WasmTypes.I32);
							var sd = curSlot() - 1; popExpect(tableAddrType(tblIdx));
							if (!topFrame().unreachable) emit(WasmIr.OP_TABLE_INIT, (tblIdx << 16) | (elemIdx & 0xFFFF), (sd << 16) | (ss & 0xFFFF), sn);
						case 13: // elem.drop
							hasRefs = true;
							var elemIdx = d.readU32();
							if (elemIdx < 0 || elemIdx >= mod.elems.length) d.fail("unknown elem segment");
							if (!topFrame().unreachable) emit(WasmIr.OP_ELEM_DROP, 0, elemIdx, 0);
						case 14: // table.copy
							hasRefs = true;
							var dstTbl = d.readU32();
							var srcTbl = d.readU32();
							var td = mod.tableTypeOf(dstTbl);
							var ts = mod.tableTypeOf(srcTbl);
							if (td == null || ts == null || !WasmGc.matches(ts.elemType, td.elemType)) d.fail("invalid table.copy");
							var dt = tableAddrType(dstTbl);
							var st = tableAddrType(srcTbl);
							var nt = (dt == WasmTypes.I64 && st == WasmTypes.I64) ? WasmTypes.I64 : WasmTypes.I32;
							var sn = curSlot() - 1; popExpect(nt);
							var ss = curSlot() - 1; popExpect(st);
							var sd = curSlot() - 1; popExpect(dt);
							if (!topFrame().unreachable) emit(WasmIr.OP_TABLE_COPY, (dstTbl << 16) | (srcTbl & 0xFFFF), (sd << 16) | (ss & 0xFFFF), sn);
						case 15: // table.grow
							hasRefs = true;
							var tblIdx = d.readU32();
							var tt = mod.tableTypeOf(tblIdx);
							if (tt == null) d.fail("unknown table");
							var ta = tableAddrType(tblIdx);
							var sDelta = curSlot() - 1; popExpect(ta);
							var sVal = curSlot() - 1; popExpect(tt.elemType);
							var dst = pushVal(ta);
							if (!topFrame().unreachable) emit(WasmIr.OP_TABLE_GROW, dst, (sVal << 16) | (sDelta & 0xFFFF), tblIdx);
						case 16: // table.size
							hasRefs = true;
							var tblIdx = d.readU32();
							if (mod.tableTypeOf(tblIdx) == null) d.fail("unknown table");
							var dst = pushVal(tableAddrType(tblIdx));
							if (!topFrame().unreachable) emit(WasmIr.OP_TABLE_SIZE, dst, tblIdx, 0);
						case 17: // table.fill
							hasRefs = true;
							var tblIdx = d.readU32();
							var tt = mod.tableTypeOf(tblIdx);
							if (tt == null) d.fail("unknown table");
							var ta = tableAddrType(tblIdx);
							var sn = curSlot() - 1; popExpect(ta);
							var sVal = curSlot() - 1; popExpect(tt.elemType);
							var si = curSlot() - 1; popExpect(ta);
							if (!topFrame().unreachable) emit(WasmIr.OP_TABLE_FILL, tblIdx, (si << 16) | (sVal & 0xFFFF), sn);
						case _:
							d.fail("unknown 0xFC sub-opcode: " + sub);
					}
				// 0xFD prefix: Wasm 2.0 128-bit SIMD
				case 0xFD:
					hasSimd = true;
					var sub = d.readU32();
					if (constant && sub != 12) d.fail("constant expression required");
					switch sub {
						// v128.load* (0..10, 92, 93)
						case 0 | 1 | 2 | 3 | 4 | 5 | 6 | 7 | 8 | 9 | 10 | 92 | 93:
							var natAlign = switch sub {
								case 0: 4;
								case 1 | 2 | 3 | 4 | 5 | 6 | 10 | 93: 3;
								case 7: 0;
								case 8: 1;
								default: 2; // 9, 92
							};
							var midx = readMemArg(natAlign);
							var sa = curSlot() - 1;
							popExpect(memAddrType(memIdxs[midx]));
							var dst = pushVal(WasmTypes.V128);
							if (!topFrame().unreachable) emit(WasmIr.OP_SIMD_MEM, dst, (sa << 16) | (midx & 0xFFFF), sub << 8);
						// v128.store (11)
						case 11:
							var midx = readMemArg(4);
							var sv = curSlot() - 1; popExpect(WasmTypes.V128);
							var sa = curSlot() - 1; popExpect(memAddrType(memIdxs[midx]));
							if (!topFrame().unreachable) emit(WasmIr.OP_SIMD_MEM, sv, (sa << 16) | (midx & 0xFFFF), sub << 8);
						// v128.load*_lane (84..87)
						case 84 | 85 | 86 | 87:
							var natAlign = sub - 84;
							var maxLane = 16 >> natAlign;
							var midx = readMemArg(natAlign);
							var lane = d.readU8();
							if (lane >= maxLane) d.fail("invalid SIMD lane index");
							var sv = curSlot() - 1; popExpect(WasmTypes.V128);
							var sa = curSlot() - 1; popExpect(memAddrType(memIdxs[midx]));
							var dst = pushVal(WasmTypes.V128);
							if (!topFrame().unreachable) emit(WasmIr.OP_SIMD_MEM, (dst << 16) | (sv & 0xFFFF), (sa << 16) | (midx & 0xFFFF), (sub << 8) | lane);
						// v128.store*_lane (88..91)
						case 88 | 89 | 90 | 91:
							var natAlign = sub - 88;
							var maxLane = 16 >> natAlign;
							var midx = readMemArg(natAlign);
							var lane = d.readU8();
							if (lane >= maxLane) d.fail("invalid SIMD lane index");
							var sv = curSlot() - 1; popExpect(WasmTypes.V128);
							var sa = curSlot() - 1; popExpect(memAddrType(memIdxs[midx]));
							if (!topFrame().unreachable) emit(WasmIr.OP_SIMD_MEM, sv, (sa << 16) | (midx & 0xFFFF), (sub << 8) | lane);
						// v128.const (12)
						case 12:
							if (d.pos + 16 > endPos) d.fail("unexpected end of v128.const");
							var w0 = d.bytes.getInt32(d.pos);
							var w1 = d.bytes.getInt32(d.pos + 4);
							var w2 = d.bytes.getInt32(d.pos + 8);
							var w3 = d.bytes.getInt32(d.pos + 12);
							d.pos += 16;
							var dst = pushVal(WasmTypes.V128);
							if (!topFrame().unreachable) {
								var ci = v128Consts.length >> 1;
								v128Consts.push(WasmExec.makeI64(w1, w0));
								v128Consts.push(WasmExec.makeI64(w3, w2));
								emit(WasmIr.OP_V128_CONST, dst, ci, 0);
							}
						// i8x16.shuffle (13)
						case 13:
							if (d.pos + 16 > endPos) d.fail("unexpected end of i8x16.shuffle");
							for (k in 0...16) if (d.bytes.get(d.pos + k) >= 32) d.fail("invalid lane index in i8x16.shuffle");
							var w0 = d.bytes.getInt32(d.pos);
							var w1 = d.bytes.getInt32(d.pos + 4);
							var w2 = d.bytes.getInt32(d.pos + 8);
							var w3 = d.bytes.getInt32(d.pos + 12);
							d.pos += 16;
							var sb = curSlot() - 1; popExpect(WasmTypes.V128);
							var sa = curSlot() - 1; popExpect(WasmTypes.V128);
							var dst = pushVal(WasmTypes.V128);
							if (!topFrame().unreachable) {
								var ci = v128Consts.length >> 1;
								v128Consts.push(WasmExec.makeI64(w1, w0));
								v128Consts.push(WasmExec.makeI64(w3, w2));
								emit(WasmIr.OP_SIMD_TERN, dst, (sa << 16) | (sb & 0xFFFF), (13 << 16) | (ci & 0xFFFF));
							}
						// v128.bitselect (82) + relaxed-simd ternary (261..268, 275)
						case 82 | 261 | 262 | 263 | 264 | 265 | 266 | 267 | 268 | 275:
							var sc = curSlot() - 1; popExpect(WasmTypes.V128);
							var sb = curSlot() - 1; popExpect(WasmTypes.V128);
							var sa = curSlot() - 1; popExpect(WasmTypes.V128);
							var dst = pushVal(WasmTypes.V128);
							if (!topFrame().unreachable) emit(WasmIr.OP_SIMD_TERN, dst, (sa << 16) | (sb & 0xFFFF), (sub << 16) | (sc & 0xFFFF));
						// Splats (15..20)
						case 15 | 16 | 17 | 18 | 19 | 20:
							var inT = switch sub {
								case 18: WasmTypes.I64;
								case 19: WasmTypes.F32;
								case 20: WasmTypes.F64;
								default: WasmTypes.I32;
							};
							var sa = curSlot() - 1; popExpect(inT);
							var dst = pushVal(WasmTypes.V128);
							if (!topFrame().unreachable) emit(WasmIr.OP_SIMD_UN, dst, sa, sub);
						// Extract lane (21, 22, 24, 25, 27, 29, 31, 33)
						case 21 | 22 | 24 | 25 | 27 | 29 | 31 | 33:
							var maxLane = switch sub {
								case 21 | 22: 16;
								case 24 | 25: 8;
								case 27 | 31: 4;
								default: 2;
							};
							var outT = switch sub {
								case 29: WasmTypes.I64;
								case 31: WasmTypes.F32;
								case 33: WasmTypes.F64;
								default: WasmTypes.I32;
							};
							var lane = d.readU8();
							if (lane >= maxLane) d.fail("invalid SIMD lane index");
							var sa = curSlot() - 1; popExpect(WasmTypes.V128);
							var dst = pushVal(outT);
							if (!topFrame().unreachable) emit(WasmIr.OP_SIMD_LANE, dst, sa << 16, (sub << 8) | lane);
						// Replace lane (23, 26, 28, 30, 32, 34)
						case 23 | 26 | 28 | 30 | 32 | 34:
							var maxLane = switch sub {
								case 23: 16;
								case 26: 8;
								case 28 | 32: 4;
								default: 2;
							};
							var inT = switch sub {
								case 30: WasmTypes.I64;
								case 32: WasmTypes.F32;
								case 34: WasmTypes.F64;
								default: WasmTypes.I32;
							};
							var lane = d.readU8();
							if (lane >= maxLane) d.fail("invalid SIMD lane index");
							var sb = curSlot() - 1; popExpect(inT);
							var sa = curSlot() - 1; popExpect(WasmTypes.V128);
							var dst = pushVal(WasmTypes.V128);
							if (!topFrame().unreachable) emit(WasmIr.OP_SIMD_LANE, dst, (sa << 16) | (sb & 0xFFFF), (sub << 8) | lane);
						// Unary v128 -> i32 (any_true, all_true, bitmask)
						case 83 | 99 | 100 | 131 | 132 | 163 | 164 | 195 | 196:
							var sa = curSlot() - 1; popExpect(WasmTypes.V128);
							var dst = pushVal(WasmTypes.I32);
							if (!topFrame().unreachable) emit(WasmIr.OP_SIMD_UN, dst, sa, sub);
						// Unary v128 -> v128 (+ relaxed-simd truncs 257..260)
						case 77 | 94 | 95 | 96 | 97 | 98 | 103 | 104 | 105 | 106 | 116 | 117 | 122 | 124 | 125 | 126 | 127 | 128 | 129 | 135 | 136 | 137 | 138 | 148 | 160 | 161 | 167 | 168 | 169 | 170 | 192 | 193 | 199 | 200 | 201 | 202 | 224 | 225 | 227 | 236 | 237 | 239 | 248 | 249 | 250 | 251 | 252 | 253 | 254 | 255 | 257 | 258 | 259 | 260:
							var sa = curSlot() - 1; popExpect(WasmTypes.V128);
							var dst = pushVal(WasmTypes.V128);
							if (!topFrame().unreachable) emit(WasmIr.OP_SIMD_UN, dst, sa, sub);
						// Shifts (v128, i32 -> v128)
						case 107 | 108 | 109 | 139 | 140 | 141 | 171 | 172 | 173 | 203 | 204 | 205:
							var sb = curSlot() - 1; popExpect(WasmTypes.I32);
							var sa = curSlot() - 1; popExpect(WasmTypes.V128);
							var dst = pushVal(WasmTypes.V128);
							if (!topFrame().unreachable) emit(WasmIr.OP_SIMD_BIN, dst, (sa << 16) | (sb & 0xFFFF), sub);
						// Binary (v128, v128 -> v128) (+ relaxed-simd 256, 269..274)
						case 14 | 35 | 36 | 37 | 38 | 39 | 40 | 41 | 42 | 43 | 44 | 45 | 46 | 47 | 48 | 49 | 50 | 51 | 52 | 53 | 54 | 55 | 56 | 57 | 58 | 59 | 60 | 61 | 62 | 63 | 64 | 65 | 66 | 67 | 68 | 69 | 70 | 71 | 72 | 73 | 74 | 75 | 76 | 78 | 79 | 80 | 81 | 101 | 102 | 110 | 111 | 112 | 113 | 114 | 115 | 118 | 119 | 120 | 121 | 123 | 130 | 133 | 134 | 142 | 143 | 144 | 145 | 146 | 147 | 149 | 150 | 151 | 152 | 153 | 155 | 156 | 157 | 158 | 159 | 174 | 177 | 181 | 182 | 183 | 184 | 185 | 186 | 188 | 189 | 190 | 191 | 206 | 209 | 213 | 214 | 215 | 216 | 217 | 218 | 219 | 220 | 221 | 222 | 223 | 228 | 229 | 230 | 231 | 232 | 233 | 234 | 235 | 240 | 241 | 242 | 243 | 244 | 245 | 246 | 247 | 256 | 269 | 270 | 271 | 272 | 273 | 274:
							var sb = curSlot() - 1; popExpect(WasmTypes.V128);
							var sa = curSlot() - 1; popExpect(WasmTypes.V128);
							var dst = pushVal(WasmTypes.V128);
							if (!topFrame().unreachable) emit(WasmIr.OP_SIMD_BIN, dst, (sa << 16) | (sb & 0xFFFF), sub);
						case _:
							d.fail("unknown 0xFD sub-opcode: " + sub);
					}
				case _:
					d.fail("illegal opcode: 0x" + StringTools.hex(op, 2));
			}
		}

		if (ctrlStack.length != 0) d.fail("unexpected end of function body");

		var codeVec = Vector.fromArrayCopy(code);
		var i64Vec = Vector.fromArrayCopy(i64Consts);
		var f64Vec = Vector.fromArrayCopy(f64Consts);
		var memVec = Vector.fromArrayCopy(memOffsets);
		var memIdxVec = Vector.fromArrayCopy(memIdxs);
		var v128Vec = Vector.fromArrayCopy(v128Consts);
		fn.ir = new WasmIr(codeVec, code.length >> 2, maxSlots, localCount, ft.results.length, i64Vec, f64Vec, memVec, memIdxVec, v128Vec, brTables, hasRefs,
			hasCalls, hasGlobals, hasMemGrow, hasSimd, tries);
		return d.pos - fn.bodyOff;
	}
}
