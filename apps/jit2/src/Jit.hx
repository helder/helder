import Rt.*;
import Rt.CCall;
import Rt.W;
import haxe.ds.Vector;
import helder.js.eval.Def;
import helder.js.eval.Op as B;
import hxmc.I64;
import hxmc.Mir;
import hxmc.Opt;
import hxmc.Regalloc;
import hxmc.unsafe.Mem;
import hxmc.unsafe.Ptr;

// A function of the program: its bytecode and, once called, its machine code.
class Fn {
	public static var all:Array<Fn> = [];

	public var code:Code;
	public var id:Int;
	public var entry:Ptr = Ptr.nil();
	public var bytes = 0;

	public function new(code:Code) {
		this.code = code;
		id = all.length;
		all.push(this);
	}
}

// The kinds a value of the bytecode's locals and stack has where the compiler
// knows it: the representation of its MIR value.
class K {
	public static inline var DEAD = 0; // a local not read again: no value
	public static inline var INT = 1; // I32, an int32
	public static inline var NUM = 2; // F64, a number
	public static inline var BOOL = 3; // I32, 0 or 1
	public static inline var WORD = 4; // I64, any value
	public static inline var REF = 5; // I64, a value that is no number

	public static inline function ty(k:Int):MTy return k == INT || k == BOOL ? I32 : k == NUM ? F64 : I64;

	// (a value of kind a can go where b is expected)
	public static inline function fits(a:Int, b:Int):Bool
		return a == b || b == DEAD || (b == WORD && a != DEAD) || (a == INT && b == NUM);
}

// A version of the code from a pc on, for one assignment of kinds to the live
// locals and the stack (basic block versioning): its block, a phi per value.
class Ver {
	public var pc:Int;
	public var kinds:Array<Int>;
	public var block:MBlock;
	public var phis:Array<Int>;

	public function new(pc, kinds, block) {
		this.pc = pc;
		this.kinds = kinds;
		this.block = block;
	}
}

// Bytecode to MIR, a function at a time, at its first call. No interpreter and
// no feedback: kinds come from what the code itself proves and from tests that
// split the code that follows into versions (bounded per pc and per function).
// Frame (words from fp, on the shadow stack, scanned by the collector):
//   0 the callee, 1 this, 2.. the locals (arguments first), then the stack's
//   homes; a call's frame starts after them. A value that may be a reference is
//   stored home before a call that may collect and read back after it.
@:access(hxmc.Opt)
@:hxmc.unsafe(gc)
class Jit {
	public static var verCap = 4; // versions per pc
	public static var verBudget = 4; // versions per function: this many per bytecode op, at most
	public static var dump = false;
	public static var totalBytes = 0;
	public static var totalMs = 0.0;
	public static var compiled = 0;
	static var abi:hxmc.Abi;
	static var scratch:Scratch;

	var fn:Fn;
	var code:Vector<Int>;
	var nloc:Int;
	var mf:MFunc;
	var cur:MBlock;
	var fp:Int;
	var argc:Int;
	var frameWords:Int;
	var live:Array<Vector<Bool>>;
	var vers:Map<Int, Array<Ver>> = new Map();
	var nvers = 0;
	var budget:Int;
	var work:Array<Ver> = [];
	// the state at the op being compiled
	var pc = 0;
	var sp = 0;
	var kind:Array<Int>;
	var val:Array<Int>;
	var homed:Array<Bool>;
	var consts:Map<Int, Int> = new Map(); // const index -> roots word

	function new(fn:Fn) {
		this.fn = fn;
		code = fn.code.code;
		nloc = fn.code.localCount;
		frameWords = 2 + nloc + fn.code.maxStack;
	}

	// ---- the lazy entry: what a function object's entry is until compiled
	@:keep @:hxmc.export("jit2_lazy")
	static function lazy(fp:Ptr, n:Int):I64 {
		var callee = Mem.getI64(fp, 0);
		var f = Fn.all[Mem.getI64(Ptr.ofI64(callee), Obj.W_FN * 8).toInt()];
		if (f.entry.isNull()) {
			var msg = try {
				compile(f);
				null;
			} catch (e:Dynamic) Std.string(e);
			if (msg != null) return error("SyntaxError", "jit2: " + msg);
		}
		Mem.setI64(Ptr.ofI64(callee), Obj.W_ENTRY * 8, f.entry.toI64());
		return CCall.c2(f.entry, fp, n);
	}

