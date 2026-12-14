# E37: raw double fields (`--raw-fields`, requires `--field-reps`)

Decision recorded (user, 2026-12-13): raw double fields and packed double
arrays with explicit GC-aware layouts are approved for development, on
three conditions: every existing memory-safety guarantee is kept;
canonicalization stays at every boundary where a raw double becomes a
tagged word; stores into raw storage keep normalizing NaN until the
representation invariant is independently validated.

## Where a raw field lives: one raw box per field, in the field's own slot

The guidance preferred one type-22 buffer per object, referenced from a
fixed slot. The object format has no free fixed slot: word 0 is the
header, word 1 the overflow array, and a root shape's `base` (the first
property's word) is fixed when the object is allocated, so an object that
gains its first double field could not grow a slot in place. Taking a
property word for the buffer would make the buffer's slot depend on which
field was first DBL, and move it when that field widens.

So the per-object buffer is split per field: a raw field's own in-object
slot holds a reference to a type-22 array of one element (hxmc's raw
F64 storage, `Mem.allocArray(T_F64S, 1, 1)`), the field's double. This is
the same storage the double arrays use, and V8's "mutable heap number":

- The collector needs no new rule. The slot is an ordinary reference
  word in a words object (scanned, updated when the box moves); the box is
  raw storage by its type alone (never scanned, copied as bytes). Nothing
  in hxmc changes.
- Field offsets do not change: every offset-based path (read and write
  cache entries, the overflow array, layouts) keeps its meaning; only what
  the slot holds differs, and that is part of the layout.
- A box belongs to exactly one object and one field. A store writes into
  the box in place (no allocation, no barrier: no reference is stored, and
  the box is never scanned). Only placing a box in a slot stores a
  reference, through `setWord` (the barrier).
- Cost against one buffer per object: one load per field access instead
  of one per object (the per-object buffer's pointer could be shared
  between fields between collecting calls); one allocation per raw field.

## Representation

A fourth rep, `RAW` (Obj.Shape), beside SMI, DBL and TAGGED: a DBL field
held raw. A field is RAW, rather than DBL, exactly where its layout says
so: a plain object's (class OBJECT) in-object property, not a prototype's
or a dictionary's, with `--raw-fields`; overflow properties and other
classes keep DBL words. Since class and capacity are part of the layout
key, every shape of a transition family agrees on which indices may be
RAW. join treats RAW as DBL (SMI < RAW < TAGGED), and a DBL result at an
eligible index is RAW: an int field that meets a double widens to RAW by
B1's deprecation (never in place).

Invariant, checked under JIT2_CHECK_DBL: a slot whose shape's rep is RAW
holds a reference to a type-22 array of length at least 1; no other slot
does.

## Transitions

- Into RAW only in the runtime: `Obj.setProp` adding a property (the box
  allocated before the header changes), and `Obj.current` migrating an
  object to its replacement (SMI or DBL word -> box). Both are runtime
  points that may already allocate (setProp grows the overflow array;
  jit2_get_ic, jit2_ic_read, jit2_put_ic, jit2_ic_write are compiled as
  collecting helpers).
- Out of RAW: `Obj.retag` (a RAW slot whose new shape is not RAW gets
  `ofNum` of the box: canonical NaN), on migration (RAW -> TAGGED),
  becoming a prototype (`makeProto`: prototypes are TAGGED), becoming a
  dictionary (past DICT_AT keys). It never allocates.
- A transition that adds a RAW field, cached: jit2_ic_write and
  jit2_raw_add (`Obj.addRaw`) make the box, place it (the barrier), then
  write the header. Compiled code (the walker's putField) allocates the box
  inline from the nursery where it has room (the header sampled at start,
  as objects' are), else calls jit2_raw_add; references are homed before
  both ways and read back after them, since the slow way collects. Graph
  calls jit2_raw_add.

## Readers and writers

Runtime: everything reads a property's value through `Obj.getOwn` and
writes through `Obj.putOwn` (getProp, setProp, getIc, putIc, for-in,
Object.keys/values/entries, JSON.stringify, printing, spread and assign
through getProp/setProp); both consult the shape's rep. `jit2_ic_write`
checks the entry's rep (word 24) and writes into the box.

Read cache entries of a RAW own field are filled with holder `RAW_OWN`
(2) and epoch 0, like OVF_OWN: code that does not know it (Base's --base-ic, and
any generic read without the flag) takes it for a prototype hit whose
epoch is never current and goes to the runtime, where jit2_ic_read returns
the box's double; under the flag the walker's and Graph's generic reads
test RAW_OWN inline, and code specialized on the entry's layout reads it
in place (fieldLoad: the box from the slot, then
the double, `movsd`, pushed as NUM). Every consumer that tested
`holder == 0 || holder == OVF_OWN` for an own property also accepts
RAW_OWN (Jit, Graph).

Compiled stores under the layout guard (fieldValue/fieldStore): the box
loaded from the slot, the double stored into it (ints converted, NaN
normalized to the canonical NaN's bits), no barrier. The box pointer is
loaded at each access and never held across a call (it is a reference: a
collection may move the box; loads from objects are not kept across
calls).

Not in jit2 (unsupported there, so not tested): delete, defineProperty,
accessors.
