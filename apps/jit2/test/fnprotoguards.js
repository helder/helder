// properties read on functions through Function.prototype (GUARD_FN_PLAIN, GUARD_FN_PROPS_SHAPE),
// then on a function whose prototype was replaced or that has other own properties
Function.prototype.tag = 1;
function plain() {}
// (re-prototyped before the code reading tag is compiled: the constants epoch it checks stays the same)
var other = function () {};
Object.setPrototypeOf(other, { tag: 2 });
var propsOther = function () {};
propsOther.a = 1;
Object.setPrototypeOf(propsOther, { tag: 4, a: 0 });
function read(f, n) { var s = 0; for (var i = 0; i < n; i++) s = (s + f.tag) | 0; return s; }
// (compiled by calls rather than entered in its loop, so that the next call enters it from the top)
for (var k = 0; k < 50; k++) read(plain, 100);
console.log(read(plain, 100), read(other, 100));
console.log(read(plain, 2000));
console.log(read(other, 2000));
console.log(read(plain, 2000));
var chainedProto = Object.create(Function.prototype);
chainedProto.tag = 3;
var chained = function () {};
Object.setPrototypeOf(chained, chainedProto);
console.log(read(chained, 2000));
// a function with own properties of one shape, then another, then the tag as its own
function withProps() {}
withProps.a = 1;
function readP(f, n) { var s = 0; for (var i = 0; i < n; i++) s = (s + f.tag + f.a) | 0; return s; }
for (var k = 0; k < 50; k++) readP(withProps, 100);
console.log(readP(withProps, 100), readP(propsOther, 100));
console.log(readP(withProps, 2000));
console.log(readP(propsOther, 2000));
function moreProps() {}
moreProps.a = 2; moreProps.b = 3;
console.log(readP(moreProps, 2000));
function ownTag() {}
ownTag.a = 4; ownTag.tag = 10;
console.log(readP(ownTag, 2000));
var swapped = function () {};
swapped.a = 5;
Object.setPrototypeOf(swapped, { tag: 20 });
console.log(readP(swapped, 2000));
console.log(readP(withProps, 2000));
// the inherited value changed while compiled code reads it
function readSwap(f, n) {
  var s = 0;
  for (var i = 0; i < n; i++) {
    s = (s + f.tag) | 0;
    if (i == 1000) Function.prototype.tag = 7;
  }
  return s;
}
console.log(readSwap(plain, 2000));
// a function's own .prototype object (LOAD_FN_PROTO, GUARD_CTOR_PROTO) replaced between runs
function K() { this.v = 1; }
function make(n) { var s = 0; for (var i = 0; i < n; i++) { var o = new K(); s = (s + o.v + (o.w | 0)) | 0; } return s; }
console.log(make(2000));
K.prototype = { w: 5 };
console.log(make(2000));
K.prototype = null;
console.log(make(2000));
