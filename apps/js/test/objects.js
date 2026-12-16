// objects, prototypes, constructors, closures, arrays, strings
var o = { a: 1, b: "two" };
o.c = o.a + 2;
console.log(o.a, o.b, o.c, o.d);
function Point(x, y) { this.x = x; this.y = y; }
Point.prototype.norm2 = function () { return this.x * this.x + this.y * this.y; };
var s = 0;
for (var i = 0; i < 1000; i++) { var p = new Point(i, i + 1); s += p.norm2(); }
console.log(s);
console.log(typeof Point, typeof p, typeof s, typeof "x", typeof undefined, typeof null, typeof true);

function counter() { var n = 0; return function () { n++; return n; }; }
var c1 = counter(), c2 = counter();
c1(); c1();
console.log(c1(), c2());
function adder(k) { return function (x) { return x + k; }; }
var add5 = adder(5);
console.log(add5(10), adder(-1)(1));
let fs = [];
for (let j = 0; j < 3; j++) fs.push(() => j);
console.log(fs[0](), fs[1](), fs[2]());

var a = [1, 2, 3];
a.push(4);
a[5] = 6;
console.log(a.length, a[3], a[4], a[5], a.join("-"));
var b = new Array(10);
for (var i = 0; i < b.length; i++) b[i] = i * i;
var t = 0;
for (var i = 0; i < b.length; i++) t += b[i];
console.log(t, b.pop(), b.length);
var grid = [];
for (var i = 0; i < 50; i++) { var row = []; for (var j = 0; j < 50; j++) row.push(i ^ j); grid.push(row); }
var g = 0;
for (var i = 0; i < 50; i++) for (var j = 0; j < 50; j++) g += grid[i][j];
console.log(g);

var str = "hello, world";
console.log(str.length, str.charCodeAt(1), str.charAt(4), str.indexOf("world"), str.slice(-5), str.substring(7, 5), str[0]);
var acc = "";
for (var i = 0; i < 5; i++) acc += String.fromCharCode(97 + i);
console.log(acc, acc + 1, 1 + acc);

// a shape seen with several layouts at one site
function getX(q) { return q.x; }
var objs = [{ x: 1 }, { y: 2, x: 3 }, { z: 0, y: 0, x: 5 }, new Point(7, 8)];
var sx = 0;
for (var r = 0; r < 100; r++) for (var i = 0; i < objs.length; i++) sx += getX(objs[i]);
console.log(sx);
// a prototype that gains a method after the cache filled
function Animal() {}
Animal.prototype.speak = function () { return "..."; };
var an = new Animal();
var said = [];
for (var i = 0; i < 3; i++) said.push(an.speak());
Animal.prototype.speak = function () { return "woof"; };
said.push(an.speak());
an.speak = function () { return "own"; };
said.push(an.speak());
console.log(said.join(" "));
// many properties (overflow)
var big = {};
for (var i = 0; i < 20; i++) big["k" + i] = i;
var bs = 0;
for (var i = 0; i < 20; i++) bs += big["k" + i];
console.log(bs, big.k19, big.k3);
function lens() { var t = "abc", a = [1, 2]; return t.length + a.length; }
console.log(lens());
function A2() {}
var a2 = new A2();
console.log(a2 instanceof A2, {} instanceof A2, [] instanceof Array, "x" in { x: 1 }, 0 in [5], 1 in [5], `t${1 + 1}s`);
