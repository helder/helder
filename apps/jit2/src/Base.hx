import Rt.*;
import Rt.W;
import Jit.Fn;
import Jit.K;
import Jit.Exit;
import helder.js.eval.Op as Bc;
import hxmc.I64;
import hxmc.unsafe.Mem;
import hxmc.unsafe.Ptr;
import hxmc.x64.Asm;
import hxmc.x64.Asm.CC;
import hxmc.x64.Asm.Mem as M;

// The baseline as templates (--base-emit, EXPERIMENTS E25): each bytecode op
// emitted straight to x86-64 from its operands' frame slots, through fixed
// registers, without MIR, SSA or register allocation. Every value lives in
// its frame home at every op boundary, so that a resume or an exit at any
// loop header finds the frame as the MIR baseline's generic code leaves it.
// The semantics stay the runtime's: an op not on its int fast path calls the
// same helpers the MIR baseline calls (jit2_binary, jit2_ic_read, ...), with
// the same caches (Jit.ic, by pc and order) and outcome cells
// (Jit.outcomeCell, by pc and slot), so that the optimized tier reads the
// same feedback. A function with an op not here is compiled by the MIR
// baseline (`unsupported`).
//
// Registers: rbx the frame, r12 the roots area, r13 the shadow stack pointer
// cell, r14 the frame's end (the callee's frame, what sp is set to around a
// helper), r15 INT_TAG; rax, rcx, rdx, rsi, rdi, r8, r9 scratch. Native
// frame: rbp, the five saved, then [rsp] argc, [rsp+8] and [rsp+16] the
// prologue's temporaries.
@:access(Jit)
class Base {
	public static var on = false;
	// (resume entries at every pc, not only at loop headers: --base-any-pc)
	public static var anyPc = false;
	public static var inlineIc = true;
	public static var compiled = 0;
	public static var fallbacks = 0;
	public static var ms = 0.0;
	public static var bytes = 0;
	public static var why:Map<String, Int> = new Map();

	static inline var FP = Asm.RBX;
	static inline var ROOTS = Asm.R12;
	static inline var SPC = Asm.R13;
	static inline var END = Asm.R14;
	static inline var TAG = Asm.R15;
	static inline var RAX = Asm.RAX;
	static inline var RCX = Asm.RCX;
	static inline var RDX = Asm.RDX;
	static inline var RSI = Asm.RSI;
	static inline var RDI = Asm.RDI;
	static inline var R8 = Asm.R8;
	static inline var R9 = Asm.R9;

	var j:Jit;
	var f:Fn;
	var a:Asm;
	var code:haxe.ds.Vector<Int>;
	var nloc:Int;
	var fw:Int;
	// the states the code is in at its pcs (versions, by the stack's depth and
	// catch marks: one per pc but in finally blocks, entered at several), each
	// emitted once; the state at the op being emitted
	var states:Array<St> = [];
	var stateOf:Map<String, Int> = new Map();
	var cur:St;
	// (the states gosubs return to, by return address)
	var rets:Array<Int> = [];
	var cold:Array<Void->Void> = [];
	var raiseL:Map<String, Int> = new Map();
	var epi:Int;
	var pc = 0;
	var top = false; // (fn.top: no counters, no outcome cells)

	function new(j:Jit) {
		this.j = j;
		f = j.fn;
		code = j.code;
		nloc = j.nloc;
		fw = j.frameWords;
		top = f.top;
	}

	// the baseline of j's function, its code's bytes; null where it has an op
	// not here (then the MIR baseline's)
	public static function emit(j:Jit):Null<{bytes:haxe.io.Bytes, len:Int}> {
		var t0 = haxe.Timer.stamp();
		var b = new Base(j);
		var bad = b.unsupported();
		if (bad != null) {
			fallbacks++;
			why.set(bad, (why.exists(bad) ? why.get(bad) : 0) + 1);
			return null;
		}
		var r = b.gen();
		compiled++;
		bytes += r.len;
		ms += (haxe.Timer.stamp() - t0) * 1000;
		return r;
	}

	// ---- what the templates cover, and the stack's depth by pc
	function unsupported():Null<String> {
		if (Jit.outcomeCounts || !Jit.baseGeneric || !Jit.baseResume || !Jit.lazyVers) return "flags";
		var n = code.length;
		var work = [];
		var bad:String = null;
		var from:St = null;
		// (r: return addresses on the stack)
		function reach(p:Int, d:Int, m:Array<Int>, r:Int):Int {
			if (p > n) return -1;
			// (a mark popped as any value is: drop pops a try's at its end)
			if (m.length > 0 && (m[m.length - 1] >> 16) >= nloc + d) m = [for (x in m) if ((x >> 16) < nloc + d) x];
			var k = p + "|" + d + "|" + m.join(",");
			var id = stateOf.get(k);
			if (id == null) {
				if (states.length > 4 * n + 64) {
					bad = "states";
					return -1;
				}
				id = states.length;
				states.push(new St(p, d, m, r));
				stateOf.set(k, id);
				work.push(id);
			} else if (states[id].r != r) bad = "finally";
			if (from != null) from.succ.set(p, id);
			return id;
		}
		reach(0, 0, [], 0);
		while (work.length > 0 && bad == null) {
			var st = states[work.pop()];
			from = st;
			var p = st.pc, d = st.d, m = st.m, r = st.r;
			if (p >= n) continue;
			var op = code[p], next = p + 1 + Bc.SIZE[op], x = code[p + 1];
			if (!covered(op, p)) return #if helder_eval_dump Bc.NAMES[op] #else "op " + op #end;
			var e = switch op {
				case Bc.call: -x;
				case Bc.call_method | Bc.call_constructor: -x - 1;
				case Bc.array_from: 1 - x;
				case _: Bc.STACK[op];
			}
			switch op {
				case Bc.return_ | Bc.return_undef | Bc.throw_ | Bc.ret:
				case Bc.gosub:
					// (a finally: entered with its return address on the stack, an int
					// word, the index of the state to return to, which ret dispatches on)
					reach(x, d + 1, m, r + 1);
					st.ret = rets.length;
					rets.push(reach(next, d, m, r));
				case Bc.goto_:
					reach(x, d + e, m, r);
				case Bc.if_false | Bc.if_true:
					reach(x, d + e, m, r);
					reach(next, d + e, m, r);
				case Bc.cmp_jump:
					reach(code[p + 3], d + e, m, r);
					reach(next, d + e, m, r);
				case Bc.cmp_loc_num_jump | Bc.cmp_loc_loc_jump:
					reach(code[p + 5], d + e, m, r);
					reach(next, d + e, m, r);
				case Bc.catch_:
					var mark:helder.js.eval.Resolve.CatchMark = f.code.consts[x];
					if (mark.pos == 0) return "iterator mark";
					// (the handler: the mark's slot the exception's, the mark gone)
					reach(mark.pos, d + 1, m, r);
					reach(next, d + 1, m.concat([(nloc + d) * 65536 + mark.pos]), r);
				case Bc.nip_catch:
					if (m.length == 0) return "nip_catch";
					var ms = m[m.length - 1] >> 16;
					reach(next, ms + 1 - nloc, m.slice(0, m.length - 1), r);
				case _:
					reach(next, d + e, m, r);
			}
		}
		from = null;
		if (Sys.getEnv("JIT2_BASE_STATES") != null) for (st in states) Sys.stderr().writeString('${f.code.name} ${st.pc} op=${code[st.pc]} d=${st.d} m=${st.m} r=${st.r}\n');
		return bad;
	}

