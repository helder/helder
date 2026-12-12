package helder.js.eval;

// The generic slow paths the interpreter and MirJit's bridge share: ops the interpreter hands off, and the
// helpers that read and write the split frame slots (Slots.refs/nums/tags) for them
import haxe.ds.Vector;
import helder.js.Builtins;
import helder.js.Frames;
import helder.js.Kind;
import helder.js.Lib;
import helder.js.Seed;
import helder.js.Shapes;
import helder.js.Sites;
import helder.js.Symbols.JsSymbol;
import helder.js.TypedArrays;
import helder.js.Values;
import helder.js.eval.Def;
import helder.js.eval.Op;
import helder.js.eval.Operators;
import helder.js.eval.Resolve.GlobalCache;
import helder.js.eval.Run;
import helder.js.eval.Slots;


#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
import hxmc.I64;
import hxmc.rt.Str;
import hxmc.rt.Types;
import hxmc.unsafe.LibC;
import hxmc.unsafe.Mem;
import hxmc.unsafe.Ptr;
import hxmc.unsafe.Struct;
import hxmc.unsafe.UInt8;
import helder.js.eval.jit.JitRt.*;
import helder.js.eval.jit.JitStats;

@:access(helder.js.eval.Run)
@:hxmc.unsafe(gc)
class SlowOps {
	// (the transitions keyed puts took: [shape, key, the shape after, -] by the key's hash and the shape's id)
	public static inline var ADDS = 4096;
	public static final adds = new Vector<Dynamic>(ADDS * 4);

	public static inline function boxSlot(f:Frame, relSlot:Int):Dynamic {
		var i = f.base + relSlot;
		if (Slots.tags[i]) return (Slots.nums[i] : Dynamic);
		var v:Dynamic = f.S[i];
		if (Std.isOfType(v, StrRope)) {
			var s = (cast v : StrRope).flatten();
			f.S[i] = s;
			return s;
		}
		return v;
	}

	public static inline function storeSlot(f:Frame, relSlot:Int, v:Dynamic):Void {
		var i = f.base + relSlot;
		if (Kind.number(v)) {
			Slots.tags[i] = true;
			Slots.nums[i] = Kind.float(v);
		} else {
			Slots.tags[i] = false;
			f.S[i] = v;
		}
	}

	public static inline function storeNum(f:Frame, relSlot:Int, n:Float):Void {
		var i = f.base + relSlot;
		Slots.tags[i] = true;
		Slots.nums[i] = n;
	}

	public static inline function storeNumAt(i:Int, n:Float):Void {
		Slots.tags[i] = true;
		Slots.nums[i] = n;
	}

	public static inline function storeRefAt(S:Refs, i:Int, v:Dynamic):Void {
		Slots.tags[i] = false;
		S[i] = v;
	}

	public static inline function storeSlotAt(S:Refs, i:Int, v:Dynamic):Void
		Run.storeVal(S, Slots.nums, Slots.tags, i, v);

	public static inline function storeRef(f:Frame, relSlot:Int, v:Dynamic):Void {
		var i = f.base + relSlot;
		Slots.tags[i] = false;
		f.S[i] = v;
	}

	public static inline function copySlotLocal(f:Frame, dst:Int, src:Int):Void {
		var di = f.base + dst, si = f.base + src;
		if (Slots.tags[si]) {
			Slots.tags[di] = true;
			Slots.nums[di] = Slots.nums[si];
		} else {
			Slots.tags[di] = false;
			f.S[di] = f.S[si];
		}
	}

	public static function hjGetArrayEl(f:Frame, objSlot:Int, keySlot:Int, dstSlot:Int, pc:Int):Void {
		JitStats.hit(JitStats.GET_ARRAY_EL);
		if (!getQuick(f.S, f.base, objSlot, keySlot, dstSlot)) getSlow(f, objSlot, keySlot, dstSlot, pc);
	}

	public static function getSlow(f:Frame, objSlot:Int, keySlot:Int, dstSlot:Int, pc:Int):Void {
		f.pc = pc;
		f.sp = f.base + dstSlot;
		var av:Dynamic = Lib.get(boxSlot(f, objSlot), boxSlot(f, keySlot));
		storeSlot(f, dstSlot, av);
	}

