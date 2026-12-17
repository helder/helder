class A { get x() { return this.y; } m() { return this.y + 1; } }
class B extends A { constructor() { super(); this.y = 5; } g() { return super.x; } h() { return super.m(); } k(n) { return super[n]; } }
var b = new B(); console.log(b.g(), b.h(), b.k("x"));
var o = { m() { return super.x; } }; Object.setPrototypeOf(o, null); try { o.m(); console.log("no throw"); } catch (e) { console.log(e.constructor.name); }
var p = { get z() { return this === q; } }, q = { __proto__: p, t() { return super.z; } }; console.log(q.t());
