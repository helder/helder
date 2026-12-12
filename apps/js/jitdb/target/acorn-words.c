// Hand-written target code for acorn's tokenizer on identifiers and keywords
// (see target.mjs): what the design in helder/js/eval/jit/DESIGN.md would
// emit for acorn's getToken and everything it calls on this path, from
// acorn 8's source, line for line.
//
// The design, as this code holds to it:
// - Values are NaN-boxed 64-bit words (JavaScriptCore's layout: a pointer
//   has its top 16 bits clear, an int32 is 0xfffe << 48 | bits).
// - Objects have a shape and in-object slots. Every property access goes
//   through an inline cache in a side table (an IC per site: shape, slot),
//   never patched into code: a shape check against the table's entry, then
//   the load or store. A miss fills the entry.
// - Allocation is a bump in a nursery with a limit check. Storing a young
//   pointer into an old object records it (a remembered set); a young
//   collection copies what is live out of the nursery.
// - What an optimizing tier with feedback may do: inline calls, speculate an
//   int32 where feedback says so (with an overflow check), allocate an
//   object in its final shape, fold two allocations into one. Not more: no
//   shape check is dropped because it is "obviously" the same object.
//   (cc -O2 stands in for that tier's back end, so it may still hoist or
//   merge what it can prove; step B, the same code in hxmc's IR, checks
//   that hxmc can.)
//
// One round: tokenize the input to the end, as target.mjs's JS does, and
// print "units:checksum" the same way.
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
static inline int is_cell(Value v) { return (v & NOT_CELL) == 0; }
static inline int is_int(Value v) { return (v & TAG_INT) == TAG_INT; }
static inline Value from_int(int32_t i) { return TAG_INT | (uint32_t)i; }
static inline Value from_bool(int b) { return V_FALSE | (b != 0); }
static inline Value from_ptr(void *p) { return (Value)(uintptr_t)p; }
NOINLINE static void deopt(const char *why) { fprintf(stderr, "deopt: %s\n", why); exit(2); }
static inline int32_t to_int(Value v) { if (unlikely(!is_int(v))) deopt("not int32"); return (int32_t)v; }

// ---- heap: shapes, objects, strings ----
enum Kind { K_OBJ, K_STR, K_ARR, K_REGEXP, K_MAP };
typedef struct Shape { int kind; int nslots; const char **names; } Shape;
typedef struct Obj { Shape *shape; uint64_t flags; Value slots[]; } Obj;
typedef struct Str { Shape *shape; uint32_t len, hash; uint8_t data[]; } Str;
#define F_REMEMBERED 1
#define FORWARDED 1 // (low bit of the shape word: forwarded, the rest the new address)

static Shape STR_SHAPE = {K_STR, 0, 0};

// the nursery, and old space (never collected here: only what survives a young collection lands there)
#define NURSERY (8u << 20)
static uint8_t *nursery, *top, *limit;
static uint8_t *old_base, *old_top;
static inline int is_young(void *p) { return (uintptr_t)((uint8_t *)p - nursery) < NURSERY; }

static Obj **remset; static int nremset, capremset;
// (the young values a frame holds across an allocation: what stack maps would give the collector)
#define MAX_ROOTS 8
static Value *roots[MAX_ROOTS]; static int nroots;

static void *old_alloc(size_t n) { n = (n + 7) & ~7ul; void *p = old_top; old_top += n; return p; }
static size_t size_of(void *p) {
  Shape *s = *(Shape **)p;
  return s->kind == K_STR ? ((sizeof(Str) + ((Str *)p)->len + 7) & ~7ul) : sizeof(Obj) + s->nslots * sizeof(Value);
}
static Value forward(Value v) {
  if (!is_cell(v) || v == 0 || !is_young((void *)v)) return v;
  uintptr_t sh = *(uintptr_t *)v;
  if (sh & FORWARDED) return sh & ~(uintptr_t)FORWARDED;
  size_t n = size_of((void *)v);
  void *to = old_alloc(n);
  memcpy(to, (void *)v, n);
  *(uintptr_t *)v = (uintptr_t)to | FORWARDED;
  return from_ptr(to);
}
NOINLINE static void collect_young(void) {
  uint8_t *scan = old_top;
  for (int i = 0; i < nroots; i++) *roots[i] = forward(*roots[i]);
  for (int i = 0; i < nremset; i++) {
    Obj *o = remset[i];
    for (int j = 0; j < o->shape->nslots; j++) o->slots[j] = forward(o->slots[j]);
    o->flags &= ~F_REMEMBERED;
  }
  nremset = 0;
  while (scan < old_top) { // (what was copied points at what is still young)
    Shape *s = *(Shape **)scan;
    if (s->kind != K_STR) { Obj *o = (Obj *)scan; for (int j = 0; j < s->nslots; j++) o->slots[j] = forward(o->slots[j]); }
    scan += size_of(scan);
  }
  top = nursery;
}
static inline void *alloc(size_t n) {
  uint8_t *p = top;
  top += n;
  if (unlikely(top > limit)) { top = p; collect_young(); p = top; top += n; }
  return p;
}
NOINLINE static void remember(Obj *o) {
  if (nremset == capremset) remset = realloc(remset, (capremset = capremset * 2 + 64) * sizeof *remset);
  remset[nremset++] = o;
  o->flags |= F_REMEMBERED;
}
static inline void barrier(Obj *o, Value v) {
  if (is_cell(v) && is_young((void *)v) && !is_young(o) && !(o->flags & F_REMEMBERED)) remember(o);
}

