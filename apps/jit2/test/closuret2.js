// Functions that make closures and keep variables in cells, hot enough for the optimizing tier

// a counter made, used and dropped in a hot loop
function makeCounter(start) {
  var n = start;
  return { inc: function () { return ++n; }, get: function () { return n; } };
}
function counters(k) {
  var total = 0;
  for (var i = 0; i < k; i++) {
    var c = makeCounter(i);
    c.inc(); c.inc();
    total += c.get();
  }
  return total;
}

// a captured variable written by a callback while the outer function runs
function each(a, f) { for (var i = 0; i < a.length; i++) f(a[i], i); }
function sumVia(a) {
  var s = 0, seen = 0;
  each(a, function (x) { s += x; seen++; });
  var before = s;
  each(a, function (x) { s -= x; });
  return before * 1000 + s + seen;
}

// `let` per iteration: each closure sees its own i (CLOSE_LOC)
function letLoop(n) {
  var fns = [];
  for (let i = 0; i < n; i++) fns.push(function () { return i * 2; });
  var t = 0;
  for (var j = 0; j < fns.length; j++) t += fns[j]();
  return t;
}

// the outer function writes a captured variable around calls that read it
function outerWrites(n) {
  var x = 0;
  var read = function () { return x; };
  var acc = 0;
  for (var i = 0; i < n; i++) {
    x = i;
    acc += read();
    x = x + 1;
    acc += read();
  }
  return acc + x;
}

// inner writes, outer reads in a loop: the read must not be hoisted over the call
function innerWrites(n) {
  var hits = 0;
  var bump = function () { hits += 2; };
  var acc = 0;
  for (var i = 0; i < n; i++) {
    acc += hits;
    bump();
    acc += hits;
  }
  return acc;
}

// captured argument, and a closure capturing the parent's upvalue (not a local)
function adder(a) {
  return function (b) {
    var g = function () { return a + b; };
    a++;
    return g();
  };
}
function nested(n) {
  var f = adder(10);
  var t = 0;
  for (var i = 0; i < n; i++) t += f(i);
  return t;
}

// a hoisted function declaration capturing locals
function hoisted(n) {
  var acc = 0;
  function add(v) { acc += v; return acc; }
  for (var i = 0; i < n; i++) add(i & 7);
  return acc;
}

// deopt while cells are live: numbers turn into doubles, then strings
function changing(v, n) {
  var cell = v;
  var get = function () { return cell; };
  var r = v;
  for (var i = 0; i < n; i++) { cell = cell + v; r = get(); }
  return r;
}

// many closures and cells: allocation slow paths and collections
function churn(n) {
  var keep = [];
  var t = 0;
  for (var i = 0; i < n; i++) {
    let a = i, b = i * 3;
    var f = function () { a++; return a + b; };
    t += f();
    if ((i & 1023) === 0) keep.push(f);
  }
  for (var j = 0; j < keep.length; j++) t += keep[j]();
  return t;
}

// a captured variable used as a loop bound and an array
function captureArr(n) {
  var arr = [];
  var push = function (v) { arr.push(v); };
  for (var i = 0; i < n; i++) push(i);
  var s = 0;
  for (var k = 0; k < arr.length; k++) s += arr[k];
  return s;
}

// a block-scoped captured const in a branch
function branchy(n) {
  var t = 0;
  for (var i = 0; i < n; i++) {
    if (i % 3 === 0) {
      const z = i;
      t += (function () { return z; })();
    } else {
      let w = -i;
      var g = () => w;
      w = w * 2;
      t += g();
    }
  }
  return t;
}

var out = [];
// each called past the tier-up count, then once more for the output
var sums = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0];
for (var r = 0; r < 2500; r++) {
  sums[0] += counters(3); sums[1] += sumVia([1, 2, r]); sums[2] += letLoop(5); sums[3] += outerWrites(4);
  sums[4] += innerWrites(4); sums[5] += nested(3); sums[6] += hoisted(5); sums[7] += churn(3);
  sums[8] += captureArr(4); sums[9] += branchy(5);
}
out.push(sums.join(","));
out.push(counters(3000), sumVia([1, 2, 3, 4, 5, 6, 7]), letLoop(200), outerWrites(5000), innerWrites(5000),
  nested(4000), hoisted(5000), churn(20000), captureArr(3000), branchy(6000));
for (var r3 = 0; r3 < 3000; r3++) changing(1, 5);
out.push(changing(1, 50), changing(0.5, 50), changing("a", 5), changing(2, 60), changing(2147483647, 3));
console.log(out.join(" "));
