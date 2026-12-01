// The browser modules a wasm32-wasi build needs, as the page helder builds
// for it chooses them (tools/helder/cli/Page.hx, Page.packages): each package
// of helder's whose imports.mjs names one of the module's import modules
// (hxmc_canvas, helder_async, ...). A test's page loads these rather than a
// list of its own, so that what the program links (a TypeScript program's
// runtime reaching helder.async's loop, say) is there as on a real page.
//
//   import { pageImports } from '../page-imports.mjs';
//   pageImports(bytes)  // ['canvas', 'async', ...]: helder/<p>/imports.mjs in a root
import { readFileSync, readdirSync, existsSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { roots, dirs } from '../tools/helder/cli/roots.mjs';

const repo = path.join(path.dirname(fileURLToPath(import.meta.url)), '..');

// a package's file by its flat path ("os/browser.mjs"), in whichever of
// helder's roots has it (a page serves them so: helder/<package>/), relative
// to the repository
export function helderFile(rel) {
	const pkg = rel.split('/')[0];
	for (const d of dirs(repo, pkg)) {
		const f = path.join(d, rel.slice(pkg.length + 1));
		if (existsSync(f)) return path.relative(repo, f);
	}
	return null;
}

// the packages, sorted by name (Page.packages' order)
export function pageImports(wasm) {
	const names = [...new Set(WebAssembly.Module.imports(new WebAssembly.Module(wasm)).map((i) => i.module))];
	const out = [];
	const packages = [...new Set(roots(repo).flatMap((r) => existsSync(path.join(r, 'helder')) ? readdirSync(path.join(r, 'helder')) : []))].sort();
	for (const d of packages) {
		const rel = helderFile(`${d}/imports.mjs`);
		if (rel == null) continue;
		const f = path.join(repo, rel);
		const s = readFileSync(f, 'utf8');
		if (names.some((n) => new RegExp('\\b' + n + '\\b').test(s))) out.push(d);
	}
	return out;
}
