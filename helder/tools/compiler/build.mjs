// Builds helder's compiler, hxmc's compiler with helder's hooks and frontends
// (helder.tools.compiler.Compiler: markup in any function, helder.js), for
// the installed @hxmc/cli, and prints its path:
// node helder/tools/compiler/build.mjs [--quiet] (--sources: hxmc's sources'
// path instead, for tests that link them too; --target <hxmc target> -o
// <file>: built for that target into that file, not the cache, as the npm
// packages' is: helder/tools/cli/npm.mjs)
//
// It links hxmc's compiler sources: @hxmc/source, at @hxmc/cli's version,
// or HXMC_SRC naming a checkout. The executable is kept in the user's cache
// per hxmc version and per hash of helder.tools.compiler's and helder.js's sources.
import {spawnSync} from 'node:child_process';
import crypto from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import process from 'node:process';
import {fileURLToPath} from 'node:url';
import {roots as helderRoots} from '../cli/roots.mjs';

// (helder's roots: package.json's haxe.classPath, the libraries' and the tools')
const repo = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../../..');
const roots = helderRoots(repo);
const src = repo;
const quiet = process.argv.includes('--quiet');
const option = flag => process.argv.includes(flag) ? process.argv[process.argv.indexOf(flag) + 1] : null;
const target = option('--target'), out = option('-o');
const log = m => { if (!quiet) console.error(m); };

function find(rel) {
	for (let d = process.cwd(); ; d = path.dirname(d)) {
		if (fs.existsSync(path.join(d, rel))) return path.join(d, rel);
		if (path.dirname(d) === d) break;
	}
	for (let d = src; ; d = path.dirname(d)) {
		if (fs.existsSync(path.join(d, rel))) return path.join(d, rel);
		if (path.dirname(d) === d) return null;
	}
}
const cli = find('node_modules/@hxmc/cli/package.json');
if (!cli) throw new Error('helder\'s compiler: @hxmc/cli is not installed');
const version = JSON.parse(fs.readFileSync(cli, 'utf8')).version;
const cache = process.env.HELDER_CACHE ?? (process.platform === 'win32' ? path.join(process.env.LOCALAPPDATA ?? os.homedir(), 'helder', 'cache')
	: process.platform === 'darwin' ? path.join(os.homedir(), 'Library/Caches/helder') : path.join(process.env.XDG_CACHE_HOME ?? path.join(os.homedir(), '.cache'), 'helder'));

let hxmc = process.env.HXMC_SRC;
if (!hxmc) {
	const source = find('node_modules/@hxmc/source/package.json');
	if (!source) throw new Error(`helder's compiler: @hxmc/source is not installed (add @hxmc/source@${version}, or set HXMC_SRC to hxmc's sources)`);
	const sourceVersion = JSON.parse(fs.readFileSync(source, 'utf8')).version;
	if (sourceVersion !== version) throw new Error(`helder's compiler: @hxmc/source ${sourceVersion} does not match @hxmc/cli ${version}`);
	hxmc = path.dirname(source);
}

if (process.argv.includes('--sources')) {
	console.log(hxmc);
	process.exit(0);
}

function hashTree(dir, h) {
	for (const e of fs.readdirSync(dir, {withFileTypes: true}).sort((a, b) => a.name < b.name ? -1 : 1)) {
		const p = path.join(dir, e.name);
		// (helder.tools.compiler.service: the library's side, not the compiler's)
		if (e.isDirectory() && e.name !== 'service') hashTree(p, h);
		else if (e.name.endsWith('.hx')) h.update(e.name).update(fs.readFileSync(p));
	}
	return h;
}
const key = ['helder/core/compiler', 'helder/tools/compiler', 'helder/tools/tsc', 'helder/js', 'helder/gfx/shader', 'helder/core/math', 'helder/app/dev', 'helder/tools/dev', 'helder/core/jobs', 'helder/app/asset', 'helder/core/css', 'helder/engine/css', 'helder/tools/pack'].flatMap((pkg) => roots.map((r) => [pkg, path.join(r, pkg)])).filter(([, d]) => fs.existsSync(d)).reduce((h, [pkg, d]) => hashTree(d, h.update(pkg)), crypto.createHash('sha256')).update(version).update(hxmc);
// (a checkout of hxmc's sources, HXMC_SRC: its compiler's sources too, edited between builds)
if (process.env.HXMC_SRC) hashTree(path.join(hxmc, 'hxmc/src/hxmc'), key);
const tag = key.digest('hex').slice(0, 16);
const exe = out ? path.resolve(out) : path.join(cache, 'compiler', tag, process.platform === 'win32' ? 'helder-compiler.exe' : 'helder-compiler');
if (out || !fs.existsSync(exe)) {
	const t0 = Date.now();
	fs.mkdirSync(path.dirname(exe), {recursive: true});
	// (Windows: hxmc names an executable .exe, so the temporary one ends so)
	const tmp = exe.replace(/(\.exe)?$/, `.${process.pid}$1`);
	const launcher = path.join(path.dirname(cli), 'hxmc/bootstrap/haxe.mjs');
	const linux = target ? target.startsWith('linux') : process.platform === 'linux';
	const args = [...roots.flatMap((r) => ['-cp', r]), '-cp', path.join(hxmc, 'haxe/src'), '-cp', path.join(hxmc, 'hxmc/src'), '-main', 'helder.tools.compiler.Compiler',
		'-D', 'disable-parallelism', '-D', 'hih_no_generators', '-D', 'hxmc.markup-braces', '-D', 'helder.soft', ...(linux ? ['-D', 'hxmc.libc=glibc'] : []), ...(target ? ['-D', `hxmc.target=${target}`] : []),
		'-D', `helder.os=${target ? target.split('-')[0] : {darwin: 'macos', win32: 'windows'}[process.platform] ?? 'linux'}`, '--custom-target', `hxmc=${tmp}`];
	log(`building helder's compiler (hxmc ${version}${target ? `, ${target}` : ''})`);
	const b = spawnSync(process.execPath, [launcher, ...args], {encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe']});
	if (b.status !== 0) {
		process.stderr.write(b.stdout + b.stderr);
		process.exit(1);
	}
	const built = fs.existsSync(tmp) ? tmp : `${tmp}.exe`;
	// (another build of the same sources may have put its compiler there as this one ran, and be running it: kept,
	// not renamed over, else its /proc/self/exe reads "(deleted)" and resolving it throws)
	if (out) fs.renameSync(built, exe);
	else {
		try {
			fs.linkSync(built, exe);
		} catch (e) {
			if (e.code !== 'EEXIST') fs.renameSync(built, exe);
		}
		fs.rmSync(built, {force: true});
	}
	// (a Mir host's symbols, for people: nothing reads them)
	fs.rmSync(`${tmp}.syms`, {force: true});
	log(`built ${exe} in ${((Date.now() - t0) / 1000).toFixed(1)} s`);
}
console.log(exe);
