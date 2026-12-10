package helder.js.eval.jit;

import haxe.ds.Vector;
import hxmc.Cfg;
import hxmc.Mir;

// MirJit keeps every number an F64, so `(x >>> 7) ^ (x << 25)` on a Uint32Array's elements goes double -> int ->
// double for each operation. Here an F64 that is always an integer of at most 52 bits (a typed array's element, a
// bit operation's result, a small constant, their sums and products, phis of those) gets an exact I64 form, and the
// conversions back to an integer (F2I) read that form instead: the doubles left unused are swept.
class IntForm {
	static inline var NONE = 99;

	final f:MFunc;
	final vals:Array<MIns>;
	// x in [-2^bits, 2^bits - 1]; -1 not yet known (a phi's optimistic start); NONE not an integer form
	final bits:Vector<Int>;
	final forms:Map<Int, Int> = [];
	// a block entered only where its one predecessor's branch found x < bound (or x <= bound): x's root -> its guards
	final below:Map<Int, Array<{b:MBlock, bound:Int}>> = [];
	var cfg:Null<Cfg<MBlock>>;

	function new(f:MFunc) {
		this.f = f;
		vals = f.vals;
		bits = new Vector<Int>(vals.length);
		for (i in 0...bits.length) bits[i] = NONE;
		// (only the doubles of live blocks start unknown: an operand outside them has no form)
		for (b in f.blocks)
			for (i in b.ins)
				if (!i.dead && i.ty == F64 && i.op != Copy) bits[i.id] = -1;
	}

	public static function run(f:MFunc) {
		var p = new IntForm(f);
		p.guards();
		p.analyze();
		if (p.rewrite()) p.sweep();
	}

	function root(v:Int):Int {
		while (vals[v].op == Copy && vals[v].a >= 0) v = vals[v].a;
		return v;
	}

	inline function at(v:Int):Int {
		var b = bits[root(v)];
		return b < 0 ? 0 : b;
	}

	static function constBits(c:Float):Int {
		if (Math.isNaN(c) || Math.ffloor(c) != c || Math.abs(c) > 4503599627370496.0) return NONE;
		var b = 0, p = 1.0;
		while (c < -p || c > p - 1) {
			b++;
			p *= 2;
		}
		return b;
	}

	function rule(i:MIns):Int {
		var r = switch i.op {
			case I2F:
				var a = vals[root(i.a)];
				a.ty == I32 ? 31 : a.op == ZExt ? 32 : NONE;
			case ConstF: constBits(i.f);
			case FAdd if (vals[root(i.b)].op == ConstF && vals[root(i.b)].f > 0 && guarded(i.a, i.block) >= 0):
				// x + c where x < bound: below bound + c, and above x's own lower end
				max(at(i.a), max(at(guarded(i.a, i.block)), constBits(vals[root(i.b)].f)) + 1);
			case FAdd | FSub: max(at(i.a), at(i.b)) + 1;
			case FMul: at(i.a) + at(i.b) + 1;
			case FNeg: at(i.a) + 1;
			case Phi:
				var m = 0;
				for (x in i.args) {
					var b = bits[root(x)];
					if (b > m) m = b;
				}
				m;
			case _: NONE;
		}
		return r > 52 ? NONE : r;
	}

	// (the counter of `for (i = 0; i < n; i++)`: i + 1 only where i < n held, so no wider than n, where the plain rule
	// widens it a bit a round to NONE)
	function guards() {
		for (b in f.blocks) {
			if (b.preds.length != 1) continue;
			var t = b.preds[0].term();
			if (t == null || t.op != Br || t.a < 0 || t.targets[0] == t.targets[1]) continue;
			var yes = t.targets[0] == b;
			var c = vals[t.a];
			while (c.op == Cmp && (c.imm == (CEq : Int) || c.imm == (CNe : Int)) && c.b >= 0 && vals[c.b].op == Const
				&& vals[c.b].sym == null && vals[c.b].imm == 0 && c.a >= 0 && vals[c.a].op == Cmp) {
				if (c.imm == (CEq : Int)) yes = !yes;
				c = vals[c.a];
			}
			if (c.op != Cmp || c.a < 0 || c.b < 0) continue;
			// (only the true side: false holds for NaN too)
			if (!yes) continue;
			var cond:Cond = c.imm;
			var x = -1, bound = -1;
			switch cond {
				case FLt | FLe:
					x = c.a;
					bound = c.b;
				case FGt | FGe:
					x = c.b;
					bound = c.a;
				case _:
			}
			if (x < 0) continue;
			var l = below.get(root(x));
			if (l == null) below.set(root(x), l = []);
			l.push({b: b, bound: bound});
		}
	}