// ---- inline caches: a side table entry per access site ----
// (two entries: polymorphic up to two shapes. A slot of MISSING: not on the shape, undefined from the prototype
// chain, which a validity cell says is unchanged)
#define MISSING 0xffffffffu
typedef struct IC { Shape *shape, *shape2; uint32_t slot, slot2; const char *name; } IC;
static int proto_valid = 1;
NOINLINE static uint32_t ic_miss(Obj *o, IC *ic) {
  uint32_t slot = MISSING;
  for (int i = 0; i < o->shape->nslots; i++)
    if (!strcmp(o->shape->names[i], ic->name)) { slot = i; break; }
  if (slot == MISSING && strcmp(ic->name, "updateContext")) { fprintf(stderr, "no property %s\n", ic->name); exit(3); }
  if (!ic->shape) { ic->shape = o->shape; ic->slot = slot; }
  else { ic->shape2 = o->shape; ic->slot2 = slot; }
  return slot;
}
static inline Obj *as_obj(Value v) { if (unlikely(!is_cell(v))) deopt("not an object"); return (Obj *)v; }
static inline uint32_t ic_slot(Obj *o, IC *ic) {
  return likely(o->shape == ic->shape) ? ic->slot : o->shape == ic->shape2 ? ic->slot2 : ic_miss(o, ic);
}
static inline Value get_ic(Value v, IC *ic) {
  Obj *o = as_obj(v);
  uint32_t slot = ic_slot(o, ic);
  if (unlikely(slot == MISSING)) { if (unlikely(!proto_valid)) deopt("prototype"); return V_UNDEF; }
  return o->slots[slot];
}
static inline void set_ic(Value v, IC *ic, Value x) {
  Obj *o = as_obj(v);
  o->slots[ic_slot(o, ic)] = x;
  barrier(o, x);
}
// (a store of a value the code knows is no pointer: an int32 or a boolean, no barrier)
static inline void set_ic_nb(Value v, IC *ic, Value x) {
  Obj *o = as_obj(v);
  o->slots[ic_slot(o, ic)] = x;
}
// TIER 1, baseline: every access reads its site's side-table entry. TIER 2, optimizing: the shape and slot
// feedback saw are constants in the code (a check, then the load), so the compiler may merge checks and loads
// it can prove the same.
#if TIER == 1
#define GET_TOKTYPE(o, n) GET(o, TOKTYPE, n)
#define GET_TOKTYPE_UPDATE(o) GET(o, TOKTYPE, updateContext)
#define GET(o, S, n) ({ static IC ic_ = {0, 0, 0, 0, #n}; get_ic(o, &ic_); })
#define SET(o, S, n, x) ({ static IC ic_ = {0, 0, 0, 0, #n}; set_ic(o, &ic_, x); })
#define SETN(o, S, n, x) ({ static IC ic_ = {0, 0, 0, 0, #n}; set_ic_nb(o, &ic_, x); })
#else
static inline Obj *check_shape(Value v, Shape *s) { Obj *o = as_obj(v); if (unlikely(o->shape != s)) deopt("shape"); return o; }
#define GET(o, S, n) (check_shape(o, &S)->slots[S##_##n])
// a token type's field: either shape, the same slot; its updateContext: on one shape, missing (undefined, from
// the prototype) on the other. (Macros: the shapes are declared below.)
#define CHECK_TOKTYPE(v) ({ Obj *t_ = as_obj(v); if (unlikely(t_->shape != &TOKTYPE && t_->shape != &TOKTYPE_U)) deopt("shape"); t_; })
#define GET_TOKTYPE(o, n) (CHECK_TOKTYPE(o)->slots[TOKTYPE_U_##n])
#define GET_TOKTYPE_UPDATE(o) ({ Obj *u_ = CHECK_TOKTYPE(o); Value r_ = V_UNDEF; \
  if (u_->shape == &TOKTYPE_U) r_ = u_->slots[TOKTYPE_U_updateContext]; else if (unlikely(!proto_valid)) deopt("prototype"); r_; })