	public static function compile(f:Fn) {
		var t0 = haxe.Timer.stamp();
		if (abi == null) {
			abi = hxmc.Abi.get("linux-x86_64");
			abi.framePointers = true;
			scratch = new Scratch(hxmc.Target.selector(abi));
		}
		var j = new Jit(f);
		var mf = j.build();
		if (dump) Sys.stderr().writeString(mf.dump() + "\n");
		var o = new Opt(mf);
		o.run();
		Opt.lowered(mf, false);
		mf.compact();
		if (dump) Sys.stderr().writeString("--- opt\n" + mf.dump() + "\n");
		var isel = hxmc.Target.selector(abi);
		var lf = isel.select(mf, order(mf));
		var ra = new Regalloc(lf, isel, scratch);
		ra.run();
		var obj = new hxmc.Obj();
		hxmc.Target.emitter(abi, obj).func(lf, ra.usedRegs, true);
		var text = obj.section(".text", Text, 16);
		var bytes = text.buf.b, len = text.buf.len;
		if (text.relocs.length > 0) {
			// (x86-64's constants in .rodata, RIP-relative: put after the code)
			var ro:hxmc.Obj.Section = null;
			for (s in obj.sections) if (s.name == ".rodata") ro = s;
			var roAt = (len + ro.align - 1) & -ro.align;
			var out = haxe.io.Bytes.alloc(roAt + ro.buf.len);
			out.blit(0, bytes, 0, len);
			out.blit(roAt, ro.buf.b, 0, ro.buf.len);
			for (r in text.relocs) {
				var at = r.sym.section == text ? 0 : roAt;
				out.setInt32(r.offset, at + r.sym.offset + r.addend - r.offset);
			}
			bytes = out;
			len = out.length;
		}
		var dir = Sys.getEnv("JIT2_CODE_DIR");
		if (dir != null) sys.io.File.saveBytes(dir + "/" + f.id + "_" + f.code.name + ".bin", bytes.sub(0, len));
		f.entry = helder.js.eval.jit.JitMem.emitRawBytes(bytes, len);
		if (f.entry.isNull()) throw "out of code memory";
		f.bytes = len;
		totalBytes += len;
		compiled++;
		totalMs += (haxe.Timer.stamp() - t0) * 1000;
	}

	// blocks in reverse postorder, the cold ones last
	static function order(f:MFunc):Vector<MBlock> {
		var rpo = f.cfg().rpo, r = new Vector<MBlock>(rpo.length), k = 0;
		for (b in rpo) if (!b.cold) r[k++] = b;
		for (b in rpo) if (b.cold) r[k++] = b;
		return r;
	}

	// ---- MIR
	inline function ins(op:Op, ty:MTy):MIns {
		var i = new MIns(op, ty);
		i.id = mf.vals.length;
		i.block = cur;
		mf.vals.push(i);
		cur.ins.push(i);
		return i;
	}

	function i32(v:Int):Int {
		var i = ins(Const, I32);
		i.imm = v;
		return i.id;
	}

	function i64(v:I64):Int {
		var i = ins(Const, I64);
		i.imm = v.toInt();
		i.imm2 = (v >> 32).toInt();
		return i.id;
	}

	function f64(v:Float):Int {
		var i = ins(ConstF, F64);
		i.f = v;
		return i.id;
	}

	function op1(op:Op, ty:MTy, a:Int):Int {
		var i = ins(op, ty);
		i.a = a;
		return i.id;
	}

	function op2(op:Op, ty:MTy, a:Int, b:Int):Int {
		var i = ins(op, ty);
		i.a = a;
		i.b = b;
		return i.id;
	}

	function cmp(c:Cond, a:Int, b:Int):Int {
		var i = ins(Cmp, I32);
		i.imm = c;
		i.a = a;
		i.b = b;
		return i.id;
	}

	function select(ty:MTy, c:Int, a:Int, b:Int):Int {
		var i = ins(Select, ty);
		i.a = c;
		i.b = a;
		i.c = b;
		return i.id;
	}

	function load(base:Int, disp:Int, mem:Int, ty:MTy = I64, size = 8):Int {
		var i = ins(Load, ty);
		i.a = base;
		i.imm = disp;
		i.size = size;
		i.mem = mem;
		return i.id;
	}

	function store(base:Int, disp:Int, v:Int, mem:Int, size = 8) {
		var i = ins(Store, Void);
		i.a = base;
		i.imm = disp;
		i.c = v;
		i.size = size;
		i.mem = mem;
	}

	function call(fnAddr:Int, args:Array<Int>, tys:Array<MTy>, ret:MTy):Int {
		var i = ins(Call, ret);
		i.a = fnAddr;
		i.args = Vector.fromArrayCopy(args);
		i.argTys = Vector.fromArrayCopy(tys);
		return i.id;
	}

	inline function addr(p:Ptr):Int return i64(p.toI64());

	function edge(from:MBlock, to:MBlock) {
		from.succs.push(to);
		to.preds.push(from);
	}

	function jmp(to:MBlock) {
		var i = ins(Jmp, Void);
		i.targets = Vector.fromArrayCopy([to]);
		edge(cur, to);
	}

	function br(c:Int, t:MBlock, f:MBlock) {
		var i = ins(Br, Void);
		i.a = c;
		i.targets = Vector.fromArrayCopy([t, f]);
		edge(cur, t);
		edge(cur, f);
	}

	function block(cold = false):MBlock {
		var b = mf.newBlock();
		b.cold = cold;
		return b;
	}

	function ret(v:Int) {
		var i = ins(Ret, Void);
		i.a = v;
	}

	// ---- words
	function box(k:Int, v:Int):Int {
		return switch k {
			case K.INT: op2(Or, I64, op1(ZExt, I64, v), i64(INT_TAG));
			case K.NUM: select(I64, cmp(FNe, v, v), i64(NAN_WORD), op2(Add, I64, op1(FToBits, I64, v), i64(DBL_OFF)));
			case K.BOOL: select(I64, v, i64(TRUE), i64(FALSE));
			case _: v;
		}
	}

	function toF(k:Int, v:Int):Int return k == K.INT ? op1(I2F, F64, v) : v;