	// o[k] of what it reads without running code or throwing (a getter's is not): false where not
	public static function getQuick(S:Refs, base:Int, objSlot:Int, keySlot:Int, dstSlot:Int):Bool {
		var oi = base + objSlot, ki = base + keySlot;
		if (!Slots.tags[oi]) {
			var o:Dynamic = S[oi];
			if (Slots.tags[ki]) {
				// (the interpreter's: compiled code's stub has looked)
				if (Std.isOfType(o, JsArray)) {
					var a:JsArray = cast o, fi = Slots.nums[ki], idx = Std.int(fi);
					if (idx == fi && idx >= 0) {
						if (a.nums != null && idx < a.nums.length) {
							storeNumAt(base + dstSlot, a.nums[idx]);
							return true;
						}
						if (a.nums == null && idx < a.items.length) {
							var el:Dynamic = a.items[idx];
							// (a hole: the prototypes')
							if (!Lib.same(el, Lib.hole)) {
								storeSlotAt(S, base + dstSlot, el);
								return true;
							}
						}
						// (Array.prototype[1] = x is an element of its own)
						if (idx >= a.length && a.shape == Shapes.array && a.proto == Builtins.ArrayProto && (cast a.proto : JsArray).length == 0 && Run.jitCleanArrayProto()) {
							storeRefAt(S, base + dstSlot, Lib.undef());
							return true;
						}
					}
				} else if (Std.isOfType(o, Run.JsArguments)) {
					var a:Run.JsArguments = cast o, fi = Slots.nums[ki], idx = Std.int(fi);
					if (idx == fi && idx >= 0 && idx < a.count && a.shape == a.made) {
						storeSlotAt(S, base + dstSlot, a.getSlot(idx));
						return true;
					}
				} else if (Kind.string(o)) {
					var s:String = cast o, fi = Slots.nums[ki], idx = Std.int(fi);
					if (idx == fi && idx >= 0 && idx < s.length) {
						storeRefAt(S, base + dstSlot, s.charAt(idx));
						return true;
					}
				} else if (Std.isOfType(o, JsTypedArray)) {
					var ta:JsTypedArray = cast o;
					var fi = Slots.nums[ki];
					var idx = Std.int(fi);
					if (idx >= 0 && fi == idx && ta.kind < TypedArrays.BIGINT64) {
						var data = ta.buffer.data;
						var len = ta.count;
						if (data != null && len >= 0 && idx < len && ta.offset + len * TypedArrays.WIDTHS[ta.kind] <= data.length) {
							storeNumAt(base + dstSlot, TypedArrays.read(ta, idx));
							return true;
						}
					}
				} else if (Std.isOfType(o, JsObject)) {
					var obj:JsObject = cast o;
					var fi = Slots.nums[ki], idx = Std.int(fi);
					if (idx >= 0 && fi == idx && obj.bits & JsObject.PROXY == 0) {
						if (obj.form == Form.INDEXED) {
							if (idx < Indexed.length(obj)) {
								storeSlotAt(S, base + dstSlot, Indexed.item(obj, idx));
								return true;
							}
						} else if (obj.form == Form.PLAIN && idx < 1024) {
							var key = Lib.intKey(idx);
							var p:JsObject = obj;
							while (p != null && p.bits & JsObject.PROXY == 0) {
								var s = p.shape, slot = s.slotOf(key);
								if (slot >= 0) {
									var v:Dynamic = p.getSlot(slot);
									if (s.attrs[slot] & Attr.ACCESSOR != 0) return false;
									storeSlotAt(S, base + dstSlot, v);
									return true;
								}
								if (p.form != Form.PLAIN || s.layout != null) break;
								p = p.proto;
								if (p == null) {
									storeRefAt(S, base + dstSlot, Lib.undef());
									return true;
								}
							}
						}
					}
				}
			} else if (Std.isOfType(o, JsObject)) {
				var k:Dynamic = S[ki], key:String = Kind.string(k) ? k : Std.isOfType(k, JsSymbol) ? (k : JsSymbol).key : null;
				var p:JsObject = key == null ? null : cast o;
				while (p != null && p.bits & JsObject.PROXY == 0) {
					var s = p.shape, slot = s.slotOf(key);
					if (slot >= 0) {
						var v:Dynamic = p.getSlot(slot);
						if (s.attrs[slot] & Attr.ACCESSOR != 0) return false;
						storeSlotAt(S, base + dstSlot, v);
						return true;
					}
					// (an element, a host's property, a function's own: Lib's way)
					if (p.form != Form.PLAIN || s.layout != null) break;
					p = p.proto;
					if (p == null) {
						storeRefAt(S, base + dstSlot, Lib.undef());
						return true;
					}
				}
			}
		}
		return false;
	}

	public static function hjPutArrayEl(f:Frame, objSlot:Int, keySlot:Int, valSlot:Int, pc:Int):Void {
		JitStats.hit(JitStats.PUT_ARRAY_EL);
		if (!putQuick(f.S, f.base, objSlot, keySlot, valSlot)) putSlow(f, objSlot, keySlot, valSlot, pc);
	}

