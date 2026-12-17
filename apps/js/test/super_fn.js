// super where the home object is a function (static methods, arrows in them): its [[Prototype]] is
// Function.prototype (FN_PROTO unset), another class or function, or null; run hot in each tier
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