#define SET(o, S, n, x) ({ Obj *o_ = check_shape(o, &S); Value x_ = (x); o_->slots[S##_##n] = x_; barrier(o_, x_); })
#define SETN(o, S, n, x) ({ Obj *o_ = check_shape(o, &S); o_->slots[S##_##n] = (x); })
#endif

// truthiness, as feedback says this site sees: a boolean, undefined/null, a string, an object
static inline int truthy(Value v) {
  if (v == V_TRUE) return 1;
  if (v == V_FALSE || v == V_UNDEF || v == V_NULL) return 0;
  if (is_int(v)) return (int32_t)v != 0;
  if (is_cell(v)) { Obj *o = (Obj *)v; return o->shape != &STR_SHAPE || ((Str *)o)->len != 0; }
  deopt("truthy: double");
  return 0;
}

// ---- strings ----
static inline int eq_bytes(const uint8_t *a, const uint8_t *b, uint32_t n) {
  for (uint32_t i = 0; i < n; i++) if (a[i] != b[i]) return 0;
  return 1;
}
static inline Str *as_str(Value v) { if (unlikely(!is_cell(v) || ((Obj *)v)->shape != &STR_SHAPE)) deopt("not a string"); return (Str *)v; }
// charCodeAt: -1 for NaN (out of range)
static inline int32_t char_code_at(Value s, int32_t i) {
  Str *str = as_str(s);
  return likely((uint32_t)i < str->len) ? str->data[i] : -1;
}
static inline int32_t str_length(Value s) { return as_str(s)->len; }
static Str *new_str_old(const char *c, uint32_t len) {
  Str *s = old_alloc(sizeof(Str) + len);
  s->shape = &STR_SHAPE; s->len = len; s->hash = 0;
  memcpy(s->data, c, len);
  return s;
}
// input.slice(a, b): a copy (V8 copies below 13 characters and slices above; a copy is the dearer)
static inline Value str_slice(Value s, int32_t a, int32_t b) {
  Str *src = as_str(s);
  uint32_t n = b - a;
  Str *r = alloc((sizeof(Str) + n + 7) & ~7ul);
  r->shape = &STR_SHAPE; r->len = n; r->hash = 0;
  memcpy(r->data, src->data + a, n);
  return from_ptr(r);
}
// === on strings: one a constant the code knows
static inline int str_eq_const(Value v, const char *c, uint32_t n) {
  if (!is_cell(v) || ((Obj *)v)->shape != &STR_SHAPE) return 0;
  Str *s = (Str *)v;
  return s->len == n && eq_bytes(s->data, (const uint8_t *)c, n);
}
static inline uint32_t str_hash(Str *s) {
  if (s->hash) return s->hash;
  uint32_t h = 0; // (V8's running one-at-a-time hash)
  for (uint32_t i = 0; i < s->len; i++) { h += s->data[i]; h += h << 10; h ^= h >> 6; }
  h += h << 3; h ^= h >> 11; h += h << 15;
  return s->hash = h | 1;
}

// ---- RegExp: test() on ^(?:a|b|...)$, compiled as a backtracking matcher would be ----
typedef struct RegExpData { int nalts; const char **alts; uint8_t *lens; } RegExpData;
static const char *REGEXP_NAMES[] = {"lastIndex"};
static Shape REGEXP_SHAPE = {K_REGEXP, 1, REGEXP_NAMES};
enum { REGEXP_SHAPE_lastIndex };
static RegExpData keywords_re; // (the compiled pattern, reached from the regexp's (hidden) data)
static inline int regexp_test(Value re, Value s) {
  Obj *r = as_obj(re);
  if (unlikely(r->shape != &REGEXP_SHAPE)) deopt("regexp shape"); // (exec is the original, not global or sticky)
  (void)to_int(r->slots[0]); // (lastIndex, read as the spec reads it)
  Str *str = as_str(s);
  RegExpData *d = &keywords_re;
  for (int i = 0; i < d->nalts; i++) // (each alternative in order, then $)
    if (str->len == d->lens[i] && eq_bytes(str->data, (const uint8_t *)d->alts[i], d->lens[i])) return 1;
  return 0;
}

