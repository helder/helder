// A TypeScript build writes helder's declaration files again when its stamp is
// stale (helder.tsc.Generator): on a copy of src (HELDER_SRC) and a cache
// of its own (HELDER_CACHE), a program built after an edit of a Haxe comment
// the declarations print sees it in helder/app's (in the cache); a build with
// nothing changed writes nothing; one linked into node_modules (apps/tables')
// and a copy installed under it are written, into the cache only.
//
//   node tests/typescript/stamp.mjs
import fs from 'node:fs';
import path from 'node:path';
import {spawnSync} from 'node:child_process';
import assert from 'node:assert/strict';

const built = spawnSync(process.execPath, ['tools/helder/compiler/build.mjs', '--quiet'], {encoding: 'utf8', stdio: ['ignore', 'pipe', 'inherit']});
if (built.status !== 0) process.exit(1);
const compiler = built.stdout.trim();
const work = path.resolve(`bin/typescript/stamp-${process.pid}`);
fs.rmSync(work, {recursive: true, force: true});
fs.mkdirSync(work, {recursive: true});
const cache = `${work}/cache`, main = `${work}/main.ts`;
fs.writeFileSync(main, 'console.log("hello")\n');
// (every root package.json's haxe.classPath lists, by its first directory)
const tops = new Set(JSON.parse(fs.readFileSync('package.json', 'utf8')).haxe.classPath.map((c) => c.split('/')[0]));
for (const d of [...tops, 'package.json']) fs.cpSync(d, `${work}/repo/${d}`, {recursive: true});

const doc = 'src/app/helder/view/Script.hx';
function edit(src, from, to) {
	const f = `${src}/${doc.slice(4)}`;
	fs.writeFileSync(f, fs.readFileSync(f, 'utf8').replace(from, to));
}
function build(src) {
	const r = spawnSync(compiler, [main, '-o', `${work}/main`], {encoding: 'utf8', env: {...process.env, HELDER_SRC: src, HELDER_CACHE: cache}});
	assert.equal(r.status, 0, `build with ${src}\n${r.stdout}\n${r.stderr}`);
}
// (the stamps; helder/app's declarations, in the cache: the newest written)
const stamps = () => fs.existsSync(`${cache}/declarations`) ? fs.readdirSync(`${cache}/declarations`).filter((f) => !f.endsWith('.d')) : [];
const app = () => fs.readdirSync(`${cache}/declarations`).filter((f) => f.endsWith('.d')).map((d) => `${cache}/declarations/${d}/app.d.ts`)
	.filter((f) => fs.existsSync(f)).sort((a, b) => fs.statSync(b).mtimeMs - fs.statSync(a).mtimeMs)[0];
const text = () => fs.readFileSync(app(), 'utf8');
const mtime = () => fs.statSync(app()).mtimeMs;

try {
	const src = `${work}/repo/src`;
	// (no stamp: written, the same files)
	build(src);
	assert.equal(stamps().length, 1, 'a stamp written');
	assert.match(text(), /export declare function signal/, 'helder/app\'s declarations written');
	// (stale: a comment the declarations print, edited)
	edit(src, 'what it reads, read back as written', 'what it reads (edited), read back as written');
	build(src);
	assert.match(text(), /what it reads \(edited\),/, 'written again after the edit');
	// (fresh: nothing written)
	const before = mtime(), stamp = fs.readFileSync(`${cache}/declarations/${stamps()[0]}`, 'utf8');
	build(src);
	assert.equal(mtime(), before, 'not written when fresh');
	assert.equal(fs.readFileSync(`${cache}/declarations/${stamps()[0]}`, 'utf8'), stamp, 'the stamp unchanged');
	// (linked into a package's node_modules, its real path the copy's: written)
	fs.mkdirSync(`${work}/app/node_modules`, {recursive: true});
	fs.symlinkSync(`${work}/repo`, `${work}/app/node_modules/helder`, 'dir');
	edit(src, 'what it reads (edited),', 'what it reads (linked),');
	build(`${work}/app/node_modules/helder/src`);
	assert.match(text(), /what it reads \(linked\),/, 'written through a link');
	fs.rmSync(`${work}/app/node_modules/helder`);
	// (installed: under node_modules, never written)
	fs.mkdirSync(`${work}/pkg/node_modules`, {recursive: true});
	fs.renameSync(`${work}/repo`, `${work}/pkg/node_modules/helder`);
	const installed = `${work}/pkg/node_modules/helder/src`;
	edit(installed, 'what it reads (linked),', 'what it reads (installed),');
	build(installed);
	assert.match(text(), /what it reads \(installed\),/, 'a package installed: its declarations written into the cache');
	assert.ok(!fs.existsSync(`${installed}/app/haxe.d.ts`), 'nothing written into the package');
	console.log('PASS declarations (stale: written again; fresh: untouched; linked: written; installed: into the cache, not the package)');
} finally {
	fs.rmSync(work, {recursive: true, force: true});
}
