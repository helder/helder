# jit2: design

An experimental JavaScript engine that compiles every function to machine
code on its first call: no interpreter. It reuses helder's parser and
bytecode (`helder/js/eval`), hxmc's MIR pipeline, register allocator and
x64 backend, hxmc's collector, and `JitMem` for executable memory. The
object model is its own. The existing engine is not modified.

Sources (`apps/jit2/src`): `Jit.hx` bytecode to MIR (the compiler), `Rt.hx`
values, roots, exceptions and conversions, `Obj.hx` shapes, objects and
arrays, `Lib.hx` the helpers compiled code calls and the built-ins,
`Main.hx` the command line. Experiments and their measurements:
EXPERIMENTS.md.

## Values

One 64-bit word in hxmc's encoding: a reference below 2^48, a double as its
bits plus 2^49, an int32 under the prefix 0xFFFF. jit2 adds small words that
are never addresses: 0 the hole (no value: an exception is pending, a slot is
empty), 2 null, 6 false, 7 true, 10 undefined. The collector forwards only
words inside the heap, so scalars and specials can sit in any scanned slot.

Compiled code keeps values unboxed where it knows their kind: int32 (I32),
double (F64), boolean (I32), word (I64), non-number word (I64).

## Calls and frames

One convention for compiled functions and built-ins: `entry(fp, argc) ->
word`. fp[0] is the callee, fp[1] this, fp[2...] the arguments, then the
callee's locals and stack. Frames live on hxmc's shadow stack, which the
collector scans precisely, so every live value has a home there. Values that
may be references are stored home before a call that may collect, and read
back after. A result of 0 (the hole) means an exception is pending in roots
word 0; callers return 0 in turn.

Function objects hold an entry address, initially `jit2_lazy`, which compiles
the function, stores the real entry in the object and calls it. The object
is read again after compiling, because compiling allocates and may move it.

## Compilation: basic block versioning on the bytecode

The compiler walks the bytecode with an abstract state: per local and stack
slot, a kind and an SSA value. At control-flow joins it jumps to a
*version*: the code from that pc for one assignment of kinds, with a phi
per live slot. `refine` tests a word's kind and compiles the operation again
in each outcome's version; int arithmetic splits on overflow into a double
continuation (cold).

Versions are bounded (EXPERIMENTS.md, E1):

- new incomparable versions (specializations) only at loop headers, from
  hot edges, up to `verCap` (8) each;
- every other state goes to the join of its kinds with an existing version
  (int and double: double; otherwise word), made where missing. Widening
  chains are bounded by the kinds' height;
- a budget per function bounds the total; past it, the all-word version.

Numeric facts reduce speculation at the source: unsigned shifts by a
constant are int32s, int32 sums only consumed by `| 0` wrap, and a counter
on the true edge of `i < bound` cannot overflow when incremented (a fact
carried in the version's kinds).

## Objects

Shapes (class, prototype, keys, layout) live on the Haxe side. An object's
first word is its shape's id as an int-tagged word: an immediate that no
collection moves, so compiled code compares shapes without loading anything.
Properties are in inline words, then an overflow array.

Property access uses inline caches as data in the roots area (shape word,
offset, holder, prototype epoch), filled by the runtime on a miss. Compiled
code is never patched. Prototypes get shapes of their own; adding a property
to one bumps the epoch, which prototype hits check. Arrays hold an elements
array (its length the capacity, holes 0) and an int32 length: inline
bounds-checked loads, stores and appends within capacity.

## Collector and roots

hxmc's precise generational copying collector. Words held by Haxe code are
typed `W` (a Dynamic) so that collections update them. The roots area, the
bottom 64K words of the shadow stack, holds constants, global variables'
cells, inline caches and the pending exception at fixed addresses that every
collection updates. Stores into heap objects take hxmc's write barrier; so do
copies into fresh arrays (one larger than the nursery is allocated old).

## AOT: keeping the option

Nothing here compiles ahead of time yet. These properties keep it possible
at no cost to the JIT:

- **One seam for runtime references.** Compiled code reaches runtime state
  and code only through `rtRoot(i)` (roots word i), `rtHelper(name)` and
  `rtVar(name)` (the shadow stack pointer's cell, the stack limit, the
  nursery bounds). The JIT resolves them to immediates; an AOT backend would
  emit a relocation per use and lay out the roots area as a data section.
  Shape words in code are of built-in shapes, created in a fixed order.
  **Known debt:** `young_ptr` and `young_limit`, the nursery's bump
  pointer and zeroed limit used by inline allocation, and `sp` are
  thread-local. The JIT bakes this thread's absolute addresses into code,
  found as `Rt.tlsOffset` finds them. That is correct with one thread. A
  second thread, or AOT code, needs a thread-pointer-relative load
  (hxmc's MIR has `TlsLoad`) in place of the immediate.
  Shapes taken from a site's cache (inline allocation's instance shape,
  shape facts) are compile-time constants, which AOT code cannot have.
  There they become loads from the cache, the generic path.
- **Code separate from mutable state.** Inline caches, global cells and the
  prototype epoch are data in the roots area; code is never patched. The
  lazy entry writes a function object's entry word, not code.
- **No execution feedback.** Specialization decisions depend only on the
  bytecode, so compilation is deterministic: with address randomization off,
  two runs produce identical MIR and machine code (checked on the tests).
  Feedback-driven recompilation stays possible as a JIT-only layer above
  this.
- **Serializable inputs.** A function's compilation reads its bytecode,
  constants (numbers, strings, nested functions' bytecode) and the runtime
  reference names: all data an AOT build has.
- **A runtime without the compiler.** The runtime (`Rt`, `Obj`, `Lib`)
  depends on the compiler only through `jit2_lazy`, the function table
  (`Jit.Fn.all`) and the globals table (`Jit.global`); the two tables would
  move to the runtime, and an AOT build would replace the lazy entry with
  the precompiled entries.

Open questions for AOT: roots indices and function ids are assigned in
compilation order (deterministic for a program, but an AOT image would
assign them all up front); a 64-bit immediate per reference is cheaper than
a rip-relative load only while code and data are within 2 GB of each other.