// ---- Map: get() on a string key (V8's OrderedHashMap: buckets, chains) ----
typedef struct MapEntry { Value key, value; int32_t next; } MapEntry;
typedef struct MapData { int nbuckets; int32_t *buckets; MapEntry *entries; int n; } MapData;
static Shape MAP_SHAPE = {K_MAP, 0, 0};
typedef struct MapObj { Shape *shape; uint64_t flags; MapData *data; } MapObj;
static inline Value map_get(Value m, Value key) {
  MapObj *mo = (MapObj *)as_obj(m);
  if (unlikely(mo->shape != &MAP_SHAPE)) deopt("map shape");
  MapData *d = mo->data;
  Str *k = as_str(key);
  for (int32_t e = d->buckets[str_hash(k) & (d->nbuckets - 1)]; e >= 0; e = d->entries[e].next) {
    Value ek = d->entries[e].key;
    if (ek == key) return d->entries[e].value;
    Str *es = (Str *)ek;
    if (es->len == k->len && es->hash == k->hash && eq_bytes(es->data, k->data, k->len)) return d->entries[e].value;
  }
  return V_UNDEF;
}

// ---- acorn's objects: shapes as its constructors leave them ----
// (a token type as TokenType's constructor leaves it, and with updateContext added after, as acorn does to
// name and a few others: two shapes, so its sites are polymorphic, as they are in V8)
static const char *TOKTYPE_NAMES[] = {"label", "keyword", "beforeExpr", "startsExpr", "isLoop", "isAssign", "prefix", "postfix", "binop"};
static Shape TOKTYPE = {K_OBJ, 9, TOKTYPE_NAMES};
static const char *TOKTYPE_U_NAMES[] = {"label", "keyword", "beforeExpr", "startsExpr", "isLoop", "isAssign", "prefix", "postfix", "binop", "updateContext"};
static Shape TOKTYPE_U = {K_OBJ, 10, TOKTYPE_U_NAMES};
enum { TOKTYPE_U_label, TOKTYPE_U_keyword, TOKTYPE_U_beforeExpr, TOKTYPE_U_startsExpr, TOKTYPE_U_isLoop, TOKTYPE_U_isAssign, TOKTYPE_U_prefix, TOKTYPE_U_postfix, TOKTYPE_U_binop, TOKTYPE_U_updateContext };

static const char *TOKCTX_NAMES[] = {"token", "isExpr", "preserveSpace", "override", "generator"};
static Shape TOKCTX = {K_OBJ, 5, TOKCTX_NAMES};
enum { TOKCTX_token, TOKCTX_isExpr, TOKCTX_preserveSpace, TOKCTX_override, TOKCTX_generator };
// (options stays a shaped object: V8 turns it into a dictionary, as getOptions adds its ~20 properties by keyed
// stores, more than V8 keeps fast; an engine may keep such an object shaped)
static const char *OPTIONS_NAMES[] = {"ecmaVersion", "sourceType", "onToken", "onComment", "locations", "ranges", "sourceFile"};
static Shape OPTIONS = {K_OBJ, 7, OPTIONS_NAMES};
enum { OPTIONS_ecmaVersion, OPTIONS_sourceType, OPTIONS_onToken, OPTIONS_onComment, OPTIONS_locations, OPTIONS_ranges, OPTIONS_sourceFile };
static const char *ARRAY_NAMES[] = {"length", "elements"};
static Shape ARRAY = {K_ARR, 2, ARRAY_NAMES};
enum { ARRAY_length, ARRAY_elements };
static const char *PARSER_NAMES[] = {"options", "sourceFile", "keywords", "input", "containsEsc", "pos", "curLine", "lineStart",
  "type", "value", "start", "end", "startLoc", "endLoc", "lastTokEndLoc", "lastTokStartLoc", "lastTokStart", "lastTokEnd",
  "context", "exprAllowed"};
static Shape PARSER = {K_OBJ, 20, PARSER_NAMES};
enum { PARSER_options, PARSER_sourceFile, PARSER_keywords, PARSER_input, PARSER_containsEsc, PARSER_pos, PARSER_curLine, PARSER_lineStart, PARSER_type, PARSER_value, PARSER_start, PARSER_end, PARSER_startLoc, PARSER_endLoc, PARSER_lastTokEndLoc, PARSER_lastTokStartLoc, PARSER_lastTokStart, PARSER_lastTokEnd, PARSER_context, PARSER_exprAllowed };
static const char *POSITION_NAMES[] = {"line", "column"};
static Shape POSITION = {K_OBJ, 2, POSITION_NAMES};
enum { POSITION_line, POSITION_column };
static const char *SOURCELOC_NAMES[] = {"start", "end"};
static Shape SOURCELOC = {K_OBJ, 2, SOURCELOC_NAMES};
enum { SOURCELOC_start, SOURCELOC_end };
static const char *TOKEN_NAMES[] = {"type", "value", "start", "end", "loc"};
static Shape TOKEN = {K_OBJ, 5, TOKEN_NAMES};
enum { TOKEN_type, TOKEN_value, TOKEN_start, TOKEN_end, TOKEN_loc };

