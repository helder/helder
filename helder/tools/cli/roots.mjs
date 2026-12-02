// helder's class paths, as helder.tools.compiler.Roots reads them: its
// package.json's haxe.classPath (the libraries' roots under src/, each
// platform's, scene's in a checkout, tools'), absolute; a package's
// directories across them (helder/<name>: a page serves them by package)
import fs from 'node:fs';
import path from 'node:path';

export function roots(home) {
	const json = JSON.parse(fs.readFileSync(path.join(home, 'package.json'), 'utf8'));
	return json.haxe.classPath.map((c) => path.join(home, c)).filter((d) => fs.existsSync(d));
}

export const cps = (home) => roots(home).flatMap((r) => ['-cp', r]);

export const dirs = (home, pkg) => roots(home).map((r) => path.join(r, 'helder', pkg)).filter((d) => fs.existsSync(d));
