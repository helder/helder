// Hand-written target code for React's server renderer on table cells (see
// target.mjs's react-cells): what the design in helder/js/eval/jit/DESIGN.md
// would emit for work() and everything it calls on this path, from React 19's
// createElement and react-dom's production server build, line for line.
//
// The design, as this code holds to it (as acorn-words.c):
// - Values are NaN-boxed 64-bit words (a pointer has its top 16 bits clear, an
//   int32 is 0xfffe << 48 | bits).
// - Objects have a shape and in-object slots; a shape knows the shape adding
//   one more property leads to (a transition). An object literal gets four
//   in-object slots, as V8's slack tracking leaves `{}`.
// - TIER 1, baseline: every named access goes through its site's side-table
//   inline cache, a keyed one through a (shape, name) stub cache; every JS
//   function and every builtin (push, hasOwnProperty, ===) is a call.
// - TIER 2, optimizing: feedback's shapes and slots are constants (a check, then
//   the load), JS functions are inlined, `===` against a constant internalized
//   string is a pointer compare after one check that the value is one, a
//   for-in over a shape with an enum cache reads by the cache's index and its
//   hasOwnProperty is true, push and Map.get are inline, arguments.length is
//   the call's argument count. Not more: no shape check is dropped because it
//   is "obviously" the same object, and RegExp exec and join stay builtins.
// - Allocation is a bump in a nursery with a limit check, a write barrier into
//   old objects, a young collection that copies what is live.
//
// One round: render rows x cols cells into one array of chunks, join them, and
// print "cells:length:middle char" as target.mjs's JS does.
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define likely(x) __builtin_expect(!!(x), 1)
#define unlikely(x) __builtin_expect(!!(x), 0)
#define NOINLINE __attribute__((noinline))

typedef uint64_t Value;

// ---- values ----
#define TAG_INT 0xfffe000000000000ull
#define NOT_CELL 0xfffe000000000002ull
#define V_NULL 0x02ull
#define V_FALSE 0x06ull
#define V_TRUE 0x07ull
#define V_UNDEF 0x0aull
static inline int is_cell(Value v) { return (v & NOT_CELL) == 0 && v != 0; }
static inline int is_int(Value v) { return (v & TAG_INT) == TAG_INT; }
static inline Value from_int(int32_t i) { return TAG_INT | (uint32_t)i; }
static inline Value from_ptr(void *p) { return (Value)(uintptr_t)p; }
NOINLINE static void deopt(const char *why) { fprintf(stderr, "deopt: %s\n", why); exit(2); }
static inline int32_t to_int(Value v) { if (unlikely(!is_int(v))) deopt("not int32"); return (int32_t)v; }

// ---- heap: shapes, objects, strings, element stores ----
enum { K_OBJ, K_STR, K_FIXED, K_ARR, K_MAP, K_REGEXP };
typedef struct Str Str;
typedef struct Shape {
  int kind, nslots, inobj; // (inobj: the slots an object of it was allocated with)
  Str **names;
  Str *tname; struct Shape *tto; // (its one transition: adding tname leads to tto)
  int enum_ok; // (an enum cache: its keys, in order, are its names)
} Shape;
typedef struct Obj { Shape *shape; uint64_t flags; Value slots[]; } Obj;
struct Str { Shape *shape; uint32_t len, hash; uint8_t data[]; };
typedef struct Fixed { Shape *shape; uint64_t cap; Value v[]; } Fixed;
#define F_REMEMBERED 1
#define FORWARDED 1

static Shape STR_SHAPE = {K_STR, 0, 0, 0, 0, 0, 0};
static Shape ISTR_SHAPE = {K_STR, 0, 0, 0, 0, 0, 0}; // (an internalized string: one object per contents)
static Shape FIXED_SHAPE = {K_FIXED, 0, 0, 0, 0, 0, 0};
static Fixed EMPTY_FIXED = {&FIXED_SHAPE, 0};

#define NURSERY (8u << 20)
static uint8_t *nursery, *top, *limit;
static uint8_t *old_base, *old_top;
static inline int is_young(void *p) { return (uintptr_t)((uint8_t *)p - nursery) < NURSERY; }
static void **remset; static int nremset, capremset;
// (the values a frame holds across an allocation: what stack maps would give the collector)
#define MAX_ROOTS 16
static Value *roots[MAX_ROOTS]; static int nroots;
#define ROOT(v) (roots[nroots++] = &(v))
#define UNROOT(n) (nroots -= (n))