	// the bound of a guard on x that dominates block b (-1: none)
	function guarded(x:Int, b:MBlock):Int {
		var l = below.get(root(x));
		if (l == null) return -1;
		if (cfg == null) {
			cfg = f.cfg();
			cfg.dom();
		}
		var bi = cfg.index(b);
		for (g in l) {
			var gi = cfg.index(g.b);
			if (gi >= 0 && bi >= 0 && cfg.dominates(gi, bi) && bits[root(g.bound)] != NONE) return g.bound;
		}
		return -1;
	}

	static inline function max(a:Int, b:Int):Int
		return a > b ? a : b;

	// (bits only grow, to NONE at most. A value still growing after a few rounds is one a loop adds to, which grows a
	// bit a round to NONE in 53: it is NONE at once, as are the values made of it)
	function analyze() {
		var changed = true, round = 0;
		while (changed) {
			changed = false;
			round++;
			for (b in f.blocks)
				for (i in b.ins) {
					if (i.dead || i.ty != F64 || i.op == Copy) continue;
					var n = rule(i);
					if (n > bits[i.id]) {
						bits[i.id] = round > 8 ? NONE : n;
						changed = true;
					}
				}
		}
	}

	function after(i:MIns, op:Op, ty:MTy):MIns {
		var n = new MIns(op, ty);
		n.id = vals.length;
		n.block = i.block;
		vals.push(n);
		var ins = i.block.ins;
		ins.insert(ins.indexOf(i) + 1, n);
		return n;
	}

	// the I64 holding v's value exactly
	function form(v:Int):Int {
		v = root(v);
		var known = forms.get(v);
		if (known != null) return known;
		var i = vals[v];
		var r = switch i.op {
			case I2F:
				var a = root(i.a);
				if (vals[a].ty == I32) {
					var n = after(i, SExt, I64);
					n.a = a;
					n.id;
				} else a;
			case ConstF:
				var n = after(i, Const, I64);
				var c = haxe.Int64.fromFloat(i.f);
				n.imm = c.low;
				n.imm2 = c.high;
				n.id;
			case Phi:
				var n = new MIns(Phi, I64);
				n.id = vals.length;
				n.block = i.block;
				vals.push(n);
				i.block.ins.insert(0, n);
				forms.set(v, n.id);
				n.args = new Vector<Int>(i.args.length);
				for (k in 0...i.args.length) n.args[k] = form(i.args[k]);
				n.id;
			case FNeg:
				var a = form(i.a);
				var n = after(i, Neg, I64);
				n.a = a;
				n.id;
			case _:
				var a = form(i.a), b = form(i.b);
				var n = after(i, i.op == FAdd ? Add : i.op == FSub ? Sub : Mul, I64);
				n.a = a;
				n.b = b;
				n.id;
		}
		forms.set(v, r);
		return r;
	}

