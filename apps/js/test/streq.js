const NS = { HTML: 'http://www.w3.org/1999/xhtml', SVG: 'http://www.w3.org/2000/svg' };
function mk(i) { return i % 3 == 0 ? NS.HTML : i % 3 == 1 ? 'http://www.w3.org/' + '1999/xhtml' : 'x' + i; }
const items = []; for (let i = 0; i < 64; i++) items.push({ ns: mk(i), tag: i & 7, b: i & 1 ? true : null, n: i * 0.5 });
function count(tag) { let c = 0; for (let i = items.length - 1; i >= 0; i--) { if (items[i].tag === tag && items[i].ns === NS.HTML) c++; } return c; }
function mixed() { let c = 0; for (let i = 0; i < items.length; i++) { const it = items[i]; if (it.b === true) c++; if (it.b === null) c += 2; if (it.ns !== 'x5') c += 3; if (it === items[3]) c += 5; if (it.ns === 'é' + i) c += 7; if ('€' + i === '€' + 3) c += 11; } return c; }
let out = [];
for (let k = 0; k < 3000; k++) { const r = count(k & 7) + ':' + mixed(); if (k % 500 == 0) out.push(r); }
console.log(out.join(' '));