static void *old_alloc(size_t n) { n = (n + 7) & ~7ul; void *p = old_top; old_top += n; return p; }
static size_t size_of(void *p) {
  Shape *s = *(Shape **)p;
  if (s->kind == K_STR) return (sizeof(Str) + ((Str *)p)->len + 7) & ~7ul;
  if (s->kind == K_FIXED) return sizeof(Fixed) + ((Fixed *)p)->cap * sizeof(Value);
  return sizeof(Obj) + s->inobj * sizeof(Value);
}
static Value forward(Value v) {
  if (!is_cell(v) || !is_young((void *)v)) return v;
  uintptr_t sh = *(uintptr_t *)v;
  if (sh & FORWARDED) return sh & ~(uintptr_t)FORWARDED;
  size_t n = size_of((void *)v);
  void *to = old_alloc(n);
  memcpy(to, (void *)v, n);
  *(uintptr_t *)v = (uintptr_t)to | FORWARDED;
  return from_ptr(to);
}
static void scan_one(void *p) {
  Shape *s = *(Shape **)p;
  if (s->kind == K_FIXED) { Fixed *f = p; for (uint64_t j = 0; j < f->cap; j++) f->v[j] = forward(f->v[j]); }
  else if (s->kind != K_STR) { Obj *o = p; for (int j = 0; j < s->nslots; j++) o->slots[j] = forward(o->slots[j]); }
}
NOINLINE static void collect_young(void) {
  uint8_t *scan = old_top;
  for (int i = 0; i < nroots; i++) *roots[i] = forward(*roots[i]);
  for (int i = 0; i < nremset; i++) { scan_one(remset[i]); ((Obj *)remset[i])->flags &= ~F_REMEMBERED; }
  nremset = 0;
  while (scan < old_top) { scan_one(scan); scan += size_of(scan); }
  top = nursery;
}
static inline void *alloc(size_t n) {
  uint8_t *p = top;
  top += n;
  if (unlikely(top > limit)) { top = p; collect_young(); p = top; top += n; }
  return p;
}
NOINLINE static void remember(void *o) {
  if (nremset == capremset) remset = realloc(remset, (capremset = capremset * 2 + 64) * sizeof *remset);
  remset[nremset++] = o;
  ((Obj *)o)->flags |= F_REMEMBERED; // (a Fixed's cap word is in the same place: element stores are young here)
}
static inline void barrier(void *o, Value v) {
  if (is_cell(v) && is_young((void *)v) && !is_young(o) && !(((Obj *)o)->flags & F_REMEMBERED)) remember(o);
}

// ---- strings ----
static inline int is_str(Value v) { return is_cell(v) && (((Obj *)v)->shape == &STR_SHAPE || ((Obj *)v)->shape == &ISTR_SHAPE); }
static inline Str *as_str(Value v) { if (unlikely(!is_str(v))) deopt("not a string"); return (Str *)v; }
static Str *istr(const char *c) { // (a constant: internalized, made once, old)
  uint32_t len = strlen(c);
  Str *s = old_alloc(sizeof(Str) + len);
  s->shape = &ISTR_SHAPE; s->len = len; s->hash = 0;
  memcpy(s->data, c, len);
  return s;
}
static Str *str_old(const uint8_t *c, uint32_t len) {
  Str *s = old_alloc(sizeof(Str) + len);
  s->shape = &STR_SHAPE; s->len = len; s->hash = 0;
  memcpy(s->data, c, len);
  return s;
}
static inline uint32_t str_hash(Str *s) {
  if (s->hash) return s->hash;
  uint32_t h = 0;
  for (uint32_t i = 0; i < s->len; i++) { h += s->data[i]; h += h << 10; h ^= h >> 6; }
  h += h << 3; h ^= h >> 11; h += h << 15;
  return s->hash = h | 1;
}
// === of two strings (the baseline's StrictEqual builtin): the same object, or both not internalized and alike
__attribute__((unused)) NOINLINE static int strict_eq(Value a, Value b) {
  if (a == b) return 1;
  if (!is_str(a) || !is_str(b)) return 0;
  Str *x = (Str *)a, *y = (Str *)b;
  if (x->shape == &ISTR_SHAPE && y->shape == &ISTR_SHAPE) return 0;
  return x->len == y->len && !memcmp(x->data, y->data, x->len);
}
// (the optimizing tier's: feedback saw internalized strings, so one check, then pointers)
static inline Value check_istr(Value v) { if (unlikely(!is_cell(v) || ((Obj *)v)->shape != &ISTR_SHAPE)) deopt("not internalized"); return v; }
// String(n) of an int32: through the number-string cache, as V8's NumberToString
#define NSC 4096
static Value nsc_key[NSC], nsc_val[NSC];
static inline Value number_to_string(Value n) {
  uint32_t h = (uint32_t)to_int(n) & (NSC - 1);
  if (likely(nsc_key[h] == n)) return nsc_val[h];
  char b[16]; int len = sprintf(b, "%d", (int32_t)n);
  nsc_key[h] = n; nsc_val[h] = from_ptr(str_old((uint8_t *)b, len)); // (the cache is old: it outlives a round)
  return nsc_val[h];
}

