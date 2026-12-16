// Values that reach the end of a function through many joins whose other edge was never taken (each
// cold `if` a branch to a deopt, its join a phi with one input once that edge is pruned): parameters
// given and missing, locals, `this`, through the fast entry (few parameters) and the standard one
// (more), called and inlined, and with all the parameters live at once

function ifs(n, v) {
  var s = "";
  for (var k = 1; k <= n; k++) s += "if (" + v + " === -" + k + ") x = x * 3 + " + k + ";\n";
  return s;
}
function names(n) {
  var a = [];
  for (var i = 0; i < n; i++) a.push("p" + i);
  return a;
}
var show = globalThis.show = function (v) { return v === undefined ? "u" : v === null ? "n" : typeof v === "number" ? "#" : String(v); };

// a function of np parameters, nifs cold ifs on p0, then the parameter (or all of them) returned
function make(np, nifs, ret) {
  return new Function(names(np).join(","), "var x = 0;\n" + ifs(nifs, "p0") + "return " + ret + ";");
}

var out = [];
[1, 2, 3, 4, 5, 6, 8].forEach(function (np) {
  [10, 16, 17, 20, 40].forEach(function (nifs) {
    var last = make(np, nifs, "p" + (np - 1));
    var all = make(np, nifs, names(np).map(function (n) { return "show(" + n + ")"; }).join("+'.'+") + "+'.'+x");
    var r = "";
    for (var i = 0; i < 3000; i++) {
      // fewer arguments than parameters, null and a string in the last, more than enough
      r = show(last(i)) + show(last(i, null)) + show(last(i, null, "q", 1, 2, 3, 4, 5, 6)) +
        show(last.apply(null, [i, "r", "s", "t", "u", "v", "w", "y"])) + " " +
        all(i) + " " + all(i, "a", "b", "c", "d", "e", "f", "g");
    }
    out.push(np + "/" + nifs + ": " + r);
  });
});
console.log(out.join("\n"));

// the same from code that is not made at run time; the callee's loop keeps it from being inlined
function two(a, b) {
  var x = 0;
  for (var j = 0; j < 50; j++) x += j;
  if (a === -1) x = x * 3 + 0;
  if (a === -2) x = x * 3 + 1;
  if (a === -3) x = x * 3 + 2;
  if (a === -4) x = x * 3 + 3;
  if (a === -5) x = x * 3 + 4;
  if (a === -6) x = x * 3 + 5;
  if (a === -7) x = x * 3 + 6;
  if (a === -8) x = x * 3 + 7;
  if (a === -9) x = x * 3 + 8;
  if (a === -10) x = x * 3 + 9;
  if (a === -11) x = x * 3 + 10;
  if (a === -12) x = x * 3 + 11;
  if (a === -13) x = x * 3 + 12;
  if (a === -14) x = x * 3 + 13;
  if (a === -15) x = x * 3 + 14;
  if (a === -16) x = x * 3 + 15;
  if (a === -17) x = x * 3 + 16;
  if (a === -18) x = x * 3 + 17;
  if (a === -19) x = x * 3 + 18;
  if (a === -20) x = x * 3 + 19;
  return "" + b + x;
}
var t = "";
for (var i = 0; i < 5000; i++) t = "" + two(i) + two(i, null) + two(i, "q");
console.log(t);

// a small callee inlined twice into a caller with its own ifs, and a bigger one called: `this`, the
// parameters given and missing
function few(a, b) {
  var x = 1;
  if (a === -1) x = x * 3 + 0;
  if (a === -2) x = x * 3 + 1;
  if (a === -3) x = x * 3 + 2;
  if (a === -4) x = x * 3 + 3;
  if (a === -5) x = x * 3 + 4;
  if (a === -6) x = x * 3 + 5;
  return x + b;
}
function many(a, b) {
  var x = 1;
  if (a === -1) x = x * 3 + 0;
  if (a === -2) x = x * 3 + 1;
  if (a === -3) x = x * 3 + 2;
  if (a === -4) x = x * 3 + 3;
  if (a === -5) x = x * 3 + 4;
  if (a === -6) x = x * 3 + 5;
  if (a === -7) x = x * 3 + 6;
  if (a === -8) x = x * 3 + 7;
  if (a === -9) x = x * 3 + 8;
  if (a === -10) x = x * 3 + 9;
  if (a === -11) x = x * 3 + 10;
  if (a === -12) x = x * 3 + 11;
  if (a === -13) x = x * 3 + 12;
  if (a === -14) x = x * 3 + 13;
  if (a === -15) x = x * 3 + 14;
  if (a === -16) x = x * 3 + 15;
  if (a === -17) x = x * 3 + 16;
  if (a === -18) x = x * 3 + 17;
  return x + b;
}
function host(a, b, c) {
  var x = 0;
  if (a === -1) x = x * 3 + 0;
  if (a === -2) x = x * 3 + 1;
  if (a === -3) x = x * 3 + 2;
  if (a === -4) x = x * 3 + 3;
  if (a === -5) x = x * 3 + 4;
  if (a === -6) x = x * 3 + 5;
  if (a === -7) x = x * 3 + 6;
  if (a === -8) x = x * 3 + 7;
  if (a === -9) x = x * 3 + 8;
  if (a === -10) x = x * 3 + 9;
  if (a === -11) x = x * 3 + 10;
  if (a === -12) x = x * 3 + 11;
  if (a === -13) x = x * 3 + 12;
  if (a === -14) x = x * 3 + 13;
  if (a === -15) x = x * 3 + 14;
  if (a === -16) x = x * 3 + 15;
  if (a === -17) x = x * 3 + 16;
  if (a === -18) x = x * 3 + 17;
  var y = few(a, 1) + few(a, 2) + many(a, 3);
  return "" + b + c + (x + y) + (this && this.tag);
}
var o = { tag: "T", host: host };
var h = "";
for (var i = 0; i < 5000; i++) h = host(i) + host(i, "b") + host(i, "b", null) + o.host(i, 2, 3);
console.log(h);

// in a loop: the joins inside the loop body, the values live around it
function inLoop(a, b, c, n) {
  var x = 0;
  for (var i = 0; i < n; i++) {
    if (a === -1) x = x * 3 + 0;
    if (a === -2) x = x * 3 + 1;
    if (a === -3) x = x * 3 + 2;
    if (a === -4) x = x * 3 + 3;
    if (a === -5) x = x * 3 + 4;
    if (a === -6) x = x * 3 + 5;
    if (a === -7) x = x * 3 + 6;
    if (a === -8) x = x * 3 + 7;
    if (a === -9) x = x * 3 + 8;
    if (a === -10) x = x * 3 + 9;
    if (a === -11) x = x * 3 + 10;
    if (a === -12) x = x * 3 + 11;
    if (a === -13) x = x * 3 + 12;
    if (a === -14) x = x * 3 + 13;
    if (a === -15) x = x * 3 + 14;
    if (a === -16) x = x * 3 + 15;
    if (a === -17) x = x * 3 + 16;
    if (a === -18) x = x * 3 + 17;
    x += i;
  }
  return show(b) + show(c) + x;
}
console.log(inLoop(1, "b", undefined, 20000), inLoop(2, null, "c", 20000));
