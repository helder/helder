package helder.js.jit;

import helder.js.Ir;
import helder.js.Val;
import helder.js.jit.SsaIr;
import hxmc.I64;
import hxmc.unsafe.BytesPtr;
import hxmc.unsafe.LibC;
import hxmc.unsafe.Mem;
import hxmc.unsafe.Ptr;

// Table-driven deopt. Tier-2 code has one deopt exit per function (SsaLower.deoptExits). A deopt
// point branches to a site of its own, a call of the exit whose return address names the site; the
// exit saves the registers and calls H_DEOPT_EXIT (Deopt.exit) with them and the function's table.
// The table gives each site's frame state: the bytecode pc to resume at, where the value of each
// live interpreter register is (a register, a spill slot, a constant, or an object SsaSra removed,
// made again on deopt) and the inlined frames around it. It is plain data in malloc'd memory, written
// once before the code is installed and never freed (as the code is not), apart from the code.
//
// The encoding keeps to frames, slots and locations; what a value's representation means (an int32
// or a double boxed as a JS value) and resuming are the JS frontend's (boxRep, JitA64.deoptResume...).
//
// Table: i32 header words (H_*), then one i32 per site (the offset of its frame state), the frame
// states, the constant pool (8-byte values, 8-aligned). Varints are LEB128 (sleb: signed).
//   frame state: uleb pc, u8 flags (F_*),
//     [F_PARENT: an inlined frame] uleb parent's offset, uleb protoId, sleb return vreg, value fn,
//       [F_CTOR] value this;
//     uleb n, n x (uleb vreg, value);
//     [F_VIRT] uleb n, n x virtual object: uleb matId, sleb slot (>= 0 the frame's value slot, -2 the
//       constructor's this, -1 only a field of another), u8 isCtor, value new.target, u32 x 2 shape
//       pointer, uleb shape id, uleb fields, fields x value
//   value: u8 kind | rep << 4; GPR, FPR: u8 register; SPILL: sleb frame-pointer offset / 8; CONST:
//     uleb pool index (the value's bits as the interpreter takes them); VIRT: uleb matId
// The exit's save area (8-byte slots): 0 the site's return address - the first site's address,
// 1 the register file (0: none, make one at freshBase), 2 the function (Fn*), 3 the frame pointer,
// gprBase + r / fprBase + r: register r, inlBase: the inlined frames' values for JitA64.deoptInline,
// matBase: the virtual objects' fields (H_MAT_OBJ's), freshBase: a register file.
@:hxmc.unsafe(gc)
class Deopt {
	public static inline var H_PROTO = 0;
	public static inline var H_OSR_PC = 1;
	public static inline var H_SITE_BYTES = 2;
	public static inline var H_SITES = 3;
	public static inline var H_GPR_BASE = 4;
	public static inline var H_FPR_BASE = 5;
	public static inline var H_INL_BASE = 6;
	public static inline var H_MAT_BASE = 7;
	public static inline var H_FRESH_BASE = 8;
	public static inline var H_NUM_REGS = 9;
	public static inline var H_POOL = 10;
	public static inline var H_WORDS = 11;

	public static inline var F_PARENT = 1;
	public static inline var F_CATCH = 2;
	public static inline var F_CTOR = 4;
	public static inline var F_VIRT = 8;

	public static inline var K_NONE = 0;
	public static inline var K_GPR = 1;
	public static inline var K_FPR = 2;
	public static inline var K_SPILL = 3;
	public static inline var K_CONST = 4;
	public static inline var K_VIRT = 5;

	// representations: the 64 bits as they are (a value or a pointer), an int32 in the low 32 bits,
	// a double's bits, a bool in the low 32 bits (0: false)
	public static inline var R_RAW = 0;
	public static inline var R_I32 = 1;
	public static inline var R_F64 = 2;
	public static inline var R_BOOL = 3;

	// save-area slots before the registers
	public static inline var S_SITE = 0;
	public static inline var S_REGS = 1;
	public static inline var S_FN = 2;
	public static inline var S_FP = 3;
	public static inline var S_HEADER = 4;

