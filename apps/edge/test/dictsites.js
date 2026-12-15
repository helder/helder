// Reads and writes of a dictionary's properties (an enum of many members, one a key was deleted from), compiled against
// its shape once Sites saw it settled; its keys changed after
'use strict';
const E = {}; for (let i = 0; i < 100; i++) E["K" + i] = i;
const D = {a: 1, b: 2}; delete D.b; D.c = 3;
function rd(o) { return o.K5 + o.K77 + (o.K99 | 0); }
function rd2(o) { return o.a + (o.c | 0); }
function wr(o, v) { o.K5 = v; return o.K5; }
let t = 0;
for (let i = 0; i < 3000; i++) { t += rd(E) + rd2(D) + wr(E, i & 7); }
delete E.K77; t += rd(E) || 0;
E.K77 = 5; t += rd(E);
delete D.a; t += rd2(D) || 0;
Object.defineProperty(E, "K99", {get() { return 1000; }}); t += rd(E);
for (let i = 0; i < 300; i++) t += rd(E) + rd2(D) || 0;
console.log(t);
