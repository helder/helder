// helder.scene's scenes (Scenes.hx; SCENES=a,b for some) on WebGPU, then on
// WebGL2 (forced), in headless Chromium (bun run test 3d-web), against
// <scene>.png by helder.gfx's rule (its compare.mjs): SceneWebCheck.wasm
// headless, then in a 256x192 canvas drawn by the browser's loop.
// Chromium renders with WebGPU on SwiftShader and WebGL2 on ANGLE's
// SwiftShader, as in tests/gfx/web.mjs.
//   node tests/3d/web.mjs <SceneWebCheck.wasm> [out dir]
// SCENES_WINDOW=a,b: those scenes in the window too, the others headless
// alone (CI's pull requests: the window's path, the canvas and the
// browser's loop, is the scene's own in few; every scene's in both on main);
// --shard i/n: every n-th run from the i-th (CI's jobs, a machine
// each: runs at once on one machine's cores starved SwiftShader's frames,
// a window's 3 frames near their 10 s); one run at a time.
import { takeShard } from '../shard.mjs';
import { createServer } from 'node:http';
import { readFile, writeFile, readdir } from 'node:fs/promises';
import path from 'node:path';
import { createRequire } from 'node:module';
import { fileURLToPath } from 'node:url';

const require = createRequire(import.meta.url);
let pw;
try { pw = require('playwright'); } catch { pw = require(path.join(process.execPath, '../../lib/node_modules/playwright')); }
const here = path.dirname(fileURLToPath(import.meta.url));
const args = process.argv.slice(2);
const [shard, shards] = takeShard(args);
const [wasm, out] = args;
if (!wasm) {
	console.error('usage: node web.mjs <SceneWebCheck.wasm> [out dir]');
	process.exit(2);
}
const CHROMIUM_ARGS = ['--enable-unsafe-webgpu', '--enable-features=Vulkan', '--use-vulkan=swiftshader', '--use-angle=swiftshader'];
const scenes = process.env.SCENES ? process.env.SCENES.split(',') : ['gltf', 'orbits', 'shadows', 'physics', 'instances', 'skin', 'overlay', 'textured', 'packed', 'spot', 'sky', 'lazy', 'normals', 'blend', 'walker', 'packedskin', 'packednormals', 'cascades', 'environment', 'morph', 'chains', 'packedmorph', 'bloom', 'normalgrid', 'gpuparticles', 'fog', 'poststage', 'unevenscale', 'softshadows', 'shading', 'primitives', 'toon', 'sprites', 'hemisphere', 'prepass', 'ssao', 'dof', 'tiltshift', 'outline', 'fxaa', 'lut', 'effects', 'lines', 'debugdraw', 'helpers', 'text3d', 'ssr', 'taa', 'smaa', 'motionblur', 'godrays', 'occlusion', 'physical', 'transmission', 'lights8', 'clustered', 'spotshadow', 'pointshadow', 'shadowatlas', 'lod', 'sh', 'probes', 'arealight', 'lightmap'];
const files = {
	'/test.wasm': wasm,
	'/os/browser.mjs': path.join(here, '../../src/app/helder/os/browser.mjs'),
	'/os/imports.mjs': path.join(here, '../../src/app/helder/os/imports.mjs'),
	'/gfx/imports.mjs': path.join(here, '../../src/gfx/helder/gfx/imports.mjs'),
	'/async/imports.mjs': path.join(here, '../../src/core/helder/async/imports.mjs'),
	'/compare.mjs': path.join(here, '../gfx/compare.mjs'),
};
// (the packed samples draw the glTF ones' frames)
for (const s of scenes) files[`/${s}.png`] = path.join(here, `${s === 'packed' ? 'gltf' : s === 'lazy' || s === 'packedskin' ? 'skin' : s === 'packednormals' ? 'normals' : s === 'packedmorph' ? 'morph' : s}.png`);
// (the files the build put beside the module, Model.of's: fetched by browser.mjs before main)
const manifest = wasm + '.assets.json';
let assets = false;
try {
	const list = JSON.parse(await readFile(manifest, 'utf8'));
	files['/test.wasm.assets.json'] = manifest;
	for (const p of list) files['/' + p] = path.join(path.dirname(wasm), p);
	// (and the files a program loads itself: Model.of(path, Lazy), fetched at run time)
	const walk = async (rel) => {
		for (const e of await readdir(path.join(path.dirname(wasm), rel), { withFileTypes: true }).catch(() => []))
			if (e.isDirectory()) await walk(rel + '/' + e.name); else files['/' + rel + '/' + e.name] = path.join(path.dirname(wasm), rel, e.name);
	};
	await walk('assets');
	assets = true;
	console.log(`web.mjs: ${list.length} files fetched before main: ${list.join(', ')}`);
} catch {}
const types = { '.mjs': 'text/javascript', '.wasm': 'application/wasm', '.png': 'image/png', '.json': 'application/json', '.glb': 'model/gltf-binary' };
const page = `<!doctype html><title>SceneWebCheck</title>
<canvas id="c" style="width: 256px; height: 192px; display: block"></canvas>
<script type="module">
import { run } from './os/browser.mjs';
import { decode, compare } from './compare.mjs';
const log = [];
window.log = log;
window.start = async (gfx, mode, scene) => {
	const golden = await decode(scene + '.png');
	const r = await run('test.wasm', { imports: ['os/imports.mjs', 'gfx/imports.mjs', 'async/imports.mjs'], canvas: 'c', gfx, args: [mode, scene], ${assets ? "assets: 'test.wasm.assets.json'," : ''} stdout: (s) => log.push(s), stderr: (s) => log.push('stderr: ' + s) });
	log.push('exit ' + r.exitCode);
	if (r.host.gfx.backend !== gfx) return { ok: false, text: gfx + ' ' + mode + ': on ' + r.host.gfx.backend };
	if (mode === 'window') {
		const t0 = performance.now();
		while (!log.some((l) => l.startsWith('SceneWebCheck: window:')) && performance.now() - t0 < 10000) await new Promise((f) => setTimeout(f, 50));
	}
	const px = await r.host.gfx.readPixels();
	window.pixels = Array.from(px.data);
	// (probes on WebGPU: its prefilter's dispatch and its captures' mips
	// within 3 to 9 levels of the other APIs', over the floor's reflection)
	const loose = { probes: { webgpu: 10 } };
	return compare(scene + ' ' + gfx + ' ' + mode, px, golden, undefined, loose[scene]?.[gfx]);
};
</script>`;
const server = createServer(async (req, res) => {
	const p = new URL(req.url, 'http://x').pathname;
	try {
		const b = p === '/' ? Buffer.from(page) : await readFile(files[p]);
		res.writeHead(200, { 'content-type': p === '/' ? 'text/html' : types[path.extname(p)] });
		res.end(b);
	} catch {
		res.writeHead(404);
		res.end();
	}
}).listen(0);
const url = `http://localhost:${server.address().port}/`;
const windowed = process.env.SCENES_WINDOW ? process.env.SCENES_WINDOW.split(',') : null;
// (a lazy scene in a window only: headless, main draws once, before its files load)
const runs = scenes.flatMap((s) => [[s, 'webgpu', 'headless'], [s, 'webgpu', 'window'], [s, 'webgl2', 'headless'], [s, 'webgl2', 'window']])
	.filter(([s, , m]) => s !== 'lazy' || m === 'window')
	.filter(([s, , m]) => m !== 'window' || !windowed || windowed.includes(s) || s === 'lazy')
	.filter((_, k) => k % shards === shard);