// ---- RegExp: exec of /["'&<>]/, as the builtin and irregexp's code run it ----
typedef struct RegExp { Shape *shape; uint64_t flags; Value lastIndex; } RegExp;
static Shape REGEXP_SHAPE = {K_REGEXP, 1, 1, 0, 0, 0, 0};
NOINLINE static Value regexp_exec_html(Value re, Value s) {
  RegExp *r = (RegExp *)re;
  if (unlikely(!is_cell(re) || r->shape != &REGEXP_SHAPE)) deopt("regexp shape"); // (the original exec, not global or sticky)
  (void)to_int(r->lastIndex); // (ToLength(lastIndex), which a non-global regexp then ignores)
  Str *str = as_str(s);
  for (uint32_t i = 0; i < str->len; i++) {
    uint8_t c = str->data[i];
    if (c == '"' || c == '\'' || c == '&' || c == '<' || c == '>') deopt("a match"); // (the input has none)
  }
  return V_NULL;
}

// ---- Map: get() on a string key ----
typedef struct MapEntry { Value key, value; int32_t next; } MapEntry;
typedef struct MapData { int nbuckets; int32_t *buckets; MapEntry *entries; int n; } MapData;
static Shape MAP_SHAPE = {K_MAP, 0, 0, 0, 0, 0, 0};
typedef struct MapObj { Shape *shape; uint64_t flags; MapData *data; } MapObj;
static inline Value map_get(Value m, Value key) {
  MapObj *mo = (MapObj *)m;
  if (unlikely(!is_cell(m) || mo->shape != &MAP_SHAPE)) deopt("map shape");
  MapData *d = mo->data;
  Str *k = as_str(key);
  for (int32_t e = d->buckets[str_hash(k) & (d->nbuckets - 1)]; e >= 0; e = d->entries[e].next) {
    Value ek = d->entries[e].key;
    if (ek == key) return d->entries[e].value;
    Str *es = (Str *)ek;
    if (es->len == k->len && es->hash == k->hash && !memcmp(es->data, k->data, k->len)) return d->entries[e].value;
  }
  return V_UNDEF;
}
static void map_set_old(Value m, Value key, Value v) { // (setup's: the values old, as a first round leaves them)
  MapData *d = ((MapObj *)m)->data;
  int b = str_hash(as_str(key)) & (d->nbuckets - 1);
  d->entries[d->n] = (MapEntry){key, v, d->buckets[b]};
  d->buckets[b] = d->n++;
}
static Value new_map(void) {
  MapObj *m = old_alloc(sizeof(MapObj));
  m->shape = &MAP_SHAPE; m->flags = 0;
  MapData *d = m->data = calloc(1, sizeof(MapData));
  d->nbuckets = 8; d->buckets = malloc(8 * sizeof(int32_t)); memset(d->buckets, 0xff, 8 * sizeof(int32_t));
  d->entries = calloc(16, sizeof(MapEntry));
  return from_ptr(m);
}

// ---- names, and the shapes the code makes ----
static Str *N_v, *N_className, *N_children, *N_key, *N_ref, *N_type, *N_props, *N_typeof, *N_defaultProps,
  *N_viewTransition, *N_self, *N_source, *N_length;
