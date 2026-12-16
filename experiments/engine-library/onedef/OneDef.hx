// Spike: an operation's semantics written once, against a Stage, and instantiated
// by Haxe's @:generic + inline for two tiers in the same program:
//   Concrete: the interpreter (a word is a value, a guard is a test, a miss returns)
//   X64:      the JIT/AOT emitter (a word is a register, a guard is a branch to a deopt label)
// The quench idea (staged rows) expressed with Haxe's own tools, no macros.
import hxmc.x64.Asm;
import hxmc.x64.Asm.CC;
import hxmc.x64.Asm.Mem as M;

interface Stage {
	// the shape id of the object in w
	function shapeOf(w:Int):Int;
	// the slot k of the object in w
	function slot(w:Int, k:Int):Int;
	// continue when x == imm, else leave for the slow path / deopt; false: the op has left
	function guardEq(x:Int, imm:Int):Bool;
	// x + y, leaving on 32-bit overflow
	function addOvf(x:Int, y:Int):Int;
	function ok():Bool;
}

class Ops {
	// o.f + y, where f is slot k of shape sid: the fast path of GET_PROP + ADD at a monomorphic site
	@:generic public static inline function loadAdd<S:Stage>(s:S, o:Int, sid:Int, k:Int, y:Int):Int {
		var sh = s.shapeOf(o);
		if (!s.guardEq(sh, sid)) return 0;
		var v = s.slot(o, k);
		return s.addOvf(v, y);
	}
}

// The interpreter's stage: memory is an Int array, objects are indices: [shape, slot0, slot1, ...]
class Concrete implements Stage {
	public var heap:Array<Int>;
	public var missed = false;

	public function new(heap) this.heap = heap;

	public inline function shapeOf(w:Int) return heap[w];

	public inline function slot(w:Int, k:Int) return heap[w + 1 + k];

	public inline function guardEq(x:Int, imm:Int) {
		if (x != imm) missed = true;
		return x == imm;
	}

	public inline function addOvf(x:Int, y:Int) {
		var r = x + y;
		if (((x ^ r) & (y ^ r)) < 0) missed = true;
		return r;
	}

	public inline function ok() return !missed;
}

// The emitter's stage: a word is a register; o's register holds an untagged pointer
class X64 implements Stage {
	public var a = new Asm();
	public var deopt:Int;
	var next = 8; // r8.. as temporaries (a real backend asks its allocator)

	public function new() deopt = a.newLabel();

	public inline function shapeOf(w:Int) {
		var d = next++;
		a.load(4, d, new M(w, 0));
		return d;
	}

	public inline function slot(w:Int, k:Int) {
		var d = next++;
		a.load(4, d, new M(w, 8 + 8 * k));
		return d;
	}

	public inline function guardEq(x:Int, imm:Int) {
		a.aluRI(7, 4, x, imm); // cmp x, imm
		a.jcc(CC.NE, deopt);
		return true;
	}

	public inline function addOvf(x:Int, y:Int) {
		a.aluRR(0, 4, x, y); // add x, y
		a.jcc(CC.O, deopt);
		return x;
	}

	public inline function ok() return true;
}

class OneDef {
	static function main() {
		// the interpreter runs the op
		var c = new Concrete([7, 40, 2, /* obj 3: */ 9, 1]);
		var r = Ops.loadAdd(c, 0, 7, 0, 2);
		Sys.println('interp: o.f + 2 = $r ok=${c.ok()}');
		var c2 = new Concrete([7, 40, 2, 9, 1]);
		Ops.loadAdd(c2, 3, 7, 0, 2);
		Sys.println('interp: wrong shape -> slow path: ok=${c2.ok()}');
		var c3 = new Concrete([7, 0x7fffffff, 2]);
		Ops.loadAdd(c3, 0, 7, 0, 1);
		Sys.println('interp: overflow -> slow path: ok=${c3.ok()}');
		// the emitter emits the same op (o in rdi, y in rsi)
		var x = new X64();
		var rr = Ops.loadAdd(x, 7, 7, 0, 6);
		x.a.movRR(4, 0, rr);
		x.a.ret();
		x.a.bind(x.deopt);
		x.a.ud2();
		x.a.finish(0);
		var b = x.a.b.b.sub(0, x.a.b.len);
		var hex = [for (i in 0...b.length) StringTools.hex(b.get(i), 2)].join(" ");
		Sys.println('x64: $hex');
	}
}
