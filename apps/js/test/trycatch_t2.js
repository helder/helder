// Functions with try/catch in optimized code: exceptions thrown inside a try (by a callee, a property
// access, an explicit throw, valueOf in +, <, ==) reach the handler with every value it reads; nested
// trys; a handler that throws on; finally; deopts inside a try; a long loop entered mid-way.

function thrower(i) {
  if (i % 7 === 3) throw new Error("bad" + i);
  return i * 2;
}

// 1. a callee throws; values of each kind live into the handler, changed inside the try first
function f1(n) {
  var acc = 0, d = 0.5, z = -0, s = "s", o = { k: 1 }, caught = 0, last = null;
  for (var i = 0; i < n; i++) {
    try {
      acc += 1;
      d = d * 1.5;
      if (d > 1e6) d = 0.25;
      z = (i & 1) ? -0 : 0;
      s = "t" + (i % 5);
      o = { k: i };
      acc += thrower(i);
      acc -= 1;
    } catch (e) {
      caught++;
      last = e.message + ":" + acc + ":" + d + ":" + (1 / z) + ":" + s + ":" + o.k;
    }
  }
  return acc + "|" + caught + "|" + last + "|" + d;
}

// 2. property access on null/undefined inside a try, then the loop goes on (continue in the handler)
function f2(xs) {
  var sum = 0, bad = 0;
  for (var i = 0; i < xs.length; i++) {
    try {
      sum += xs[i].v;
    } catch (e) {
      bad++;
      continue;
    }
    sum++;
  }
  return sum + "/" + bad;
}

// 3. explicit throw inside the try, with the value thrown not an Error
function f3(n) {
  var r = 0;
  for (var i = 0; i < n; i++) {
    try {
      if (i % 11 === 5) throw i;
      if (i % 13 === 7) throw { code: i };
      r += i;
    } catch (e) {
      r += typeof e === "number" ? 1000 * e : -e.code;
    }
  }
  return r;
}

// 4. nested trys: the inner handler rethrows to the outer, or not; an exception thrown in the
// inner handler goes to the outer one
function f4(n) {
  var log = 0, inner = 0, outer = 0;
  for (var i = 0; i < n; i++) {
    try {
      log += 1;
      try {
        log += thrower(i);
      } catch (e) {
        inner++;
        if (i % 2) throw new Error("re" + i);
        log += 100;
      }
      log += 3;
    } catch (e2) {
      outer++;
      log += e2.message.length;
    }
  }
  return log + "," + inner + "," + outer;
}

// 5. valueOf throwing inside +, <, == (helper calls), and a getter
var evil = { valueOf: function () { throw new Error("valueOf"); } };
var getterObj = {};
Object.defineProperty(getterObj, "g", { get: function () { throw new Error("getter"); } });
var nice = { valueOf: function () { return 3; } };
function f5(n) {
  var c = 0, ok = 0, x, y = 0;
  for (var i = 0; i < n; i++) {
    var v = (i % 9 === 4) ? evil : i;
    var w = (i % 9 === 4) ? evil : nice;
    try { x = 1 + v; ok += x === x ? 1 : 2; } catch (e) { c += 1; }
    try { y = y + w; } catch (e) { c += 2; }
    try { if (v < 5) ok++; } catch (e) { c += 10; }
    try { if (w < 5) ok++; } catch (e) { c += 20; }
    try { if (v == 7) ok++; } catch (e) { c += 100; }
    try { if (w == 3) ok++; } catch (e) { c += 200; }
    try { if (i % 17 === 0) x = getterObj.g; ok++; } catch (e) { c += 1000; }
  }
  return c + ";" + ok + ";" + y;
}

// 6. finally (not optimized): still right
function f6(n) {
  var r = 0, f = 0;
  for (var i = 0; i < n; i++) {
    try {
      r += thrower(i);
    } catch (e) {
      r -= 1;
    } finally {
      f++;
    }
  }
  return r + "~" + f;
}

// 7. a deopt inside the try (the type of a value changes), then an exception after it
function f7(xs) {
  var t = 0, c = 0;
  for (var i = 0; i < xs.length; i++) {
    try {
      t = t + xs[i];
      if (xs[i] === 13) null.x;
    } catch (e) {
      c++;
      t = t + 0.5;
    }
  }
  return t + "#" + c;
}

// 8. an exception thrown outside any try propagates out of the function
function f8(i) {
  try { thrower(1); } catch (e) { return "no"; }
  return thrower(i);
}

// 9. one long call: its loop is entered in optimized code, exceptions before and after
function f9(n) {
  var h = 7, errs = 0, k = 0.5;
  for (var i = 0; i < n; i++) {
    try {
      if (i === 10 || i === 30000 || i === 59999) throw new Error("e" + i);
      h = (h * 31 + i) | 0;
      k = k + 0.25;
    } catch (e) {
      errs++;
      h = h ^ e.message.length;
    }
  }
  return h + "!" + errs + "!" + k;
}

// 10. deep recursion caught (stack overflow inside a try)
function rec(n) { return rec(n + 1) + 1; }
function f10() {
  try { rec(0); } catch (e) { return e instanceof RangeError; }
  return "none";
}

for (var r = 0; r < 3; r++) {
  console.log(f1(500));
  console.log(f2([{ v: 1 }, { v: 2 }, null, { v: 4 }, undefined, { v: 6 }]));
  console.log(f3(300));
  console.log(f4(400));
  console.log(f5(300));
  console.log(f6(200));
}
var arr = [];
for (var i = 0; i < 400; i++) arr.push(i % 50);
for (var r = 0; r < 30; r++) f7(arr);
var arr2 = arr.slice();
arr2[200] = 1.5;
console.log(f7(arr), f7(arr2), f7(arr));
var outs = [];
for (var i = 0; i < 300; i++) {
  try { outs.push(f8(i)); } catch (e) { outs.push(e.message); }
}
console.log(outs.slice(0, 12).join(","), outs.length);
for (var r = 0; r < 200; r++) f2([{ v: r }, null]);
console.log(f9(60000));
console.log(f10());

// 11. one long call whose loop throws often: after each handler the loop goes on in optimized code
// (from its header); the handler may leave the inner loop for the outer one, or return
function f11(n, stopAt) {
  var a = 0, d = 0.5, s = "", o = { n: 0 }, errs = 0;
  for (var i = 0; i < n; i++) {
    for (var j = 0; j < 5; j++) {
      try {
        if ((i * 5 + j) % 3 === 1) throw new Error("x" + j);
        if (j === 4 && i % 7 === 0) null.f;
        a = (a + i * j) | 0;
        d = d * 1.0001;
      } catch (e) {
        errs++;
        o = { n: errs };
        s = e.message;
        if (i === stopAt) return "stop " + a + " " + errs;
        if (j === 2) break;
        continue;
      }
      a ^= j;
    }
  }
  return a + " " + d.toFixed(6) + " " + s + " " + o.n + " " + errs;
}
console.log(f11(30000, -1));
console.log(f11(30000, 20001));
