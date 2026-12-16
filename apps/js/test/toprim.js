// objects to primitives (7.1.1) through each operator, exceptions passed on
var log = [];
var v = {valueOf: function () { log.push("v"); return 4; }, toString: function () { log.push("s"); return "S"; }};
var thrower = {valueOf: function () { throw new Error("boom"); }};
var bad = {valueOf: function () { return {}; }, toString: function () { return {}; }};
var out = [v + 1, v * 2, v - "1", v < 5, v == 4, 4 == v, v != 4, -v, +v, v | 1, v > v, "x" + v, [v] + "", Math.max(v, 1), String.fromCharCode({valueOf: function () { return 65; }})];
var w = v; w++; out.push(w);
out.push(log.join(""));
function tryOp(f) { try { return f(); } catch (e) { return "caught " + e.message; } }
out.push(tryOp(function () { return thrower * 2; }), tryOp(function () { return thrower + 1; }), tryOp(function () { return thrower == 1; }),
  tryOp(function () { return thrower < 1; }), tryOp(function () { return -thrower; }), tryOp(function () { var t = thrower; t++; return t; }),
  tryOp(function () { return Math.max(1, thrower); }), tryOp(function () { return bad * 1; }).slice ? "TypeError?" : "x");
out.push(tryOp(function () { return bad * 1; }) === "caught Cannot convert object to primitive value");
// in a hot loop, the slow path taken late
function sum(xs) { var s = 0; for (var i = 0; i < xs.length; i++) s = s + xs[i] * 1; return s; }
var xs = []; for (var i = 0; i < 1000; i++) xs.push(i);
for (var r = 0; r < 100; r++) sum(xs);
xs[500] = {valueOf: function () { return 0.5; }}; out.push(sum(xs));
xs[600] = thrower; out.push(tryOp(function () { return sum(xs); }));
// hex, octal, binary literals in strings, exactly rounded
out.push("0x1fffffffffffff" * 1, "0x20000000000001" * 1, "0x20000000000003" * 1, "0xffffffffffffffffffff" * 1, "0b" + "1".repeat ? 1 : 1, "0o777" * 1, "0B101" * 1, "0X1F" * 1, "  ﻿42 " * 1, "1e-400" * 1, "-0" * 1 === 0, 1 / ("-0" * 1));
console.log(out.join(" | "));
