// Arrays frozen, sealed, not extensible, or with elements of other attributes (an accessor, a read-only
// element, a read-only length); the mutating Array methods on them and on array-likes.
function show(a) { return JSON.stringify(a) + "/" + a.length; }
var f = Object.freeze([1, 2, {x: 1}]); f[0] = 9; f[5] = 1; f.length = 0; f.foo = 1; delete f[1];
console.log(show(f), Object.isFrozen(f), Object.isSealed(f), Object.isExtensible(f), f.foo, f[2].x = 5, f[2].x);
(function () { "use strict"; for (var t of [() => f.push(1), () => f.pop(), () => f.shift(), () => f.unshift(0), () => f.splice(0, 1), () => f.reverse(), () => f.sort(), () => f.fill(0)]) { try { t(); console.log("no throw", t.toString()); } catch (e) { console.log(e.constructor.name); } } })();
var s = Object.seal([1, 2]); s[0] = 5; s[2] = 7; delete s[1]; s.length = 0; console.log(show(s), Object.isSealed(s), Object.isFrozen(s));
var p = Object.preventExtensions([1, 2, 3]); p[3] = 4; delete p[2]; p[2] = 9; p[0] = 0; console.log(show(p), Object.isExtensible(p), Object.isSealed(p));
var b = [1, 2, 3]; Object.defineProperty(b, 1, {get() { return 42; }, configurable: true}); console.log(b[1], show(b), Object.keys(b).join(), JSON.stringify(Object.getOwnPropertyDescriptor(b, 1)));
b[1] = 7; console.log(b[1]); Object.defineProperty(b, 1, {value: 8, writable: true, enumerable: true, configurable: true}); console.log(b[1], show(b));
var c = [1, 2, 3]; Object.defineProperty(c, 0, {writable: false}); c[0] = 8; console.log(c[0], JSON.stringify(Object.getOwnPropertyDescriptor(c, 0)), c.map(x => x * 2).join());
var d = [1, 2, 3]; Object.defineProperty(d, 1, {configurable: false}); d.length = 0; console.log(show(d));
var e = [1, 2, 3]; Object.defineProperty(e, "length", {writable: false}); e[3] = 4; e[1] = 9; console.log(show(e), JSON.stringify(Object.getOwnPropertyDescriptor(e, "length")));
try { [].length = -1; } catch (err) { console.log(err.constructor.name); }
var g = [1, 2]; Object.defineProperty(g, 5, {value: 6, enumerable: false}); console.log(g.length, Object.keys(g).join(), g[5], 5 in g);
var h = [0, 1, 2]; Object.defineProperty(h, 1, {set(v) { this.got = v; }}); h[1] = 3; console.log(h.got, h[1], h.hasOwnProperty(1), Object.getOwnPropertyNames(h).join());
var arrLike = {length: 3, 0: "a", 1: "b", 2: "c"}; console.log(Array.prototype.pop.call(arrLike), arrLike.length, Array.prototype.reverse.call(arrLike)[0], Array.prototype.shift.call(arrLike), JSON.stringify(arrLike));
var ta = new Uint8Array(2); console.log(delete ta[0], delete ta[5], Object.isFrozen(Object.freeze(new Uint8Array(0))));
try { Object.freeze(new Uint8Array(1)); } catch (e) { console.log(e.constructor.name); }
var big = [5, 1, 4, , 3, undefined]; Object.preventExtensions(big); try { big.sort(); } catch (e) { console.log(e.constructor.name); } console.log(JSON.stringify(big), 3 in big, big.length);
var sp = Object.seal([1, 2, 3, 4]); try { sp.splice(1, 1); } catch (e) { console.log(e.constructor.name, JSON.stringify(sp)); }
console.log(JSON.stringify(Object.preventExtensions([3, 1, 2]).reverse()), JSON.stringify(Object.seal([1, 2, 3]).fill(0)));