	// the value of slot s as kind k (one it fits)
	function coerce(s:Int, k:Int):Int {
		var have = kind[s];
		if (have == k) return val[s];
		if (k == K.NUM) return toF(have, val[s]);
		return box(have, val[s]);
	}

	inline function word(s:Int):Int return box(kind[s], val[s]);

	// ---- the state
	inline function top(n = 0):Int return nloc + sp - 1 - n;

	function push(k:Int, v:Int) {
		var s = nloc + sp++;
		set(s, k, v);
	}

	inline function set(s:Int, k:Int, v:Int) {
		kind[s] = k;
		val[s] = v;
		homed[s] = false;
	}

	function save():{kind:Array<Int>, val:Array<Int>, homed:Array<Bool>, sp:Int}
		return {kind: kind.copy(), val: val.copy(), homed: homed.copy(), sp: sp};

	function restore(st:{kind:Array<Int>, val:Array<Int>, homed:Array<Bool>, sp:Int}) {
		kind = st.kind.copy();
		val = st.val.copy();
		homed = st.homed.copy();
		sp = st.sp;
	}

	// the version for pc of the state's kinds (dead locals dropped): an existing
	// one it fits, a new one while under the caps, else the generic one (WORD)
	function version(at:Int, cold:Bool, exact = false):Ver {
		var n = nloc + sp, want = [for (s in 0...n) s < nloc && !live[at][s] ? K.DEAD : kind[s]];
		var list = vers.get(at);
		if (list == null) vers.set(at, list = []);
		for (v in list) if (v.kinds.length == n && same(want, v.kinds)) return hot(v, cold);
		if (exact || list.length < verCap && nvers < budget) return made(at, want, list, cold);
		for (v in list) if (v.kinds.length == n && fitsAll(want, v.kinds)) return hot(v, cold);
		return made(at, [for (k in want) k == K.DEAD ? K.DEAD : K.WORD], list, cold);
	}

	static function same(a:Array<Int>, b:Array<Int>):Bool {
		for (i in 0...a.length) if (a[i] != b[i]) return false;
		return true;
	}

	static function fitsAll(a:Array<Int>, b:Array<Int>):Bool {
		for (i in 0...a.length) if (!K.fits(a[i], b[i])) return false;
		return true;
	}

	function hot(v:Ver, cold:Bool):Ver {
		if (!cold) v.block.cold = false;
		return v;
	}

	function made(at:Int, kinds:Array<Int>, list:Array<Ver>, cold:Bool):Ver {
		var save = cur;
		var v = new Ver(at, kinds, block(cold));
		cur = v.block;
		v.phis = [for (k in kinds) if (k == K.DEAD) -1 else ins(Phi, K.ty(k)).id];
		cur = save;
		list.push(v);
		nvers++;
		work.push(v);
		return v;
	}

	// jump to the version of the state at pc `at`, coercing the values to its kinds
	function goto(at:Int, exact = false) {
		var v = version(at, cur.cold, exact);
		var args = [for (s in 0...v.kinds.length) v.kinds[s] == K.DEAD ? -1 : coerce(s, v.kinds[s])];
		var from = cur;
		jmp(v.block);
		for (s in 0...args.length) if (args[s] >= 0) mf.vals[v.phis[s]].addArg(args[s]);
		cur = from;
	}

	// two ways on, each from a copy of the state: f(true) on c != 0, f(false) else;
	// each ends with a goto (or a return)
	function split(c:Int, f:Bool->Void, coldT = false, coldF = false) {
		var st = save();
		var t = block(cur.cold || coldT), e = block(cur.cold || coldF);
		br(c, t, e);
		cur = t;
		f(true);
		restore(st);
		cur = e;
		f(false);
	}

	// ---- build
	function build():MFunc {
		budget = verBudget * code.length + 16;
		liveness();
		mf = new MFunc("js_" + fn.id + "_" + fn.code.name);
		mf.params = Vector.fromArrayCopy([MTy.I64, MTy.I32]);
		mf.ret = I64;
		mf.entry = cur = block();
		var p0 = ins(Param, I64);
		p0.imm = 0;
		fp = p0.id;
		var p1 = ins(Param, I32);
		p1.imm = 1;
		argc = p1.id;
		var n = nloc + fn.code.maxStack;
		kind = [for (_ in 0...n) K.DEAD];
		val = [for (_ in 0...n) -1];
		homed = [for (_ in 0...n) false];
		// (frames past the limit: RangeError)
		var over = block(true), ok = block();
		br(cmp(CUGt, op2(Add, I64, fp, i64((frameWords + 64) * 8)), addr(stackLimit)), over, ok);
		cur = over;
		helper("jit2_stack_overflow", [], [], I64, false);
		ret(i64(HOLE));
		cur = ok;
		var undef = i64(UNDEF);
		for (s in 0...nloc) {
			if (s < fn.code.argCount)
				set(s, K.WORD, select(I64, cmp(CGt, argc, i32(s)), load(fp, (2 + s) * 8, Opt.MFrame), undef));
			else set(s, K.WORD, undef);
			homed[s] = s < fn.code.argCount;
		}
		goto(0);
		while (work.length > 0) {
			var v = work.shift();
			enter(v);
		}
		for (b in mf.blocks) if (b.ins.length > 0 && b.ins[0].op == Phi && b.ins[0].args.length != b.preds.length) throw "phi arity";
		return mf;
	}

