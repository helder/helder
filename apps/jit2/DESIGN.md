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

## Compilation scalability: review (E18)

**Today** (lazy=2):
- A function's first compile is eager except at `refine`'s outcomes. An
  outcome that has not run yet is an exit.
- An exit's first run compiles a *region*: a new compiler instance from
  the exit's (pc, kinds) to the end of the function. It is memoized per
  key, and then the whole function is recompiled with every version that
  has run (`reached`).
- Inlined bodies are compiled again in every version of every call site,
  in every unit.
- Nothing is freed.

**What the measurements say:**
- Code and compile time grow with exits × function size × inlining.
  Raytrace compiles the same (op, kinds) pairs 33 times over.
- Even so, eager compilation is faster in steady state on whole programs
  (1.67× node against 2.93×).
- E7 chose lazy=2 on small kernels, which could not show this cost.

**Answers to the questions:**
- **Separate compiler instances per region.** They are not what makes
  the cost, and one compiler per function makes it worse (lazy=0,
  33 MB). The unit of laziness is wrong: an exit should add *versions*
  to the function's code, joining versions that already exist. Today it
  adds a *program*: the rest of the function, compiled again.
- **Overlapping regions.** They are measured: nearly identical regions
  from consecutive pcs of one function, and whole-function recompiles of
  which 70–88% is replaced code.
- **Shared continuations.** They are necessary while code can exit. They
  need entries into compiled code at a state other than the function's
  start: one block that loads the frame and jumps into an existing
  version.
- **Function-wide budgets.** They are necessary but not enough on their
  own. A version cap conflicts with the reached protocol (`--exact-cap`
  hangs), and a compile-local inlining budget leaves the number of
  compiles unbounded. The bound must be on compile *events* per
  function, with byte budgets inside each.
- **Cumulative inlining.** A per-function budget in inlined steps or
  bytes over the function's lifetime, not per site or per compile.
- **Reclamation.** It needs a code allocator that can free, and proof
  that no activation still runs the code (return addresses at a
  collection). With a bounded number of compiles per function, the waste
  is bounded first, so reclamation can come after.
- **Instability.** Specializing to per-call identities (Finding 5) must
  stop by itself. A site that has seen several identities of the same
  code is compiled by code identity, or generically. A function that
  keeps missing stops being recompiled.

**Target: two tiers from one compiler, the function as the unit.**
1. **Baseline: today's eager mode.** Compiled at first call, complete,
   never exits.
   - It records feedback where it already has caches: refine outcomes per
     site, shapes and call targets in the ICs.
   - It is deterministic and feedback-free, so it is also what AOT would
     emit (see "AOT").
   - Every loop header gets an entry from the frame at boxed (word) kinds.
2. **Optimized: one recompile once the function is hot**, from its
   feedback.
   - Specialized outcomes, shape and target facts, and inlining under the
     cumulative budget.
   - A cold or failed guess exits to a *bridge*: generic code from the
     exit pc up to the next loop header or return, which then jumps to the
     baseline's entry there.
   - Bridges are keyed by pc alone (their kinds are words), so a function
     has at most one per pc, each the size of the code between headers.
3. **Bounded reoptimization.** An exit that fires more than N times marks
   its site generic and schedules one recompile. After k recompiles
   (k ≈ 2), the function keeps what it has.
   - Replaced optimized code goes on a free list once no activation runs
     it.
   - Per function, code is at most baseline + k × optimized + bridges.

This keeps what made lazy=2 win on the kernels: versions from the kinds
that actually arrive, not static guesses. It drops the cost that kept it
from scaling: emitting a continuation again per exit.

**Unified facts** (stage 3). The compiler has grown several separate kinds
of fact:
- shape facts, keyed by slot, with an epoch pseudo-entry;
- function facts;
- array-root and string-shape words;
- stack-copy aliases;
- `idx` kinds;
- `thisFact` and `epochIn` for inlined bodies;
- shape versions (`svers`) apart from kind versions;
- `noProof`, `unspec` and `learned` keys.

They become one abstract value per slot, `{kind, shape|null, code|null,
alias}`:
- `shape` covers object, array and string shapes;
- `code` is the function's code identity, not the object;
- one lattice with one meet at joins;
- one version key: kinds always, and shapes only where a loop-entry proof
  checks them.

Heap knowledge (the prototype epoch, cached holders) is one table of
dependencies, killed by one effect rule: a call, a shape transition or an
unknown store. Feedback is one per-site record (outcomes, shapes,
targets, miss count), read by the optimizing tier.

**Stages and acceptance.** Each stage is measured against `--eager` and
the current default on `bench/js.mjs`, `bench/programs.mjs`, the kernels
(dev and held out) and the micro suite.
- **Stage 1: baseline plus one optimizing recompile with bridges;
  regions removed.**
  - On the program suites: code ≤ 1.5× eager, compile ≤ 2× eager,
    RSS ≤ 1.2× eager, and steady state no worse than the better of eager
    and lazy=2 per workload (±5%).
  - Kernels within 3% of lazy=2.
- **Stage 2: cumulative inlining budget, bounded reoptimization, code
  reclamation.**
  - No workload's code grows with run length.
  - Per-call class programs (nbody and deltablue as written) settle
    within k recompiles.
- **Stage 3: unified facts.** The same results with fewer concepts: the
  fact kinds listed above and their flags removed, and Jit.hx smaller.

**Stage 1 as built** (`--tiers`, E19). Differences from the target above:
- The baseline is *generic*, not today's eager mode: one version per pc,
  every value a word. Refinements only record outcomes, and back edges
  record each slot's kinds for OSR. That makes it a third of eager's
  size, and resuming it at any pc only needs the frame's words.
- Shapes are guarded by *layout* (class, base, capacity, keys), not
  exact shape, where the access only needs the layout. Repeated class
  declarations then share optimized code; prototypes keep exact
  identity.
- Exits resume in the baseline: directly at a loop header, else through
  a bridge to the next header (E19). A bridge is one native call deep
  per deopt, not per iteration, so it needs no trampoline. That
  trampoline is what the `--region-loop` crash showed bounded regions
  would need.
- OSR enters whole-function optimized code at the kinds the back edges
  recorded.
- Optimization is gated by profitability (`--compile-share`, E19):
  compile time so far at most a quarter of the time run. Count
  thresholds alone were orders of magnitude too low for what an
  optimized compile costs, and on the held-out programs the baseline
  alone beat the optimized tier.
- Versions are bounded where caps did not reach (the architect's
  review, E19): overflow arms exit, falling into a header joins its
  version, int/number headers are numbers, widened versions join with
  every version at the pc, and a step budget counts inlined steps.
- Lazy=2 stays the default and is kept for comparison until `--tiers`
  meets the criteria. On `bench/js.mjs` (04cd611) code is 0.81× eager,
  compile 0.61×, RSS 0.92×, and wall time 0.62× eager and 0.83× ungated
  tiers. Steady state in these short runs is 1.11× eager, because the
  gate keeps hot code in the baseline. Held-out whole programs: 8 of 9
  run, each near the better of baseline and optimized.
- The criteria need restating for a gated tier: whole-run time, and
  steady state only for runs long enough for the gate to open.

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
