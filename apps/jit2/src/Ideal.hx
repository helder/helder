import Rt.*;
import hxmc.I64;
import hxmc.Mir;
import hxmc.Opt;

// The performance ceiling (E34): hand-built MIR for representative hot loops,
// in place of the optimizing tier's MIR for one function (JIT2_IDEAL=name),
// run through the same hxmc backend on jit2's own objects and words.
// Variant (JIT2_IDEAL_V):
//   js    every check JS semantics and jit2's word representation need, each
//         at the outermost place where it is still correct (loop-invariant
//         checks once, per-object checks per object, per-element checks per
//         element); NaN canonicalized on every number stored
//   dbl   js, but number words checked as doubles only (a field or element
//         representation known double, checked per load): one test, no select
//   rep   dbl without the per-load test: the cost with a field representation
//         system (valid only where dbl never fails on the same data)
//   floor js without any check but the word decode (not JS: the backend's floor)
// A failed check calls jit2_stack_overflow (a RangeError): never silent, so a
// clean run against node's output validates the assumptions.
@:access(Jit)
class Ideal {
	static inline var UNDEF_W = 10;

	public static function build(j:Jit, name:String):MFunc {
		var v = Sys.getEnv("JIT2_IDEAL_V");
		if (v == null) v = "js";
		var b = new Ideal(j, v);
		return switch name {
			case "multiply": b.matmul();
			case "advance": b.advance();
			case _: null;
		}
	}

	var j:Jit;
	var v:String;
	var checks:Bool;
	var fail:MBlock;

	function new(j:Jit, v:String) {
		this.j = j;
		this.v = v;
		checks = v != "floor";
	}

	function start(argc:Int):Array<Int> {
		j.prepare();
		var mf = j.mf = new MFunc("ideal_" + j.fn.code.name);
		mf.params = haxe.ds.Vector.fromArrayCopy([MTy.I64, MTy.I32]);
		mf.ret = I64;
		mf.entry = j.cur = j.block();
		var p0 = j.ins(Param, I64);
		p0.imm = 0;
		j.fp = p0.id;
		var p1 = j.ins(Param, I32);
		p1.imm = 1;
		var body = j.block();
		fail = j.block(true);
		j.br(j.cmp(CGe, p1.id, j.i32(argc)), body, fail);
		j.cur = fail;
		j.helper("jit2_stack_overflow", [], [], I64, false);
		j.ret(j.i64(HOLE));
		j.cur = body;
		return [for (s in 0...argc) j.load(j.fp, (2 + s) * 8, Opt.MFrame)];
	}

	// to fail unless c (where checking)
	function guard(c:Int, always = false) {
		if (!checks && !always) return;
		var ok = j.block();
		j.br(c, ok, fail);
		j.cur = ok;
	}

	// a word as an int (checked)
	function int(w:Int):Int {
		guard(j.cmp(CUGe, w, j.i64(INT_TAG)));
		return j.op1(Trunc, I32, w);
	}

	// w an object of shape word sw: a reference, a words object, the shape
	function shaped(w:Int, sw:I64) {
		guard(j.cmp(CULt, j.op2(Sub, I64, w, j.i64(UNDEF_W + 1)), j.i64(((1 : I64) << 48) - UNDEF_W - 1)));
		guard(j.cmp(CEq, j.load(w, -8, Opt.MConst, I32, 2), j.i32(Obj.T_WORDS)));
		guard(j.cmp(CEq, j.load(w, 0, Opt.MField), j.i64(sw)));
	}

	// a number word as a double: js and floor both encodings (a select), dbl a
	// double checked, rep a double assumed
	function num(w:Int):Int {
		if (v == "dbl" || v == "rep") {
			if (v == "dbl") {
				guard(j.cmp(CUGe, w, j.i64(DBL_OFF)));
				guard(j.cmp(CULt, w, j.i64(INT_TAG)));
			}
			return j.op1(BitsToF, F64, j.op2(Sub, I64, w, j.i64(DBL_OFF)));
		}
		guard(j.cmp(CUGe, w, j.i64(DBL_OFF)));
		return j.op1(BitsToF, F64, j.select(I64, j.cmp(CUGe, w, j.i64(INT_TAG)), j.op1(FToBits, I64, j.op1(I2F, F64, j.op1(Trunc, I32, w))), j.op2(Sub, I64, w, j.i64(DBL_OFF))));
	}