	function covered(op:Int, p:Int):Bool {
		return switch op {
			case Bc.nop | Bc.line_num | Bc.push_num | Bc.push_const | Bc.undefined | Bc.null_ | Bc.push_true | Bc.push_false | Bc.push_this | Bc.drop
				| Bc.dup | Bc.nip | Bc.swap | Bc.insert2 | Bc.insert3 | Bc.dup1 | Bc.dup2 | Bc.nip1 | Bc.rot3l | Bc.rot3r | Bc.perm3 | Bc.perm4 | Bc.perm5
				| Bc.get_loc | Bc.get_loc_check | Bc.put_loc | Bc.put_loc_check | Bc.put_loc_check_init | Bc.set_loc | Bc.set_loc_uninitialized
				| Bc.inc_loc | Bc.dec_loc | Bc.add_loc_loc | Bc.get_loc_sub_num | Bc.get_loc_add_num | Bc.add | Bc.sub | Bc.mul | Bc.div | Bc.mod
				| Bc.and | Bc.or | Bc.xor | Bc.shl | Bc.sar | Bc.shr | Bc.lt | Bc.lte | Bc.gt | Bc.gte | Bc.strict_eq | Bc.strict_neq | Bc.eq | Bc.neq
				| Bc.neg | Bc.plus | Bc.not | Bc.lnot | Bc.inc | Bc.dec | Bc.post_inc | Bc.post_dec | Bc.if_false | Bc.if_true | Bc.goto_
				| Bc.cmp_jump | Bc.cmp_loc_num_jump | Bc.cmp_loc_loc_jump | Bc.return_ | Bc.return_undef | Bc.call | Bc.call_method
				| Bc.call_constructor | Bc.get_var | Bc.get_var_undef | Bc.put_var | Bc.put_var_init | Bc.global_decl | Bc.fclosure
				| Bc.get_var_ref | Bc.get_var_ref_check | Bc.put_var_ref | Bc.set_var_ref | Bc.put_var_ref_check | Bc.inc_var_ref
				| Bc.get_cell | Bc.get_cell_check | Bc.put_cell | Bc.set_cell | Bc.put_cell_check | Bc.new_cell | Bc.new_cell_uninit
				| Bc.close_loc | Bc.object | Bc.array_from | Bc.typeof_ | Bc.throw_ | Bc.is_undefined_or_null | Bc.is_undefined | Bc.is_null
				| Bc.instanceof_ | Bc.in_ | Bc.to_string | Bc.catch_ | Bc.nip_catch | Bc.check_ctor | Bc.rest | Bc.get_super | Bc.init_ctor
				| Bc.set_name | Bc.for_in_start | Bc.for_in_next | Bc.get_field | Bc.get_field2 | Bc.get_loc_field | Bc.get_this_field
				| Bc.get_length | Bc.get_loc_length | Bc.put_field | Bc.define_field | Bc.get_array_el | Bc.get_array_el2 | Bc.get_loc_array_el
				| Bc.get_array_el3 | Bc.put_array_el | Bc.put_array_el_loc_num | Bc.gosub | Bc.ret:
				true;
			case Bc.special_object: code[p + 1] >= 1 && code[p + 1] <= 3;
			case Bc.define_method: code[p + 2] & 3 == 0;
			case Bc.define_class: p >= 2 && code[p - 2] == Bc.push_const && Std.isOfType(f.code.consts[code[p - 1]], helder.js.eval.Def.Code);
			case _: false;
		}
	}

	// ---- operands
	inline function slot(s:Int):M return new M(FP, (2 + s) * 8);

	inline function rootM(i:Int):M return new M(ROOTS, i * 8);

	inline function topS(n = 0):Int return nloc + cur.d - 1 - n;

	function imm64(r:Int, v:I64)
		a.movRI64(r, v.toInt(), (v >> 32).toInt());

	function ld(r:Int, s:Int)
		a.load(8, r, slot(s));

	function st(s:Int, r:Int)
		a.store(8, slot(s), r);

	function stI(s:Int, v:Int)
		a.storeI(8, slot(s), v);

	function mov(dst:Int, src:Int)
		if (dst != src) a.store(8, slot(dst), RAX) else {};

	function copy(dst:Int, src:Int) {
		if (dst == src) return;
		ld(RAX, src);
		st(dst, RAX);
	}

	// (an operand: a slot, or with s < 0 the word w)
	function ldOp(r:Int, s:Int, w:I64) if (s >= 0) ld(r, s) else imm64(r, w);

	static function numWord(v:Float):I64 return Rt.ofNum(v).bits();

	function constNum(ci:Int):I64 return numWord(f.code.numConsts[ci]);

	function strRoot(name:String):Int {
		var r = Jit.strRoots.get(name);
		if (r == null) Jit.strRoots.set(name, r = root(W.str(name)));
		return r;
	}

	// (the label of the state the current one goes to at pc t)
	function L(t:Int):Int return states[cur.succ.get(t)].label;

	// ---- calls of the runtime
	function callH(name:String) {
		a.store(8, new M(SPC, 0), END);
		imm64(RAX, Lib.sym(name).toI64());
		a.callR(RAX);
	}

	// (the op's exception: to the innermost catch mark at pc, else HOLE returned)
	function raiseLabel():Int {
		var m = cur.m;
		var key = m.length == 0 ? -1 : m[m.length - 1];
		var mk = m.join(",");
		var l = raiseL.get(mk);
		if (l != null) return l;
		l = a.newLabel();
		raiseL.set(mk, l);
		// (the handler's state: the mark's slot the exception's, the marks below)
		var hs = key < 0 ? null : states[stateOf.get((key & 0xFFFF) + "|" + ((key >> 16) + 1 - nloc) + "|" + m.slice(0, m.length - 1).join(","))];
		cold.push(() -> {
			a.bind(l);
			if (key < 0) {
				a.aluRR(Asm.XOR, 4, RAX, RAX);
				a.jmp(epi);
			} else {
				a.load(8, RAX, rootM(0));
				a.storeI(8, rootM(0), HOLE);
				st(key >> 16, RAX);
				a.jmp(hs.label);
			}
		});
		return l;
	}

	function check() {
		a.testRR(8, RAX, RAX);
		a.jcc(CC.E, raiseLabel());
	}

	// (a helper that sets the pending exception, then the throw)
	function throwing(name:String) {
		callH(name);
		a.jmp(raiseLabel());
	}

	// ---- feedback
	// (the word in rax: its outcome, INT_TAG | 1 int, 2 number, 4 other, or'ed
	// into roots word cell; rcx, rdx, rsi clobbered)
	function recordRax(cell:Int) {
		a.movRR(8, RCX, RAX);
		a.shiftI(Asm.SHR, 8, RCX, 48);
		a.movRI(4, RDX, 4);
		a.movRI(4, RSI, 2);
		a.aluRI(Asm.CMP, 4, RCX, 2);
		a.cmovRR(CC.AE, 4, RDX, RSI);
		a.movRI(4, RSI, 1);
		a.aluRI(Asm.CMP, 4, RCX, 0xFFFF);
		a.cmovRR(CC.E, 4, RDX, RSI);
		a.aluRR(Asm.OR, 8, RDX, TAG);
		a.aluMR(Asm.OR, 8, rootM(cell), RDX);
	}

	// (Jit.refine's recording, as the generic baseline does it)
	function refine(s:Int) {
		if (top) return;
		var cell = j.outcomeCell(s);
		ld(RAX, s);
		recordRax(cell);
	}

	// (Jit.needNums; a strict compare's operands too, which the optimized
	// code refines where the other is a number kind, E32)
	function needNums(x:Int, y:Int, o:Int) {
		refine(x);
		refine(y);
	}

