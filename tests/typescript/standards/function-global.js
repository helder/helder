// The global object as libraries find it (lodash's root): no node `global`
// or browser `self`, then Function("return this")(); other code from a
// string is compiled when the program runs (helder.js.eval)
function check(ok, what) {
	if (!ok) throw new Error(what);
}
const root = (typeof global == "object" && global) || (typeof self == "object" && self) || Function("return this")();
check(root === globalThis && root.Math === Math, "Function('return this')()");
check(new Function("return this")() === globalThis, "new Function('return this')()");
check(Function("return 1")() === 1, "other code from a string runs");
console.log("ok");
