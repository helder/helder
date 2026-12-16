// instanceof in optimized code: constant and variable constructors, prototype chains of several objects,
// arrays, primitives, prototypes replaced after warm-up
function C() {}
function D() {}
D.prototype = Object.create(C.prototype);
function E() {}
E.prototype = Object.create(D.prototype);
function isC(o) { return o instanceof C; }
function isD(o) { return o instanceof D; }
function isArr(o) { return o instanceof Array; }
function isObj(o) { return o instanceof Object; }
function iof(o, F) { return o instanceof F; }
var objs = [new C(), new D(), new E(), {}, [], [1, 2], Object.create(null), Object.create(new E()), 1, 1.5, "s", null, undefined, true, function () {}];
var ctors = [C, D, E, Object, Array, Function];
var counts = [0, 0, 0, 0, 0];
for (var it = 0; it < 4000; it++) {
  for (var i = 0; i < objs.length; i++) {
    var o = objs[i];
    if (isC(o)) counts[0]++;
    if (isD(o)) counts[1]++;
    if (isArr(o)) counts[2]++;
    if (isObj(o)) counts[3]++;
    for (var j = 0; j < ctors.length; j++) if (iof(o, ctors[j])) counts[4]++;
  }
}
console.log(counts.join());
var bits = "";
for (var i = 0; i < objs.length; i++) for (var j = 0; j < ctors.length; j++) bits += iof(objs[i], ctors[j]) ? 1 : 0;
console.log(bits);
// prototype replaced: old instances are no longer instances, new ones are
var c0 = new C(), d0 = new D();
C.prototype = { m: 1 };
var c1 = new C();
var r = [];
for (var it = 0; it < 3000; it++) { if (it === 2999) r.push(isC(c0), isC(d0), isC(c1), isD(d0)); else { isC(c0); isC(c1); } }
console.log(r.join());
D.prototype = C.prototype;
for (var it = 0; it < 3000; it++) { if (it === 2999) r = [isD(c1), isD(d0), isC(new D())]; else isD(c1); }
console.log(r.join());
// deep chains
function Base() {}
var P = Base, deep = [];
for (var k = 0; k < 12; k++) { var Q = function () {}; Q.prototype = Object.create(P.prototype); deep.push(Q); P = Q; }
var leaf = new P(), hits = 0;
for (var it = 0; it < 2000; it++) for (var k = 0; k < deep.length; k++) if (iof(leaf, deep[k]) && isBase(leaf)) hits++;
function isBase(o) { return o instanceof Base; }
console.log(hits, isBase({}), isBase(Object.create(leaf)));