	// ---- the code
	function gen():{bytes:haxe.io.Bytes, len:Int} {
		a = new Asm();
		a.reset();
		var n = code.length;
		for (st in states) st.label = a.newLabel();
		epi = a.newLabel();
		j.liveness();
		var headers = [for (_ in 0...n + 1) false];
		var extra = 4;
		var p = 0;
		while (p < n) {
			if (states.length > 0) for (t in j.succs(p)) if (t <= p) headers[t] = true;
			var op = code[p];
			if (op == Bc.call || op == Bc.call_method || op == Bc.call_constructor) extra = Std.int(Math.max(extra, code[p + 1] + 4));
			if (op == Bc.fclosure) {
				var c:helder.js.eval.Def.Code = f.code.consts[code[p + 1]];
				if (c.closureVars != null) extra = Std.int(Math.max(extra, c.closureVars.length + 2));
			}
			if (op == Bc.array_from) extra = Std.int(Math.max(extra, 4));
			p += 1 + Bc.SIZE[op];
		}
		j.headers = headers;
		// prologue
		a.push(Asm.RBP);
		a.movRR(8, Asm.RBP, Asm.RSP);
		for (r in [FP, ROOTS, SPC, END, TAG]) a.push(r);
		a.aluRI(Asm.SUB, 8, Asm.RSP, 24);
		a.movRR(8, FP, RDI);
		a.store(8, new M(Asm.RSP, 0), RSI);
		imm64(ROOTS, rootAddr(0).toI64());
		imm64(SPC, spAddr.toI64());
		a.lea(8, END, new M(FP, fw * 8));
		imm64(TAG, INT_TAG);
		// (frames past the limit: RangeError; rt_sp_hw raised to the frame's
		// extent, RAX, before anything writes there, resume entries included:
		// the collector's invariant. One test while within rt_sp_hw, which
		// never exceeds the limit: Jit.entryCheck)
		a.lea(8, RAX, new M(FP, (fw + 64 + extra) * 8));
		imm64(RCX, spHwAddr.toI64());
		a.load(8, RDX, new M(RCX, 0));
		a.aluRR(Asm.CMP, 8, RAX, RDX);
		var up = a.newLabel(), upDone = a.newLabel(), over = a.newLabel();
		a.jcc(CC.A, up);
		cold.push(() -> {
			a.bind(up);
			imm64(RDX, stackLimit.toI64());
			a.aluRR(Asm.CMP, 8, RAX, RDX);
			a.jcc(CC.A, over);
			a.store(8, new M(RCX, 0), RAX);
			a.jmp(upDone);
			a.bind(over);
			callH("jit2_stack_overflow");
			a.aluRR(Asm.XOR, 4, RAX, RAX);
			a.jmp(epi);
		});
		a.bind(upDone);
		// (argc -2 - i: resumed at the i-th loop header, the frame its words)
		var resumeDisp = -1;
		if (!top) {
			resumeDisp = a.newLabel();
			a.aluMI(Asm.CMP, 4, new M(Asm.RSP, 0), 0);
			a.jcc(CC.L, resumeDisp);
		}
		// (code a newer compilation replaced: on to the newer)
		if (f.genRoot < 0) f.genRoot = root(W.of(HOLE));
		a.load(8, RAX, rootM(f.genRoot));
		imm64(RCX, f.gen);
		a.aluRR(Asm.CMP, 8, RAX, RCX);
		var stale = a.newLabel();
		a.jcc(CC.NE, stale);
		cold.push(() -> {
			a.bind(stale);
			a.movRR(8, RDI, FP);
			a.load(8, RSI, new M(Asm.RSP, 0));
			callH("jit2_redirect");
			a.jmp(epi);
		});
		if (!top) countHot(0, null);
		// the arguments' array and new.target, before the locals' homes
		// overwrite the arguments past argCount
		var argc = f.code.argCount;
		if (j.argsSlot >= 0) {
			a.movRR(8, RDI, FP);
			a.load(8, RSI, new M(Asm.RSP, 0));
			callH("jit2_args");
			pc = 0;
			cur = states[0];
			check();
			a.store(8, new M(Asm.RSP, 8), RAX);
		}
		if (j.ntSlot >= 0) {
			a.movsxd(RAX, new M(Asm.RSP, 0));
			a.load(8, RAX, new M(FP, 16, RAX, 8));
			a.store(8, new M(Asm.RSP, 16), RAX);
		}
		if (argc > 0) {
			var full = a.newLabel();
			a.load(4, RCX, new M(Asm.RSP, 0));
			a.aluRI(Asm.CMP, 4, RCX, argc);
			a.jcc(CC.GE, full);
			for (s in 0...argc) {
				var skip = a.newLabel();
				a.aluRI(Asm.CMP, 4, RCX, s);
				a.jcc(CC.G, skip);
				stI(s, UNDEF);
				a.bind(skip);
			}
			a.bind(full);
		}
		for (s in argc...nloc) stI(s, UNDEF);
		if (j.argsSlot >= 0) {
			a.load(8, RAX, new M(Asm.RSP, 8));
			st(j.argsSlot, RAX);
		}
		if (j.ntSlot >= 0) {
			a.load(8, RAX, new M(Asm.RSP, 16));
			st(j.ntSlot, RAX);
		}
		// the ops, by pc; each state's op, then on to its next pc's state where
		// that is not what follows
		var order = [for (i in 0...states.length) i];
		order.sort((x, y) -> states[x].pc != states[y].pc ? states[x].pc - states[y].pc : x - y);
		a.jmp(states[0].label);
		for (k in 0...order.length) {
			cur = states[order[k]];
			pc = cur.pc;
			a.bind(cur.label);
			if (pc >= n) {
				a.movRI(4, RAX, UNDEF);
				a.jmp(epi);
				continue;
			}
			var op = code[pc];
			j.pc = pc;
			j.icOrd = 0;
			step(op, headers);
			var next = pc + 1 + Bc.SIZE[op];
			if (falls(op)) {
				var ns = cur.succ.get(next);
				if (k + 1 >= order.length || order[k + 1] != ns) a.jmp(states[ns].label);
			}
		}
		// resume entries: one per state outside finally code (any pc an exit of
		// optimized code can leave at: every value is in the frame already), its
		// kinds the generic ones; argc -2 - i indexes a table of their offsets
		var table = -1, entries:Array<Int> = [];
		if (resumeDisp >= 0) {
			f.resumeOrder = [];
			f.resumeKindsList = [];
			for (k in order) {
				var st = states[k];
				if (st.pc >= n || st.r > 0 || st.label < 0 || !anyPc && !headers[st.pc]) continue;
				entries.push(st.label);
				f.resumeOrder.push(st.pc);
				f.resumeKindsList.push(want(st));
			}
			a.bind(resumeDisp);
			table = a.newLabel();
			var bad = a.newLabel();
			a.load(4, RCX, new M(Asm.RSP, 0));
			a.neg(4, RCX);
			a.aluRI(Asm.SUB, 4, RCX, 2);
			a.aluRI(Asm.CMP, 4, RCX, entries.length);
			a.jcc(CC.AE, bad);
			a.leaLabel(RDX, table);
			a.movsxd(RAX, new M(RDX, 0, RCX, 4));
			a.aluRR(Asm.ADD, 8, RAX, RDX);
			a.jmpR(RAX);
			a.bind(bad);
			a.movRI(4, RAX, UNDEF);
			a.jmp(epi);
		}
		var i = 0;
		while (i < cold.length) cold[i++]();
		// epilogue
		a.bind(epi);
		a.lea(8, Asm.RSP, new M(Asm.RBP, -40));
		for (r in [TAG, END, SPC, ROOTS, FP]) a.pop(r);
		a.pop(Asm.RBP);
		a.ret();
		a.finish(0);
		if (table >= 0) {
			a.b.align(4, 0);
			a.bind(table);
			var at = a.b.len;
			for (l in entries) a.b.u32(a.labelPos(l) - at);
		}
		a.patchLabelRefs();
		return {bytes: a.b.b, len: a.b.len};
	}

	// (the kinds at header h: the live locals' words, the stack's, its marks)
	function want(st:St):Array<Int> {
		var h = st.pc, ks = [];
		for (s in 0...nloc) ks.push(j.live[h][s] ? K.WORD : K.DEAD);
		for (s in nloc...nloc + st.d) ks.push(K.WORD);
		for (m in st.m) ks[m >> 16] = K.MARK + (m & 0xFFFF);
		return ks;
	}

	// (an op that goes on to the next pc's)
	static function falls(op:Int):Bool
		return switch op {
			case Bc.if_false | Bc.if_true | Bc.goto_ | Bc.cmp_jump | Bc.cmp_loc_num_jump | Bc.cmp_loc_loc_jump | Bc.return_ | Bc.return_undef
				| Bc.throw_ | Bc.gosub | Bc.ret: false;
			case _: true;
		}

	// (the baseline: count one more call (loop -1) or iteration of loop h, and
	// past the threshold, hot: at a loop header, OSR where the runtime finds it
	// worth it)
	function countHot(n:Int, hs:St) {
		var h = hs == null ? -1 : hs.pc;
		if (f.counterRoot < 0) f.counterRoot = root(W.of(INT_TAG));
		a.load(8, RAX, rootM(f.counterRoot));
		a.aluRI(Asm.ADD, 8, RAX, 1);
		a.store(8, rootM(f.counterRoot), RAX);
		imm64(RCX, INT_TAG | (Jit.tierUp + Jit.tierPerOp * code.length));
		a.aluRR(Asm.CMP, 8, RAX, RCX);
		var hot = a.newLabel(), back = a.newLabel();
		a.jcc(CC.A, hot);
		a.bind(back);
		var ks = h < 0 ? null : want(hs);
		cold.push(() -> {
			a.bind(hot);
			a.movRI(4, RDI, f.id);
			a.movRI(4, RSI, h < 0 ? 0 : 1);
			callH("jit2_hot");
			if (h < 0) {
				a.jmp(back);
				return;
			}
			a.testRR(8, RAX, RAX);
			a.jcc(CC.E, back);
			// (an exit to the optimized code at the header, the frame its state)
			var e = new Exit(f.id, h, ks, false);
			e.learned = 4;
			e.gen = f.gen;
			Exit.all.push(e);
			a.movRR(8, RDI, FP);
			a.movRI(4, RSI, Exit.all.length - 1);
			callH("jit2_exit");
			a.jmp(epi);
		});
	}

	// (a jump from pc to t: through the back edge's counting where t is a loop header behind)
	function target(t:Int, headers:Array<Bool>):Int {
		var ts = states[cur.succ.get(t)];
		if (top || t > pc || !headers[t] || ts.r > 0) return ts.label;
		var l = a.newLabel(), p0 = pc, c0 = cur;
		cold.push(() -> {
			var save = pc, csave = cur;
			pc = p0;
			cur = c0;
			a.bind(l);
			backEdge(ts);
			a.jmp(ts.label);
			pc = save;
			cur = csave;
		});
		return l;
	}

