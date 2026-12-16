// instanceof per spec: Symbol.hasInstance, TypeErrors, prototype chains through functions and arrays
function A() {}
function B() {}
B.prototype = Object.create(A.prototype);
var objs = [new A(), new B(), {}, [], function () {}, 1, "s", null, undefined, Object.setPrototypeOf({}, function () {})];
function test(v, c) { return v instanceof c; }
var out = [];
for (var k = 0; k < 3000; k++) {
  for (var i = 0; i < objs.length; i++) {
    var r = [test(objs[i], A), test(objs[i], B), test(objs[i], Object), test(objs[i], Function), test(objs[i], Array)];
    if (k == 2999) out.push(r.map(Number).join(""));
  }
}
console.log(out.join(" "));
// errors
function err(f) { try { return String(f()); } catch (e) { return e instanceof TypeError ? "TypeError" : "other"; } }
var C = function () {}; C.prototype = 7;
var errs = [];
for (var k = 0; k < 2000; k++) {
  var e = [err(() => test({}, {})), err(() => test({}, 5)), err(() => test(1, C)), err(() => test({}, C)), err(() => test({}, null))];
  if (k == 1999) errs.push(e.join(","));
}
console.log(errs.join(" "));
// a function in the middle of the chain
var mid = Object.setPrototypeOf({}, Object.setPrototypeOf({}, B));
var r2 = [];
for (var k = 0; k < 3000; k++) { var t = [test(mid, Function), test(mid, Object), test(mid, A)]; if (k == 2999) r2 = t; }
console.log(r2.join(","));
// Symbol.hasInstance given after warm-up: compiled code must see it
function Even() {}
var hot = 0;
for (var k = 0; k < 5000; k++) if (test(k, Even)) hot++;
Object.defineProperty(Even, Symbol.hasInstance, { value: function (v) { return v % 2 === 0; } });
for (var k = 0; k < 5000; k++) if (test(k, Even)) hot++;
console.log(hot);
class Odd { static [Symbol.hasInstance](v) { return v % 2 === 1; } }
var odd = 0;
for (var k = 0; k < 5000; k++) if (test(k, Odd)) odd++;
console.log(odd);
var thrower = { [Symbol.hasInstance]() { throw new RangeError("hi"); } };
var caught = 0;
for (var k = 0; k < 2000; k++) { try { test(1, thrower); } catch (e) { if (e instanceof RangeError) caught++; } }
console.log(caught);
var notFn = { [Symbol.hasInstance]: 5 };
console.log(err(() => test(1, notFn)));
