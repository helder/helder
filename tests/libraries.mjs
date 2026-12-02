// The libraries' manifests (helder/<library>/library.json) against their code: the roots each one's Haxe
// names a module of (helder.x.Y, a package's module in the root that has
// it) are its `uses`; one missing fails, so the roots a build joins
// (helder.tools.cli.Entry: a target's platform, scene by use) stay enough. The
// cycles are printed: what the web-shape work untangles.
//   node tests/libraries.mjs            the check
//   node tests/libraries.mjs --write    the uses written from the code
import fs from 'node:fs';
import path from 'node:path';

// (each library a folder under helder/ with its library.json: helder/app, helder/platform/apple)
const roots = ['helder', 'helder/platform'].flatMap((d) => fs.readdirSync(d).map((n) => `${d}/${n}`)).filter((r) => fs.existsSync(`${r}/library.json`)).sort();
const name = (r) => JSON.parse(fs.readFileSync(`${r}/library.json`, 'utf8')).name;
const files = (d) => fs.readdirSync(d, { recursive: true }).map((f) => path.join(d, f));
// (a module, helder/a/b/C.hx, by its library; a package's libraries)
const modules = new Map(), packages = new Map();
for (const r of roots)
	for (const f of files(r).filter((f) => f.endsWith('.hx'))) {
		const rel = f.split(path.sep).join('/');
		modules.set(rel, r);
		const pkg = path.dirname(rel);
		packages.set(pkg, new Set([...(packages.get(pkg) ?? []), r]));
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
for (const r of roots) {
	const out = new Set();
	for (const f of files(r).filter((f) => f.endsWith('.hx') && !f.endsWith('.test.hx'))) {
		// (an @:allow or @:access names who may reach in, not what it uses)
		const s = fs.readFileSync(f, 'utf8').replace(/\/\/.*$/gm, '').replace(/"(?:\\.|[^"\\])*"/g, '""').replace(/@:(allow|access)\([^)]*\)/g, '');
		for (const m of s.matchAll(/\bhelder(?:\.[a-z]\w*)+(?:\.[A-Z]\w*)?/g))
			for (const o of owners(m[0])) if (o !== r) out.add(name(o));
	}
	uses.set(r, [...out].sort());
}
let bad = 0;
for (const r of roots) {
	const file = `${r}/library.json`, m = JSON.parse(fs.readFileSync(file, 'utf8'));
	if (process.argv.includes('--write')) {
		m.uses = uses.get(r);
		fs.writeFileSync(file, JSON.stringify(m, null, 2) + '\n');
		continue;
	}
	const missing = uses.get(r).filter((u) => !(m.uses ?? []).includes(u));
	if (missing.length) {
		console.log(`libraries: ${m.name} uses ${missing.join(', ')}, which its library.json does not list (node tests/libraries.mjs --write)`);
		bad++;
	}
}
const of = new Map(roots.map((r) => [name(r), uses.get(r)]));
const cycles = [];
for (const [a, us] of of) for (const b of us) if (a < b && (of.get(b) ?? []).includes(a)) cycles.push(`${a} <-> ${b}`);
console.log(`libraries: ${roots.length} roots, ${bad ? bad + ' manifests short' : 'their uses as their code has them'}; cycles: ${cycles.join(', ') || 'none'}`);
process.exit(bad ? 1 : 0);