static Str *S_td, *S_odd, *S_even, *S_class, *S_space, *S_eqq, *S_q, *S_gt, *S_dash, *S_string, *S_dangerously, *S_empty;
static Value REACT_ELEMENT_TYPE;
// (Cell's argument {v: ...}, createElement's config {className: ...}: literals in their final shapes)
static Str *CELLARG_NAMES[1], *CONFIG_NAMES[1];
static Shape CELLARG = {K_OBJ, 1, 4, CELLARG_NAMES, 0, 0, 1};
static Shape CONFIG = {K_OBJ, 1, 4, CONFIG_NAMES, 0, 0, 1};
enum { CELLARG_v = 0, CONFIG_className = 0 };
// (createElement's props: {} then className then children, by transitions)
static Str *PROPS1_NAMES[1], *PROPS2_NAMES[2];
static Shape PROPS2 = {K_OBJ, 2, 4, PROPS2_NAMES, 0, 0, 1};
static Shape PROPS1 = {K_OBJ, 1, 4, PROPS1_NAMES, 0, &PROPS2, 1};
static Shape PROPS0 = {K_OBJ, 0, 4, 0, 0, &PROPS1, 1};
static Str *ELEMENT_NAMES[5];
static Shape ELEMENT = {K_OBJ, 5, 5, ELEMENT_NAMES, 0, 0, 1};
enum { ELEMENT_typeof, ELEMENT_type, ELEMENT_key, ELEMENT_ref, ELEMENT_props };
static Str *FORMAT_NAMES[4];
static Shape FORMAT = {K_OBJ, 4, 4, FORMAT_NAMES, 0, 0, 1};
enum { FORMAT_insertionMode, FORMAT_selectedValue, FORMAT_tagScope, FORMAT_viewTransition };
static Str *ARGS_NAMES[1];
__attribute__((unused)) static Shape ARGUMENTS = {K_OBJ, 1, 4, ARGS_NAMES, 0, 0, 0}; // (length, then the arguments' Fixed in slot 1)
static Str *ARRAY_NAMES[2];
static Shape ARRAY = {K_ARR, 2, 2, ARRAY_NAMES, 0, 0, 0};
enum { ARRAY_length, ARRAY_elements };

static Obj *new_old(Shape *s) {
  Obj *o = old_alloc(sizeof(Obj) + s->inobj * sizeof(Value));
  o->shape = s; o->flags = 0;
  for (int i = 0; i < s->inobj; i++) o->slots[i] = V_UNDEF;
  return o;
}
static inline Obj *new_young(Shape *s) {
  Obj *o = alloc(sizeof(Obj) + s->inobj * sizeof(Value));
  o->shape = s; o->flags = 0;
  for (int i = s->nslots; i < s->inobj; i++) o->slots[i] = V_UNDEF;
  return o;
}
static inline Obj *as_obj(Value v) { if (unlikely(!is_cell(v))) deopt("not an object"); return (Obj *)v; }
static inline int slot_of(Shape *s, Str *name) {
  for (int i = 0; i < s->nslots; i++) if (s->names[i] == name) return i;
  return -1;
}

// ---- inline caches (TIER 1) ----
typedef struct IC { Shape *shape; int slot; } IC;
NOINLINE static int ic_miss(Obj *o, Str *name, IC *ic) {
  ic->shape = o->shape; ic->slot = slot_of(o->shape, name); // (-1: missing, undefined from the prototype)
  return ic->slot;
}
static inline Value get_ic(Value v, Str *name, IC *ic) {
  Obj *o = as_obj(v);
  int slot = likely(o->shape == ic->shape) ? ic->slot : ic_miss(o, name, ic);
  return slot < 0 ? V_UNDEF : o->slots[slot];
}
// (a store that may add the property: the IC keeps the shape before and after)
typedef struct SIC { Shape *shape, *after; int slot; } SIC;
static inline void set_ic(Value v, Str *name, SIC *ic, Value x) {
  Obj *o = as_obj(v);
  if (unlikely(o->shape != ic->shape)) {
    int s = slot_of(o->shape, name);
    ic->shape = o->shape;
    if (s >= 0) { ic->after = o->shape; ic->slot = s; }
    else if (o->shape->tname == name || (!o->shape->tname && o->shape->tto)) { ic->after = o->shape->tto; ic->slot = o->shape->nslots; }
    else deopt("no transition");
  }
  o->slots[ic->slot] = x;
  o->shape = ic->after;
  barrier(o, x);
}
// keyed access by a name (KeyedLoadIC megamorphic): the stub cache, by shape and name
#define STUBS 256
static struct { Shape *shape; Str *name; int slot; } stubs[STUBS];
static inline int stub_slot(Obj *o, Str *name) {
  uint32_t h = ((uintptr_t)o->shape >> 3 ^ (uintptr_t)name >> 3) & (STUBS - 1);
  if (likely(stubs[h].shape == o->shape && stubs[h].name == name)) return stubs[h].slot;
  stubs[h].shape = o->shape; stubs[h].name = name; stubs[h].slot = slot_of(o->shape, name);
  return stubs[h].slot;
}
__attribute__((unused)) NOINLINE static Value keyed_get(Value v, Value key) {
  Obj *o = as_obj(v);
  int s = stub_slot(o, as_str(key));
  return s < 0 ? V_UNDEF : o->slots[s];
}
__attribute__((unused)) NOINLINE static void keyed_set(Value v, Value key, Value x) {
  Obj *o = as_obj(v);
  Str *name = as_str(key);
  int s = stub_slot(o, name);
  if (s < 0) {
    if (!o->shape->tto) deopt("no transition");
    s = o->shape->nslots;
    o->shape = o->shape->tto;
  }
  o->slots[s] = x;
  barrier(o, x);
}
// Object.prototype.hasOwnProperty, called (TIER 1)
__attribute__((unused)) NOINLINE static int has_own(Value v, Value key) { return stub_slot(as_obj(v), as_str(key)) >= 0; }