	function backEdge(hs:St) {
		var h = hs.pc;
		// (the kinds each slot had at the back edges: what OSR enters with)
		if (Jit.headerKinds) {
			var ks = want(hs);
			for (s in 0...ks.length) if (ks[s] == K.WORD) {
				var c = j.headerCell(h, s);
				ld(RAX, s);
				recordRax(c);
			}
		}
		countHot(1, hs);
	}

	function jumpTo(t:Int, headers:Array<Bool>) {
		var ts = states[cur.succ.get(t)];
		if (!top && t <= pc && headers[t] && ts.r == 0) backEdge(ts);
		a.jmp(ts.label);
	}

	// ---- arithmetic: x op y (a slot, or with xs/ys < 0 the word xw/yw) to slot dst
	static inline var INTCHK = 0;

	// (to `slow` unless both rax and rcx are ints; rdx clobbered)
	function bothInts(slow:Int) {
		a.movRR(8, RDX, RAX);
		a.aluRR(Asm.AND, 8, RDX, RCX);
		a.aluRR(Asm.CMP, 8, RDX, TAG);
		a.jcc(CC.B, slow);
	}

	function binary(o:Int, xs:Int, xw:I64, ys:Int, yw:I64, dst:Int) {
		var slow = a.newLabel(), done = a.newLabel();
		ldOp(RAX, xs, xw);
		ldOp(RCX, ys, yw);
		var fast = true;
		switch o {
			case Jit.ADD | Jit.SUB:
				bothInts(slow);
				a.aluRR(o == Jit.ADD ? Asm.ADD : Asm.SUB, 4, RAX, RCX);
				a.jcc(CC.O, slow);
				a.aluRR(Asm.OR, 8, RAX, TAG);
			case Jit.MUL:
				bothInts(slow);
				a.movRR(4, RDX, RAX);
				a.aluRR(Asm.OR, 4, RDX, RCX);
				a.imulRR(4, RAX, RCX);
				a.jcc(CC.O, slow);
				// (0 of a negative operand: -0, no int)
				var ok = a.newLabel();
				a.testRR(4, RAX, RAX);
				a.jcc(CC.NE, ok);
				a.testRR(4, RDX, RDX);
				a.jcc(CC.S, slow);
				a.bind(ok);
				a.movRR(4, RAX, RAX);
				a.aluRR(Asm.OR, 8, RAX, TAG);
			case Jit.MOD:
				// (a non-negative int by a positive one)
				bothInts(slow);
				a.testRR(4, RAX, RAX);
				a.jcc(CC.S, slow);
				a.testRR(4, RCX, RCX);
				a.jcc(CC.LE, slow);
				a.aluRR(Asm.XOR, 4, RDX, RDX);
				a.unary(6, 4, RCX); // div ecx
				a.movRR(4, RAX, RDX);
				a.aluRR(Asm.OR, 8, RAX, TAG);
			case Jit.AND | Jit.OR | Jit.XOR:
				bothInts(slow);
				a.aluRR(o == Jit.AND ? Asm.AND : o == Jit.OR ? Asm.OR : Asm.XOR, 4, RAX, RCX);
				a.aluRR(Asm.OR, 8, RAX, TAG);
			case Jit.SHL | Jit.SAR | Jit.SHR:
				bothInts(slow);
				a.shiftCl(o == Jit.SHL ? Asm.SHL : o == Jit.SAR ? Asm.SAR : Asm.SHR, 4, RAX);
				if (o == Jit.SHR) {
					a.testRR(4, RAX, RAX);
					a.jcc(CC.S, slow);
				}
				a.aluRR(Asm.OR, 8, RAX, TAG);
			case Jit.LT | Jit.LE | Jit.GT | Jit.GE:
				bothInts(slow);
				a.aluRR(Asm.CMP, 4, RAX, RCX);
				a.setcc(icc(o), RAX);
				a.movzx8R(RAX, RAX);
				a.aluRI(Asm.ADD, 4, RAX, FALSE);
			case Jit.SEQ | Jit.SNE:
				// (ints by their int32s; an immediate (no number, no reference) by its word)
				var cmpW = a.newLabel(), ints = a.newLabel();
				bothInts(cmpW);
				a.aluRR(Asm.CMP, 4, RAX, RCX);
				a.jmp(ints);
				a.bind(cmpW);
				a.aluRI(Asm.CMP, 8, RAX, 16);
				var imm = a.newLabel();
				a.jcc(CC.B, imm);
				a.aluRI(Asm.CMP, 8, RCX, 16);
				a.jcc(CC.AE, slow);
				a.bind(imm);
				a.aluRR(Asm.CMP, 8, RAX, RCX);
				a.bind(ints);
				a.setcc(o == Jit.SEQ ? CC.E : CC.NE, RAX);
				a.movzx8R(RAX, RAX);
				a.aluRI(Asm.ADD, 4, RAX, FALSE);
			case _:
				fast = false;
				a.jmp(slow);
		}
		if (fast) st(dst, RAX);
		a.bind(done);
		var p0 = pc, c0 = cur;
		cold.push(() -> {
			var save = pc, csave = cur;
			pc = p0;
			cur = c0;
			a.bind(slow);
			if (o <= Jit.DIV || o >= Jit.LT && o <= Jit.GE) {
				// (numbers: in doubles, inline; else the runtime's)
				var gen = a.newLabel();
				toDoubles(xs, xw, ys, yw, gen);
				if (o <= Jit.DIV) {
					a.sdRR(o == Jit.ADD ? 0x58 : o == Jit.SUB ? 0x5c : o == Jit.MUL ? 0x59 : 0x5e, XMM0, XMM1);
					boxDouble();
				} else {
					fcmp(o);
					a.setcc(fcc(o), RAX);
					a.movzx8R(RAX, RAX);
					a.aluRI(Asm.ADD, 4, RAX, FALSE);
				}
				st(dst, RAX);
				a.jmp(done);
				a.bind(gen);
			}
			slowBinary(o, xs, xw, ys, yw);
			st(dst, RAX);
			a.jmp(done);
			pc = save;
			cur = csave;
		});
	}

	// (the runtime's x op y, its word in rax: === and !== are jit2_strict_eq's)
	function slowBinary(o:Int, xs:Int, xw:I64, ys:Int, yw:I64) {
		if (o == Jit.SEQ || o == Jit.SNE) {
			ldOp(RDI, xs, xw);
			ldOp(RSI, ys, yw);
			callH("jit2_strict_eq");
			if (o == Jit.SNE) a.aluRI(Asm.XOR, 4, RAX, 1);
			a.aluRI(Asm.ADD, 4, RAX, FALSE);
			return;
		}
		a.movRI(4, RDI, o);
		ldOp(RSI, xs, xw);
		ldOp(RDX, ys, yw);
		callH("jit2_binary");
		check();
	}

	static inline var XMM0 = 16;
	static inline var XMM1 = 17;

	// (x and y as doubles in xmm0 and xmm1, to `no` unless both are numbers; rax, rcx, rdx clobbered)
	function toDoubles(xs:Int, xw:I64, ys:Int, yw:I64, no:Int) {
		imm64(RDX, DBL_OFF);
		for (k in 0...2) {
			var x = k == 0 ? XMM0 : XMM1, isInt = a.newLabel(), ok = a.newLabel();
			ldOp(RAX, k == 0 ? xs : ys, k == 0 ? xw : yw);
			a.aluRR(Asm.CMP, 8, RAX, TAG);
			a.jcc(CC.AE, isInt);
			a.aluRR(Asm.CMP, 8, RAX, RDX);
			a.jcc(CC.B, no);
			a.aluRR(Asm.SUB, 8, RAX, RDX);
			a.movqXR(x, RAX);
			a.jmp(ok);
			a.bind(isInt);
			a.cvtsi2sd(4, x, RAX);
			a.bind(ok);
		}
	}

	// (xmm0's double boxed in rax: NaN the canonical word)
	function boxDouble() {
		var nan = a.newLabel(), ok = a.newLabel();
		a.ucomisdRR(XMM0, XMM0);
		a.jcc(CC.P, nan);
		a.movqRX(RAX, XMM0);
		imm64(RDX, DBL_OFF);
		a.aluRR(Asm.ADD, 8, RAX, RDX);
		a.jmp(ok);
		a.bind(nan);
		imm64(RAX, NAN_WORD);
		a.bind(ok);
	}

	// (the flags of x op y for fcc: unordered false for every relation)
	function fcmp(o:Int) {
		if (o == Jit.LT || o == Jit.LE) a.ucomisdRR(XMM1, XMM0) else a.ucomisdRR(XMM0, XMM1);
	}

	static function fcc(o:Int):CC return o == Jit.LT || o == Jit.GT ? CC.A : CC.AE;

	static function icc(o:Int):CC
		return o == Jit.LT ? CC.L : o == Jit.LE ? CC.LE : o == Jit.GT ? CC.G : CC.GE;