	// The deopt exit, from Tier-2 code (H_DEOPT_EXIT): the frame state of the site it came from, its
	// values read from where the table says, the interpreter resumes the function (and the frames
	// inlined into it), and its result is the function's
	@:hxmc.callback public static function exit(save:Ptr, t:Ptr):I64 {
		var site = Std.int(Mem.getI64(save, S_SITE * 8).toInt() / hdr(t, H_SITE_BYTES)) - 1;
		var r = new DeoptReader(t, save, Mem.getPtr(save, S_FP * 8));
		var leaf = readFrame(r, hdr(t, H_WORDS + site));
		var regs = Mem.getPtr(save, S_REGS * 8);
		if (regs.isNull()) {
			// entered at the fast entry, without a register file: one on the exit's stack
			regs = save.add(hdr(t, H_FRESH_BASE) * 8);
			for (k in 0...hdr(t, H_NUM_REGS)) Mem.setI64(regs, k * 8, Val.UNDEF());
		}
		var fnp = Mem.getPtr(save, S_FN * 8);
		var pid = hdr(t, H_PROTO);
		if (leaf.parent < 0) {
			for (i in 0...leaf.vregs.length) if (r.present(leaf.vals[i])) Mem.setI64(regs, leaf.vregs[i] * 8, r.value(leaf.vals[i]));
			if (leaf.virts != null) materialize(r, [leaf], [regs], [-1], save.add(hdr(t, H_MAT_BASE) * 8));
			if ((leaf.flags & F_CATCH) != 0) return JitA64.deoptCatch(regs, fnp, leaf.pc, pid | ((hdr(t, H_OSR_PC) + 1) << 20));
			return JitA64.deoptResume(regs, fnp, leaf.pc, pid);
		}
		// inlined frames, innermost first, then the root (this code's own)
		var inl:Array<DeoptFrame> = [];
		var root = leaf;
		while (root.parent >= 0) {
			inl.push(root);
			root = readFrame(r, root.parent);
		}
		for (i in 0...root.vregs.length) if (r.present(root.vals[i])) Mem.setI64(regs, root.vregs[i] * 8, r.value(root.vals[i]));
		var buf = save.add(hdr(t, H_INL_BASE) * 8);
		var descs:Array<SsaDeoptFrameDesc> = [];
		var total = 0;
		var anyVirt = root.virts != null;
		var dList = [root], bases = [regs], offs = [-1];
		for (f in inl) {
			var vOff = total;
			total += f.vals.length;
			var fOff = total++;
			var tOff = (f.flags & F_CTOR) != 0 ? total++ : -1;
			descs.push(new SsaDeoptFrameDesc(f.protoId, f.pc, f.vregs, f.retVreg, (f.flags & F_CTOR) != 0, vOff, fOff, tOff));
			for (j in 0...f.vals.length) if (r.present(f.vals[j])) Mem.setI64(buf, (vOff + j) * 8, r.value(f.vals[j]));
			Mem.setI64(buf, fOff * 8, r.value(f.fnVal));
			if (tOff >= 0 && r.present(f.thisVal)) Mem.setI64(buf, tOff * 8, r.value(f.thisVal));
			if (f.virts != null) anyVirt = true;
			dList.push(f);
			bases.push(buf);
			offs.push(vOff);
		}
		if (anyVirt) materialize(r, dList, bases, offs, save.add(hdr(t, H_MAT_BASE) * 8));
		return JitA64.deoptInline(regs, fnp, pid, root.pc, buf, descs);
	}

	static inline function hdr(t:Ptr, w:Int):Int return Mem.getI32(t, w * 4);