	function enter(v:Ver) {
		cur = v.block;
		sp = v.kinds.length - nloc;
		for (s in 0...kind.length) {
			kind[s] = s < v.kinds.length ? v.kinds[s] : K.DEAD;
			val[s] = s < v.kinds.length ? v.phis[s] : -1;
			homed[s] = false;
		}
		pc = v.pc;
		while (step()) {}
	}

	// ---- liveness of the locals, by pc
	function liveness() {
		var n = code.length;
		live = [for (_ in 0...n + 1) new Vector<Bool>(nloc)];
		for (v in live) for (i in 0...nloc) v[i] = false;
		var pcs = [], p = 0;
		while (p < n) {
			pcs.push(p);
			p += 1 + B.SIZE[code[p]];
		}
		var changed = true;
		while (changed) {
			changed = false;
			var k = pcs.length;
			while (k-- > 0) {
				var at = pcs[k], op = code[at], out = new Vector<Bool>(nloc);
				for (i in 0...nloc) out[i] = false;
				for (s in succs(at)) for (i in 0...nloc) if (live[s][i]) out[i] = true;
				var a = code[at + 1], b = code[at + 2];
				switch op {
					case B.put_loc | B.set_loc | B.put_loc_check_init | B.set_loc_uninitialized:
						out[a] = false;
					case B.get_loc | B.get_loc_check | B.put_loc_check | B.inc_loc | B.dec_loc | B.cmp_loc_num_jump
						| B.get_loc_sub_num | B.get_loc_add_num | B.get_loc_field | B.get_loc_length:
						out[a] = true;
					case B.add_loc_loc | B.cmp_loc_loc_jump | B.get_loc_array_el | B.put_array_el_loc_num:
						out[a] = true;
						out[b] = true;
					case _:
				}
				for (i in 0...nloc) if (out[i] != live[at][i]) {
					live[at][i] = out[i];
					changed = true;
				}
			}
		}
	}

	function succs(at:Int):Array<Int> {
		var op = code[at], next = at + 1 + B.SIZE[op];
		return switch op {
			case B.goto_: [code[at + 1]];
			case B.if_false | B.if_true: [next, code[at + 1]];
			case B.cmp_jump: [next, code[at + 3]];
			case B.cmp_loc_num_jump | B.cmp_loc_loc_jump: [next, code[at + 5]];
			case B.return_ | B.return_undef | B.throw_ | B.throw_error: [];
			case _: [next];
		}
	}

	// ---- helpers: calls to the runtime. One that may collect (gc) stores the
	// values that may be references home first and reads them back after.
	function helper(name:String, args:Array<Int>, tys:Array<MTy>, ret:MTy, gc:Bool, keep = 0):Int {
		if (gc) spill(keep);
		store(addr(spAddr), 0, op2(Add, I64, fp, i64(frameWords * 8)), Opt.MOther);
		var r = call(addr(Lib.sym(name)), args, tys, ret);
		if (gc) reload(keep);
		return r;
	}

	// (the stack's top `keep` values are the call's own: neither stored nor read back)
	function spill(keep:Int) {
		for (s in 0...nloc + sp - keep) if (!homed[s] && (kind[s] == K.WORD || kind[s] == K.REF)) {
			store(fp, (2 + s) * 8, val[s], Opt.MFrame);
			homed[s] = true;
		}
	}

	function reload(keep:Int) {
		for (s in 0...nloc + sp - keep) if (kind[s] == K.WORD || kind[s] == K.REF) val[s] = load(fp, (2 + s) * 8, Opt.MFrame);
	}

	// a helper's result HOLE: an exception, passed on to the caller
	function check(r:Int) {
		var t = block(true), ok = block();
		br(cmp(CEq, r, i64(HOLE)), t, ok);
		cur = t;
		ret(i64(HOLE));
		cur = ok;
	}

	function rootConst(ci:Int):Int {
		var r = consts.get(ci);
		if (r == null) {
			var c:Dynamic = fn.code.consts[ci];
			r = root(W.obj(c));
			consts.set(ci, r);
		}
		return r;
	}

	inline function constWord(ci:Int):Int return load(addr(rootAddr(rootConst(ci))), 0, Opt.MCallOnly);

	function key(ci:Int):String {
		var c:Dynamic = fn.code.consts[ci];
		if (Std.isOfType(c, String)) return c;
		if (Std.isOfType(c, helder.js.Sites.Site)) return (c : helder.js.Sites.Site).key;
		if (Std.isOfType(c, helder.js.eval.Resolve.GlobalCache)) return (c : helder.js.eval.Resolve.GlobalCache).name;
		throw "a name constant of an unknown kind";
	}

	function num(v:Float) {
		var i = Std.int(v);
		if (i == v && (i != 0 || 1 / v > 0)) push(K.INT, i32(i)) else push(K.NUM, f64(v));
	}

	// ---- refining: a WORD tested for an int, then a number; the op at pc again,
	// in the version of each outcome. False where the budget is spent.
	function refine(s:Int):Bool {
		if (kind[s] != K.WORD || nvers + 3 > budget) return false;
		var w = val[s];
		split(cmp(CUGe, w, i64(INT_TAG)), isInt -> {
			if (isInt) {
				set(s, K.INT, op1(Trunc, I32, w));
				goto(pc, true);
			} else {
				split(cmp(CUGe, w, i64(DBL_OFF)), isNum -> {
					if (isNum) set(s, K.NUM, op1(BitsToF, F64, op2(Sub, I64, w, i64(DBL_OFF))));
					else set(s, K.REF, w);
					goto(pc, true);
				});
			}
		});
		return true;
	}

