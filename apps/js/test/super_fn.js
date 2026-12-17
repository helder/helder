// super where the home object is a function (static methods, arrows in them): its [[Prototype]] is
// Function.prototype (FN_PROTO unset), another class or function, or null; super getters' receiver; run hot
Function.prototype.zz = 5;
class A { static who() { return 'A'; } }
class B extends A { static m() { return super.who(); } }
class C { static m() { return super.zz; } }
class D extends null { static m() { return super.zz; } }
class E { static m() { return (() => super.zz)(); } }
function F() {}
F.zz = 7;
class G { static m() { return super.zz; } }
Object.setPrototypeOf(G, F);
class H { static m() { return typeof super.call; } }
const o = { m() { return super.hasOwnProperty === Object.prototype.hasOwnProperty; } };
let r;
for (let i = 0; i < 30000; i++) r = [B.m(), C.m(), D.m(), E.m(), G.m(), H.m(), o.m()].join();
console.log(r);
// super getters read with this as the receiver; a null home prototype throws (hot, in each tier)
class SA { get x() { return this.y; } }
class SB extends SA { constructor() { super(); this.y = 5; } g() { return super.x; } }
var sb = new SB(), ss = 0;
for (var i = 0; i < 200000; i++) ss += sb.g();
console.log(ss);
var so = { m() { return super.x; } }, sc = 0;
for (var i = 0; i < 200000; i++) { try { so.m(); } catch (e) { sc++; } if (i == 100) Object.setPrototypeOf(so, null); }
console.log(sc);