	static function readFrame(r:DeoptReader, off:Int):DeoptFrame {
		r.pos = off;
		var f = new DeoptFrame();
		f.pc = r.uleb();
		f.flags = r.u8();
		if ((f.flags & F_PARENT) != 0) {
			f.parent = r.uleb();
			f.protoId = r.uleb();
			f.retVreg = r.sleb();
			f.fnVal = r.skipValue();
			if ((f.flags & F_CTOR) != 0) f.thisVal = r.skipValue();
		}
		var n = r.uleb();
		f.vregs = [];
		f.vals = [];
		for (_ in 0...n) {
			f.vregs.push(r.uleb());
			f.vals.push(r.skipValue());
		}
		if ((f.flags & F_VIRT) != 0) {
			f.virts = [];
			for (_ in 0...r.uleb()) {
				var v = new DeoptVirt();
				v.matId = r.uleb();
				v.slot = r.sleb();
				v.isCtor = r.u8() != 0;
				v.ntVal = r.skipValue();
				var lo = r.u32(), hi = r.u32();
				v.shapePtr = Ptr.ofI64(((hi : I64) << 32) | ((lo : I64) & (0xFFFFFFFF : I64)));
				v.shapeId = r.uleb();
				v.fields = [for (_ in 0...r.uleb()) r.skipValue()];
				f.virts.push(v);
			}
		}
		return f;
	}

	// The objects SsaSra removed, made again (H_MAT_OBJ's way), each once however many frames and fields
	// hold it, and stored where those hold it: frame di's value slot k is bases[di][k] (offs[di] -1: the
	// register file, where k is the frame's vreg k), its constructor's this (slot -2) the inlined frame's
	// this slot. Every field is read first (into the stack area mat), then the objects are made, an
	// object a field holds before the object holding it.
	static function materialize(r:DeoptReader, dList:Array<DeoptFrame>, bases:Array<Ptr>, offs:Array<Int>, mat:Ptr) {
		var groups:Array<DeoptVirt> = [];
		var gTargets:Array<Array<Int>> = []; // (frame index << 1 | 0, slot) or (-1, mat slot) pairs
		var gIdx = new Map<Int, Int>();
		for (di in 0...dList.length) {
			var d = dList[di];
			if (d.virts == null) continue;
			for (vo in d.virts) {
				var gi = gIdx.exists(vo.matId) ? gIdx.get(vo.matId) : -1;
				if (gi < 0) {
					gi = groups.length;
					gIdx.set(vo.matId, gi);
					groups.push(vo);
					gTargets.push([]);
				}
				if (vo.slot >= 0) {
					gTargets[gi].push(di);
					gTargets[gi].push(offs[di] < 0 ? d.vregs[vo.slot] : offs[di] + vo.slot);
				} else if (vo.slot == -2 && offs[di] >= 0) {
					gTargets[gi].push(di);
					gTargets[gi].push(offs[di] + d.vals.length + 1);
				}
			}
		}
		// pass 1: every input of every object, before any is made
		var gOff:Array<Int> = [];
		var inner:Array<Array<Int>> = [];
		var cur = 0;
		for (gi in 0...groups.length) {
			var vo = groups[gi];
			gOff.push(cur);
			inner.push(null);
			Mem.setI64(mat, cur * 8, vo.isCtor && r.present(vo.ntVal) ? r.value(vo.ntVal) : (0 : I64));
			cur++;
			for (fv in vo.fields) {
				if (r.isVirt(fv)) {
					Mem.setI64(mat, cur * 8, (0 : I64));
					var ig = gIdx.exists(r.virtId(fv)) ? gIdx.get(r.virtId(fv)) : -1;
					if (ig >= 0) {
						gTargets[ig].push(-1);
						gTargets[ig].push(cur);
						if (inner[gi] == null) inner[gi] = [];
						inner[gi].push(ig);
					}
				} else {
					Mem.setI64(mat, cur * 8, r.present(fv) ? r.value(fv) : (0 : I64));
				}
				cur++;
			}
		}
		// pass 2: each object once, inner ones first
		var done = [for (_ in 0...groups.length) false];
		function make(gi:Int) {
			if (done[gi]) return;
			done[gi] = true;
			if (inner[gi] != null) for (ig in inner[gi]) make(ig);
			var vo = groups[gi];
			var off = gOff[gi];
			var o = JitA64.matObj(Mem.getI64(mat, off * 8), vo.isCtor ? 1 : 0, vo.shapePtr, vo.shapeId, mat.add((off + 1) * 8), vo.fields.length);
			var tg = gTargets[gi];
			var k = 0;
			while (k < tg.length) {
				var di = tg[k], slot = tg[k + 1];
				Mem.setI64(di < 0 ? mat : bases[di], slot * 8, o);
				k += 2;
			}
		}
		for (gi in 0...groups.length) make(gi);
	}