	// a double as a word, NaN canonicalized (always: memory safety)
	function word(x:Int):Int return j.box(Jit.K.NUM, x);

	// a counted loop: for (i = from; i < to; i++) body(i), ints
	function loop(from:Int, to:Int, body:Int->Void) {
		var pre = j.cur, hdr = j.block(), bodyB = j.block(), exit = j.block();
		j.jmp(hdr);
		j.cur = hdr;
		var i = j.phi(I32, [from, from]);
		j.br(j.cmp(CLt, i, to), bodyB, exit);
		j.cur = bodyB;
		body(i);
		var n = j.op2(Add, I32, i, j.i32(1));
		j.jmp(hdr);
		j.mf.vals[i].args[1] = n;
		j.cur = exit;
	}

	// the same with a double accumulator: s = init; for (...) s = body(i, s); s
	function loopAcc(from:Int, to:Int, init:Int, body:(Int, Int) -> Int):Int {
		var hdr = j.block(), bodyB = j.block(), exit = j.block();
		j.jmp(hdr);
		j.cur = hdr;
		var i = j.phi(I32, [from, from]);
		var s = j.phi(F64, [init, init]);
		j.br(j.cmp(CLt, i, to), bodyB, exit);
		j.cur = bodyB;
		var s2 = body(i, s);
		var n = j.op2(Add, I32, i, j.i32(1));
		j.jmp(hdr);
		j.mf.vals[i].args[1] = n;
		j.mf.vals[s].args[1] = s2;
		j.cur = exit;
		return s;
	}

	inline function len(a:Int):Int return j.load(a, Obj.W_LEN * 8, Opt.MField, I32, 4);

	inline function elems(a:Int):Int return j.load(a, Obj.W_ELEMS * 8, Opt.MField);

	function elem(e:Int, i:Int, mem = Opt.MElem):Int {
		var ix = j.op1(ZExt, I64, i);
		var el = j.ins(Load, I64);
		el.a = e;
		el.b = ix;
		el.imm2 = 8;
		el.size = 8;
		el.mem = mem;
		return el.id;
	}

	function setElem(e:Int, i:Int, w:Int)
		j.store(j.op2(Add, I64, e, j.op2(Shl, I64, j.op1(ZExt, I64, i), j.i64(3))), 0, w, Opt.MElem);

	// function multiply(a, b, c, n) {
	//   for (i < n) { ai = a[i], ci = c[i]; for (j < n) { s = 0; for (k < n) s += ai[k] * b[k][j]; ci[j] = s } } }
	function matmul():MFunc {
		var p = start(4), arr = Obj.arrayRoot.word();
		var a = p[0], b = p[1], c = p[2];
		var n = int(p[3]);
		shaped(a, arr);
		shaped(b, arr);
		shaped(c, arr);
		// (k < n <= b.length, i < n <= a.length, c.length: no bounds tests below)
		guard(j.cmp(CLe, n, len(a)));
		guard(j.cmp(CLe, n, len(b)));
		guard(j.cmp(CLe, n, len(c)));
		var ea = elems(a), eb = elems(b), ec = elems(c);
		loop(j.i32(0), n, i -> {
			var ai = elem(ea, i), ci = elem(ec, i);
			// (a hole fails the shape test: not a reference)
			shaped(ai, arr);
			shaped(ci, arr);
			guard(j.cmp(CLe, n, len(ai)));
			guard(j.cmp(CLe, n, len(ci)));
			var eai = elems(ai), eci = elems(ci);
			loop(j.i32(0), n, jj -> {
				var s = loopAcc(j.i32(0), n, j.f64(0), (k, s) -> {
					var x = num(elem(eai, k));
					var bk = elem(eb, k);
					shaped(bk, arr);
					guard(j.cmp(CULt, jj, len(bk)));
					var y = num(elem(elems(bk), jj));
					return j.op2(FAdd, F64, s, j.op2(FMul, F64, x, y));
				});
				setElem(eci, jj, word(s));
			});
		});
		j.ret(j.i64(UNDEF_W));
		return j.mf;
	}