#if TIER == 1
#define JSFN static NOINLINE
#define BUILTIN static NOINLINE
#define GET(o, S, n) ({ static IC ic_; get_ic(o, N_##n, &ic_); })
#define SET(o, n, x) ({ static SIC ic_; set_ic(o, N_##n, &ic_, x); })
#define GETU(o, S, n) ({ static IC ic_; get_ic(o, N_##n, &ic_); })
#define EQ_CONST(v, c) strict_eq(v, from_ptr(c))
#else
#define JSFN static inline
#define BUILTIN static inline
static inline Obj *check_shape(Value v, Shape *s) { Obj *o = as_obj(v); if (unlikely(o->shape != s)) deopt("shape"); return o; }
#define GET(o, S, n) (check_shape(o, &S)->slots[S##_##n])
// (a property feedback saw missing, on that shape and its prototypes: undefined)
#define GETU(o, S, n) (check_shape(o, &S), V_UNDEF)
#define EQ_CONST(v, c) ((v) == from_ptr(c))
#endif

// ---- arrays: push, join ----
NOINLINE static Fixed *grow(Value *arr, uint64_t need) {
  Obj *a = (Obj *)*arr;
  Fixed *old = (Fixed *)a->slots[ARRAY_elements];
  uint64_t cap = need + (need >> 1) + 16; // (V8's growth)
  ROOT(*arr);
  Fixed *f = alloc(sizeof(Fixed) + cap * sizeof(Value));
  UNROOT(1);
  a = (Obj *)*arr; old = (Fixed *)a->slots[ARRAY_elements];
  f->shape = &FIXED_SHAPE; f->cap = cap;
  uint64_t n = (uint32_t)a->slots[ARRAY_length];
  memcpy(f->v, old->v, n * sizeof(Value));
  for (uint64_t i = n; i < cap; i++) f->v[i] = V_UNDEF;
  a->slots[ARRAY_elements] = from_ptr(f);
  barrier(a, from_ptr(f));
  return f;
}
// push(x...): (the array a root: growing it allocates)
BUILTIN void push(Value *arr, int n, const Value *xs) {
  Obj *a = as_obj(*arr);
  if (unlikely(a->shape != &ARRAY)) deopt("array shape");
  uint32_t len = (uint32_t)a->slots[ARRAY_length];
  Fixed *f = (Fixed *)a->slots[ARRAY_elements];
  if (unlikely(len + n > f->cap)) { f = grow(arr, len + n); a = (Obj *)*arr; }
  for (int i = 0; i < n; i++) { f->v[len + i] = xs[i]; barrier(f, xs[i]); }
  a->slots[ARRAY_length] = from_int(len + n);
}
#define PUSH(arr, ...) ({ Value xs_[] = {__VA_ARGS__}; push(&(arr), sizeof xs_ / sizeof xs_[0], xs_); })
// join(''): every element a flat string
NOINLINE static Value join(Value *arr) {
  Obj *a = as_obj(*arr);
  uint32_t len = (uint32_t)a->slots[ARRAY_length], total = 0;
  Fixed *f = (Fixed *)a->slots[ARRAY_elements];
  for (uint32_t i = 0; i < len; i++) total += as_str(f->v[i])->len;
  ROOT(*arr);
  Str *r = alloc((sizeof(Str) + total + 7) & ~7ul);
  UNROOT(1);
  r->shape = &STR_SHAPE; r->len = total; r->hash = 0;
  a = (Obj *)*arr; f = (Fixed *)a->slots[ARRAY_elements];
  uint8_t *d = r->data;
  for (uint32_t i = 0; i < len; i++) { Str *s = (Str *)f->v[i]; memcpy(d, s->data, s->len); d += s->len; }
  return from_ptr(r);
}

