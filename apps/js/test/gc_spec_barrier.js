// Symbols and BigInts are heap cells under the T_SPEC tag. Made young and stored into old objects
// (properties, elements, captured variables, globals), each store must remember the old object, or a
// minor collection frees the cell while it is still referenced. Run hot (both tiers) with a small
// young generation (RT_MINOR_KB=64) to make collections frequent.
const N = 2000;
function churn(n) { let a; for (let i = 0; i < n; i++) a = { i: i, s: "x" + i, b: [i, i + 1] }; return a; }

// old holders: made first, then promoted by allocating a lot
const props = [];
for (let i = 0; i < N; i++) props.push({ sym: null, big: null });
const elems = new Array(N).fill(0);
const bigElems = new Array(N).fill(0);
let capSym = null, capBig = null;
function setCap(s, b) { capSym = s; capBig = b; }
const cells = [];
for (let i = 0; i < 64; i++) {
	let cs = null, cb = null;
	cells.push({ set(s, b) { cs = s; cb = b; }, get() { return [cs, cb]; } });
}
var gSym = null, gBig = null;
churn(200000);

function storeProps(i) { const o = props[i]; o.sym = Symbol("p" + i); o.big = BigInt(i) * 1000000000000000000000n + 7n; }
function storeElems(i) { elems[i] = Symbol("e" + i); bigElems[i] = BigInt(i) ** 3n + 12345678901234567890n; }
function storeCell(i) { cells[i & 63].set(Symbol("c" + i), BigInt(i) * -99999999999999999999n); }
function storeGlob(i) { gSym = Symbol("g" + i); gBig = BigInt(i) + 2n ** 80n; }
function storeCap(i) { setCap(Symbol("k" + i), BigInt(i) - 2n ** 70n); }

let bad = 0;
for (let round = 0; round < 20; round++) {
	for (let i = 0; i < N; i++) { storeProps(i); storeElems(i); storeCell(i); storeGlob(i); storeCap(i); churn(2); }
	churn(20000);
	for (let i = 0; i < N; i++) {
		const o = props[i];
		if (o.sym.description !== "p" + i || o.big !== BigInt(i) * 1000000000000000000000n + 7n) bad++;
		if (elems[i].description !== "e" + i || bigElems[i] !== BigInt(i) ** 3n + 12345678901234567890n) bad++;
	}
	for (let k = 0; k < 64; k++) {
		const i = N - 64 + k, [s, b] = cells[i & 63].get();
		if (s.description !== "c" + i || b !== BigInt(i) * -99999999999999999999n) bad++;
	}
	if (gSym.description !== "g" + (N - 1) || gBig !== BigInt(N - 1) + 2n ** 80n) bad++;
	if (capSym.description !== "k" + (N - 1) || capBig !== BigInt(N - 1) - 2n ** 70n) bad++;
}
console.log("bad", bad);
console.log(String(props[5].big), String(bigElems[7]), String(gBig), capSym.toString());