	public static function putSlow(f:Frame, objSlot:Int, keySlot:Int, valSlot:Int, pc:Int):Void {
		f.pc = pc;
		f.sp = f.base + (objSlot < f.c.code.localCount ? valSlot : objSlot);
		var ov:Dynamic = boxSlot(f, objSlot), kv:Dynamic = boxSlot(f, keySlot), vv:Dynamic = boxSlot(f, valSlot);
		if (f.c.code.strict) Lib.put(ov, kv, vv) else Run.jitSloppyPut(ov, kv, vv);
	}

	// o[k] = v that runs no code and throws nothing (a new key where nothing above takes it): false where not
	public static function putQuick(S:Refs, base:Int, objSlot:Int, keySlot:Int, valSlot:Int):Bool {
		var oi = base + objSlot, ki = base + keySlot, vi = base + valSlot;
		if (!Slots.tags[oi]) {
			var o:Dynamic = S[oi];
			if (Slots.tags[ki]) {
				if (Std.isOfType(o, JsArray)) {
					var a:JsArray = cast o;
					var fi = Slots.nums[ki];
					var idx = Std.int(fi);
					if (idx >= 0 && fi == idx && a.shape == Shapes.array && a.extensible) {
						if (a.nums != null) {
							if (Slots.tags[vi]) {
								var nv = Slots.nums[vi];
								if (idx < a.nums.length) {
									a.nums[idx] = nv;
									return true;
								}
								if (idx == a.nums.length && a.lengthWritable && a.proto == Builtins.ArrayProto && Run.jitCleanArrayProto()) {
									a.nums.push(nv);
									a.length = a.nums.length;
									return true;
								}
							} else if (idx == 0 && a.nums.length == 0 && a.length == 0 && a.lengthWritable && a.proto == Builtins.ArrayProto && Run.jitCleanArrayProto()) {
								a.items = [Run.boxAt(S, Slots.nums, Slots.tags, vi)];
								a.length = 1;
								return true;
							}
						} else {
							if (idx < a.items.length && (!Lib.same(a.items[idx], Lib.hole) || a.proto == Builtins.ArrayProto && Run.jitCleanArrayProto())) {
								a.items[idx] = Run.boxAt(S, Slots.nums, Slots.tags, vi);
								return true;
							}
							if (idx == a.items.length && a.lengthWritable && a.proto == Builtins.ArrayProto && Run.jitCleanArrayProto()) {
								a.items.push(Run.boxAt(S, Slots.nums, Slots.tags, vi));
								if (idx >= a.length) a.length = idx + 1;
								return true;
							}
						}
					}
				} else if (Slots.tags[vi] && Std.isOfType(o, JsTypedArray)) {
					var ta:JsTypedArray = cast o;
					var fi = Slots.nums[ki];
					var idx = Std.int(fi);
					if (idx >= 0 && fi == idx && ta.kind < TypedArrays.BIGINT64) {
						var data = ta.buffer.data;
						var len = ta.count;
						if (data != null && len >= 0 && idx < len && ta.offset + len * TypedArrays.WIDTHS[ta.kind] <= data.length) {
							TypedArrays.write(ta, idx, Slots.nums[vi]);
							return true;
						}
					}
				} else if (Std.isOfType(o, JsObject)) {
					var obj:JsObject = cast o;
					var fi = Slots.nums[ki], idx = Std.int(fi);
					if (idx >= 0 && fi == idx && idx < 1024 && obj.form == Form.PLAIN && obj.bits & (JsObject.PROXY | JsObject.LOCKED) == 0) {
						var key = Lib.intKey(idx);
						var s = obj.shape, slot = s.slotOf(key);
						if (slot >= 0) {
							if (s.attrs[slot] & (Attr.READONLY | Attr.ACCESSOR | Attr.FROZEN) == 0) {
								obj.setSlot(slot, Run.boxAt(S, Slots.nums, Slots.tags, vi));
								return true;
							}
						} else if (obj.extensible && s.layout == null) {
							var p = obj.proto;
							if (p == null || p == Builtins.ObjectProto && p.proto == null && p.shape.slotOf(key) < 0) {
								obj.add(key, Run.boxAt(S, Slots.nums, Slots.tags, vi), 0, Shapes.KEYED, true);
								return true;
							}
						}
					}
				}
			} else if (Std.isOfType(o, JsObject) && Kind.string(S[ki])) {
				var obj:JsObject = cast o;
				if (obj.form == Form.PLAIN && obj.bits & (JsObject.PROXY | JsObject.LOCKED) == 0) {
					var s = obj.shape;
					var slot = s.slotOf(cast S[ki]);
					if (slot >= 0) {
						if (s.attrs[slot] & (Attr.READONLY | Attr.ACCESSOR | Attr.FROZEN) == 0) {
							obj.setSlot(slot, Run.boxAt(S, Slots.nums, Slots.tags, vi));
							return true;
						}
					} else if (obj.extensible && s.layout == null) {
						// (a new one: none above it takes the write)
						var p = obj.proto;
						if (p == null || p == Builtins.ObjectProto && p.proto == null && p.shape.slotOf(cast S[ki]) < 0) {
							obj.add(cast S[ki], Run.boxAt(S, Slots.nums, Slots.tags, vi), 0, Shapes.KEYED, true);
							if (obj.shape.parent == s && !s.dict) added(s, cast S[ki], obj.shape);
							return true;
						}
					}
				}
			}
		}
		return false;
	}

