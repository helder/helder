// helder's libraries (each folder under helder/, a platform's under
// helder/platform/) against their code:
// - each library's index.ts re-exports every module of it marked
//   @:typescript, directly or through an index.ts it re-exports, but one
//   marked @:typescript.internal too (declared for the signatures naming
//   it); one missing fails
// - the libraries each one's Haxe names a module of (helder.x.Y, a
//   package's module in the library that has it) are its uses, printed with
//   the cycles among them: what the web-shape work untangles
//   node tests/libraries.mjs
import fs from 'node:fs';
import path from 'node:path';

const LIBS = ['helder', 'helder/platform'];
const libs = LIBS.flatMap((d) => fs.readdirSync(d).map((n) => `${d}/${n}`))
	.filter((l) => fs.statSync(l).isDirectory() && l !== 'helder/platform').sort();
const name = (l) => l.slice('helder/'.length);
const files = (d) => fs.readdirSync(d, { recursive: true }).map((f) => path.join(d, f).split(path.sep).join('/'));
const sources = (l) => files(l).filter((f) => f.endsWith('.hx') && !f.endsWith('.test.hx'));

// (the .hx files an index.ts reaches: its re-exports and imports, the index.ts files it re-exports in turn)
function reached(index, out = new Set()) {
	if (!fs.existsSync(index) || out.has(index)) return out;
	out.add(index);
	for (const m of fs.readFileSync(index, 'utf8').matchAll(/from\s+["'](\.[^"']*)["']/g)) {
		const target = path.join(path.dirname(index), m[1]).split(path.sep).join('/');
		if (target.endsWith('.hx')) out.add(target);
		else for (const f of [`${target}.ts`, `${target}/index.ts`]) if (fs.existsSync(f)) reached(f, out);
	}
	return out;
}
let bad = 0;
for (const l of libs) {
	const has = reached(`${l}/index.ts`);
	// (a nested index.ts of its own, a subpath's: helder/tools/test)
	for (const f of files(l)) if (f.endsWith('/index.ts')) reached(f, has);
	for (const f of sources(l)) {
		const text = fs.readFileSync(f, 'utf8');
		if (!/^[ \t]*@:typescript\b/m.test(text) || has.has(f)) continue;
		if (/^[ \t]*@:typescript\.internal\b/m.test(text)) continue;
		console.log(`libraries: ${f} is marked @:typescript, but ${l}/index.ts does not re-export it`);
		bad++;
	}
}

// (a module, helder/a/b/C.hx, by its library; a package's libraries)
const modules = new Map(), packages = new Map();
for (const l of libs)
	for (const f of sources(l)) {
		modules.set(f, l);
		const pkg = path.dirname(f);
		packages.set(pkg, new Set([...(packages.get(pkg) ?? []), l]));
	}
function owners(ref) {
	const parts = ref.split('.');
	for (let k = parts.length; k > 1; k--) {
		const m = modules.get(parts.slice(0, k).join('/') + '.hx');
		if (m) return [m];
	}
	for (let k = parts.length; k > 1; k--) {
		const p = packages.get(parts.slice(0, k).join('/'));
		if (p && p.size == 1) return [...p];
		if (p) return [];
	}
	return [];
}
const uses = new Map();
for (const l of libs) {
	const out = new Set();
	for (const f of sources(l)) {
		// (an @:allow or @:access names who may reach in, not what it uses)
		const s = fs.readFileSync(f, 'utf8').replace(/\/\/.*$/gm, '').replace(/"(?:\\.|[^"\\])*"/g, '""').replace(/@:(allow|access)\([^)]*\)/g, '');
		for (const m of s.matchAll(/\bhelder(?:\.[a-z]\w*)+(?:\.[A-Z]\w*)?/g))
			for (const o of owners(m[0])) if (o !== l) out.add(name(o));
	}
	uses.set(name(l), [...out].sort());
}
for (const [l, us] of uses) console.log(`libraries: ${l} uses ${us.join(', ') || 'nothing'}`);
const cycles = [];
for (const [a, us] of uses) for (const b of us) if (a < b && (uses.get(b) ?? []).includes(a)) cycles.push(`${a} <-> ${b}`);
console.log(`libraries: ${libs.length}, ${bad ? bad + ' marked modules no index.ts re-exports' : 'every marked module re-exported'}; cycles: ${cycles.join(', ') || 'none'}`);
process.exit(bad ? 1 : 0);