	// A value of representation rep with bits raw, as the interpreter holds it: an int32 or a bool
	// boxed, a NaN canonical
	public static function boxRep(raw:I64, rep:Int):I64 {
		return switch rep {
			case R_I32: Val.TAG_INT() | (raw & (0xFFFFFFFF : I64));
			case R_BOOL: raw.toInt() != 0 ? Val.TRUE() : Val.FALSE();
			case R_F64: ((raw >>> 52).toInt() & 0x7FF) == 0x7FF && (raw & (((1 : I64) << 52) - 1)) != (0 : I64) ? Val.CANON_NAN() : raw;
			case _: raw;
		}
	}
}

@:hxmc.unsafe(gc)
class DeoptFrame {
	public var pc:Int = 0;
	public var flags:Int = 0;
	public var parent:Int = -1;
	public var protoId:Int = -1;
	public var retVreg:Int = -1;
	public var fnVal:Int = -1;
	public var thisVal:Int = -1;
	public var vregs:Array<Int>;
	public var vals:Array<Int>; // the table offsets of their values
	public var virts:Array<DeoptVirt> = null;

	public function new() {}
}

@:hxmc.unsafe(gc)
class DeoptVirt {
	public var matId:Int = 0;
	public var slot:Int = -1;
	public var isCtor:Bool = false;
	public var ntVal:Int = -1;
	public var shapePtr:Ptr;
	public var shapeId:Int = 0;
	public var fields:Array<Int>;

	public function new() {}
}

// Reads a deopt table; values from the exit's save area (registers) and the frame (spill slots)
@:hxmc.unsafe(gc)
class DeoptReader {
	var t:Ptr;
	var save:Ptr;
	var fp:Ptr;
	public var pos:Int = 0;

	public function new(t:Ptr, save:Ptr, fp:Ptr) {
		this.t = t;
		this.save = save;
		this.fp = fp;
	}

	public inline function u8():Int return Mem.getU8(t, pos++);

	public function u32():Int {
		var v = Mem.getI32(t, pos);
		pos += 4;
		return v;
	}

	public function uleb():Int {
		var v = 0, sh = 0;
		while (true) {
			var b = Mem.getU8(t, pos++);
			v |= (b & 0x7F) << sh;
			if ((b & 0x80) == 0) return v;
			sh += 7;
		}
	}

	public function sleb():Int {
		var v = 0, sh = 0, b = 0;
		do {
			b = Mem.getU8(t, pos++);
			v |= (b & 0x7F) << sh;
			sh += 7;
		} while ((b & 0x80) != 0);
		return sh < 32 && (b & 0x40) != 0 ? v | (-1 << sh) : v;
	}

	// The offset of the value here, which it skips
	public function skipValue():Int {
		var at = pos;
		switch u8() & 15 {
			case Deopt.K_GPR | Deopt.K_FPR: pos++;
			case Deopt.K_SPILL: sleb();
			case Deopt.K_CONST | Deopt.K_VIRT: uleb();
			case _:
		}
		return at;
	}

	public inline function present(at:Int):Bool return at >= 0 && (Mem.getU8(t, at) & 15) != Deopt.K_NONE;
	public inline function isVirt(at:Int):Bool return at >= 0 && (Mem.getU8(t, at) & 15) == Deopt.K_VIRT;

	public function virtId(at:Int):Int {
		pos = at + 1;
		return uleb();
	}

	// The value at table offset at, as the interpreter holds it
	public function value(at:Int):I64 {
		var tag = Mem.getU8(t, at);
		pos = at + 1;
		var raw:I64 = switch tag & 15 {
			case Deopt.K_GPR: Mem.getI64(save, (Mem.getI32(t, Deopt.H_GPR_BASE * 4) + u8()) * 8);
			case Deopt.K_FPR: Mem.getI64(save, (Mem.getI32(t, Deopt.H_FPR_BASE * 4) + u8()) * 8);
			case Deopt.K_SPILL: Mem.getI64(fp, sleb() * 8);
			case Deopt.K_CONST: return Mem.getI64(t, Mem.getI32(t, Deopt.H_POOL * 4) + uleb() * 8);
			case _: return Val.UNDEF();
		}
		return Deopt.boxRep(raw, tag >>> 4);
	}
}