	inline function isNumK(k:Int):Bool return k == K.INT || k == K.NUM;

	// ---- arithmetic. a, b: slots; the result pushed after both are popped
	static inline var ADD = 0;
	static inline var SUB = 1;
	static inline var MUL = 2;
	static inline var DIV = 3;
	static inline var MOD = 4;
	static inline var AND = 5;
	static inline var OR = 6;
	static inline var XOR = 7;
	static inline var SHL = 8;
	static inline var SAR = 9;
	static inline var SHR = 10;
	static inline var LT = 11;
	static inline var LE = 12;
	static inline var GT = 13;
	static inline var GE = 14;
	static inline var SEQ = 15;
	static inline var SNE = 16;
	static inline var EQ = 17;
	static inline var NE = 18;

	// the operands' kinds made known where a test can (refine); true: refined,
	// the op compiled again in each outcome's version
	function needNums(a:Int, b:Int, op:Int):Bool {
		if ((op == SEQ || op == SNE) && !isNumK(kind[a]) && !isNumK(kind[b])) return false;
		return refine(a) || refine(b);
	}

	// a op b (slots); the operands popped (pop), the result pushed, then k() in
	// each way the result's kind went: true where it went one way and the code
	// goes on here, false where it split (each way then went on to next)
	function binary(op:Int, a:Int, b:Int, pop:Int, next:Int, k:Void->Void):Bool {
		var ka = kind[a], kb = kind[b], va = val[a], vb = val[b];
		inline function two(c:Int, f:Bool->Void, coldF = false) {
			split(c, w -> {
				f(w);
				k();
				if (!ended()) goto(next);
			}, false, coldF);
		}
		sp -= pop;
		if (ka == K.INT && kb == K.INT && op <= MUL) {
			var t, ok;
			var cb = constOf(vb);
			if (op == MUL) {
				var w = op2(Mul, I64, op1(SExt, I64, va), op1(SExt, I64, vb));
				t = op1(Trunc, I32, w);
				ok = cmp(CEq, op1(SExt, I64, t), w);
				// (a product 0 of a negative factor is -0; not where the other is a positive constant)
				if (cb == null || cb <= 0) ok = op2(And, I32, ok, op2(Or, I32, cmp(CNe, t, i32(0)), cmp(CGe, op2(Or, I32, va, vb), i32(0))));
			} else {
				t = op2(op == ADD ? Add : Sub, I32, va, vb);
				if (cb != null && cb != 0x80000000) {
					// (a constant: one comparison of the other operand)
					var c = op == ADD ? cb : -cb;
					ok = c > 0 ? cmp(CLe, va, i32(0x7FFFFFFF - c)) : cmp(CGe, va, i32(0x80000000 - c));
				} else {
					// (overflow: the result's sign differs from both operands' (add), from a's where b's differs (sub))
					var x = op == ADD ? op2(And, I32, op2(Xor, I32, va, t), op2(Xor, I32, vb, t)) : op2(And, I32, op2(Xor, I32, va, vb), op2(Xor, I32, va, t));
					ok = cmp(CGe, x, i32(0));
				}
			}
			two(ok, fits -> if (fits) push(K.INT, t) else push(K.NUM, fop(op, op1(I2F, F64, va), op1(I2F, F64, vb))), true);
			return false;
		}
		if (isNumK(ka) && isNumK(kb)) {
			var fa = toF(ka, va), fb = toF(kb, vb);
			if (op <= DIV) push(K.NUM, fop(op, fa, fb));
			else if (op == MOD) {
				if (ka == K.INT && kb == K.INT) {
					// (a non-negative int modulo a positive one: an int)
					two(op2(And, I32, cmp(CGe, va, i32(0)), cmp(CGt, vb, i32(0))), ints -> if (ints) push(K.INT, op2(Rem, I32, va, vb)) else push(K.NUM, fmod(fa, fb)));
					return false;
				}
				push(K.NUM, fmod(fa, fb));
			} else if (op <= SHR) {
				var ia = ka == K.INT ? va : int32(fa), ib = kb == K.INT ? vb : int32(fb);
				switch op {
					case AND: push(K.INT, op2(And, I32, ia, ib));
					case OR: push(K.INT, op2(Or, I32, ia, ib));
					case XOR: push(K.INT, op2(Xor, I32, ia, ib));
					case SHL: push(K.INT, op2(Shl, I32, ia, ib));
					case SAR: push(K.INT, op2(Sar, I32, ia, ib));
					case _:
						var r = op2(Shr, I32, ia, ib);
						two(cmp(CGe, r, i32(0)), small -> if (small) push(K.INT, r) else push(K.NUM, op1(I2F, F64, op1(ZExt, I64, r))));
						return false;
				}
			} else if (ka == K.INT && kb == K.INT) push(K.BOOL, cmp(icond(op), va, vb));
			else push(K.BOOL, cmp(fcond(op), fa, fb));
			return true;
		}
		if ((op == SEQ || op == SNE) && ka == K.BOOL && kb == K.BOOL) {
			push(K.BOOL, cmp(op == SEQ ? CEq : CNe, va, vb));
			return true;
		}
		var wa = box(ka, va), wb = box(kb, vb);
		if (op == SEQ || op == SNE) {
			var r = helper("jit2_strict_eq", [wa, wb], [I64, I64], I32, false);
			push(K.BOOL, op == SEQ ? r : op2(Xor, I32, r, i32(1)));
			return true;
		}
		// (the operands are the call's: not stored home)
		sp += pop;
		var r = helper("jit2_binary", [i32(op), wa, wb], [I32, I64, I64], I64, true, pop);
		sp -= pop;
		check(r);
		push(K.WORD, r);
		return true;
	}