// ---- module bindings ----
static struct { Value matchHtmlRegExp, validatedTagCache, endTagCache, formatContext; Str *cases[46]; } M;
static const char *CASES[46] = {"div", "span", "svg", "path", "a", "g", "p", "li", "select", "option", "textarea", "input",
  "button", "form", "menuitem", "object", "title", "link", "script", "style", "meta", "listing", "pre", "img", "base", "area",
  "br", "col", "embed", "hr", "keygen", "param", "source", "track", "wbr", "annotation-xml", "color-profile", "font-face",
  "font-face-src", "font-face-uri", "font-face-format", "font-face-name", "missing-glyph", "head", "body", "html"};

// ---- React, as compiled ----
// typeof, as each site's feedback has seen it: strings
static inline int is_string(Value v) { return is_str(v); }

// ReactElement(type, key, props)
JSFN Value ReactElement(Value type, Value key, Value *props) {
  Value refProp = GETU(*props, PROPS2, ref); // (not on props, nor its prototype)
  Obj *e = new_young(&ELEMENT);
  e->slots[ELEMENT_typeof] = REACT_ELEMENT_TYPE;
  e->slots[ELEMENT_type] = type;
  e->slots[ELEMENT_key] = key;
  e->slots[ELEMENT_ref] = refProp != V_UNDEF ? refProp : V_NULL;
  e->slots[ELEMENT_props] = *props;
  return from_ptr(e);
}

// createElement(type, config, children), called with three arguments
JSFN Value createElement(Value type, Value *configp, Value children) {
  Value props = from_ptr(new_young(&PROPS0)), key = V_NULL; // (config and children are roots: old, or the caller's)
  ROOT(props);
#if TIER == 1
  // (arguments: made, as the function reads it)
  Obj *args = new_young(&ARGUMENTS);
  args->slots[0] = from_int(3);
  Value argsv = from_ptr(args);
#endif
  Value config = *configp;
  if (config != V_NULL && config != V_UNDEF) {
    if (GETU(config, CONFIG, key) != V_UNDEF) deopt("a key");
    // for (propName in config): its shape's enum cache
    Obj *c = as_obj(config);
#if TIER == 1
    if (!c->shape->enum_ok) deopt("no enum cache");
    for (int i = 0; i < c->shape->nslots; i++) {
      Value propName = from_ptr(c->shape->names[i]);
      if (has_own(config, propName) && !strict_eq(propName, from_ptr(N_key)) && !strict_eq(propName, from_ptr(N_self))
          && !strict_eq(propName, from_ptr(N_source)))
        keyed_set(props, propName, keyed_get(config, propName));
    }
#else
    if (unlikely(c->shape != &CONFIG)) deopt("config shape");
    for (int i = 0; i < CONFIG.nslots; i++) {
      Value propName = from_ptr(CONFIG.names[i]);
      // (hasOwnProperty in a for-in over an enum cache: true; the key compares: pointers)
      if (propName != from_ptr(N_key) && propName != from_ptr(N_self) && propName != from_ptr(N_source)) {
        // props[propName] = config[propName]: by the cache's index, a store adding it (one transition)
        Obj *p = as_obj(props);
        if (unlikely(p->shape->tto == 0 || i != p->shape->nslots)) deopt("props transition");
        p->slots[p->shape->nslots] = c->slots[i];
        p->shape = p->shape->tto;
        barrier(p, c->slots[i]);
      }
    }
#endif
  }
#if TIER == 1
  int32_t childrenLength = to_int(GET(argsv, ARGUMENTS, length)) - 2;
#else
  int32_t childrenLength = 3 - 2;
#endif
  if (childrenLength != 1) deopt("children");
#if TIER == 1
  SET(props, children, children);
#else
  { Obj *p = check_shape(props, &PROPS1); p->slots[1] = children; p->shape = &PROPS2; barrier(p, children); }
#endif
  // type && type.defaultProps: a string's, from String.prototype: undefined
  if (as_str(type)->len && GETU(type, ISTR_SHAPE, defaultProps) != V_UNDEF) deopt("defaultProps");
  Value e = ReactElement(type, key, &props);
  UNROOT(1);
  return e;
}