// Writes a deopt table (SsaLower.deoptExits): the frame state of each used deopt, in site order, and
// of the frames it is inlined into; the registers they read
@:hxmc.unsafe(gc)
class DeoptTable {
	var fn:SsaFunc;
	var spillBase:Int;
	var b:haxe.io.Bytes;
	var len:Int = 0;
	var recOff:Map<Int, Int> = new Map();
	var pool:Array<I64> = [];
	var poolIdx:Map<Int, Int> = new Map();
	// registers the frame states read: GPR / FPR location numbers
	public var gprs:Array<Int> = [];
	public var fprs:Array<Int> = [];
	// the most inlined-frame and virtual-object slots one site needs
	public var maxInl:Int = 0;
	public var maxMat:Int = 0;
	public var anyCatch:Bool = false;

	// spillBase: the frame-pointer offset of spill slot loc is spillBase + 8 * loc (loc < 0)
	public function new(fn:SsaFunc, spillBase:Int) {
		this.fn = fn;
		this.spillBase = spillBase;
		b = haxe.io.Bytes.alloc(256);
	}

	// The table of sites `used` (siteBytes apart; the exit's save area as in Deopt), in malloc'd memory
	public function build(used:Array<SsaDeopt>, siteBytes:Int, gprBase:Int, fprBase:Int, numFprs:Int, numRegs:Int, fresh:Bool):Ptr {
		var nh = Deopt.H_WORDS + used.length;
		len = nh * 4;
		grow(0);
		for (d in used) frame(d);
		for (d in used) siteSlots(d);
		var poolOff = (len + 7) & ~7;
		len = poolOff;
		grow(pool.length * 8);
		for (v in pool) {
			b.setInt32(len, v.toInt());
			b.setInt32(len + 4, (v >>> 32).toInt());
			len += 8;
		}
		var inlBase = fprBase + numFprs;
		var matBase = inlBase + maxInl;
		var freshBase = matBase + maxMat;
		var h = [fn.p.id, fn.osrPc, siteBytes, used.length, gprBase, fprBase, inlBase, matBase, fresh ? freshBase : -1, numRegs, poolOff];
		for (i in 0...h.length) b.setInt32(i * 4, h[i]);
		for (i in 0...used.length) b.setInt32((Deopt.H_WORDS + i) * 4, recOff.get(used[i].id));
		slots = freshBase + (fresh ? numRegs : 0);
		var t = LibC.malloc((len : I64));
		LibC.memcpy(t, BytesPtr.of(b, 0, len), (len : I64));
		return t;
	}

	// the save area's slots (after build)
	public var slots:Int = 0;
	public var bytes(get, never):Int;
	inline function get_bytes():Int return len;

	function grow(n:Int) {
		if (len + n <= b.length) return;
		var cap = b.length * 2;
		while (cap < len + n) cap *= 2;
		var nb = haxe.io.Bytes.alloc(cap);
		nb.blit(0, b, 0, len < b.length ? len : b.length);
		b = nb;
	}

	inline function u8(v:Int) {
		if (len >= b.length) grow(1);
		b.set(len++, v);
	}

	function uleb(v:Int) {
		while (v >>> 7 != 0) {
			u8((v & 0x7F) | 0x80);
			v >>>= 7;
		}
		u8(v);
	}

	function sleb(v:Int) {
		while (true) {
			var byte = v & 0x7F;
			v >>= 7;
			if ((v == 0 && (byte & 0x40) == 0) || (v == -1 && (byte & 0x40) != 0)) {
				u8(byte);
				return;
			}
			u8(byte | 0x80);
		}
	}