	// x op y, then a jump to t where the result is jumpIf
	function compareJump(kindOp:Int, xs:Int, xw:I64, ys:Int, yw:I64, jumpIf:Bool, t:Int, next:Int, headers:Array<Bool>) {
		var o = [Jit.LT, Jit.LE, Jit.GT, Jit.GE, Jit.SEQ, Jit.SNE][kindOp];
		var slow = a.newLabel(), tl = target(t, headers);
		ldOp(RAX, xs, xw);
		ldOp(RCX, ys, yw);
		if (o == Jit.SEQ || o == Jit.SNE) {
			var cmpW = a.newLabel(), go = a.newLabel();
			bothInts(cmpW);
			a.aluRR(Asm.CMP, 4, RAX, RCX);
			a.jmp(go);
			a.bind(cmpW);
			a.aluRI(Asm.CMP, 8, RAX, 16);
			var imm = a.newLabel();
			a.jcc(CC.B, imm);
			a.aluRI(Asm.CMP, 8, RCX, 16);
			a.jcc(CC.AE, slow);
			a.bind(imm);
			a.aluRR(Asm.CMP, 8, RAX, RCX);
			a.bind(go);
			var eq = o == Jit.SEQ;
			a.jcc(eq == jumpIf ? CC.E : CC.NE, tl);
		} else {
			bothInts(slow);
			a.aluRR(Asm.CMP, 4, RAX, RCX);
			var c = icc(o);
			a.jcc(jumpIf ? c : neg(c), tl);
		}
		a.jmp(L(next));
		var p0 = pc, c0 = cur;
		cold.push(() -> {
			var save = pc, csave = cur;
			pc = p0;
			cur = c0;
			a.bind(slow);
			if (o != Jit.SEQ && o != Jit.SNE) {
				var gen = a.newLabel();
				toDoubles(xs, xw, ys, yw, gen);
				fcmp(o);
				a.jcc(jumpIf ? fcc(o) : neg(fcc(o)), tl);
				a.jmp(L(next));
				a.bind(gen);
			}
			slowBinary(o, xs, xw, ys, yw);
			a.aluRI(Asm.CMP, 8, RAX, TRUE);
			a.jcc(jumpIf ? CC.E : CC.NE, tl);
			a.jmp(L(next));
			pc = save;
			cur = csave;
		});
	}

	static function neg(c:CC):CC return cast((c : Int) ^ 1);

	// (the truthiness of rax as 0 or 1 in eax)
	function truthy() {
		var done = a.newLabel(), notT = a.newLabel(), slow = a.newLabel();
		a.aluRI(Asm.CMP, 8, RAX, TRUE);
		a.jcc(CC.NE, notT);
		a.movRI(4, RAX, 1);
		a.jmp(done);
		a.bind(notT);
		a.aluRI(Asm.CMP, 8, RAX, FALSE);
		a.jcc(CC.NE, slow);
		a.aluRR(Asm.XOR, 4, RAX, RAX);
		a.jmp(done);
		a.bind(slow);
		a.movRR(8, RDI, RAX);
		callH("jit2_truthy");
		a.bind(done);
	}

	// x + d (d = 1 or -1) of slot x's word made a number: to slot dst (and
	// with keep >= 0 the number itself to slot keep)
	function incr(x:Int, d:Int, dst:Int, keep:Int) {
		var slow = a.newLabel(), done = a.newLabel();
		ld(RAX, x);
		a.aluRR(Asm.CMP, 8, RAX, TAG);
		a.jcc(CC.B, slow);
		if (keep >= 0 && keep != x) st(keep, RAX);
		a.aluRI(Asm.ADD, 4, RAX, d);
		a.jcc(CC.O, slow);
		a.aluRR(Asm.OR, 8, RAX, TAG);
		st(dst, RAX);
		a.bind(done);
		var p0 = pc, c0 = cur;
		cold.push(() -> {
			var save = pc, csave = cur;
			pc = p0;
			cur = c0;
			a.bind(slow);
			ld(RDI, x);
			callH("jit2_to_number_w");
			check();
			if (keep >= 0) st(keep, RAX);
			a.movRI(4, RDI, Jit.ADD);
			a.movRR(8, RSI, RAX);
			imm64(RDX, INT_TAG | ((d : I64) & 0xFFFFFFFF));
			callH("jit2_binary");
			check();
			st(dst, RAX);
			a.jmp(done);
			pc = save;
			cur = csave;
		});
	}

	// (the store of rax into word off of the object in rcx: the generational
	// barrier where an old object gets a young reference; rdx, rsi, rdi, r8 clobbered)
	function storeBarrier(off:Int) {
		var done = a.newLabel(), b2 = a.newLabel();
		a.load(8, R8, new M(RCX, off));
		a.store(8, new M(RCX, off), RAX);
		imm64(RDI, youngStart.toI64());
		a.load(8, RDI, new M(RDI, 0));
		imm64(RSI, youngEnd.toI64());
		a.load(8, RSI, new M(RSI, 0));
		a.aluRR(Asm.SUB, 8, RSI, RDI);
		// (the value young, the object not, the previous value not young)
		a.movRR(8, RDX, RAX);
		a.aluRR(Asm.SUB, 8, RDX, RDI);
		a.aluRR(Asm.CMP, 8, RDX, RSI);
		a.jcc(CC.AE, done);
		a.movRR(8, RDX, RCX);
		a.aluRR(Asm.SUB, 8, RDX, RDI);
		a.aluRR(Asm.CMP, 8, RDX, RSI);
		a.jcc(CC.B, done);
		a.movRR(8, RDX, R8);
		a.aluRR(Asm.SUB, 8, RDX, RDI);
		a.aluRR(Asm.CMP, 8, RDX, RSI);
		a.jcc(CC.B, done);
		// hxmc_barrier_slow(o, o + off, v, prev)
		a.movRR(8, RDI, RCX);
		a.lea(8, RSI, new M(RCX, off));
		a.movRR(8, RDX, RAX);
		a.movRR(8, RCX, R8);
		imm64(RAX, Lib.sym("hxmc_barrier_slow").toI64());
		a.callR(RAX);
		a.bind(done);
	}

	// (the function object's captured cells' cell i, in rcx)
	function envCell(i:Int) {
		a.load(8, RCX, slot(-2));
		a.load(8, RCX, new M(RCX, Obj.W_ENV * 8));
		a.load(8, RCX, new M(RCX, i * 8));
	}

	function holeCheck() {
		var bad = a.newLabel();
		a.testRR(8, RAX, RAX);
		a.jcc(CC.E, bad);
		var p0 = pc, c0 = cur;
		cold.push(() -> {
			var save = pc, csave = cur;
			pc = p0;
			cur = c0;
			a.bind(bad);
			throwing("jit2_uninit");
			pc = save;
			cur = csave;
		});
	}

	// (to `no` unless rax is an object; rcx clobbered)
	function ifObject(no:Int) {
		a.lea(8, RCX, new M(RAX, -(UNDEF + 1)));
		imm64(RDX, ((1 : I64) << 48) - UNDEF - 1);
		a.aluRR(Asm.CMP, 8, RCX, RDX);
		a.jcc(CC.AE, no);
		a.movzx16(RCX, new M(RAX, -8));
		a.aluRI(Asm.CMP, 4, RCX, Obj.T_WORDS);
		a.jcc(CC.NE, no);
	}