// Cell({v}) { return h('td', {className: v % 2 ? 'odd' : 'even'}, String(v)) }
JSFN Value Cell(Value arg) {
  Value v = GET(arg, CELLARG, v);
  int32_t vi = to_int(v);
  Obj *config = new_young(&CONFIG);
  config->slots[0] = from_ptr(vi % 2 ? S_odd : S_even);
  Value cv = from_ptr(config);
  ROOT(cv);
  Value children = number_to_string(v);
  Value e = createElement(from_ptr(S_td), &cv, children);
  UNROOT(1);
  return e;
}

JSFN Value escapeTextForBrowser(Value text) {
  if (!is_string(text)) deopt("typeof text"); // (boolean, number, bigint: never seen)
  // text = "" + text: a string already
  Value match = regexp_exec_html(M.matchHtmlRegExp, text);
  if (match != V_NULL) deopt("match");
  return text;
}

JSFN void pushStringAttribute(Value *target, Value name, Value value) {
  if (is_string(value)) // (typeof value !== "function" && !== "symbol" && !== "boolean")
    PUSH(*target, from_ptr(S_space), name, from_ptr(S_eqq), escapeTextForBrowser(value), from_ptr(S_q));
}

JSFN void pushAttribute(Value *target, Value name, Value value) {
  // switch (name): its first case
  if (EQ_CONST(name, N_className)) pushStringAttribute(target, from_ptr(S_class), value);
  else deopt("attribute");
}

JSFN Value startChunkForTag(Value tag) {
  Value chunk = map_get(M.validatedTagCache, tag);
  if (chunk == V_UNDEF) deopt("an uncached tag"); // (validated and cached in the first round)
  return chunk;
}
JSFN Value endChunkForTag(Value tag) {
  Value chunk = map_get(M.endTagCache, tag);
  if (chunk == V_UNDEF) deopt("an uncached end tag");
  return chunk;
}

JSFN void pushViewTransitionAttributes(Value *target, Value formatContext) {
  (void)target;
  if (GET(formatContext, FORMAT, viewTransition) != V_NULL) deopt("viewTransition");
}
JSFN void pushInnerHTML(Value *target, Value innerHTML, Value children) {
  (void)target; (void)children;
  if (innerHTML != V_NULL && innerHTML != V_UNDEF) deopt("innerHTML");
}

