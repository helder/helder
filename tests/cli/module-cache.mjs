// hxmc's module cache never hands a build a typed module made for another:
// a console program built with one cache (its own HXMC_CACHE, no compile
// server), run after each change, prints what a build of the change
// prints. Its library on another class path edited (as helder's own
// modules are to a program), a define its code reads, another target
// (wasm32-wasi, run by node) and back, a dev build and back; a build
// again restores its modules. The cli lane:
//   node tests/cli/module-cache.mjs <helder>
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import process from 'node:process';

const helder = path.resolve(process.argv[2] ?? 'bin/cli/helder');
const dir = path.resolve('bin/cli/module-cache');
const cache = path.join(dir, 'cache');
fs.rmSync(dir, { recursive: true, force: true });
fs.mkdirSync(path.join(dir, 'lib'), { recursive: true });

const lib = path.join(dir, 'lib/Lib.hx');
const write = (f, s) => fs.writeFileSync(path.join(dir, f), s);
write('Main.hx', `class Main {
	static function main() {
		var flag = #if probe_flag "flag" #else "noflag" #end;
		var mode = #if hxmc.dev "dev" #else "release" #end;
		Sys.println(Lib.name() + " " + flag + " " + mode + " " + StringTools.hex(helder.core.css.CssColors.argb("rebeccapurple"), 8));
	}
}
`);
const libText = (name) => `class Lib {\n\tpublic static function name():String return "${name}";\n}\n`;
fs.writeFileSync(lib, libText('one'));
// (a project of its own: its helder.hxml, not the checkout's)
write('package.json', '{"name": "module-cache"}\n');
// (its class path absolute: the compiler runs in the working directory)
const hxml = (extra = []) => write('helder.hxml', [`-cp ${path.join(dir, 'lib')}`, ...extra].join('\n') + '\n');

let failures = 0;
const check = (what, ok, detail = '') => {
	console.log(`${ok ? 'ok  ' : 'FAIL'}  ${what}${ok || !detail ? '' : '\n' + detail}`);
	if (!ok) failures++;
};

// a build (the cache's summary in its output) and its program's line
function build(target, out) {
	const args = ['build', path.join(dir, 'Main.hx'), '-o', out, ...(target ? ['--target', target] : [])];
	const r = spawnSync(helder, args, {
		encoding: 'utf8',
		env: { ...process.env, HXMC_CACHE: cache, HELDER_BUILD_SERVER: '0', HXMC_STATS: '1', HELDER_BACKGROUND: '1' }
	});
	const log = (r.stdout ?? '') + (r.stderr ?? '');
	if (r.status !== 0) return { log, line: null };
	const exe = target === 'wasm32-wasi' ? fs.readdirSync(path.dirname(out)).map((f) => path.join(path.dirname(out), f)).find((f) => f.startsWith(out) && f.endsWith('.wasm')) ?? out : out;
	const run = target === 'wasm32-wasi'
		? spawnSync(process.execPath, ['--stack-size=65500', path.resolve('tests/wasi.mjs'), exe], { encoding: 'utf8' })
		: spawnSync(exe, [], { encoding: 'utf8' });
	return { log, line: (run.stdout ?? '').trim() };
}

const valid = (log) => Number(/verdicts: (\d+) valid/.exec(log)?.[1] ?? 0);
const refused = (log) => /module cache not used/.exec(log)?.[0];

let n = 0;
function step(what, expected, target) {
	const b = build(target, path.join(dir, `out-${n++}`));
	check(`${what}: ${expected}`, b.line === expected, b.line === null ? b.log.slice(-3000) : `printed: ${b.line}`);
	return b;
}

const purple = 'FF663399';
hxml();
step('cold', `one noflag release ${purple}`);
const warm = step('warm', `one noflag release ${purple}`);
// (an hxmc that keeps no module cache with init macros has nothing to restore)
if (refused(warm.log)) console.log(`(${refused(warm.log)}: nothing restored to check)`);
else check(`warm: restored (${valid(warm.log)} modules)`, valid(warm.log) > 100, warm.log.slice(-2000));
fs.writeFileSync(lib, libText('two'));
step('the library edited', `two noflag release ${purple}`);
hxml(['-D probe_flag']);
step('a define its code reads', `two flag release ${purple}`);
step('another target', `two flag release ${purple}`, 'wasm32-wasi');
step('back to this machine', `two flag release ${purple}`);
hxml(['-D probe_flag', '-D hxmc.dev']);
step('a dev build', `two flag dev ${purple}`);
hxml(['-D probe_flag']);
step('a release build again', `two flag release ${purple}`);
fs.writeFileSync(lib, libText('one'));
hxml();
step('back', `one noflag release ${purple}`);
const again = step('back, warm', `one noflag release ${purple}`);
if (!refused(again.log)) check(`back, warm: restored (${valid(again.log)} modules)`, valid(again.log) > 100, again.log.slice(-2000));

console.log(failures === 0 ? 'module cache: all checks passed' : `module cache: ${failures} failed`);
if (failures === 0) fs.rmSync(dir, { recursive: true, force: true });
process.exit(failures === 0 ? 0 : 1);
