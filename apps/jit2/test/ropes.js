// Ropes (cons strings): long concatenations, flattened on first content access. Every reader must see the
// same content as for a flat string: deep ropes both ways, keys, compares, methods, JSON, regexps, GC.

function check(name, v) { console.log(name, v); }

// Deep left-leaning (s += c) and right-leaning (s = c + s) ropes, a million deep: flattening takes no stack
var left = "";
for (var i = 0; i < 1000000; i++) left += String.fromCharCode(97 + i % 26);
check("left", left.length + " " + left.charCodeAt(0) + " " + left.charCodeAt(999999) + " " + left.slice(500000, 500010));
var right = "";
for (var i = 0; i < 1000000; i++) right = String.fromCharCode(65 + i % 26) + right;
check("right", right.length + " " + right.charCodeAt(0) + " " + right[999999] + " " + right.substring(3, 13));

// Balanced: both children unflattened ropes at many levels
function tree(d) { return d == 0 ? "leaf-" + "x".repeat(300) + "|" : tree(d - 1) + tree(d - 1); }
var bal = tree(12);
check("bal", bal.length + " " + bal.lastIndexOf("leaf") + " " + bal.split("|").length);

// Compares of ropes with ropes and flat strings, before and after flattening
var base = "0123456789".repeat(30);
var r1 = base + base, r2 = base + base, f2 = (base + base).slice(0);
check("eq", (r1 === r2) + " " + (r1 == f2) + " " + (r1 !== base) + " " + (r1 === base + base + ""));
check("rel", (r1 < r2 + "!") + " " + (r1 > base) + " " + (r1 <= f2) + " " + ((base + "a" + base) < (base + "b" + base)));
var r3 = base + "Ā" + base, r4 = base + "Ā" + base;
check("u16", (r3 === r4) + " " + r3.length + " " + r3.charCodeAt(80) + " " + (r3 === r1) + " " + r3.indexOf("Ā"));

// Ropes as Map/Set keys and property keys (keys are interned flat)
var m = new Map(), st = new Set(), o = {};
for (var i = 0; i < 50; i++) {
  var k = base + "key" + i;
  m.set(k, i); st.add(k); o[k] = i * 2;
}
var hits = 0;
for (var i = 0; i < 50; i++) {
  var k2 = base + "key" + i;
  if (m.get(k2) === i && st.has(k2) && o[k2] === i * 2 && (k2 in o)) hits++;
}
check("keys", hits + " " + Object.keys(o).length + " " + Object.keys(o)[7].slice(-4) + " " + m.size);
var dict = {};
for (var i = 0; i < 300; i++) dict[base + i] = i;
var dsum = 0;
for (var i = 0; i < 300; i++) dsum += dict[base + i];
delete dict[base + 5];
check("dict", dsum + " " + (base + 5 in dict) + " " + (base + 6 in dict));

// charCodeAt / charAt / [] in hot loops on ropes built fresh each time (Tier 1 and Tier 2 fast paths)
function scan(s) {
  var h = 0;
  for (var i = 0; i < s.length; i++) h = (h * 31 + s.charCodeAt(i)) | 0;
  return h;
}
function scanAt(s) {
  var n = 0;
  for (var i = 0; i < s.length; i++) if (s.charAt(i) === "7" || s[i] === "a") n++;
  return n;
}
var acc = 0, acc2 = 0;
for (var round = 0; round < 300; round++) {
  var t = "";
  for (var j = 0; j < 100; j++) t += "abc" + (round * 100 + j) + ";";
  acc = (acc + scan(t)) | 0;
  acc2 += scanAt(t);
}
check("scan", acc + " " + acc2);