	// o.name (o in rax): the cache's, to slot dst
	function getField(name:String, dst:Int) {
		var done = a.newLabel();
		if (name == "length") {
			// (an array's and a string's length inline: no cache holds them)
			var other = a.newLabel(), notWords = a.newLabel();
			a.lea(8, RCX, new M(RAX, -(UNDEF + 1)));
			imm64(RDX, ((1 : I64) << 48) - UNDEF - 1);
			a.aluRR(Asm.CMP, 8, RCX, RDX);
			a.jcc(CC.AE, other);
			a.movzx16(RCX, new M(RAX, -8));
			a.aluRI(Asm.CMP, 4, RCX, Obj.T_WORDS);
			a.jcc(CC.NE, notWords);
			a.movzx8(RDX, new M(RAX, 3));
			a.aluRI(Asm.CMP, 4, RDX, Obj.ARRAY);
			a.jcc(CC.NE, other);
			a.load(4, RDX, new M(RAX, Obj.W_LEN * 8));
			a.aluRR(Asm.OR, 8, RDX, TAG);
			st(dst, RDX);
			a.jmp(done);
			a.bind(notWords);
			a.aluRI(Asm.OR, 4, RCX, 1);
			a.aluRI(Asm.CMP, 4, RCX, 17);
			a.jcc(CC.NE, other);
			a.load(4, RDX, new M(RAX, 0));
			a.aluRR(Asm.OR, 8, RDX, TAG);
			st(dst, RDX);
			a.jmp(done);
			a.bind(other);
		}
		var at = j.ic(4 * Jit.ways);
		if (Base.inlineIc) {
			// (--base-ic: the cache's first way inline, an own property of an
			// object whose shape word it holds: a load; else the call)
			var miss = a.newLabel();
			a.lea(8, RCX, new M(RAX, -(UNDEF + 1)));
			imm64(RDX, ((1 : I64) << 48) - UNDEF - 1);
			a.aluRR(Asm.CMP, 8, RCX, RDX);
			a.jcc(CC.AE, miss);
			a.movzx16(RCX, new M(RAX, -8));
			a.aluRI(Asm.CMP, 4, RCX, Obj.T_WORDS);
			a.jcc(CC.NE, miss);
			a.load(8, RCX, new M(RAX, 0));
			a.aluRM(Asm.CMP, 8, RCX, rootM(at));
			a.jcc(CC.NE, miss);
			var own = a.newLabel();
			a.load(8, RDX, rootM(at + 2));
			a.aluRI(Asm.CMP, 8, RDX, 0);
			a.jcc(CC.E, own);
			// (a prototype's: while the epoch is the entry's, from the holder)
			imm64(RSI, Obj.epochAddr.toI64());
			a.load(8, RSI, new M(RSI, 0));
			a.aluRM(Asm.CMP, 8, RSI, rootM(at + 3));
			a.jcc(CC.NE, miss);
			a.load(4, RCX, rootM(at + 1));
			a.load(8, RDX, new M(RDX, 0, RCX, 1));
			st(dst, RDX);
			a.jmp(done);
			a.bind(own);
			a.load(4, RDX, rootM(at + 1));
			a.load(8, RDX, new M(RAX, 0, RDX, 1));
			st(dst, RDX);
			a.jmp(done);
			a.bind(miss);
		}
		a.movRR(8, RDI, RAX);
		a.load(8, RSI, rootM(strRoot(name)));
		a.movRI(4, RDX, at);
		a.movRI(4, RCX, Jit.mega ? Obj.megaKey(name) : 0);
		callH("jit2_ic_read");
		check();
		st(dst, RAX);
		a.bind(done);
	}

	// js call: argcN arguments above fnSlot's function, this (a slot, or -1:
	// undefined, -2: rdi's... no: thisS), new.target ntS (or -1: undefined);
	// the result in rax
	function callJs(argcN:Int, fnSlot:Int, thisS:Int, ntS:Int, site:Int) {
		ld(RAX, fnSlot);
		a.store(8, new M(END, 0), RAX);
		if (thisS >= 0) {
			ld(RCX, thisS);
			a.store(8, new M(END, 8), RCX);
		} else if (thisS == -1) a.storeI(8, new M(END, 8), UNDEF);
		for (i in 0...argcN) {
			ld(RCX, fnSlot + 1 + (ntS >= 0 ? 1 : 0) + i);
			a.store(8, new M(END, (2 + i) * 8), RCX);
		}
		if (ntS >= 0) {
			ld(RCX, ntS);
			a.store(8, new M(END, (2 + argcN) * 8), RCX);
		} else a.storeI(8, new M(END, (2 + argcN) * 8), UNDEF);
		// (a function object: a reference to slots whose shape's class is FUNCTION)
		var notFn = a.newLabel();
		a.lea(8, RCX, new M(RAX, -(UNDEF + 1)));
		imm64(RDX, ((1 : I64) << 48) - UNDEF - 1);
		a.aluRR(Asm.CMP, 8, RCX, RDX);
		a.jcc(CC.AE, notFn);
		a.movzx8(RCX, new M(RAX, 3));
		a.aluRI(Asm.CMP, 4, RCX, Obj.FUNCTION);
		a.jcc(CC.NE, notFn);
		var p0 = pc, c0 = cur;
		cold.push(() -> {
			var save = pc, csave = cur;
			pc = p0;
			cur = c0;
			a.bind(notFn);
			a.movRR(8, RDI, RAX);
			throwing("jit2_not_callable");
			pc = save;
			cur = csave;
		});
		if (site >= 0) {
			a.load(8, RCX, new M(RAX, Obj.W_FN * 8));
			a.store(8, rootM(site), RCX);
		}
		a.lea(8, RCX, new M(END, (3 + argcN) * 8));
		a.store(8, new M(SPC, 0), RCX);
		a.movRR(8, RDI, END);
		a.movRI(4, RSI, argcN);
		a.callM(new M(RAX, Obj.W_ENTRY * 8));
		check();
	}

	function shuffle(n:Int, out:Array<Int>) {
		var regs = [RAX, RCX, RDX, RSI, RDI, R8, R9];
		var base = topS(n - 1);
		for (i in 0...n) ld(regs[i], base + i);
		for (k in 0...out.length) st(base + k, regs[out[k]]);
	}

