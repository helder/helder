// Direct calls into strict functions that start by making `arguments` (createElement's shape). Steady callers compile
// and call `el` directly first; then, with everything compiled, the same callers pass fewer and more arguments than
// parameters, keep the arguments object past the call, collect in the middle of a call, and reassign a parameter. The
// ones that stay off this path (sloppy, `arguments` made later, rest parameters) run alongside.
"use strict";
function el(type, config, children) {
  const a = arguments;
  const props = { type: type };
  if (config != null) props.key = config.key === undefined ? null : "" + config.key;
  const n = a.length - 2;
  if (n === 1) props.children = children;
  else if (n > 1) {
    const arr = Array(n);
    for (let i = 0; i < n; i++) arr[i] = a[i + 2];
    props.children = arr;
  }
  children = "changed";
  props.last = a[a.length - 1] === children ? "same" : "kept";
  return props;
}
function count() { const a = arguments; return a.length; }
function hold() { const a = arguments; return a; }
function late(x) { const y = x + 1; const a = arguments; return a.length + y; }
function rest(x, ...more) { const a = arguments; return a.length + more.length + x; }
function sloppy(x) { return new Function("x", "return arguments.length + arguments[0]")(x, 1); }
function describe(p) {
  const c = p.children;
  const kids = c === undefined ? "-" : Array.isArray(c) ? c.length + "[" + c.map(k => typeof k === "object" && k ? k.type : String(k)).join(",") + "]" : typeof c === "object" ? c.type : String(c);
  return p.type + "/" + p.key + "/" + kids + "/" + p.last;
}
function item(i, label) { return el("li", { key: i }, label); }
function list(i) { return el("ul", null, item(i, "a"), item(i + 1, "b"), item(i + 2, "c")); }
function card(i, title) { return el("div", { key: "c" + i }, el("h1", null, title), list(i), el("p", null)); }
function bare(i) { return el("hr") ; }
function render(i) {
  const c = card(i, "t" + (i & 7));
  const b = bare(i);
  return describe(c) + describe(c.children[1]) + describe(b) + count() + count(i) + count(i, i, i);
}
let total = 0, log = [];
for (let i = 0; i < 4000; i++) {
  const s = render(i);
  total += s.length;
  if (i % 1000 === 0) log.push(s);
}
const kept = [];
for (let i = 0; i < 3000; i++) {
  const s = render(i);
  total += s.length;
  const wide = el("ol", { key: i }, 1, 2.5, "three", null, undefined, { type: "obj" }, i);
  total += describe(wide).length;
  const few = el("span");
  total += describe(few).length + describe(el("b", undefined)).length;
  if (i % 100 === 0) kept.push(hold(i, "k" + i, [i]), el("em", { key: i }, "x", "y"));
  if (i % 250 === 0) {
    const junk = [];
    for (let k = 0; k < 20000; k++) junk.push({ k, s: "j" + k });
    total += junk.length + describe(el("big", { key: junk[19999].s }, junk[5].s, junk[6].s)).length;
  }
  total += late(i) + late(i, i) + rest(1, 2, 3) + rest(i) + count(...[1, 2, 3, 4, 5]);
  if (i % 1000 === 0) log.push(s, describe(wide), describe(few), sloppy(i));
}
let k = 0;
for (let j = 0; j < kept.length; j += 2) {
  const a = kept[j], e = kept[j + 1];
  k += a.length + a[0] + a[1].length + a[2][0] + e.children.length;
}
log.push(kept.length + ":" + k + ":" + Object.prototype.toString.call(kept[4]) + ":" + describe(kept[5]));
try { kept[0].callee; } catch (e) { log.push("callee " + e.constructor.name); }
console.log(total, log.join("|"));

// (a directly called one that bails before any effect, so from its start, after the call made its arguments object:
// a field read of another shape, the arguments the interpreter makes again from what the call passed)
function pick(a, b, c) {
  const args = arguments;
  return b.key.length + args.length + a + c + args[1].key.length;
}
function picks(n, b) {
  let t = 0;
  for (let i = 0; i < n; i++) t += pick(i, b, 2);
  return t;
}
let pt = 0;
const shapes = [{ key: "k" }, { other: 1, key: "kk" }, { a: 1, b: 2, key: "kkk" }, { key: 7 + "" }];
for (let r = 0; r < 40; r++) pt += picks(300, shapes[0]);
for (let r = 0; r < 40; r++) pt += picks(300, shapes[r & 3]);
console.log("pick", pt);