static Obj *new_old(Shape *s) {
  Obj *o = old_alloc(sizeof(Obj) + s->nslots * sizeof(Value));
  o->shape = s; o->flags = 0;
  for (int i = 0; i < s->nslots; i++) o->slots[i] = V_UNDEF;
  return o;
}
// (an allocation in the object's final shape, as an optimizing tier does with a constructor it inlined)
static inline Obj *new_young(Shape *s, size_t extra) {
  Obj *o = alloc(sizeof(Obj) + s->nslots * sizeof(Value) + extra);
  o->shape = s; o->flags = 0;
  return o;
}

// module-level bindings (a function's context): what the code loads them from
static struct { Value tt_name, tt_eof, tt_dot, tt_questionDot, tt_in, tt_instanceof, keywordMap, name_updateContext; } M;

// ---- acorn, as compiled ----
// (each JS function: a call of its own in the baseline tier, which inlines nothing; the optimizing tier may inline)
#if TIER == 1
#define JSFN static NOINLINE
#else
#define JSFN static inline
#endif
JSFN int isIdentifierStart(int32_t code, int astral) {
  (void)astral;
  if (code < 65) return code == 36;
  if (code < 91) return 1;
  if (code < 97) return code == 95;
  if (code < 123) return 1;
  deopt("non-ASCII identifier start"); // (the input is ASCII: the code past here was never run)
  return 0;
}
JSFN int isIdentifierChar(int32_t code, int astral) {
  (void)astral;
  if (code < 48) return code == 36;
  if (code < 58) return 1;
  if (code < 65) return 0;
  if (code < 91) return 1;
  if (code < 97) return code == 95;
  if (code < 123) return 1;
  deopt("non-ASCII identifier char");
  return 0;
}
JSFN int32_t fullCharCodeAt(Value p, int32_t pos) {
  int32_t code = char_code_at(GET(p, PARSER, input), pos);
  if (code <= 0xd7ff || code >= 0xdc00) return code; // (-1, NaN: false both ways in JS; the input has no surrogates)
  deopt("surrogate");
  return 0;
}
JSFN Value curPosition(Value p) {
  if (truthy(GET(GET(p, PARSER, options), OPTIONS, locations))) {
    int32_t line = to_int(GET(p, PARSER, curLine));
    int32_t pos = to_int(GET(p, PARSER, pos)), ls = to_int(GET(p, PARSER, lineStart));
    int32_t col;
    if (__builtin_sub_overflow(pos, ls, &col)) deopt("overflow");
    Obj *o = new_young(&POSITION, 0);
    o->slots[0] = from_int(line); o->slots[1] = from_int(col);
    return from_ptr(o);
  }
  return V_UNDEF;
}
JSFN void inc_pos(Value p) {
  int32_t pos;
  if (__builtin_add_overflow(to_int(GET(p, PARSER, pos)), 1, &pos)) deopt("overflow");
  SETN(p, PARSER, pos, from_int(pos));
}
JSFN void skipBlockComment(Value p) { (void)p; deopt("block comment"); }
JSFN void skipLineComment(Value p, int n) { (void)p; (void)n; deopt("line comment"); }
JSFN void skipSpace(Value p) {
  while (to_int(GET(p, PARSER, pos)) < str_length(GET(p, PARSER, input))) {
    int32_t ch = char_code_at(GET(p, PARSER, input), to_int(GET(p, PARSER, pos)));
    switch (ch) {
    case 32: case 160:
      inc_pos(p);
      break;
    case 13:
      if (char_code_at(GET(p, PARSER, input), to_int(GET(p, PARSER, pos)) + 1) == 10) inc_pos(p);
      /* fallthrough */
    case 10: case 8232: case 8233:
      inc_pos(p);
      if (truthy(GET(GET(p, PARSER, options), OPTIONS, locations))) {
        int32_t l;
        if (__builtin_add_overflow(to_int(GET(p, PARSER, curLine)), 1, &l)) deopt("overflow");
        SETN(p, PARSER, curLine, from_int(l));
        SETN(p, PARSER, lineStart, GET(p, PARSER, pos));
      }
      break;
    case 47:
      switch (char_code_at(GET(p, PARSER, input), to_int(GET(p, PARSER, pos)) + 1)) {
      case 42: skipBlockComment(p); break;
      case 47: skipLineComment(p, 2); break;
      default: return;
      }
      break;
    default:
      if ((ch > 8 && ch < 14) || ch >= 5760) { if (ch >= 5760) deopt("non-ASCII space"); inc_pos(p); }
      else return;
    }
  }
}
JSFN int inGeneratorContext(Value p) {
  Value ctx = GET(p, PARSER, context);
  for (int32_t i = to_int(GET(ctx, ARRAY, length)) - 1; i >= 1; i--) deopt("generator context");
  return 0;
}
JSFN void name_updateContext(Value p, Value prevType) {
  int allowed = 0;
  if (to_int(GET(GET(p, PARSER, options), OPTIONS, ecmaVersion)) >= 6 && prevType != M.tt_dot && prevType != M.tt_questionDot) {
    Value v = GET(p, PARSER, value);
    if ((str_eq_const(v, "of", 2) && !truthy(GET(p, PARSER, exprAllowed))) || (str_eq_const(v, "yield", 5) && inGeneratorContext(p)))
      allowed = 1;
  }
  SETN(p, PARSER, exprAllowed, from_bool(allowed));
}
JSFN void updateContext(Value p, Value prevType) {
  Value type = GET(p, PARSER, type), update;
  if (truthy(GET_TOKTYPE(type, keyword)) && (prevType == M.tt_dot || prevType == M.tt_questionDot))
    SETN(p, PARSER, exprAllowed, V_FALSE);
  else if (truthy(update = GET_TOKTYPE_UPDATE(type))) {
    // (a call through a function value: the one target feedback saw, checked)
    if (unlikely(update != M.name_updateContext)) deopt("updateContext target");
    name_updateContext(p, prevType);
  } else
    SET(p, PARSER, exprAllowed, GET_TOKTYPE(type, beforeExpr));
}
// (val by reference: a root, as the collector may move it at endLoc's allocation)
JSFN void finishToken(Value p, Value type, Value *val) {
  SETN(p, PARSER, end, GET(p, PARSER, pos));
  if (truthy(GET(GET(p, PARSER, options), OPTIONS, locations))) SET(p, PARSER, endLoc, curPosition(p));
  Value prevType = GET(p, PARSER, type);
  SET(p, PARSER, type, type);
  SET(p, PARSER, value, *val);
  updateContext(p, prevType);
}
JSFN Value readWord1(Value p) {
  SETN(p, PARSER, containsEsc, V_FALSE);
  int32_t chunkStart = to_int(GET(p, PARSER, pos));
  int astral = to_int(GET(GET(p, PARSER, options), OPTIONS, ecmaVersion)) >= 6;
  while (to_int(GET(p, PARSER, pos)) < str_length(GET(p, PARSER, input))) {
    int32_t ch = fullCharCodeAt(p, to_int(GET(p, PARSER, pos)));
    if (isIdentifierChar(ch, astral)) {
      int32_t pos;
      if (__builtin_add_overflow(to_int(GET(p, PARSER, pos)), ch <= 0xffff ? 1 : 2, &pos)) deopt("overflow");
      SETN(p, PARSER, pos, from_int(pos));
    } else if (ch == 92) {
      deopt("escape in word");
    } else break;
  }
  // ("" + slice: adding to the empty string gives the slice back)
  return str_slice(GET(p, PARSER, input), chunkStart, to_int(GET(p, PARSER, pos)));
}
JSFN void readWord(Value p) {
  Value word = readWord1(p);
  roots[nroots++] = &word; // (live across finishToken's allocation)
  Value type = M.tt_name;
  if (regexp_test(GET(p, PARSER, keywords), word)) {
    Value kw = map_get(M.keywordMap, word);
    if (!truthy(GET(p, PARSER, containsEsc)) || (kw != M.tt_in && kw != M.tt_instanceof)) type = kw;
  }
  finishToken(p, type, &word);
  nroots--;
}
JSFN void getTokenFromCode(Value p, int32_t code) { (void)p; (void)code; deopt("punctuation"); }
JSFN void readToken(Value p, int32_t code) {
  if (isIdentifierStart(code, to_int(GET(GET(p, PARSER, options), OPTIONS, ecmaVersion)) >= 6) || code == 92) { readWord(p); return; }
  getTokenFromCode(p, code);
}
JSFN Value curContext(Value p) {
  Value ctx = GET(p, PARSER, context);
  int32_t i = to_int(GET(ctx, ARRAY, length)) - 1;
  Obj *a = (Obj *)ctx;
  if (unlikely((uint32_t)i >= (uint32_t)to_int(a->slots[0]))) deopt("bounds");
  return ((Value *)a->slots[1])[i];
}
JSFN void nextToken(Value p) {
  Value cc = curContext(p);
  if (!truthy(cc) || !truthy(GET(cc, TOKCTX, preserveSpace))) skipSpace(p);
  SETN(p, PARSER, start, GET(p, PARSER, pos));
  if (truthy(GET(GET(p, PARSER, options), OPTIONS, locations))) SET(p, PARSER, startLoc, curPosition(p));
  if (to_int(GET(p, PARSER, pos)) >= str_length(GET(p, PARSER, input))) { Value u = V_UNDEF; finishToken(p, M.tt_eof, &u); return; }
  if (truthy(GET(cc, TOKCTX, override))) deopt("context override");
  readToken(p, fullCharCodeAt(p, to_int(GET(p, PARSER, pos))));
}
JSFN void next(Value p, int ignoreEscapeSequenceInKeyword) {
  if (!ignoreEscapeSequenceInKeyword && truthy(GET_TOKTYPE(GET(p, PARSER, type), keyword)) && truthy(GET(p, PARSER, containsEsc))) deopt("raise");
  if (truthy(GET(GET(p, PARSER, options), OPTIONS, onToken))) deopt("onToken");
  SETN(p, PARSER, lastTokEnd, GET(p, PARSER, end));
  SETN(p, PARSER, lastTokStart, GET(p, PARSER, start));
  SET(p, PARSER, lastTokEndLoc, GET(p, PARSER, endLoc));
  SET(p, PARSER, lastTokStartLoc, GET(p, PARSER, startLoc));
  nextToken(p);
}
JSFN Value getToken(Value p) {
  next(p, 0);
  // new Token(p), its new SourceLocation folded into the one allocation
  Obj *t = new_young(&TOKEN, sizeof(Obj) + 2 * sizeof(Value));
  Obj *loc = (Obj *)((uint8_t *)t + sizeof(Obj) + 5 * sizeof(Value));
  t->slots[0] = GET(p, PARSER, type);
  t->slots[1] = GET(p, PARSER, value);
  t->slots[2] = GET(p, PARSER, start);
  t->slots[3] = GET(p, PARSER, end);
  if (truthy(GET(GET(p, PARSER, options), OPTIONS, locations))) {
    loc->shape = &SOURCELOC; loc->flags = 0;
    loc->slots[0] = GET(p, PARSER, startLoc);
    loc->slots[1] = GET(p, PARSER, endLoc);
    if (GET(p, PARSER, sourceFile) != V_NULL) deopt("sourceFile");
    t->slots[4] = from_ptr(loc);
  } else t->slots[4] = V_UNDEF;
  if (truthy(GET(GET(p, PARSER, options), OPTIONS, ranges))) deopt("ranges");
  return from_ptr(t);
}

