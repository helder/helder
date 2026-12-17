package helder.js.jit;

import hxmc.I64;

// The MacroAssembler ("masm") of this build's processor, named by hxmc.arch: machine operations on
// registers, memory, labels and calls, written once per processor and shared by both JIT tiers (Tier 1
// over the bytecode, Tier 2 over SSA). It knows no JS: values are registers and bits, and the JS
// engine's own operations (NaN-boxed values, its runtime's helpers, the write barrier) are in JsMasm,
// which extends it. Builds for no processor or one without a JIT type both and run neither.
#if (hxmc.arch == "arm64")
typedef Masm = MasmA64;
typedef JsMasm = JsMasmA64;
#else
typedef Masm = MasmX64;
typedef JsMasm = JsMasmX64;
#end

// A condition, in ARM64's numbering; each masm maps it to its own (MasmX64.cc, MasmA64.cc). After a
// compare of doubles (branchF64, cmpF64Set): MI <, LS <=, GT >, GE >=, EQ ==, all false when unordered
// (a NaN); NE !=, PL !<, HI !<=, LE !>, LT !>=, all true when unordered.
enum abstract Cond(Int) to Int {
	var EQ = 0;
	var NE = 1;
	var HS = 2; // unsigned >=
	var LO = 3; // unsigned <
	var MI = 4;
	var PL = 5;
	var VS = 6;
	var VC = 7;
	var HI = 8; // unsigned >
	var LS = 9; // unsigned <=
	var GE = 10;
	var LT = 11;
	var GT = 12;
	var LE = 13;
}

// A 32-bit integer operation
enum abstract IntOp(Int) {
	var ADD = 0;
	var SUB = 1;
	var MUL = 2;
	var AND = 3;
	var OR = 4;
	var XOR = 5;
	var SHL = 6;
	var SAR = 7; // >>
	var SHR = 8; // >>>
}

// A binary operation on doubles
enum abstract FpOp(Int) {
	var FADD = 0;
	var FSUB = 1;
	var FMUL = 2;
	var FDIV = 3;
}

// An argument of a call (Masm.setArg): a register, a constant, a register's low 32 bits plus k
// (zero-extended), or the address of the stack area at off (Masm.pushValues)
enum HelperArg {
	Reg(r:Int);
	RegPlus32(r:Int, k:Int);
	I32(v:Int);
	I64(v:I64);
	StackAddr(off:Int);
}