	// The frame state of deopt d (and of the frames it is inlined into): its offset
	function frame(d:SsaDeopt):Int {
		if (recOff.exists(d.id)) return recOff.get(d.id);
		var par = d.parentDeoptId >= 0 ? frame(fn.deopts[d.parentDeoptId]) : -1;
		if (d.catchReg >= 0 && d.parentDeoptId < 0) anyCatch = true;
		var at = len;
		recOff.set(d.id, at);
		uleb(d.pc);
		var flags = (par >= 0 ? Deopt.F_PARENT : 0) | (d.catchReg >= 0 ? Deopt.F_CATCH : 0) | (d.isCtor ? Deopt.F_CTOR : 0)
			| (d.virtObjs != null ? Deopt.F_VIRT : 0);
		u8(flags);
		if (par >= 0) {
			uleb(par);
			uleb(d.protoId);
			sleb(d.retVreg);
			value(d.fnValId);
			if (d.isCtor) value(d.ctorThisValId);
		}
		uleb(d.vregs.length);
		for (i in 0...d.vregs.length) {
			uleb(d.vregs[i]);
			value(d.vals[i]);
		}
		if (d.virtObjs != null) {
			uleb(d.virtObjs.length);
			for (vo in d.virtObjs) {
				uleb(vo.matId);
				sleb(vo.deoptSlotIdx);
				u8(vo.isCtor ? 1 : 0);
				value(vo.isCtor ? vo.ntValId : -1);
				grow(8);
				b.setInt32(len, vo.shapePtr.toInt());
				b.setInt32(len + 4, (vo.shapePtr >>> 32).toInt());
				len += 8;
				uleb(vo.shapeId);
				uleb(vo.fieldVals.length);
				for (fv in vo.fieldVals) {
					if (fv <= -10) {
						u8(Deopt.K_VIRT);
						uleb(-fv - 10);
					} else value(fv);
				}
			}
		}
		return at;
	}

	// The slots of the save area a site's inlined frames and virtual objects take
	function siteSlots(d:SsaDeopt) {
		var inl = 0, mat = 0;
		var seen:Array<Int> = [];
		var cur = d;
		while (true) {
			if (cur.parentDeoptId >= 0) inl += cur.vals.length + 1 + (cur.isCtor ? 1 : 0);
			if (cur.virtObjs != null) for (vo in cur.virtObjs) if (seen.indexOf(vo.matId) < 0) {
				seen.push(vo.matId);
				mat += 1 + vo.fieldVals.length;
			}
			if (cur.parentDeoptId < 0) break;
			cur = fn.deopts[cur.parentDeoptId];
		}
		if (inl > maxInl) maxInl = inl;
		if (mat > maxMat) maxMat = mat;
	}

	// SSA value v (< 0: none) where the code holds it at the deopt
	function value(v:Int) {
		if (v < 0) {
			u8(Deopt.K_NONE);
			return;
		}
		var ins = fn.insts[v];
		var rep = switch ins.rep {
			case SsaRep.I32: Deopt.R_I32;
			case SsaRep.F64: Deopt.R_F64;
			case SsaRep.BOOL: Deopt.R_BOOL;
			case _: Deopt.R_RAW;
		}
		var l = fn.loc[v];
		if (SsaOp.isRematConst(ins.op) || l == SsaRegAlloc.LOC_REMAT) {
			var pi = poolIdx.exists(v) ? poolIdx.get(v) : -1;
			if (pi < 0) {
				pi = pool.length;
				poolIdx.set(v, pi);
				// (a CONST_I32 is an int32 unless SsaSra folded a test into it: a bool)
				pool.push(switch ins.op {
					case SsaOp.CONST_I32: rep == Deopt.R_BOOL ? Deopt.boxRep((ins.imm : I64), rep) : Val.ofInt(ins.imm);
					case SsaOp.CONST_F64 | SsaOp.CONST_VAL: ins.imm64;
					case _: Deopt.boxRep(ins.imm64, rep);
				});
			}
			u8(Deopt.K_CONST);
			uleb(pi);
		} else if (l >= 0) {
			var isF = rep == Deopt.R_F64;
			var set = isF ? fprs : gprs;
			if (set.indexOf(l) < 0) set.push(l);
			u8((isF ? Deopt.K_FPR : Deopt.K_GPR) | rep << 4);
			u8(l);
		} else {
			u8(Deopt.K_SPILL | rep << 4);
			sleb((spillBase + 8 * l) >> 3);
		}
	}
}