	// function advance(bodies, n, dt) {
	//   for (i < n) { bi = bodies[i]; for (j = i + 1; j < n) { bj = bodies[j]; dx.. d2; mag = dt / (d2 * sqrt(d2));
	//     bi.v* -= d* * bj.mass * mag; bj.v* += d* * bi.mass * mag } }
	//   for (i < n) { b = bodies[i]; b.x += dt * b.vx; ... } }
	function advance():MFunc {
		var p = start(3), arr = Obj.arrayRoot.word();
		// (Body's shape, as a compiler takes it from the inline caches; its
		// properties' places from it)
		var sh:Obj.Shape = null;
		for (s in Obj.Shape.all) if (s.keys.join(",") == "x,y,z,vx,vy,vz,mass" && !s.dict) sh = s;
		// (raw fields (--raw-fields) are not modelled here: their slots hold boxes)
		if (sh == null || Obj.Shape.rawFields) return null;
		var sw = sh.word();
		var place = (k:String) -> {
			var i = sh.index.get(k);
			return i < sh.cap ? {ovf: false, off: (sh.base + i) * 8} : {ovf: true, off: (i - sh.cap) * 8};
		};
		var get = (o:Int, k:String) -> {
			var pl = place(k);
			return num(pl.ovf ? j.load(j.load(o, 8, Opt.MField), pl.off, Opt.MField) : j.load(o, pl.off, Opt.MField));
		};
		var put = (o:Int, k:String, x:Int) -> {
			var pl = place(k);
			// (a number: no barrier)
			if (pl.ovf) j.store(j.load(o, 8, Opt.MField), pl.off, word(x), Opt.MField) else j.store(o, pl.off, word(x), Opt.MField);
		};
		var bodies = p[0];
		var n = int(p[1]);
		var dt = numArg(p[2]);
		shaped(bodies, arr);
		guard(j.cmp(CLe, n, len(bodies)));
		var e = elems(bodies);
		loop(j.i32(0), n, i -> {
			var bi = elem(e, i);
			shaped(bi, sw);
			loop(j.op2(Add, I32, i, j.i32(1)), n, jj -> {
				var bj = elem(e, jj);
				shaped(bj, sw);
				var dx = j.op2(FSub, F64, get(bi, "x"), get(bj, "x"));
				var dy = j.op2(FSub, F64, get(bi, "y"), get(bj, "y"));
				var dz = j.op2(FSub, F64, get(bi, "z"), get(bj, "z"));
				var d2 = j.op2(FAdd, F64, j.op2(FAdd, F64, j.op2(FMul, F64, dx, dx), j.op2(FMul, F64, dy, dy)), j.op2(FMul, F64, dz, dz));
				var mag = j.op2(FDiv, F64, dt, j.op2(FMul, F64, d2, j.op1(FSqrt, F64, d2)));
				var mj = get(bj, "mass");
				var ds = [dx, dy, dz], ks = ["vx", "vy", "vz"];
				for (q in 0...3) put(bi, ks[q], j.op2(FSub, F64, get(bi, ks[q]), j.op2(FMul, F64, j.op2(FMul, F64, ds[q], mj), mag)));
				var mi = get(bi, "mass");
				for (q in 0...3) put(bj, ks[q], j.op2(FAdd, F64, get(bj, ks[q]), j.op2(FMul, F64, j.op2(FMul, F64, ds[q], mi), mag)));
			});
		});
		loop(j.i32(0), n, i -> {
			var b = elem(e, i);
			shaped(b, sw);
			for (d in [["x", "vx"], ["y", "vy"], ["z", "vz"]])
				put(b, d[0], j.op2(FAdd, F64, get(b, d[0]), j.op2(FMul, F64, dt, get(b, d[1]))));
		});
		j.ret(j.i64(UNDEF_W));
		return j.mf;
	}

	// a number argument, either encoding (whatever the variant)
	function numArg(w:Int):Int {
		guard(j.cmp(CUGe, w, j.i64(DBL_OFF)), true);
		return j.op1(BitsToF, F64, j.select(I64, j.cmp(CUGe, w, j.i64(INT_TAG)), j.op1(FToBits, I64, j.op1(I2F, F64, j.op1(Trunc, I32, w))), j.op2(Sub, I64, w, j.i64(DBL_OFF))));
	}
}
