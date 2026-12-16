// method fold: every way a prototype's method changes under a compiled call; this across collections; array facts
function create(p) { function T() {} T.prototype = p; return new T(); }
function P(x) { this.x = x; }
P.prototype.get = function () { return this.x; };
function call(o, n) { var s = 0; for (var i = 0; i < n; i++) s = (s + o.get()) | 0; return s; }
var o = new P(3), out = [];
out.push(call(o, 300));
P.prototype.get = function () { return this.x * 2; }; out.push(call(o, 300));
P.prototype["get"] = function () { return this.x * 3; }; out.push(call(o, 300));
var key = "ge"; key += "t"; P.prototype[key] = function () { return this.x * 4; }; out.push(call(o, 300));
function setter(p, f, n) { for (var i = 0; i < n; i++) p.get = f; }   // a hot store site, first on plain objects
setter({get: 1}, 2, 300); setter({get: 1}, 3, 300);
setter(P.prototype, function () { return this.x * 5; }, 300); out.push(call(o, 300));
P.prototype.get = 7; try { call(o, 3); } catch (e) { out.push("not fn"); }
P.prototype.get = function () { return this.x * 6; }; out.push(call(o, 300));
// an object with a cached plain shape becomes a prototype, then its method is replaced at the same store site
var base = {get: function () { return 11; }};
setter(base, function () { return 12; }, 300);
var d = create(base); out.push(call(d, 300));
setter(base, function () { return 13; }, 300); out.push(call(d, 300));
// two levels, shadowing added in the middle and on the object
function Q(x) { this.x = x; } Q.prototype = create(P.prototype);
var q = new Q(2); out.push(call(q, 300));
Q.prototype.get = function () { return this.x * 7; }; out.push(call(q, 300));
q.get = function () { return -1; }; out.push(call(q, 300));
// replaced inside the loop that calls it
function mid(o, n) { var s = 0; for (var i = 0; i < n; i++) { s = (s + o.get()) | 0; if (i == n >> 1) P.prototype.get = function () { return 1000; }; } return s; }
out.push(mid(o, 400));
// this across collections: the callee allocates before and after it reads this
P.prototype.big = function (k) { var t = [k, k + 1, {a: k}]; var r = this.x + t[2].a; var u = {b: [r, r]}; return r + u.b[1] + this.x; };
function gc(o, n) { var s = 0; for (var i = 0; i < n; i++) s = (s + o.big(i & 7)) | 0; return s; }
out.push(gc(o, 300000));
console.log(out.join(" "));
// arrays: length after pushes, pops, length writes, a named property, as a prototype
function arr(a, n) { var s = 0; for (var i = 0; i < n; i++) { s += a.length + a[i % a.length]; if ((i & 63) == 0) a.push(i); if ((i & 127) == 1) a.pop(); if (i == 500) a.length = 3; if (i == 700) a.tag = 9; if (i == 800) a[a.length] = 5; } return s + ":" + a.length + ":" + a.tag; }
console.log(arr([1, 2, 3, 4], 1000));
var pa = [5, 6, 7], child = create(pa);
function len(x, n) { var s = 0; for (var i = 0; i < n; i++) s += x.length; return s; }
console.log(len(pa, 300), len(child, 300), len("abc", 300), len({length: 2}, 300), len(pa, 300));
