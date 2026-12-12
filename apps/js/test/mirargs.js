// arguments and rest parameters in compiled code
"use strict";
function count() { return arguments.length; }
function sum() { let s = 0; for (let i = 0; i < arguments.length; i++) s += arguments[i]; return s; }
function make(type, config, children) {
  const props = {};
  for (const k in config) props[k] = config[k];
  const n = arguments.length - 2;
  if (n === 1) props.children = children;
  else if (n > 1) { const a = []; for (let i = 0; i < n; i++) a.push(arguments[i + 2]); props.children = a; }
  return props;
}
function tail(a, ...rest) { return a + rest.length * 10 + (rest[0] ?? 0); }
let t = 0;
for (let i = 0; i < 5000; i++) {
  t += count(i, i, i) + count() + sum(1, 2, i & 7);
  const p = make("td", { className: i & 1 ? "odd" : "even" }, "x");
  t += p.children.length + p.className.length;
  const q = make("tr", { k: 1 }, "a", "b", i);
  t += q.children.length + q.k;
  t += tail(i & 3) + tail(1, 2, 3);
}
console.log(t);
