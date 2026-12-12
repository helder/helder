// for-in over plain objects and strict arguments objects, warmed so compiled code runs them: keys added or deleted
// during the loop, inherited keys, integer keys' order, a shape that changes, keyed stores into a fresh object
"use strict";
function copy(src) {
  const out = {};
  for (const k in src) if (Object.prototype.hasOwnProperty.call(src, k) && k !== "skip") out[k] = src[k];
  return out;
}
function keys(o) { const r = []; for (const k in o) r.push(k); return r.join(","); }
function delDuring(o) { const r = []; for (const k in o) { r.push(k); if (k === "a") delete o.b; } return r.join(","); }
function addDuring(o) { const r = []; for (const k in o) { r.push(k); if (k === "a") o.z = 1; } return r.join(","); }
function count() { return arguments.length; }
function second(a, b) { return arguments[1]; }
function late(a) { a = 9; return arguments[0]; }
function el(type, config, children) {
  const props = {};
  for (const p in config) if (Object.prototype.hasOwnProperty.call(config, p) && p !== "key") props[p] = config[p];
  const n = arguments.length - 2;
  if (n === 1) props.children = children;
  else if (n > 1) { const c = []; for (let i = 0; i < n; i++) c.push(arguments[i + 2]); props.children = c; }
  return props;
}
let out = [];
for (let r = 0; r < 3000; r++) {
  const s = copy({ x: r, y: "s" + (r & 3), skip: 1, key: 2 });
  out.push(s.x + s.y);
  const e = el("td", r & 1 ? { className: "odd", key: r } : { id: r, title: "t" }, r % 3 ? "c" : undefined, r % 5 ? undefined : "d");
  out.push(keys(e) + ":" + (e.children === undefined ? "-" : String(e.children)));
  out.push(count(r, r, r) + count() + second(1, r) + late(r));
}
const proto = { inh: 1 };
const child = Object.create(proto); child.own = 2;
out.push(keys(child));
out.push(keys({ b: 1, 2: 1, a: 1, 1: 1, "-1": 1, "01": 1 }));
for (let r = 0; r < 200; r++) { out.push(delDuring({ a: 1, b: 2, c: 3 })); out.push(addDuring({ a: 1, b: 2 })); }
const shaped = { p: 1, q: 2 };
for (let r = 0; r < 200; r++) { if (r === 100) { delete shaped.p; shaped.r = 3; } out.push(keys(shaped)); }
Object.prototype.leak = 1;
out.push(keys({ own: 1 }));
delete Object.prototype.leak;
out.push(keys({ own: 1 }));
let h = 0;
for (const s of out) for (let i = 0; i < s.length; i++) h = (h * 31 + s.charCodeAt(i)) | 0;
console.log(out.length, h, out.slice(-8).join(" | "));
