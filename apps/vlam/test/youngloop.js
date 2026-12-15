"use strict";
// Object literals made in a compiled loop until the young space fills, many times: each object as made, the ones
// kept through the collections whole.
function make(n) {
  const kept = [];
  let s = 0;
  for (let i = 0; i < n; i++) {
    const e = {};
    const o = { a: i, b: i * 0.5, c: e };
    if ((i & 1023) === 0) kept.push(o);
    s += o.a + o.b + (o.c === e ? 1 : 0);
  }
  return [s, sum(kept), kept.length];
}
function sum(kept) {
  let t = 0;
  for (let i = 0; i < kept.length; i++) t += kept[i].a + kept[i].b + (kept[i].c !== null ? 1 : 0);
  return t;
}
for (let r = 0; r < 6; r++) console.log(make(400000).join(" "));