	// (a transition a keyed put took, for stubPutArrayEl's next ones)
	public static function added(s:Shape, k:String, next:Shape):Void {
		var h = Str.strHash(k), i = ((h ^ (s.id * 31) ^ (h >>> 13)) & (ADDS - 1)) << 2;
		adds[i] = s;
		adds[i + 1] = k;
		adds[i + 2] = next;
	}

	public static function readsNewTarget(b:Code):Bool {
		var code = b.code, pc = 0;
		while (pc < code.length) {
			var op = code[pc];
			if (op == Op.special_object && code[pc + 1] == Special.NEW_TARGET) return true;
			pc += 1 + Op.SIZE[op];
		}
		return false;
	}

	public static function hjBinOp(f:Frame, op:Int, sa:Int, pc:Int):Void {
		JitStats.hit(JitStats.BINOP);
		f.pc = pc;
		f.sp = f.base + sa + 2;
		binop(f.S, f.base + sa, op, f.c.code.strict);
	}

	// (an operator of the two values at i made in the slots where it runs no code and throws nothing: false where not)
	public static function quietOp(op:Int, i:Int):Bool {
		if (!quietBinop(op, i)) return false;
		binop(Slots.refs, i, op, false);
		return true;
	}

	// (a value an operator converts without running code or throwing, a string's length, -1 another)
	public static function quietLength(i:Int):Int {
		if (Slots.tags[i]) return 32;
		var v:Dynamic = Slots.refs[i];
		return Kind.string(v) ? (v : String).length : Std.isOfType(v, StrRope) ? (v : StrRope).len
			: v == null || Kind.bool(v) || Kind.number(v) || Lib.same(v, Lib.undef()) ? 32 : -1;
	}

	// an operator of the two values at i that runs no code and throws nothing: === of any, others of primitives (a
	// string no longer than one may be)
	public static function quietBinop(op:Int, i:Int):Bool {
		if (op == Op.strict_eq || op == Op.strict_neq) return true;
		if (op == Op.instanceof_ || op == Op.in_ || op == Op.delete_) return false;
		var a = quietLength(i), b = quietLength(i + 1);
		return a >= 0 && b >= 0 && a + b < 1 << 28;
	}