JSFN Value pushStartGenericElement(Value *target, Value *propsp, Value tag, Value formatContext) {
  PUSH(*target, startChunkForTag(tag));
  Value innerHTML = V_NULL, children = V_NULL;
  Value props = *propsp;
  Obj *p = as_obj(props);
#if TIER == 1
  if (!p->shape->enum_ok) deopt("no enum cache");
  for (int i = 0; i < p->shape->nslots; i++) {
    Value propKey = from_ptr(p->shape->names[i]);
    if (has_own(props, propKey)) {
      Value propValue = keyed_get(props, propKey);
#else
  if (unlikely(p->shape != &PROPS2)) deopt("props shape");
  for (int i = 0; i < PROPS2.nslots; i++) {
    Value propKey = from_ptr(PROPS2.names[i]);
    { // (hasOwnProperty in a for-in over an enum cache: true)
      Value propValue = p->slots[i];
#endif
      if (propValue != V_NULL && propValue != V_UNDEF) {
        if (EQ_CONST(propKey, N_children)) children = propValue;
        else if (EQ_CONST(propKey, S_dangerously)) innerHTML = propValue;
        else pushAttribute(target, propKey, propValue);
      }
      props = *propsp; p = (Obj *)props; // (pushAttribute may allocate: props is a root, reloaded)
    }
  }
  pushViewTransitionAttributes(target, formatContext);
  PUSH(*target, from_ptr(S_gt));
  pushInnerHTML(target, innerHTML, children);
  if (is_string(children)) { PUSH(*target, escapeTextForBrowser(children)); return V_NULL; }
  return children;
}

JSFN Value pushStartInstance(Value *target, Value type, Value *props, Value formatContext) {
  // switch (type): none of its 46 cases
#if TIER == 2
  check_istr(type);
#endif
  for (int i = 0; i < 46; i++) if (EQ_CONST(type, M.cases[i])) deopt("a case");
  // default: type.indexOf("-") === -1
  Str *t = as_str(type);
  for (uint32_t i = 0; i < t->len; i++) if (t->data[i] == '-') deopt("a custom element");
  return pushStartGenericElement(target, props, type, formatContext);
}

// the workload, as target.mjs's work() is written
static int32_t ROWS, COLS;
JSFN const char *work(char *out) {
  Obj *ta = new_young(&ARRAY); // ([]: no elements yet, the empty store)
  ta->slots[ARRAY_length] = from_int(0); ta->slots[ARRAY_elements] = from_ptr(&EMPTY_FIXED);
  Value target = from_ptr(ta), el = V_UNDEF, props = V_UNDEF;
  ROOT(target); ROOT(el); ROOT(props);
  int32_t n = 0;
  for (int32_t i = 0; i < ROWS; i++)
    for (int32_t c = 0; c < COLS; c++) {
      Obj *arg = new_young(&CELLARG);
      arg->slots[0] = from_int(i * COLS + c);
      el = Cell(from_ptr(arg));
      Value type = GET(el, ELEMENT, type);
      props = GET(el, ELEMENT, props);
      pushStartInstance(&target, type, &props, M.formatContext);
      PUSH(target, endChunkForTag(GET(el, ELEMENT, type)));
      n++;
    }
  Value s = join(&target);
  UNROOT(3);
  Str *ss = (Str *)s;
  sprintf(out, "%d:%u:%d", n, ss->len, ss->len ? ss->data[ss->len >> 1] : -1);
  return out;
}

static void setup(const char *input) {
  nursery = top = aligned_alloc(64, NURSERY); limit = nursery + NURSERY;
  old_base = old_top = malloc(1u << 30);
  N_v = istr("v"); N_className = istr("className"); N_children = istr("children"); N_key = istr("key");
  N_ref = istr("ref"); N_type = istr("type"); N_props = istr("props"); N_typeof = istr("$$typeof");
  N_defaultProps = istr("defaultProps"); N_viewTransition = istr("viewTransition"); N_self = istr("__self");
  N_source = istr("__source"); N_length = istr("length");
  S_td = istr("td"); S_odd = istr("odd"); S_even = istr("even"); S_class = istr("class"); S_space = istr(" ");
  S_eqq = istr("=\""); S_q = istr("\""); S_gt = istr(">"); S_dash = istr("-"); S_string = istr("string");
  S_dangerously = istr("dangerouslySetInnerHTML"); S_empty = istr("");
  CELLARG_NAMES[0] = N_v; CONFIG_NAMES[0] = N_className;
  PROPS1_NAMES[0] = N_className; PROPS2_NAMES[0] = N_className; PROPS2_NAMES[1] = N_children;
  PROPS0.tname = N_className; PROPS1.tname = N_children;
  ELEMENT_NAMES[0] = N_typeof; ELEMENT_NAMES[1] = N_type; ELEMENT_NAMES[2] = N_key; ELEMENT_NAMES[3] = N_ref; ELEMENT_NAMES[4] = N_props;
  FORMAT_NAMES[0] = istr("insertionMode"); FORMAT_NAMES[1] = istr("selectedValue"); FORMAT_NAMES[2] = istr("tagScope");
  FORMAT_NAMES[3] = N_viewTransition;
  ARGS_NAMES[0] = N_length; ARRAY_NAMES[0] = N_length; ARRAY_NAMES[1] = istr("elements");
  REACT_ELEMENT_TYPE = from_ptr(istr("react.transitional.element")); // (a symbol: an old cell)
  for (int i = 0; i < 46; i++) M.cases[i] = istr(CASES[i]);
  RegExp *re = old_alloc(sizeof(RegExp));
  re->shape = &REGEXP_SHAPE; re->flags = 0; re->lastIndex = from_int(0);
  M.matchHtmlRegExp = from_ptr(re);
  M.validatedTagCache = new_map(); M.endTagCache = new_map();
  map_set_old(M.validatedTagCache, from_ptr(S_td), from_ptr(istr("<td")));
  map_set_old(M.endTagCache, from_ptr(S_td), from_ptr(istr("</td>")));
  Obj *fc = new_old(&FORMAT);
  fc->slots[0] = from_int(0); fc->slots[1] = V_NULL; fc->slots[2] = from_int(0); fc->slots[3] = V_NULL;
  M.formatContext = from_ptr(fc);
  if (sscanf(input, "%d %d", &ROWS, &COLS) != 2) exit(1);
}

int main(int argc, char **argv) {
  if (argc < 3) return 1;
  FILE *f = fopen(argv[1], "rb");
  char buf[64] = {0};
  if (!f || !fread(buf, 1, sizeof buf - 1, f)) return 1;
  fclose(f);
  setup(buf);
  int rounds = atoi(argv[2]);
  char out[64];
  for (int i = 0; i < rounds; i++) work(out);
  printf("target react-cells %d %s\n", rounds, out);
  return 0;
}
