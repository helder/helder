// The browser modules a wasm32-wasi build needs, as the page helder builds
// for it chooses them (helder/tools/cli/Page.hx, Page.packages): each package
// of helder's whose imports.mjs names one of the module's import modules
// (hxmc_canvas, helder_core_async, ...). A test's page loads these rather than a
// list of its own, so that what the program links (a TypeScript program's
// runtime reaching helder.core.async's loop, say) is there as on a real page.
//
//   import { pageImports } from '../page-imports.mjs';
//   pageImports(bytes)  // ['core/async', 'engine/canvas', ...]: helder/<p>/imports.mjs
import { readFileSync, readdirSync, existsSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const repo = path.join(path.dirname(fileURLToPath(import.meta.url)), '..');

// a package's file by its path under helder/ ("app/os/browser.mjs": a page
// serves them so), relative to the repository
export function helderFile(rel) {
	const f = path.join(repo, 'helder', rel);
	return existsSync(f) ? path.relative(repo, f) : null;
}

// the packages, sorted by path (Page.packages' order)
export function pageImports(wasm) {
	const names = [...new Set(WebAssembly.Module.imports(new WebAssembly.Module(wasm)).map((i) => i.module))];
	const dirs = readdirSync(path.join(repo, 'helder'), {recursive: true}).filter((f) => path.basename(f) === 'imports.mjs').map((f) => path.dirname(f).split(path.sep).join('/')).sort();
	return dirs.filter((d) => {
		const s = readFileSync(path.join(repo, 'helder', d, 'imports.mjs'), 'utf8');
		return names.some((n) => new RegExp('\\b' + n + '\\b').test(s));
	});
}