	public static function binop(S:Refs, ia:Int, op:Int, strict:Bool):Void {
		var N = Slots.nums, T = Slots.tags, ib = ia + 1;
		switch op {
			case Op.add:
				var rv:Dynamic = StrRope.addSlots(S[ia], T[ia], N[ia], S[ib], T[ib], N[ib]);
				if (rv != null) {
					storeRefAt(S, ia, rv);
				} else {
					rv = Seed.add(Run.boxAt(S, N, T, ia), Run.boxAt(S, N, T, ib));
					storeSlotAt(S, ia, rv);
				}
			case Op.mod:
				if (T[ia] && T[ib]) {
					storeNumAt(ia, N[ia] % N[ib]);
				} else {
					var rv:Dynamic = Operators.binary(op, Run.boxAt(S, N, T, ia), Run.boxAt(S, N, T, ib));
					storeSlotAt(S, ia, rv);
				}
			case Op.sub | Op.mul | Op.div | Op.pow | Op.and | Op.or | Op.xor | Op.shl | Op.sar | Op.shr:
				// (a boolean as the number it is: `found | 0`)
				inline function plain(i:Int):Bool return T[i] || Kind.bool(S[i]);
				inline function num(i:Int):Float {
					if (T[i]) return N[i];
					var b:Bool = S[i];
					return b ? 1 : 0;
				}
				if (plain(ia) && plain(ib)) storeNumAt(ia, Operators.number(op, num(ia), num(ib)));
				else storeSlotAt(S, ia, Operators.binary(op, Run.boxAt(S, N, T, ia), Run.boxAt(S, N, T, ib)));
			case Op.lt:
				var r = T[ia] && T[ib] ? N[ia] < N[ib] : Lib.relation(Run.boxAt(S, N, T, ia), Run.boxAt(S, N, T, ib), "<");
				storeRefAt(S, ia, r);
			case Op.lte:
				var r = T[ia] && T[ib] ? N[ia] <= N[ib] : Lib.relation(Run.boxAt(S, N, T, ia), Run.boxAt(S, N, T, ib), "<=");
				storeRefAt(S, ia, r);
			case Op.gt:
				var r = T[ia] && T[ib] ? N[ia] > N[ib] : Lib.relation(Run.boxAt(S, N, T, ia), Run.boxAt(S, N, T, ib), ">");
				storeRefAt(S, ia, r);
			case Op.gte:
				var r = T[ia] && T[ib] ? N[ia] >= N[ib] : Lib.relation(Run.boxAt(S, N, T, ia), Run.boxAt(S, N, T, ib), ">=");
				storeRefAt(S, ia, r);
			case Op.eq:
				var r = T[ia] && T[ib] ? N[ia] == N[ib] : Seed.looseEq(Run.boxAt(S, N, T, ia), Run.boxAt(S, N, T, ib));
				storeRefAt(S, ia, r);
			case Op.neq:
				var r = T[ia] && T[ib] ? N[ia] != N[ib] : !Seed.looseEq(Run.boxAt(S, N, T, ia), Run.boxAt(S, N, T, ib));
				storeRefAt(S, ia, r);
			case Op.strict_eq:
				var r = T[ia] && T[ib] ? N[ia] == N[ib] : (T[ia] != T[ib] ? false : Seed.strictEq(Run.boxAt(S, N, T, ia), Run.boxAt(S, N, T, ib)));
				storeRefAt(S, ia, r);
			case Op.strict_neq:
				var r = T[ia] && T[ib] ? N[ia] != N[ib] : (T[ia] != T[ib] ? true : !Seed.strictEq(Run.boxAt(S, N, T, ia), Run.boxAt(S, N, T, ib)));
				storeRefAt(S, ia, r);
			case Op.instanceof_:
				storeRefAt(S, ia, Lib.instanceOf(Run.boxAt(S, N, T, ia), Run.boxAt(S, N, T, ib)));
			case Op.in_:
				var obj:Dynamic = Run.boxAt(S, N, T, ib);
				if (!Lib.isObject(obj)) Lib.error("TypeError", "Cannot use 'in' operator to search for '" + Seed.text(Run.boxAt(S, N, T, ia)) + "' in " + Seed.text(obj));
				storeRefAt(S, ia, Lib.has(obj, Lib.key(Run.boxAt(S, N, T, ia))));
			case Op.delete_:
				storeRefAt(S, ia, Run.jitDeleteProperty(Run.boxAt(S, N, T, ia), Run.boxAt(S, N, T, ib), strict));
			case _:
		}
	}

	public static function unop(S:Refs, is:Int, op:Int):Void {
		var N = Slots.nums, T = Slots.tags;
		switch op {
			case Op.neg | Op.plus | Op.inc | Op.dec | Op.not:
				var rv:Dynamic = Operators.unary(op, Run.boxAt(S, N, T, is));
				storeSlotAt(S, is, rv);
			case Op.post_inc | Op.post_dec:
				var v:Dynamic = Operators.toNumeric(Run.boxAt(S, N, T, is));
				storeSlotAt(S, is, v);
				var r2:Dynamic = Operators.unary(op == Op.post_inc ? Op.inc : Op.dec, v);
				storeSlotAt(S, is + 1, r2);
			case Op.lnot:
				var truth = if (T[is]) {
					var x = N[is];
					x != 0 && x == x;
				} else {
					var v:Dynamic = S[is];
					Std.isOfType(v, StrRope) ? (cast v : StrRope).len > 0 : Seed.truth(v);
				}
				storeRefAt(S, is, !truth);
			case Op.typeof_:
				storeRefAt(S, is, T[is] ? Seed.TYPEOF[Seed.NUMBER] : (Std.isOfType(S[is], StrRope) ? Seed.TYPEOF[Seed.STRING] : Seed.typeOf(S[is])));
			case Op.to_string:
				if (!T[is] && Std.isOfType(S[is], StrRope)) return;
				var v:Dynamic = Run.boxAt(S, N, T, is);
				if (Std.isOfType(v, helder.js.Symbols.JsSymbol)) Lib.error("TypeError", "Cannot convert a Symbol value to a string");
				storeRefAt(S, is, Seed.text(v));
			case Op.to_object:
				storeRefAt(S, is, Lib.toObject(Run.boxAt(S, N, T, is)));
			case Op.to_propkey:
				storeSlotAt(S, is, Run.jitPropKey(Run.boxAt(S, N, T, is)));
			case _:
		}
	}

