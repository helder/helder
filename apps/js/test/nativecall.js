// Compiled functions called from the runtime (sort, forEach, map, reduce, replace, accessors):
// locals start undefined, temporaries are written before use, deopts resume correctly
function mixed(a, b) {
  var t, u;
  if (a.k === undefined || b.k === undefined) return 0;
  var d = (a.k * 3 + (t === undefined ? 1 : 0)) - (b.k * 3 + (u === undefined ? 1 : 0));
  return d !== 0 ? d : (a.s < b.s ? -1 : a.s > b.s ? 1 : 0);
}
var xs = [];
for (var i = 0; i < 4000; i++) xs.push({ k: (i * 7919) % 101, s: "s" + ((i * 31) % 211) });
xs.sort(mixed);
var h = 0; for (var j = 0; j < xs.length; j++) h = (h * 31 + xs[j].k + xs[j].s.length) | 0;
console.log(h, xs[0].s, xs[xs.length - 1].s);
// a callback whose types change after warm-up (deopt inside a runtime-called frame)
var acc = [];
function cb(v, idx) { var q; var r = v + idx; if (q !== undefined) r = -1; acc.push(r); return r; }
var nums = []; for (var n = 0; n < 3000; n++) nums.push(n);
nums.forEach(cb);
["a", "b", 1.5, null, undefined, { valueOf: function () { return 7; } }].forEach(cb);
console.log(acc.length, acc.slice(2995).join("|"));
// arguments, rest of locals undefined on every call, closures over locals
function va() { var x, y; var s = arguments.length; for (var z = 0; z < arguments.length; z++) s += arguments[z]; return [s, x, y]; }
var m = nums.slice(0, 2000).map(function (v) { return va(v, 1)[0]; });
console.log(m.length, m[1999], String(va(1)[1]), String(va()[2]));
var red = nums.reduce(function (p, c) { var w; return p + c + (w === undefined ? 0 : 1000); }, 0);
console.log(red);
function mk(i) { var cnt; return function () { cnt = (cnt === undefined ? 0 : cnt) + i; return cnt; }; }
var fns = nums.slice(0, 50).map(mk);
var tot = 0; for (var r = 0; r < 100; r++) fns.forEach(function (f) { tot += f(); });
console.log(tot);
// replace callbacks and try/catch inside runtime-called code
var str = "abcdefghij".repeat(300);
var rep = str.replace(/[aeiou]/g, function (c, off) { var lo; return lo === undefined ? c.toUpperCase() + (off % 10) : c; });
console.log(rep.length, rep.slice(0, 30));
var errs = 0;
nums.forEach(function (v) { var e; try { if (v % 500 === 0) throw new Error("x" + v); } catch (ex) { e = ex; } if (e !== undefined) errs++; });
console.log(errs);
