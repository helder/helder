// BigInts through compiled code (run hot so both tiers compile): the bitwise ops, unary - and ~, **,
// ++/--, === / !== / switch by value, typeof and ToBoolean, and a BigInt mixed with a Number throwing
const N = 20000;
function hot(f) { let r; for (let i = 0; i < N; i++) r = f(i); return r; }
function show(label, v) { console.log(label, typeof v, String(v)); }
// how often each result came, over all the iterations
function tally(f) {
	const m = new Map();
	for (let i = 0; i < N; i++) { const k = String(f(i)); m.set(k, (m.get(k) || 0) + 1); }
	return [...m].map(([k, n]) => k + ":" + n).join(" ");
}
// a result's type and last digit, to tally
function kind(v) { return typeof v + "/" + String(v).slice(-1); }
function err(f) {
	try { f(); return "no error"; } catch (e) { return e.constructor.name; }
}

function band(a, b) { return a & b }
function bor(a, b) { return a | b }
function bxor(a, b) { return a ^ b }
function shl(a, b) { return a << b }
function sar(a, b) { return a >> b }
function shr(a, b) { return a >>> b }
function bnot(a) { return ~a }
function neg(a) { return -a }
function pos(a) { return +a }
function pow(a, b) { return a ** b }
function add(a, b) { return a + b }
function sub(a, b) { return a - b }
function mul(a, b) { return a * b }
function div(a, b) { return a / b }
function mod(a, b) { return a % b }
function orZero(a, b) { return (a + b) | 0 }
function divZero(a, b) { return (a / b) | 0 }
function inc(a) { a++; return a }
function dec(a) { a--; return a }
function preInc(a) { return ++a }
function postInc(a) { const old = a++; return [old, a] }
function postDec(a) { const old = a--; return [old, a] }
function upInc(v) { let x = v; const f = () => { x++; }; f(); return x }

// the repro: 12345678901234567890n & 97n is 66n
show("band", hot(() => band(12345678901234567890n, 97n)));
show("bor", hot(() => bor(12345678901234567890n, 97n)));
show("bxor", hot(() => bxor(12345678901234567890n, 97n)));
show("shl", hot(() => shl(12345678901234567890n, 3n)));
show("sar", hot(() => sar(-12345678901234567890n, 3n)));
show("bnot", hot(() => bnot(12345678901234567890n)));
show("neg", hot(() => neg(12345678901234567890n)));
show("neg0", hot(() => neg(0n)));
show("pow", hot(() => pow(3n, 40n)));
show("add", hot(() => add(12345678901234567890n, 1n)));
show("sub", hot(() => sub(12345678901234567890n, 1n)));
show("mul", hot(() => mul(12345678901234567890n, 3n)));
show("div", hot(() => div(12345678901234567890n, 7n)));
show("mod", hot(() => mod(12345678901234567890n, 7n)));
show("inc", hot(() => inc(12345678901234567890n)));
show("dec", hot(() => dec(-12345678901234567890n)));
show("preInc", hot(() => preInc(1n)));
show("postInc", hot(() => postInc(5n)).join());
show("postDec", hot(() => postDec(5n)).join());
show("upInc", hot(() => upInc(41n)));
// the ops with numbers too (the int and double paths stay right)
show("band num", hot((i) => band(i, 0xff)));
show("bnot num", hot((i) => bnot(i)));
show("neg num", hot((i) => neg(i + 0.5)));
show("pos num", hot((i) => pos("" + i)));
show("pow num", hot((i) => pow(2, i % 10)));
show("inc num", hot((i) => inc(i)));
show("postInc num", hot((i) => postInc(i + 0.5)).join());
// BigInts and numbers alternating at one site
console.log("band mixed", tally((i) => kind((i & 1) ? band(i, 3) : band(BigInt(i), 3n))));
console.log("neg mixed", tally((i) => kind((i & 1) ? neg(i) : neg(BigInt(i)))));
console.log("inc mixed", tally((i) => kind((i & 1) ? inc(i) : inc(BigInt(i)))));
console.log("bnot mixed", tally((i) => kind((i & 1) ? bnot(i) : bnot(BigInt(i)))));

// a BigInt with a Number throws a TypeError; unary + of a BigInt too
console.log("band err", hot(() => err(() => band(1n, 1))));
console.log("shr err", hot(() => err(() => shr(1n, 1n))));
console.log("pow err", hot(() => err(() => pow(2n, 1))));
console.log("add err", hot(() => err(() => add(1n, 1))));
console.log("orZero err", hot(() => err(() => orZero(1n, 2n))));
console.log("divZero err", hot(() => err(() => divZero(4n, 2n))));
console.log("pos err", hot(() => err(() => pos(1n))));
console.log("pow neg err", hot(() => err(() => pow(2n, -1n))));

// === by value: two equal BigInts are different cells
function eq(a, b) { return a === b }
function ne(a, b) { return a !== b }
function eqOne(x) { return x === 1n }
function sw(x) {
	switch (x) {
		case 0n: return "zero";
		case 1n: return "one";
		case 2n: return "two";
		default: return "other";
	}
}
function branchEq(a, b) { if (a === b) return "same"; return "different" }
console.log("eq", tally((i) => eq(BigInt(i % 3), BigInt(i % 3))));
console.log("eq different", tally((i) => eq(BigInt(i % 3), BigInt(i % 3 + 1))));
console.log("ne", tally((i) => ne(BigInt(i % 3), BigInt(i % 3))));
console.log("eq number", hot((i) => eq(BigInt(1), 1)));
console.log("eqOne", tally((i) => eqOne(BigInt(i % 2 + 1) - 1n + 1n - BigInt(i % 2))));
console.log("switch", tally((i) => sw(BigInt(i % 4))));
console.log("branchEq", tally((i) => branchEq(BigInt(i % 3) * 7n, BigInt(i % 3) * 7n)));
console.log("eq sym", hot((i) => eq(Symbol.iterator, Symbol.iterator)), hot((i) => eq(Symbol("a"), Symbol("a"))));
console.log("eq spec", hot((i) => eq(undefined, null)), hot((i) => eq(true, true)), hot((i) => eq(true, false)));

// typeof and ToBoolean
function ty(x) { return typeof x }
function truthy(x) { return x ? "yes" : "no" }
function not2(x) { return !!x }
console.log("typeof", hot((i) => ty(BigInt(i))));
console.log("truthy 0n", tally((i) => truthy(BigInt(i) - BigInt(i))), hot((i) => truthy(BigInt(i) + 1n)));
console.log("!!0n", hot((i) => not2(0n)), hot((i) => not2(BigInt(i) * 0n)), hot((i) => not2(-5n)));
console.log("truthy sym", hot((i) => truthy(Symbol.iterator)), hot((i) => truthy(Symbol())), hot((i) => not2(Symbol(""))));