	@:keep @:hxmc.export("sj_var_op")
	public static function hjVarOp(f:Frame, op:Int, arg:Int, slot:Int, pc:Int):Void {
		JitStats.hit(JitStats.VAR_OP);
		f.pc = pc;
		f.sp = f.base + slot;
		var b = f.c.code;
		switch op {
			case Op.get_var:
				var gv:Dynamic = Run.jitGlobalGet(b.consts[arg], false);
				storeSlot(f, slot, gv);
			case Op.get_var_undef:
				var gv:Dynamic = Run.jitGlobalGet(b.consts[arg], true);
				storeSlot(f, slot, gv);
			case Op.put_var:
				Run.jitGlobalPut(b.consts[arg], boxSlot(f, slot), b.strict);
			case Op.put_var_init:
				Run.jitGlobalPutInit(b.consts[arg], boxSlot(f, slot), b.strict);
			case Op.delete_var:
				storeRef(f, slot, Run.jitDeleteVar(b.consts[arg]));
			case Op.get_var_ref_check | Op.put_var_ref_check:
				Run.jitUninitializedRef(b, arg);
			case Op.inc_var_ref:
				var r = f.c.refs[arg];
				if (r.isNum) r.n = r.n + 1.0 else Run.slowIncRef(r);
			case Op.get_cell_check | Op.put_cell_check:
				Run.jitUninitialized(b, arg);
			case _:
		}
	}