	function step(op:Int, headers:Array<Bool>) {
		var x = code[pc + 1], next = pc + 1 + Bc.SIZE[op];
		var t = topS();
		switch op {
			case Bc.nop | Bc.line_num | Bc.set_name:
			case Bc.push_num:
				imm64(RAX, constNum(x));
				st(t + 1, RAX);
			case Bc.push_const:
				a.load(8, RAX, rootM(j.rootConst(x)));
				st(t + 1, RAX);
			case Bc.undefined:
				stI(t + 1, UNDEF);
			case Bc.null_:
				stI(t + 1, NULL);
			case Bc.push_true:
				stI(t + 1, TRUE);
			case Bc.push_false:
				stI(t + 1, FALSE);
			case Bc.push_this:
				copy(t + 1, -1);
			case Bc.drop:
			case Bc.dup:
				copy(t + 1, t);
			case Bc.nip:
				copy(t - 1, t);
			case Bc.swap:
				shuffle(2, [1, 0]);
			case Bc.insert2:
				shuffle(2, [1, 0, 1]);
			case Bc.insert3:
				shuffle(3, [2, 0, 1, 2]);
			case Bc.dup1:
				shuffle(2, [0, 0, 1]);
			case Bc.dup2:
				shuffle(2, [0, 1, 0, 1]);
			case Bc.nip1:
				shuffle(3, [1, 2]);
			case Bc.rot3l:
				shuffle(3, [1, 2, 0]);
			case Bc.rot3r:
				shuffle(3, [2, 0, 1]);
			case Bc.perm3:
				shuffle(3, [1, 0, 2]);
			case Bc.perm4:
				shuffle(4, [2, 0, 1, 3]);
			case Bc.perm5:
				shuffle(5, [3, 0, 1, 2, 4]);
			case Bc.get_loc | Bc.get_loc_check:
				ld(RAX, x);
				if (op == Bc.get_loc_check) holeCheck();
				st(t + 1, RAX);
			case Bc.put_loc | Bc.put_loc_check | Bc.put_loc_check_init | Bc.set_loc:
				copy(x, t);
			case Bc.set_loc_uninitialized:
				stI(x, HOLE);
			case Bc.inc_loc | Bc.dec_loc:
				refine(x);
				incr(x, op == Bc.inc_loc ? 1 : -1, x, -1);
			case Bc.add_loc_loc:
				var y = code[pc + 2];
				needNums(x, y, Jit.ADD);
				binary(Jit.ADD, x, 0, y, 0, x);
			case Bc.get_loc_sub_num | Bc.get_loc_add_num:
				refine(x);
				binary(op == Bc.get_loc_sub_num ? Jit.SUB : Jit.ADD, x, 0, -1, constNum(code[pc + 2]), t + 1);
			case Bc.add | Bc.sub | Bc.mul | Bc.div | Bc.mod | Bc.and | Bc.or | Bc.xor | Bc.shl | Bc.sar | Bc.shr | Bc.lt | Bc.lte | Bc.gt | Bc.gte
				| Bc.strict_eq | Bc.strict_neq | Bc.eq | Bc.neq:
				var o = switch op {
					case Bc.add: Jit.ADD;
					case Bc.sub: Jit.SUB;
					case Bc.mul: Jit.MUL;
					case Bc.div: Jit.DIV;
					case Bc.mod: Jit.MOD;
					case Bc.and: Jit.AND;
					case Bc.or: Jit.OR;
					case Bc.xor: Jit.XOR;
					case Bc.shl: Jit.SHL;
					case Bc.sar: Jit.SAR;
					case Bc.shr: Jit.SHR;
					case Bc.lt: Jit.LT;
					case Bc.lte: Jit.LE;
					case Bc.gt: Jit.GT;
					case Bc.gte: Jit.GE;
					case Bc.strict_eq: Jit.SEQ;
					case Bc.strict_neq: Jit.SNE;
					case Bc.eq: Jit.EQ;
					case _: Jit.NE;
				}
				if (o != Jit.EQ && o != Jit.NE) needNums(t - 1, t, o);
				binary(o, t - 1, 0, t, 0, t - 1);
			case Bc.neg:
				refine(t);
				// (-0 and -(-2^31) are no ints: by the runtime, as x * -1)
				var slow = a.newLabel(), done = a.newLabel();
				ld(RAX, t);
				a.aluRR(Asm.CMP, 8, RAX, TAG);
				a.jcc(CC.B, slow);
				a.testRR(4, RAX, RAX);
				a.jcc(CC.E, slow);
				a.aluRI(Asm.CMP, 4, RAX, 0x80000000);
				a.jcc(CC.E, slow);
				a.neg(4, RAX);
				a.aluRR(Asm.OR, 8, RAX, TAG);
				st(t, RAX);
				a.bind(done);
				var p0 = pc, c0 = cur;
				cold.push(() -> {
					var save = pc, csave = cur;
					pc = p0;
			cur = c0;
					a.bind(slow);
					a.movRI(4, RDI, Jit.MUL);
					ld(RSI, t);
					imm64(RDX, INT_TAG | 0xFFFFFFFF);
					callH("jit2_binary");
					check();
					st(t, RAX);
					a.jmp(done);
					pc = save;
			cur = csave;
				});
			case Bc.not:
				refine(t);
				binary(Jit.XOR, t, 0, -1, INT_TAG | 0xFFFFFFFF, t);
			case Bc.plus:
				refine(t);
				var done = a.newLabel();
				ld(RAX, t);
				imm64(RCX, DBL_OFF);
				a.aluRR(Asm.CMP, 8, RAX, RCX);
				a.jcc(CC.AE, done);
				a.movRR(8, RDI, RAX);
				callH("jit2_to_number_w");
				check();
				st(t, RAX);
				a.bind(done);
			case Bc.lnot:
				ld(RAX, t);
				truthy();
				a.aluRI(Asm.XOR, 4, RAX, 1);
				a.aluRI(Asm.ADD, 4, RAX, FALSE);
				st(t, RAX);
			case Bc.inc | Bc.dec:
				refine(t);
				incr(t, op == Bc.inc ? 1 : -1, t, -1);
			case Bc.post_inc | Bc.post_dec:
				refine(t);
				incr(t, op == Bc.post_inc ? 1 : -1, t + 1, t);
			case Bc.if_false | Bc.if_true:
				ld(RAX, t);
				truthy();
				a.testRR(4, RAX, RAX);
				a.jcc(op == Bc.if_true ? CC.NE : CC.E, target(x, headers));
				a.jmp(L(next));
			case Bc.goto_:
				jumpTo(x, headers);
			case Bc.cmp_jump:
				var o = [Jit.LT, Jit.LE, Jit.GT, Jit.GE, Jit.SEQ, Jit.SNE][x];
				needNums(t - 1, t, o);
				compareJump(x, t - 1, 0, t, 0, code[pc + 2] != 0, code[pc + 3], next, headers);
			case Bc.cmp_loc_num_jump:
				refine(x);
				compareJump(code[pc + 3], x, 0, -1, constNum(code[pc + 2]), code[pc + 4] != 0, code[pc + 5], next, headers);
			case Bc.cmp_loc_loc_jump:
				var y = code[pc + 2];
				needNums(x, y, [Jit.LT, Jit.LE, Jit.GT, Jit.GE, Jit.SEQ, Jit.SNE][code[pc + 3]]);
				compareJump(code[pc + 3], x, 0, y, 0, code[pc + 4] != 0, code[pc + 5], next, headers);
			case Bc.return_:
				ld(RAX, t);
				a.jmp(epi);
			case Bc.return_undef:
				a.movRI(4, RAX, UNDEF);
				a.jmp(epi);
			case Bc.call | Bc.call_method:
				var site = Jit.inlining ? j.ic(1) : -1;
				var fnSlot = topS(x);
				callJs(x, fnSlot, op == Bc.call ? -1 : fnSlot - 1, -1, site);
				st(op == Bc.call ? fnSlot : fnSlot - 1, RAX);
			case Bc.call_constructor:
				// [f, new.target, args...] -> [result]
				var fnSlot = topS(x + 1);
				var at = j.ic(5);
				ld(RDI, fnSlot);
				ld(RSI, fnSlot + 1);
				a.movRI(4, RDX, at);
				a.movRI(4, RCX, -1);
				callH("jit2_new_this_ic");
				check();
				// (this in the callee's frame, as callJs writes it)
				a.store(8, new M(END, 8), RAX);
				callJs(x, fnSlot, -2, fnSlot + 1, -1);
				// (the result where an object, else this)
				var no = a.newLabel(), done = a.newLabel();
				ifObject(no);
				a.jmp(done);
				a.bind(no);
				a.load(8, RAX, new M(END, 8));
				a.bind(done);
				st(fnSlot, RAX);
			case Bc.get_var | Bc.get_var_undef:
				var cell = Jit.global(j.key(x));
				a.load(8, RAX, rootM(cell));
				if (op == Bc.get_var) {
					var bad = a.newLabel(), p0 = pc, c0 = cur, name = j.key(x);
					a.testRR(8, RAX, RAX);
					a.jcc(CC.E, bad);
					cold.push(() -> {
						var save = pc, csave = cur;
						pc = p0;
			cur = c0;
						a.bind(bad);
						a.load(8, RDI, rootM(strRoot(name)));
						throwing("jit2_not_defined");
						pc = save;
			cur = csave;
					});
				} else {
					a.movRI(4, RCX, UNDEF);
					a.testRR(8, RAX, RAX);
					a.cmovRR(CC.E, 8, RAX, RCX);
				}
				st(t + 1, RAX);
			case Bc.put_var | Bc.put_var_init:
				ld(RAX, t);
				a.store(8, rootM(Jit.global(j.key(x))), RAX);
			case Bc.global_decl:
				if (!f.declared) j.declare(f.code.consts[x]);
				f.declared = true;
			case Bc.fclosure:
				var c:helder.js.eval.Def.Code = f.code.consts[x];
				var g = Fn.of(c);
				var vars = c.closureVars == null ? [] : c.closureVars;
				if (vars.length == 0) a.movRI(4, RSI, NULL) else {
					for (i in 0...vars.length) {
						var cv = vars[i];
						if (cv.isLocal) ld(RAX, cv.isArg ? cv.varIdx : f.code.argCount + cv.varIdx) else {
							envCell(cv.varIdx);
							a.movRR(8, RAX, RCX);
						}
						st(t + 1 + i, RAX);
					}
					a.lea(8, RDI, slot(t + 1));
					a.movRI(4, RSI, vars.length);
					callH("jit2_array_of");
					a.movRR(8, RSI, RAX);
				}
				a.movRI(4, RDI, g.id);
				callH("jit2_new_fn");
				st(t + 1, RAX);
			case Bc.get_var_ref | Bc.get_var_ref_check:
				envCell(x);
				a.load(8, RAX, new M(RCX, 0));
				if (op == Bc.get_var_ref_check) holeCheck();
				st(t + 1, RAX);
			case Bc.put_var_ref | Bc.set_var_ref | Bc.put_var_ref_check:
				envCell(x);
				if (op == Bc.put_var_ref_check) {
					a.load(8, RAX, new M(RCX, 0));
					holeCheck();
				}
				ld(RAX, t);
				storeBarrier(0);
			case Bc.inc_var_ref:
				// (the cell's value made a number, plus 1: a number, no barrier)
				envCell(x);
				a.load(8, RAX, new M(RCX, 0));
				st(t + 1, RAX);
				incr(t + 1, 1, t + 1, -1);
				envCell(x);
				ld(RAX, t + 1);
				a.store(8, new M(RCX, 0), RAX);
			case Bc.get_cell | Bc.get_cell_check:
				ld(RCX, x);
				a.load(8, RAX, new M(RCX, 0));
				if (op == Bc.get_cell_check) holeCheck();
				st(t + 1, RAX);
			case Bc.put_cell | Bc.set_cell | Bc.put_cell_check:
				ld(RCX, x);
				if (op == Bc.put_cell_check) {
					a.load(8, RAX, new M(RCX, 0));
					holeCheck();
				}
				ld(RAX, t);
				storeBarrier(0);
			case Bc.new_cell | Bc.new_cell_uninit | Bc.close_loc:
				if (op == Bc.new_cell) ld(RDI, x) else if (op == Bc.new_cell_uninit) a.movRI(4, RDI, HOLE) else {
					ld(RCX, x);
					a.load(8, RDI, new M(RCX, 0));
				}
				callH("jit2_cell");
				st(x, RAX);
			case Bc.object:
				callH("jit2_new_object");
				st(t + 1, RAX);
			case Bc.array_from:
				var base = topS(x - 1);
				a.lea(8, RDI, slot(base));
				a.movRI(4, RSI, x);
				callH("jit2_array_of");
				a.movRR(8, RDI, RAX);
				callH("jit2_new_array");
				st(base, RAX);
			case Bc.typeof_:
				ld(RDI, t);
				callH("jit2_typeof");
				st(t, RAX);
			case Bc.throw_:
				ld(RDI, t);
				throwing("jit2_throw");
			case Bc.is_undefined_or_null:
				ld(RAX, t);
				a.aluRI(Asm.CMP, 8, RAX, UNDEF);
				a.setcc(CC.E, RCX);
				a.aluRI(Asm.CMP, 8, RAX, NULL);
				a.setcc(CC.E, RDX);
				a.aluRR(Asm.OR, 4, RCX, RDX);
				a.movzx8R(RAX, RCX);
				a.aluRI(Asm.ADD, 4, RAX, FALSE);
				st(t, RAX);
			case Bc.is_undefined | Bc.is_null:
				ld(RAX, t);
				a.aluRI(Asm.CMP, 8, RAX, op == Bc.is_undefined ? UNDEF : NULL);
				a.setcc(CC.E, RAX);
				a.movzx8R(RAX, RAX);
				a.aluRI(Asm.ADD, 4, RAX, FALSE);
				st(t, RAX);
			case Bc.instanceof_ | Bc.in_:
				ld(RDI, t - 1);
				ld(RSI, t);
				callH(op == Bc.in_ ? "jit2_in" : "jit2_instanceof");
				check();
				st(t - 1, RAX);
			case Bc.to_string:
				ld(RDI, t);
				callH("jit2_to_string");
				check();
				st(t, RAX);
			case Bc.catch_:
				stI(t + 1, 0);
			case Bc.nip_catch:
				var m = cur.m[cur.m.length - 1] >> 16;
				copy(m, t);
			case Bc.check_ctor:
				var bad = a.newLabel(), p0 = pc, c0 = cur;
				a.aluMI(Asm.CMP, 8, slot(j.ntSlot), UNDEF);
				a.jcc(CC.E, bad);
				cold.push(() -> {
					var save = pc, csave = cur;
					pc = p0;
			cur = c0;
					a.bind(bad);
					ld(RDI, -2);
					throwing("jit2_not_ctor");
					pc = save;
			cur = csave;
				});
			case Bc.special_object:
				switch x {
					case 1: copy(t + 1, -2);
					case 2: copy(t + 1, j.ntSlot);
					case _:
						ld(RCX, -2);
						a.load(8, RAX, new M(RCX, Obj.W_HOME * 8));
						st(t + 1, RAX);
				}
			case Bc.rest:
				ld(RDI, j.argsSlot);
				a.movRI(4, RSI, x);
				callH("jit2_rest");
				st(t + 1, RAX);
			case Bc.get_super:
				ld(RDI, t);
				callH("jit2_get_super");
				st(t, RAX);
			case Bc.init_ctor:
				a.movRR(8, RDI, FP);
				ld(RSI, j.argsSlot);
				ld(RDX, j.ntSlot);
				callH("jit2_init_ctor");
				check();
				st(t + 1, RAX);
			case Bc.define_class:
				// [parent, code] -> [constructor, prototype]
				var c:helder.js.eval.Def.Code = f.code.consts[code[pc - 1]];
				var g = Fn.of(c);
				var vars = c.closureVars == null ? [] : c.closureVars;
				// (the env above the stack, as fclosure makes it)
				if (vars.length == 0) a.movRI(4, RAX, NULL) else {
					for (i in 0...vars.length) {
						var cv = vars[i];
						if (cv.isLocal) ld(RAX, cv.isArg ? cv.varIdx : f.code.argCount + cv.varIdx) else {
							envCell(cv.varIdx);
							a.movRR(8, RAX, RCX);
						}
						st(t + 1 + i, RAX);
					}
					a.lea(8, RDI, slot(t + 1));
					a.movRI(4, RSI, vars.length);
					callH("jit2_array_of");
				}
				st(t + 1, RAX);
				ld(RDI, t - 1);
				a.movRI(4, RSI, g.id);
				a.movRI(4, RDX, code[pc + 2] & 1);
				ld(RCX, t + 1);
				callH("jit2_define_class");
				check();
				st(t - 1, RAX);
				a.movRR(8, RDI, RAX);
				a.load(8, RSI, rootM(strRoot("prototype")));
				a.movRI(4, RDX, j.ic(4 * Jit.ways));
				a.movRI(4, RCX, 0);
				callH("jit2_get_ic");
				st(t, RAX);
			case Bc.define_method:
				// [obj, fn] -> [obj]
				ld(RDI, t - 1);
				a.load(8, RSI, rootM(strRoot(j.key(x))));
				ld(RDX, t);
				a.movRI(4, RCX, code[pc + 2]);
				callH("jit2_define_method");
				check();
			case Bc.for_in_start:
				ld(RDI, t);
				callH("jit2_forin_start");
				st(t, RAX);
			case Bc.for_in_next:
				ld(RDI, t);
				callH("jit2_forin_next");
				a.movRI(4, RCX, UNDEF);
				a.aluRI(Asm.CMP, 8, RAX, NULL);
				a.setcc(CC.E, RDX);
				a.cmovRR(CC.E, 8, RAX, RCX);
				st(t + 1, RAX);
				a.movzx8R(RDX, RDX);
				a.aluRI(Asm.ADD, 4, RDX, FALSE);
				st(t + 2, RDX);
			case Bc.get_field | Bc.get_field2 | Bc.get_loc_field | Bc.get_this_field | Bc.get_length | Bc.get_loc_length:
				var ci = op == Bc.get_loc_field ? code[pc + 2] : x;
				switch op {
					case Bc.get_loc_field | Bc.get_loc_length: ld(RAX, x);
					case Bc.get_this_field: ld(RAX, -1);
					case _: ld(RAX, t);
				}
				var name = op == Bc.get_loc_length || op == Bc.get_length ? "length" : j.key(ci);
				getField(name, op == Bc.get_field || op == Bc.get_length ? t : t + 1);
			case Bc.put_field | Bc.define_field:
				var at = j.ic(4);
				ld(RDI, t - 1);
				a.load(8, RSI, rootM(strRoot(j.key(x))));
				ld(RDX, t);
				a.movRI(4, RCX, at);
				a.movRI(4, R8, op == Bc.define_field ? 1 : 0);
				callH("jit2_ic_write");
				check();
			case Bc.get_array_el | Bc.get_array_el2 | Bc.get_loc_array_el | Bc.get_array_el3:
				var arr = op == Bc.get_loc_array_el ? x : t - 1, idx = op == Bc.get_loc_array_el ? code[pc + 2] : t;
				refine(idx);
				ld(RDI, arr);
				ld(RSI, idx);
				callH("jit2_get_elem");
				check();
				st(switch op {
					case Bc.get_array_el: t - 1;
					case Bc.get_array_el2: t;
					case _: t + 1;
				}, RAX);
			case Bc.put_array_el | Bc.put_array_el_loc_num:
				if (op == Bc.put_array_el_loc_num) {
					// (the operands pushed, as the MIR baseline does)
					copy(t + 1, x);
					copy(t + 2, code[pc + 2]);
					imm64(RAX, constNum(code[pc + 3]));
					st(t + 3, RAX);
					t += 3;
				}
				j.pc = pc;
				refine(t - 1);
				ld(RDI, t - 2);
				ld(RSI, t - 1);
				ld(RDX, t);
				callH("jit2_put_elem");
				check();
			case Bc.gosub:
				imm64(RAX, INT_TAG | cur.ret);
				st(t + 1, RAX);
				a.jmp(L(x));
			case Bc.ret:
				ld(RAX, t);
				for (i in 0...rets.length) if (states[rets[i]].d == cur.d - 1) {
					a.aluRI(Asm.CMP, 4, RAX, i);
					a.jcc(CC.E, states[rets[i]].label);
				}
				a.ud2();
			case _:
				throw "Base: no template for op " + op;
		}
		// (falling through to next)
		switch op {
			case Bc.if_false | Bc.if_true | Bc.goto_ | Bc.cmp_jump | Bc.cmp_loc_num_jump | Bc.cmp_loc_loc_jump | Bc.return_ | Bc.return_undef
				| Bc.throw_:
			case _:
		}
	}
}

private class St {
	public var pc:Int;
	public var d:Int;
	public var m:Array<Int>;
	public var r:Int;
	public var label = -1;
	public var ret = -1; // (a gosub's: its return address)
	public var succ:Map<Int, Int> = new Map();

	public function new(pc, d, m, r) {
		this.pc = pc;
		this.d = d;
		this.m = m;
		this.r = r;
	}
}