// ---- setup: acorn's objects as its module and new Parser(options, input) leave them ----
static const char *KEYWORDS = "break case catch continue debugger default do else finally for function if return switch throw try var while with null true false instanceof typeof void delete new in this const class extends export import super";
static const char *BEFORE_EXPR = "case default do else return throw instanceof typeof void delete new in extends";
static Value OPTS, CTX_ARRAY, INPUT;

static Value tok_type(const char *label, Value keyword, int beforeExpr, Value update) {
  Obj *t = new_old(update != V_UNDEF ? &TOKTYPE_U : &TOKTYPE);
  t->slots[0] = from_ptr(new_str_old(label, strlen(label)));
  t->slots[1] = keyword;
  t->slots[2] = from_bool(beforeExpr);
  for (int i = 3; i < 9; i++) t->slots[i] = V_FALSE;
  if (update != V_UNDEF) t->slots[9] = update;
  return from_ptr(t);
}
static int has_word(const char *list, const char *w, size_t n) {
  for (const char *s = list; *s;) {
    size_t m = strcspn(s, " ");
    if (m == n && !memcmp(s, w, n)) return 1;
    s += m; while (*s == ' ') s++;
  }
  return 0;
}
static void setup(const char *input, size_t len) {
  old_base = old_top = malloc(1u << 30);
  nursery = top = malloc(NURSERY); limit = nursery + NURSERY;
  INPUT = from_ptr(new_str_old(input, len));
  static int name_update_fn; // (stands for the function object types.name.updateContext)
  M.name_updateContext = from_ptr(new_old(&TOKCTX)); (void)name_update_fn;
  M.tt_name = tok_type("name", V_UNDEF, 0, M.name_updateContext);
  M.tt_eof = tok_type("eof", V_UNDEF, 0, V_UNDEF);
  M.tt_dot = tok_type(".", V_UNDEF, 0, V_UNDEF);
  M.tt_questionDot = tok_type("?.", V_UNDEF, 0, V_UNDEF);
  // keywordMap: a Map of each keyword to its type
  MapObj *m = old_alloc(sizeof(MapObj));
  m->shape = &MAP_SHAPE; m->flags = 0;
  MapData *d = m->data = calloc(1, sizeof(MapData));
  d->nbuckets = 32; d->buckets = malloc(32 * sizeof(int32_t)); memset(d->buckets, 0xff, 32 * sizeof(int32_t));
  d->entries = calloc(64, sizeof(MapEntry));
  keywords_re.alts = calloc(64, sizeof(char *)); keywords_re.lens = calloc(64, 1);
  for (const char *s = KEYWORDS; *s;) {
    size_t n = strcspn(s, " ");
    Str *k = new_str_old(s, n);
    Value t = tok_type(s, from_ptr(k), has_word(BEFORE_EXPR, s, n), V_UNDEF);
    if (n == 2 && !memcmp(s, "in", 2)) M.tt_in = t;
    if (n == 10 && !memcmp(s, "instanceof", 10)) M.tt_instanceof = t;
    int b = str_hash(k) & 31;
    d->entries[d->n] = (MapEntry){from_ptr(k), t, d->buckets[b]};
    d->buckets[b] = d->n++;
    keywords_re.alts[keywords_re.nalts] = strndup(s, n); keywords_re.lens[keywords_re.nalts++] = n;
    s += n; while (*s == ' ') s++;
  }
  M.keywordMap = from_ptr(m);
  Obj *o = new_old(&OPTIONS);
  o->slots[0] = from_int(100000000); o->slots[1] = from_ptr(new_str_old("script", 6));
  o->slots[2] = V_NULL; o->slots[3] = V_NULL; o->slots[4] = V_TRUE; o->slots[5] = V_FALSE; o->slots[6] = V_NULL;
  OPTS = from_ptr(o);
  Obj *b_stat = new_old(&TOKCTX);
  b_stat->slots[0] = from_ptr(new_str_old("{", 1)); b_stat->slots[1] = V_FALSE; b_stat->slots[2] = V_FALSE;
  Obj *arr = new_old(&ARRAY);
  Value *els = old_alloc(4 * sizeof(Value)); els[0] = from_ptr(b_stat);
  arr->slots[0] = from_int(1); arr->slots[1] = (Value)els;
  CTX_ARRAY = from_ptr(arr);
}
static Value new_parser(void) {
  Obj *p = new_old(&PARSER);
  Obj *re = new_old(&REGEXP_SHAPE); re->slots[0] = from_int(0);
  p->slots[0] = OPTS; p->slots[1] = V_NULL; p->slots[2] = from_ptr(re); p->slots[3] = INPUT;
  p->slots[4] = V_FALSE; p->slots[5] = from_int(0); p->slots[6] = from_int(1); p->slots[7] = from_int(0);
  p->slots[8] = M.tt_eof; p->slots[9] = V_NULL; p->slots[10] = from_int(0); p->slots[11] = from_int(0);
  Value pv = from_ptr(p);
  p->slots[12] = p->slots[13] = curPosition(pv);
  barrier(p, p->slots[12]);
  p->slots[14] = p->slots[15] = V_NULL;
  p->slots[16] = p->slots[17] = from_int(0);
  p->slots[18] = CTX_ARRAY; p->slots[19] = V_TRUE;
  return pv;
}