	public static function misc(f:Frame, op:Int, a0:Int, a1:Int, slot:Int, pc:Int):Void {
		f.pc = pc;
		f.sp = f.base + slot;
		var b = f.c.code;
		switch op {
			case Op.object:
				storeRef(f, slot, new JsObject(Builtins.ObjectProto));
			case Op.fclosure:
				var fn = Run.jitClosure(b.consts[a0], f);
				if (a1 > 0) Run.jitSetName(fn, b.consts[a1 - 1]);
				storeRef(f, slot, fn);
			case Op.array_from:
				var n = a0;
				var base = f.base + slot;
				if (n == 0) {
					storeRef(f, slot, new JsArray(Builtins.ArrayProto, null, []));
				} else {
					var allNum = true;
					for (i in 0...n) if (!Slots.tags[base + i]) {
						allNum = false;
						break;
					}
					if (allNum) {
						var an = new Array<Float>();
						an.resize(n);
						for (i in 0...n) an[i] = Slots.nums[base + i];
						var arr = new JsArray(Builtins.ArrayProto, null, an);
						arr.length = n;
						storeRef(f, slot, arr);
					} else {
						var items = new Array<Dynamic>();
						items.resize(n);
						for (i in 0...n) items[i] = boxSlot(f, slot + i);
						var arr = new JsArray(Builtins.ArrayProto, items);
						arr.length = n;
						storeRef(f, slot, arr);
					}
				}
			case Op.define_array_el:
				Lib.defineOwn(boxSlot(f, slot - 2), Lib.key(boxSlot(f, slot - 1)), boxSlot(f, slot));
			case Op.append:
				var idx = Run.jitAppend(boxSlot(f, slot - 2), boxSlot(f, slot - 1), boxSlot(f, slot));
				storeNum(f, slot - 1, idx);
			case Op.copy_data_properties:
				var m = a0;
				Run.jitCopyDataProperties(boxSlot(f, slot - 1 - (m & 3)), boxSlot(f, slot - 1 - ((m >> 2) & 7)), boxSlot(f, slot - 1 - ((m >> 5) & 7)));
			case Op.set_name:
				Run.jitSetName(boxSlot(f, slot - 1), b.consts[a0]);
			case Op.set_name_computed:
				Run.jitSetName(boxSlot(f, slot - 1), helder.js.Symbols.functionName(Lib.key(boxSlot(f, slot - 2))));
			case Op.set_proto:
				var p:Dynamic = boxSlot(f, slot);
				if (p == null || Lib.isObject(p)) Lib.setPrototype(boxSlot(f, slot - 1), p);
			case Op.define_method:
				Run.jitDefineMethod(f, boxSlot(f, slot - 1), b.consts[a0], boxSlot(f, slot), a1);
			case Op.define_method_computed:
				Run.jitDefineMethod(f, boxSlot(f, slot - 1), boxSlot(f, slot), boxSlot(f, slot + 1), a0);
			case Op.regexp:
				storeRef(f, slot - 1, Seed.libRegExp(boxSlot(f, slot - 1), boxSlot(f, slot)));
			case Op.special_object:
				var res:Dynamic = switch a0 {
					case Special.ARGUMENTS | Special.MAPPED_ARGUMENTS | Special.GIVEN_ARGUMENTS: Run.jitArguments(f, a0);
					case Special.VAR_OBJECT: new JsObject(null);
					case Special.THIS_FUNC: f.fn;
					case Special.NEW_TARGET: f.newTarget;
					case _: f.c.home;
				};
				storeRef(f, slot, res);
			case Op.rest:
				var first = a0;
				storeRef(f, slot, Lib.array(first < f.args.length ? f.args.slice(first) : []));
			case Op.apply:
				if (a0 == 0 && Run.jitApply(f, slot, pc)) return;
				var args = Lib.toList(boxSlot(f, slot + 2));
				var r:Dynamic = a0 == 0 ? Lib.call(boxSlot(f, slot), boxSlot(f, slot + 1), args) : Lib.construct(boxSlot(f, slot), args, boxSlot(f, slot + 1));
				storeSlot(f, slot, r);
			case Op.close_loc:
				var i = f.base + a0;
				var r:Ref = cast f.S[i];
				f.S[i] = new Ref(r.v, r.n, r.isNum);
			case Op.get_array_el2:
				hjGetArrayEl(f, slot - 2, slot - 1, slot - 1, pc);
			case Op.get_array_el3:
				var o:Dynamic = boxSlot(f, slot - 2), rawK:Dynamic = boxSlot(f, slot - 1);
				if (o == null || Lib.same(o, Lib.undef())) Lib.get(o, rawK);
				var k:Dynamic = Run.jitPropKey(rawK);
				storeSlot(f, slot - 1, k);
				var av:Dynamic = Lib.get(o, k);
				storeSlot(f, slot, av);
			case Op.put_array_el_loc_num:
				var al = a0 & 1023, il = a0 >> 10, ci = a1;
				var nv = b.numConsts[ci];
				var ai = f.base + al, ii = f.base + il;
				if (Slots.tags[ii] && !Slots.tags[ai] && Std.isOfType(f.S[ai], JsArray)) {
					var a:JsArray = cast f.S[ai];
					var fi = Slots.nums[ii];
					var idx = Std.int(fi);
					if (idx >= 0 && fi == idx && a.shape == Shapes.array && a.extensible) {
						if (a.nums != null) {
							if (idx < a.nums.length) {
								a.nums[idx] = nv;
								return;
							}
							if (idx == a.nums.length && a.lengthWritable && a.proto == Builtins.ArrayProto && Run.jitCleanArrayProto()) {
								a.nums.push(nv);
								a.length = a.nums.length;
								return;
							}
						} else if (idx < a.items.length && !Lib.same(a.items[idx], Lib.hole)) {
							a.items[idx] = (nv : Dynamic);
							return;
						}
					}
				}
				var ov:Dynamic = boxSlot(f, al), kv:Dynamic = boxSlot(f, il);
				if (b.strict) Lib.put(ov, kv, (nv : Dynamic)) else Run.jitSloppyPut(ov, kv, (nv : Dynamic));
			case Op.for_in_start:
				Run.jitForInStart(f, slot - 1);
			case Op.for_in_next:
				Run.jitForInNext(f, slot);
			case Op.throw_:
				throw Frames.throwing(boxSlot(f, slot));
			case Op.throw_error:
				Run.jitThrowError(b.consts[a0], a1);
			case Op.get_loc_check: // TDZ error
				Run.jitUninitialized(b, a0);
			case Op.perm4 | Op.perm5 | Op.insert4 | Op.swap2 | Op.rot4l | Op.rot5l | Op.dup3:
				doStackPerm(f, op, slot);
			case _:
				Run.jitRareOp(f, op, a0, slot - 1);
		}
	}

	// an operation's numbers for sj_misc: its operands, and the slot it works from, `top` the first free one
	public static var arg0 = 0;

	public static var arg1 = 0;

