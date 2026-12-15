// Optimized functions holding cells and closures when a guard fails: the interpreter resumes with the
// cells (not their values) in the frame, and the closures made before still share them

function getX(o) { return o.x; }
function sumX(objs) {
  var total = 0, count = 0;
  var report = function () { return total + "/" + count; };
  for (var i = 0; i < objs.length; i++) {
    total += getX(objs[i]); // inlined; deopts on a new shape
    count++;
  }
  return report();
}

// a `let` per iteration, changed after its closure is made
function lets(n, k) {
  var fns = [];
  for (let i = 0; i < n; i++) {
    let j = i * k; // k turns into a double: deopt with live cells
    fns.push(function () { return i + j; });
    j += 1;
    i += 0;
  }
  var t = 0;
  for (var m = 0; m < fns.length; m++) t += fns[m]();
  return t;
}

// a closure kept across calls sees writes made after a deopt
function keeper(seed) {
  var v = seed;
  var getV = function () { return v; };
  var setV = function (x) { v = x; };
  for (var i = 0; i < 10; i++) v = v + seed; // seed: int, then string -> deopt mid-loop
  setV(v + v);
  return [getV, setV];
}

var objs = [];
for (var i = 0; i < 50; i++) objs.push({ x: i });
var acc = [];
for (var r = 0; r < 2000; r++) sumX(objs);
acc.push(sumX(objs));
var mixed = objs.slice();
mixed.push({ y: 1, x: 0.5 });
mixed.push({ z: 2, w: 3, x: "s" });
acc.push(sumX(mixed), sumX(objs));

for (var r2 = 0; r2 < 2000; r2++) lets(4, 2);
acc.push(lets(10, 2), lets(10, 1.5), lets(10, 2));

for (var r3 = 0; r3 < 2000; r3++) keeper(1);
var kp = keeper(3);
acc.push(kp[0]());
var ks = keeper("ab");
acc.push(ks[0]());
ks[1]("z");
acc.push(ks[0](), kp[0]());
console.log(acc.join(" "));