	function rewrite():Bool {
		var any = false;
		// (an F2I to I32 of a value that fits: the test `v == I2F(F2I(v))` that it is an integer always holds)
		var exact = new Map<Int, Int>();
		// (an F2I to I64 of a value with a form: at most 52 bits, so MirJit's test that it did not saturate holds)
		var small = new Map<Int, Bool>();
		var conv = [for (b in f.blocks) for (i in b.ins) if (!i.dead && i.op == F2I) i];
		for (i in conv) {
			var v = root(i.a), b = bits[v];
			if (b < 0 || b == NONE) continue;
			if (i.ty == I64) {
				var x = form(v);
				i.op = Copy;
				i.a = x;
				small.set(i.id, true);
			} else if (b <= 31) {
				var x = form(v);
				i.op = Trunc;
				i.a = x;
				exact.set(i.id, v);
			} else continue;
			any = true;
		}
		// (a deopt's store of a value with a form: from the form, so no double stays live through a loop for it)
		var stores = [for (b in f.blocks) for (i in b.ins) if (!i.dead && i.op == Store && i.c >= 0 && vals[i.c].ty == F64) i];
		for (i in stores) {
			var v = root(i.c), b = bits[v];
			if (b < 0 || b == NONE || !signed0Free(v, [])) continue;
			var x = form(v);
			var n = new MIns(I2F, F64);
			n.id = vals.length;
			n.block = i.block;
			vals.push(n);
			n.a = x;
			i.block.ins.insert(i.block.ins.indexOf(i), n);
			i.c = n.id;
			any = true;
		}
		for (b in f.blocks)
			for (i in b.ins) {
				if (i.dead || i.op != Cmp) continue;
				// ((r ^ (r >> 63)) >>> 62 == 0: i32Of's test)
				if (i.imm == CEq && vals[i.a].op == Shr && vals[i.b].op == Const && vals[i.b].imm == 0) {
					var x = vals[vals[i.a].a];
					if (x.op == Xor && small.exists(x.a)) {
						i.imm = 1;
						i.op = Const;
						i.a = i.b = -1;
					}
					continue;
				}
				if (i.imm != FEq && i.imm != FNe) continue;
				function same(x:Int, y:Int):Bool {
					var c = vals[root(y)];
					return c.op == I2F && exact.get(root(c.a)) == root(x);
				}
				if (same(i.a, i.b) || same(i.b, i.a)) {
					i.imm = i.imm == FEq ? 1 : 0;
					i.op = Const;
					i.a = i.b = -1;
				}
			}
		return any;
	}

	// whether v is never -0, which its I64 form would make +0
	function signed0Free(v:Int, seen:Array<Int>):Bool {
		v = root(v);
		if (seen.contains(v)) return true;
		seen.push(v);
		var i = vals[v];
		return switch i.op {
			case I2F: true;
			case ConstF: i.f != 0 || 1 / i.f > 0;
			// (x + y is -0 only where both are, x - y only where x is)
			case FAdd: signed0Free(i.a, seen) || signed0Free(i.b, seen);
			case FSub: signed0Free(i.a, seen);
			case Phi:
				var all = true;
				for (x in i.args) if (!signed0Free(x, seen)) all = false;
				all;
			case _: false;
		}
	}

	static function removable(i:MIns):Bool
		return switch i.op {
			case Const | ConstF | Copy | Phi | Load | Add | Sub | Mul | And | Or | Xor | Shl | Sar | Shr | Rotr | Neg
				| Not | FAdd | FSub | FMul | FDiv | FNeg | FSqrt | FAbs | Cmp | SExt | ZExt | Trunc | I2F | F2I | Select:
				true;
			case _: false;
		}

	// (from what has an effect: a cycle of phis and the operations between them that nothing else reads goes too,
	// which Opt's count of uses keeps)
	function sweep() {
		var live = new Vector<Bool>(vals.length);
		var work = [];
		function mark(v:Int) {
			if (v < 0 || live[v]) return;
			live[v] = true;
			work.push(v);
		}
		for (b in f.blocks)
			for (i in b.ins)
				if (!i.dead && !removable(i)) mark(i.id);
		while (work.length > 0) {
			var i = vals[work.pop()];
			mark(i.a);
			mark(i.b);
			mark(i.c);
			for (x in i.args) mark(x);
		}
		for (b in f.blocks) {
			var k = 0, ins = b.ins;
			for (i in ins)
				if (live[i.id] && !i.dead) ins[k++] = i else i.dead = true;
			if (k < ins.length) ins.resize(k);
		}
	}
}