	public static function decode(op:Int, code:Vector<Int>, pc:Int, top:Int):Int {
		var n = Op.SIZE[op];
		arg0 = n > 0 ? code[pc] : 0;
		arg1 = n > 1 ? code[pc + 1] : 0;
		return switch op {
			case Op.define_class | Op.define_class_computed:
				arg0 = (arg0 << 1) | (arg1 & 1);
				top;
			case Op.put_array_el_loc_num:
				arg0 |= arg1 << 10;
				arg1 = code[pc + 2];
				top;
			case Op.define_method_computed: top - 2;
			case Op.array_from: top - arg0;
			case Op.apply: top - 3;
			case Op.define_array_el | Op.append | Op.set_proto | Op.regexp | Op.define_method: top - 1;
			case _: top;
		}
	}

	// one of them run for the interpreter, at pc, `top` its first free slot: the next
	public static function step(f:Frame, op:Int, pc:Int, top:Int):Int {
		var code = f.c.code.code, slot = decode(op, code, pc, top);
		misc(f, op, arg0, arg1, slot, pc + Op.SIZE[op]);
		return top + stackEffect(code, pc - 1, op);
	}

	public static function doStackPerm(f:Frame, op:Int, sp:Int):Void {
		switch op {
			case Op.dup3: for (i in 0...3) copySlotLocal(f, sp + i, sp - 3 + i);
			case Op.insert4:
				copySlotLocal(f, sp, sp - 1);
				move(f, sp - 1, sp - 4);
			case Op.perm4: move(f, sp - 2, sp - 4);
			case Op.perm5: move(f, sp - 2, sp - 5);
			case Op.swap2:
				move(f, sp - 4, sp - 1);
				move(f, sp - 4, sp - 1);
			case Op.rot4l: move(f, sp - 4, sp - 1);
			case _: move(f, sp - 5, sp - 1);
		}
	}

	// a slot's value to another's place, those between one nearer to where it was
	public static function move(f:Frame, from:Int, to:Int):Void {
		var i = f.base + from, t = Slots.tags[i], n = t ? Slots.nums[i] : 0.0, v:Dynamic = t ? null : f.S[i];
		var d = from < to ? 1 : -1, at = from;
		while (at != to) {
			copySlotLocal(f, at, at + d);
			at += d;
		}
		i = f.base + to;
		Slots.tags[i] = t;
		if (t) Slots.nums[i] = n else f.S[i] = v;
	}


	// ---- Compiler ----

	public static inline function stackEffect(code:Vector<Int>, pc:Int, op:Int):Int {
		return switch op {
			case Op.call: -code[pc + 1];
			case Op.call_method | Op.call_constructor: -code[pc + 1] - 1;
			case Op.array_from: 1 - code[pc + 1];
			case _: Op.STACK[op];
		};
	}

	public static function codeHasLoop(b:Code):Bool {
		var p = 0, code = b.code, back = false;
		while (p < code.length) {
			var op = code[p];
			if (op == Op.catch_ || op == Op.gosub || op == Op.ret || op >= Op.with_get_var && op <= Op.with_get_ref) return true;
			var t = jumpTarget(code, p);
			if (t >= 0 && t <= p) back = true;
			p += 1 + Op.SIZE[op];
		}
		return back && cycles(code);
	}

	public static function jumpTarget(code:haxe.ds.Vector<Int>, p:Int):Int
		return switch code[p] {
			case Op.goto_ | Op.if_false | Op.if_true: code[p + 1];
			case Op.cmp_jump: code[p + 3];
			case Op.cmp_loc_num_jump | Op.cmp_loc_loc_jump: code[p + 5];
			case _: -1;
		}

	// (a jump back is no loop where nothing after its target leads to it again: destructuring's `const {a} = b`
	// parses the pattern before b and jumps back to it)
	public static function cycles(code:haxe.ds.Vector<Int>):Bool {
		var len = code.length;
		// (0 unseen, 1 on the path, 2 done)
		var state = new haxe.ds.Vector<Int>(len + 1), stack:Array<Int> = [0], next:Array<Int> = [0];
		for (i in 0...len + 1) state[i] = 0;
		state[0] = 1;
		while (stack.length > 0) {
			var p = stack[stack.length - 1], k = next[next.length - 1]++;
			var op = code[p], after = p + 1 + Op.SIZE[op], t = jumpTarget(code, p);
			var to = switch op {
				case Op.return_ | Op.return_undef | Op.return_async | Op.throw_ | Op.throw_error: -1;
				case Op.goto_: k == 0 ? t : -1;
				case _: k == 0 ? after : k == 1 && t >= 0 ? t : -1;
			}
			if (to < 0) {
				state[p] = 2;
				stack.pop();
				next.pop();
				continue;
			}
			if (to >= len) continue;
			if (state[to] == 1) return true;
			if (state[to] == 0) {
				state[to] = 1;
				stack.push(to);
				next.push(0);
			}
		}
		return false;
	}
}
#end
