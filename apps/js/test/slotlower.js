// Tier-2 cells, upvalues and arguments: young values stored into old cells and upvalues (the write
// barrier) and read after other allocation, and arguments read past their count
(function () {
var out = [], acc = 0;
function mix(x) { x = String(x); for (var i = 0; i < x.length; i++) acc = (acc * 31 + x.charCodeAt(i)) | 0; }
function junk(n) { var a = []; for (var i = 0; i < n; i++) a.push({ i: i, s: "j" + i }); return a.length; }
// allocation that escapes (a minor GC every so often)
var keep = [], spent = 0;
function churn(n) { for (var j = 0; j < n; j++) { keep[j & 1023] = { j: j, a: [j] }; spent += keep[j & 1023].a.length; } }

// STORE_CELL (the owner writes its captured variables, in a loop long enough for its cells to grow old,
// and setKept, inlined), STORE_UPVAL (a closure writes one), LOAD_CELL, LOAD_UPVAL: young objects nothing
// else holds into old cells, then allocation before they are read (the write barrier keeps them)
function owner(n, tag) {
  var held = null, kept = null, last = "";
  function setKept(v) { kept = v; }
  function read() { return (held ? held.v + held.s : "-") + "/" + (kept ? kept.v + kept.s : "-"); }
  for (var r = 0; r < n; r++) {
    held = { v: r, s: tag + r };
    if (r & 1) setKept({ v: -r, s: "k" + r }); else kept = { v: r, s: "q" + r };
    churn(r & 63);
    last = read();
    mix(last);
  }
  return [last, read];
}
var steps = [];
function stepper(tag) {
  var held = null;
  return function (r) { var was = held; held = { v: r, s: tag + r }; junk(r & 7); return was ? was.s + was.v : "-"; };
}
// (the last values stored are read once many owners returned, after more allocation)
var reads = [];
for (var k = 0; k < 40; k++) {
  var res = owner(2000, "h" + k);
  if (k % 10 == 9) out.push("cells " + res[0]);
  reads.push(res[1]);
  if (k < 4) steps.push(stepper("s" + k));
}
churn(300000);
var all = "";
for (var k = 0; k < 40; k++) all += reads[k]() + " ";
mix(all);
out.push("cells later " + all.slice(0, 60) + " " + all.slice(-60));
junk(20000);
for (var r = 0; r < 20000; r++) {
  var x = steps[r & 3](r);
  mix(x);
  if (r % 5000 == 4999) out.push("upvals " + x);
}

// The same through closures made first and grown old (STORE_UPVAL), several minor GCs before the read
function cellPair(i) { var held = { v: i, s: "" }; return { set: function (o) { held = o; }, get: function () { return held; } }; }
var pairs = [];
for (var k = 0; k < 256; k++) pairs.push(cellPair(k));
function setAll(r) { for (var k = 0; k < 256; k++) pairs[k].set({ v: r * 256 + k, s: "u" + k }); }
for (var r = 0; r < 20; r++) {
  churn(20000);
  setAll(r);
  churn(80000);
  var t = 0, u = "";
  for (var k = 0; k < 256; k++) { var o = pairs[k].get(); t += o.v; u = o.s + o.v; }
  if (r % 5 == 4) out.push("wb upval " + t + " " + u);
}

// ARGS_LEN, ARGS_GET: indices below and past the count, a negative one
function args() {
  var s = arguments.length + ":";
  for (var i = -1; i < 5; i++) { var v = arguments[i]; s += v === undefined ? "u" : v; }
  return s;
}
for (var r = 0; r < 3000; r++) {
  var a = args(r) + " " + args(r, r + 1, r + 2) + " " + args() + " " + args(1, 2, 3, 4, 5, 6);
  mix(a);
  if (r % 1000 == 999) out.push("args " + a);
}
out.push("acc " + acc + " " + spent);
console.log(out.join("\n"));
})();