// the workload, as target.mjs's work() is written
JSFN const char *work(char *out) {
  Value t = new_parser();
  int32_t n = 0; uint32_t sum = 0;
  for (;;) {
    Value tok = getToken(t);
    Value type = GET(tok, TOKEN, type);
    if (type == M.tt_eof) break;
    n++;
    Value loc = GET(tok, TOKEN, loc);
    sum = sum + to_int(GET(tok, TOKEN, end)) + to_int(GET(GET(loc, SOURCELOC, start), POSITION, line)) + to_int(GET(GET(loc, SOURCELOC, end), POSITION, column))
      + str_length(GET(tok, TOKEN, value)) + (truthy(GET_TOKTYPE(type, keyword)) ? 7 : 0);
  }
  sprintf(out, "%d:%d", n, (int32_t)sum);
  return out;
}

int main(int argc, char **argv) {
  FILE *f = fopen(argv[1], "rb");
  fseek(f, 0, SEEK_END); long len = ftell(f); fseek(f, 0, SEEK_SET);
  char *buf = malloc(len); if (fread(buf, 1, len, f) != (size_t)len) return 1; fclose(f);
  setup(buf, len);
  int rounds = atoi(argv[2]);
  char out[64];
  for (int i = 0; i < rounds; i++) work(out);
  printf("target acorn-words %d %s\n", rounds, out);
  return 0;
}