const browser = await pw.chromium.launch({ args: CHROMIUM_ARGS });
console.log(`web.mjs: chromium ${browser.version()}, ${runs.length} runs${shards > 1 ? ` (shard ${shard} of ${shards})` : ''}${windowed ? `, in a window: ${windowed.join(', ')}` : ''}`);
let failed = 0;
const t0 = Date.now();
async function one([scene, gfx, mode]) {
	const started = Date.now();
	const p = await browser.newPage({ viewport: { width: 400, height: 300 } });
	const errors = [];
	p.on('pageerror', (e) => errors.push(e.message));
	p.on('console', (m) => m.type() === 'error' && errors.push(m.text()));
	await p.goto(url);
	const r = await p.evaluate(([g, m, s]) => window.start(g, m, s), [gfx, mode, scene]).catch((e) => ({ ok: false, text: e.message.split('\n')[0] }));
	const api = gfx === 'webgpu' ? 'WebGPU' : 'WebGL2';
	const expect = [mode === 'window' ? `SceneWebCheck: window: 3 frames (${api})` : `SceneWebCheck: headless: 256x192 (${api})`];
	const log = await p.evaluate(() => window.log);
	if (out) {
		const png = await p.evaluate(async () => {
			const c = new OffscreenCanvas(256, 192), g = c.getContext('2d');
			g.putImageData(new ImageData(new Uint8ClampedArray(window.pixels ?? new Array(256 * 192 * 4).fill(0)), 256, 192), 0, 0);
			return Array.from(new Uint8Array(await (await c.convertToBlob()).arrayBuffer()));
		});
		await writeFile(path.join(out, `${scene}-${gfx}-${mode}.png`), Buffer.from(png));
	}
	const missing = expect.filter((e) => !log.some((l) => l.startsWith(e)));
	const ok = r.ok && missing.length === 0 && errors.length === 0 && log.includes('exit 0');
	if (!ok) failed++;
	console.log([`web.mjs: ${r.text}${ok ? '' : ' FAILED'} (${Date.now() - started} ms)`, ...log.map((l) => '  ' + l), ...missing.map((m) => '  missing: ' + m), ...errors.map((e) => '  error: ' + e)].join('\n'));
	await p.close();
}
for (const r of runs) await one(r);
console.log(`web.mjs: ${runs.length} runs in ${Math.round((Date.now() - t0) / 1000)} s${failed ? `, ${failed} failed` : ''}`);
await browser.close();
server.close();
process.exit(failed ? 1 : 0);