// String.prototype methods on a rope (those this engine has)
var s = base + "Hello, World " + base;
check("methods", [
  s.charCodeAt(s.length - 1), s.charCodeAt(301), s.includes("World"), s.startsWith(base + "Hell"), s.endsWith("789"),
  s.indexOf("o", 310), s.lastIndexOf("0"), s.search(/W/), s.match(/W.r/)[0], s.padStart(200, "*").length,
  s.padEnd(200).length, s.repeat(2).length, s.replace("World", "There").slice(300, 315), s.replaceAll("0", "").length,
  s.slice(-5), s.split(",").length, s.substr(300, 5), s.toLowerCase().slice(300, 305), s.toUpperCase().slice(300, 305),
  s.trim().length, ("   " + s + "   ").trim().length, s.concat("!", "?").slice(-2), s.trimStart().length,
  s.trimEnd().length, [...s].length, Array.from(s).length, s.charAt(305), s.valueOf() === s,
  String(s).length, `${s}`.length, (s + 1).slice(-2), (1 + s).slice(0, 2)
].join("|"));

// JSON and regexps
var js = JSON.stringify({ a: s, b: [r1, r3] });
var back = JSON.parse(js);
check("json", js.length + " " + (back.a === s) + " " + (back.b[1] === r3) + " " + JSON.parse('"' + r1 + '"').length);
var big = "";
for (var i = 0; i < 2000; i++) big += "{\"k\":" + i + "},";
var parsed = JSON.parse("[" + big.slice(0, -1) + "]");
check("jsonbig", parsed.length + " " + parsed[1999].k);
var rx = /(\d+);abc(\d+)/g, mm, cnt = 0, last = "";
var text = "";
for (var i = 0; i < 100; i++) text += "abc" + i + ";";
while ((mm = rx.exec(text)) !== null) { cnt++; last = mm[2]; }
check("regexp", cnt + " " + last + " " + text.replace(/abc/g, "-").length + " " + text.split(/;/).length + " " + /abc99;$/.test(text));

// String(x), template literals, += of numbers and mixed types, conversions
var mix = "";
for (var i = 0; i < 100; i++) mix += i + ",";
mix += true; mix += null; mix += 1.5; mix += undefined;
check("mix", mix.length + " " + mix.slice(-30) + " " + Number(("1" + "0".repeat(70)).slice(0, 5)) + " " + parseInt("12" + "3".repeat(70)));
var tl = "";
for (var i = 0; i < 50; i++) tl = `${tl}<${i}>`;
check("tmpl", tl.length + " " + tl.slice(0, 12) + " " + [tl, tl].join("").length + " " + [r1, s].join("/").length);

// Very long rope (32M chars) by doubling, read at its ends
var dbl = "abcdefgh";
for (var i = 0; i < 22; i++) dbl = dbl + dbl;
check("long", dbl.length + " " + dbl.charCodeAt(dbl.length - 1) + " " + dbl.slice(-3) + " " + dbl.indexOf("ha"));

// GC stress: many live ropes, some flattened, some kept unflattened across collections
var keep = [];
for (var g = 0; g < 20000; g++) {
  var p = "piece-" + g + "-" + "y".repeat(300);
  var q = p + "/" + p;
  if (g % 3 == 0) q.charCodeAt(5);
  if (g % 100 == 0) keep.push(q);
  var junk = [];
  for (var z = 0; z < 5; z++) junk.push({ z: z, s: q + z });
}
var ok = 0;
for (var i = 0; i < keep.length; i++) {
  var g2 = i * 100, p2 = "piece-" + g2 + "-" + "y".repeat(300);
  if (keep[i] === p2 + "/" + p2) ok++;
}
check("gc", keep.length + " " + ok);
// Old ropes flattened after promotion (the flat copy is young: the write barrier keeps it), then more collections
var old = [];
for (var i = 0; i < 400; i++) old.push("old-" + i + "-" + "q".repeat(300));
for (var i = 0; i < 400; i++) old[i] = old[i] + "|" + i;
for (var c = 0; c < 30; c++) { var tmp = []; for (var z = 0; z < 20000; z++) tmp.push({ z: z }); }
var sum = 0;
for (var i = 0; i < 400; i++) sum += old[i].charCodeAt(4);
for (var c = 0; c < 30; c++) { var tmp = []; for (var z = 0; z < 20000; z++) tmp.push([z, "t" + z]); }
var good = 0;
for (var i = 0; i < 400; i++) if (old[i] === "old-" + i + "-" + "q".repeat(300) + "|" + i) good++;
check("old", sum + " " + good + " " + old[399].slice(0, 8) + " " + old[123].slice(-5));
