// helder-env: HELDER_MIR_CALL_WORDS=32|0
// Code entered at any of a function's loops: a local the code holds as a
// reference that the interpreter has as a number when it enters (a Map's
// value), loops entered in turn, and a closure that captures some locals (the
// others not live before they are set).
function maps() {
  const keys = [];
  for (let i = 0; i < 200; i++) keys.push("k" + i);
  let acc = 0;
  for (let iter = 0; iter < 40; iter++) {
    const m = new Map();
    for (let i = 0; i < 200; i++) {
      m.set(keys[i], i * 3 + iter);
      m.set(i, i % 7 ? i * 5 : "s" + i);
    }
    for (let i = 0; i < 200; i++) {
      const v1 = m.get(keys[i]);
      const v2 = m.get(i);
      acc += v1 + (typeof v2 === "number" ? v2 : v2.length);
    }
    for (let i = 0; i < 100; i++) m.delete(keys[i]);
    m.forEach((v) => { acc += typeof v === "number" ? v & 63 : 1; });
    acc += m.size;
  }
  return acc;
}

function closures() {
  const fns = [];
  let total = 0;
  for (let i = 0; i < 60; i++) {
    const k = (i % 5) + 1;
    fns.push((v) => v * k);
  }
  for (let round = 0; round < 300; round++) {
    for (let i = 0; i < fns.length; i++) total += fns[i](round) & 255;
  }
  return total;
}

console.log(maps(), closures());