	// (an I32 constant's value, else null)
	function constOf(v:Int):Null<Int> {
		var i = mf.vals[v];
		return i.op == Const && i.ty == I32 ? i.imm : null;
	}

	inline function ended():Bool return cur.ins.length > 0 && cur.ins[cur.ins.length - 1].isTerm();

	// binary, then k() where it did not split: true where the code goes on here
	function arith(op:Int, a:Int, b:Int, pop:Int, next:Int, k:Void->Void):Bool {
		if (!binary(op, a, b, pop, next, k)) return false;
		k();
		return !ended();
	}

	function fop(op:Int, a:Int, b:Int):Int return op2(op == ADD ? FAdd : op == SUB ? FSub : op == MUL ? FMul : FDiv, F64, a, b);

	function fmod(a:Int, b:Int):Int return helper("jit2_fmod", [a, b], [F64, F64], F64, false);

	// ToInt32 of a double: truncated to 64 bits, its low half (exact below 2^63;
	// NaN, the infinities and the rest give 2^63's pattern: the runtime's)
	function int32(f:Int):Int {
		var t = op1(F2I, I64, f);
		var r = new MIns(Phi, I32);
		var fast = op1(Trunc, I32, t);
		var slow = block(true), done = block();
		br(cmp(CNe, t, i64((1 : I64) << 63)), done, slow);
		cur = slow;
		var s = helper("jit2_to_int32", [f], [F64], I32, false);
		jmp(done);
		cur = done;
		r.id = mf.vals.length;
		r.block = done;
		mf.vals.push(r);
		done.ins.push(r);
		r.args = Vector.fromArrayCopy([fast, s]);
		return r.id;
	}

	static function icond(op:Int):Cond return op == LT ? CLt : op == LE ? CLe : op == GT ? CGt : op == GE ? CGe : op == SEQ || op == EQ ? CEq : CNe;

	static function fcond(op:Int):Cond return op == LT ? FLt : op == LE ? FLe : op == GT ? FGt : op == GE ? FGe : op == SEQ || op == EQ ? FEq : FNe;

	// a value's truth, as an I32 (false: refined)
	function truth(s:Int):Int {
		var v = val[s];
		return switch kind[s] {
			case K.BOOL: v;
			case K.INT: cmp(CNe, v, i32(0));
			case K.NUM: op2(And, I32, cmp(FNe, v, f64(0)), cmp(FEq, v, v));
			case _: helper("jit2_truthy", [v], [I64], I32, false);
		}
	}

	// ---- calls: the callee's frame after this one's
	function callJs(argcN:Int, fnSlot:Int, thisV:Int) {
		var out = op2(Add, I64, fp, i64(frameWords * 8));
		var f = word(fnSlot);
		var args = [for (i in 0...argcN) word(top(argcN - 1 - i))];
		var consumed = nloc + sp - fnSlot;
		spill(consumed);
		store(out, 0, f, Opt.MFrame);
		store(out, 8, thisV, Opt.MFrame);
		for (i in 0...argcN) store(out, (2 + i) * 8, args[i], Opt.MFrame);
		// (a function object: a reference to slots whose shape's class is FUNCTION)
		var notFn = block(true), isRef = block(), isObj = block(), isFn = block();
		br(cmp(CULt, op2(Sub, I64, f, i64(UNDEF + 1)), i64(((1 : I64) << 48) - UNDEF - 1)), isRef, notFn);
		cur = isRef;
		br(cmp(CEq, load(f, -8, Opt.MConst, I32, 2), i32(Obj.T_WORDS)), isObj, notFn);
		cur = isObj;
		br(cmp(CEq, op2(And, I32, op2(Shr, I32, load(f, 0, Opt.MField, I32, 4), i32(24)), i32(0xFF)), i32(Obj.FUNCTION)), isFn, notFn);
		cur = notFn;
		helper("jit2_not_callable", [f], [I64], I64, false);
		ret(i64(HOLE));
		cur = isFn;
		var entry = load(f, Obj.W_ENTRY * 8, Opt.MField);
		store(addr(spAddr), 0, op2(Add, I64, out, i64((2 + argcN) * 8)), Opt.MOther);
		var r = call(entry, [out, i32(argcN)], [I64, I32], I64);
		check(r);
		sp -= consumed;
		reload(0);
		push(K.WORD, r);
	}

	// ---- one op; false at the end of the version
	function step():Bool {
		var op = code[pc], next = pc + 1 + B.SIZE[op];
		var a = code[pc + 1];
		switch op {
			case B.nop | B.line_num:
			case B.push_num:
				num(fn.code.numConsts[a]);
			case B.push_const:
				push(K.WORD, constWord(a));
			case B.undefined:
				push(K.WORD, i64(UNDEF));
			case B.null_:
				push(K.WORD, i64(NULL));
			case B.push_true:
				push(K.BOOL, i32(1));
			case B.push_false:
				push(K.BOOL, i32(0));
			case B.push_this:
				push(K.WORD, load(fp, 8, Opt.MFrame));
			case B.drop:
				sp--;
			case B.dup:
				push(kind[top()], val[top()]);
			case B.nip:
				var t = top();
				set(t - 1, kind[t], val[t]);
				sp--;
			case B.swap:
				var x = top(), y = top(1), k = kind[x], v = val[x];
				set(x, kind[y], val[y]);
				set(y, k, v);
			case B.get_loc | B.get_loc_check:
				if (op == B.get_loc_check && !uninitCheck(a)) return false;
				push(kind[a], val[a]);
			case B.put_loc | B.put_loc_check | B.put_loc_check_init:
				var t = top();
				set(a, kind[t], val[t]);
				sp--;
			case B.set_loc:
				var t = top();
				set(a, kind[t], val[t]);
			case B.set_loc_uninitialized:
				set(a, K.WORD, i64(HOLE));
			case B.inc_loc | B.dec_loc:
				if (refine(a)) return false;
				if (!isNumK(kind[a])) set(a, K.NUM, helper("jit2_to_number", [word(a)], [I64], F64, true));
				push(kind[a], val[a]);
				num(op == B.inc_loc ? 1 : -1);
				if (!arith(ADD, top(1), top(), 2, next, () -> putLoc(a))) return false;
			case B.add_loc_loc:
				var b = code[pc + 2];
				if (needNums(a, b, ADD)) return false;
				push(kind[a], val[a]);
				push(kind[b], val[b]);
				if (!arith(ADD, top(1), top(), 2, next, () -> putLoc(a))) return false;
			case B.get_loc_sub_num | B.get_loc_add_num:
				if (refine(a)) return false;
				push(kind[a], val[a]);
				num(fn.code.numConsts[code[pc + 2]]);
				if (!arith(op == B.get_loc_sub_num ? SUB : ADD, top(1), top(), 2, next, () -> {})) return false;
			case B.add | B.sub | B.mul | B.div | B.mod | B.and | B.or | B.xor | B.shl | B.sar | B.shr | B.lt | B.lte
				| B.gt | B.gte | B.strict_eq | B.strict_neq | B.eq | B.neq:
				var o = switch op {
					case B.add: ADD;
					case B.sub: SUB;
					case B.mul: MUL;
					case B.div: DIV;
					case B.mod: MOD;
					case B.and: AND;
					case B.or: OR;
					case B.xor: XOR;
					case B.shl: SHL;
					case B.sar: SAR;
					case B.shr: SHR;
					case B.lt: LT;
					case B.lte: LE;
					case B.gt: GT;
					case B.gte: GE;
					case B.strict_eq: SEQ;
					case B.strict_neq: SNE;
					case B.eq: EQ;
					case _: NE;
				}
				if (o != EQ && o != NE && needNums(top(1), top(), o)) return false;
				if (!arith(o, top(1), top(), 2, next, () -> {})) return false;
			case B.neg | B.plus:
				var t = top();
				if (refine(t)) return false;
				if (!isNumK(kind[t])) set(t, K.NUM, helper("jit2_to_number", [word(t)], [I64], F64, true, 1));
				if (op == B.neg) {
					if (kind[t] == K.INT) {
						// (-0 and -(-2^31) are no ints)
						var v = val[t];
						sp--;
						split(op2(And, I32, cmp(CNe, v, i32(0)), cmp(CNe, v, i32(0x80000000))), ok -> {
							if (ok) push(K.INT, op2(Sub, I32, i32(0), v)) else push(K.NUM, op1(FNeg, F64, op1(I2F, F64, v)));
							goto(next);
						});
						return false;
					}
					set(t, K.NUM, op1(FNeg, F64, val[t]));
				}
			case B.not:
				var t = top();
				if (refine(t)) return false;
				if (!isNumK(kind[t])) set(t, K.NUM, helper("jit2_to_number", [word(t)], [I64], F64, true, 1));
				set(t, K.INT, op2(Xor, I32, kind[t] == K.INT ? val[t] : int32(val[t]), i32(-1)));
			case B.lnot:
				var t = top();
				set(t, K.BOOL, op2(Xor, I32, truth(t), i32(1)));
			case B.inc | B.dec | B.post_inc | B.post_dec:
				var t = top();
				if (refine(t)) return false;
				if (!isNumK(kind[t])) set(t, K.NUM, helper("jit2_to_number", [word(t)], [I64], F64, true, 1));
				if (op == B.post_inc || op == B.post_dec) push(kind[t], val[t]);
				num(op == B.inc || op == B.post_inc ? 1 : -1);
				if (!arith(ADD, top(1), top(), 2, next, () -> {})) return false;
			case B.if_false | B.if_true:
				var t = top();
				if (kind[t] == K.WORD && refineBool(t)) return false;
				var c = truth(t);
				sp--;
				branch(c, op == B.if_true, a, next);
				return false;
			case B.goto_:
				goto(a);
				return false;
			case B.cmp_jump:
				if (needNums(top(1), top(), [LT, LE, GT, GE, SEQ, SNE][a])) return false;
				compare(a, top(1), top(), 2, code[pc + 2] != 0, code[pc + 3], next);
				return false;
			case B.cmp_loc_num_jump:
				if (refine(a)) return false;
				num(fn.code.numConsts[code[pc + 2]]);
				compare(code[pc + 3], a, top(), 1, code[pc + 4] != 0, code[pc + 5], next);
				return false;
			case B.cmp_loc_loc_jump:
				var b = code[pc + 2];
				if (needNums(a, b, [LT, LE, GT, GE, SEQ, SNE][code[pc + 3]])) return false;
				compare(code[pc + 3], a, b, 0, code[pc + 4] != 0, code[pc + 5], next);
				return false;
			case B.return_:
				ret(word(top()));
				return false;
			case B.return_undef:
				ret(i64(UNDEF));
				return false;
			case B.call | B.call_method:
				var fnSlot = op == B.call ? top(a) : top(a);
				var thisV = op == B.call ? i64(UNDEF) : word(top(a + 1));
				callJs(a, fnSlot, thisV);
				if (op == B.call_method) {
					var t = top();
					sp--;
					var s = top();
					set(s, kind[t], val[t]);
				}
			case B.get_var | B.get_var_undef:
				var cell = addr(rootAddr(global(key(a))));
				var v = load(cell, 0, Opt.MGlobal);
				if (op == B.get_var) {
					var bad = block(true), ok = block();
					br(cmp(CEq, v, i64(HOLE)), bad, ok);
					cur = bad;
					helper("jit2_not_defined", [constWord(a)], [I64], I64, false);
					ret(i64(HOLE));
					cur = ok;
				} else v = select(I64, cmp(CEq, v, i64(HOLE)), i64(UNDEF), v);
				push(K.WORD, v);
			case B.put_var | B.put_var_init:
				store(addr(rootAddr(global(key(a)))), 0, word(top()), Opt.MGlobal);
				sp--;
			case B.global_decl:
				declare(fn.code.consts[a]);
			case B.fclosure:
				var c:Code = fn.code.consts[a];
				if (c.closureVars != null && c.closureVars.length > 0) throw "unsupported: closures";
				var f = new Fn(c);
				var r = helper("jit2_new_fn", [i32(f.id)], [I32], I64, true);
				push(K.WORD, r);
			case B.get_field | B.get_field2:
				var o = word(top());
				var r = helper("jit2_get_field", [o, constWord(a)], [I64, I64], I64, false);
				check(r);
				if (op == B.get_field) set(top(), K.WORD, r) else push(K.WORD, r);
			default:
				throw "unsupported op " + B.NAMES[op] + " in " + fn.code.name;
		}
		pc = next;
		return true;
	}

	// (the top of the stack put in local l)
	function putLoc(l:Int) {
		var t = top();
		set(l, kind[t], val[t]);
		sp--;
	}

	function uninitCheck(l:Int):Bool {
		if (kind[l] != K.WORD) return true;
		var bad = block(true), ok = block();
		br(cmp(CEq, val[l], i64(HOLE)), bad, ok);
		cur = bad;
		helper("jit2_uninit", [], [], I64, false);
		ret(i64(HOLE));
		cur = ok;
		return true;
	}

	// a WORD tested as a condition: true, false, else as a number (refine) or by the runtime
	function refineBool(s:Int):Bool {
		if (nvers + 2 > budget) return false;
		var w = val[s];
		split(cmp(CEq, op2(Or, I64, w, i64(1)), i64(TRUE)), isBool -> {
			if (isBool) set(s, K.BOOL, cmp(CEq, w, i64(TRUE)));
			else set(s, K.REF, w);
			goto(pc, true);
		});
		return true;
	}

	function branch(c:Int, jumpIf:Bool, target:Int, next:Int) {
		split(c, t -> goto(t == jumpIf ? target : next));
	}

	// a comparison of slots a and b, the operands popped (pop), then a branch
	function compare(kindOp:Int, a:Int, b:Int, pop:Int, jumpIf:Bool, target:Int, next:Int) {
		var o = [LT, LE, GT, GE, SEQ, SNE][kindOp];
		var k = () -> {
			var c = truth(top());
			sp--;
			branch(c, jumpIf, target, next);
		};
		arith(o, a, b, pop, next, k);
	}

	// ---- globals: a cell per name in the roots area
	public static var globals:Map<String, Int> = new Map();

	public static function global(name:String):Int {
		var r = globals.get(name);
		if (r == null) globals.set(name, r = root(W.of(HOLE)));
		return r;
	}

	function declare(d:GlobalDecl) {
		for (i in 0...d.names.length) {
			var cell = global(d.names[i]);
			switch d.kinds[i] {
				case 1:
					var f = new Fn(fn.code.consts[d.pool[i]]);
					Mem.setI64(rootAddr(cell), 0, Obj.newFn(Lib.sym("jit2_lazy"), f.id, special(NULL)).bits());
				case 0:
					if (Mem.getI64(rootAddr(cell), 0) == (HOLE : I64)) Mem.setI64(rootAddr(cell), 0, UNDEF);
				case _:
			}
		}
	}
}
