// The web's own scrolling and text input, end to end (bun run test ui-web):
// WebPage.wasm in headless Chromium, one process: a wheel over the scroll
// container scrolls it through the browser's scroll view (web.Scroll, the
// page told back), a click on the field and keys typed through the page's
// textarea mirror (Window.textInput) reach its value.
//   node tests/web/web.mjs <WebPage.wasm>
import { createServer } from 'node:http';
import { readFile } from 'node:fs/promises';
import path from 'node:path';
import { createRequire } from 'node:module';
import { fileURLToPath } from 'node:url';
import { helderFile } from '../page-imports.mjs';

const require = createRequire(import.meta.url);
let pw;
try { pw = require('playwright'); } catch { pw = require(path.join(process.execPath, '../../lib/node_modules/playwright')); }
const here = path.dirname(fileURLToPath(import.meta.url)), repo = path.join(here, '../..'), at = (rel) => path.join(repo, helderFile(rel));
const files = {
	'/page.wasm': process.argv[2],
	'/os/browser.mjs': at('os/browser.mjs'),
	'/os/imports.mjs': at('os/imports.mjs'),
	'/os/thread.mjs': at('os/thread.mjs'),
	'/os/worker.mjs': at('os/worker.mjs'),
	'/gfx/imports.mjs': at('gfx/imports.mjs'),
	'/text/imports.mjs': at('text/imports.mjs'),
	'/ui/imports.mjs': at('ui/imports.mjs'),
	'/Inter.ttf': at('text/fonts/Inter.ttf'),
};
const types = { '.mjs': 'text/javascript', '.wasm': 'application/wasm', '.ttf': 'font/ttf' };
const html = `<!doctype html><title>Web</title><body style="margin:0">
<canvas id="c" style="width: 400px; height: 300px; display: block"></canvas>
<script type="module">
import { run } from './os/browser.mjs';
window.log = [];
window.r = run('page.wasm', { imports: ['os', 'gfx', 'text', 'ui', 'async', 'canvas', 'media', 'jobs'].map((m) => m + '/imports.mjs'), canvas: 'c', gfx: 'webgl2',
	fonts: ['Inter.ttf'], stdout: (s) => window.log.push(s), stderr: (s) => window.log.push('stderr: ' + s) });
</script>`;
const server = createServer(async (req, res) => {
	const p = new URL(req.url, 'http://x').pathname;
	try {
		const b = p === '/' ? Buffer.from(html) : await readFile(files[p] ?? (p.endsWith('.mjs') && helderFile(p.slice(1)) ? path.join(repo, helderFile(p.slice(1))) : ''));
		res.writeHead(200, { 'content-type': p === '/' ? 'text/html' : types[path.extname(p)] });
		res.end(b);
	} catch {
		res.writeHead(404);
		res.end();
	}
}).listen(0);
const browser = await pw.chromium.launch({ args: ['--use-angle=swiftshader'] });
const failed = [];
try {
	const p = await browser.newPage({ viewport: { width: 400, height: 300 } });
	const errors = [];
	p.on('pageerror', (e) => errors.push(e.message));
	await p.goto(`http://localhost:${server.address().port}/`);
	try {
		await p.waitForFunction(() => window.log.some((l) => l.startsWith('ready ')), null, { timeout: 30000 });
	} catch (e) {
		throw new Error('no frame: ' + JSON.stringify(await p.evaluate(() => window.log.slice(-10))) + ' ' + errors.join('; '));
	}
	const state = () => p.evaluate(() => window.log.filter((l) => l.startsWith('state ')).pop() ?? '');
	const until = async (what, f) => {
		try { await p.waitForFunction(f, null, { timeout: 5000 }); } catch { failed.push(what + ': ' + (await state())); }
	};
	// (a wheel over the scroll container: the browser's scroll view scrolls it, the page told)
	await p.mouse.move(100, 50);
	await p.mouse.wheel(0, 120);
	await until('the scroll container scrolled by the browser', () => /box=([1-9]\d*)/.test(window.log.filter((l) => l.startsWith('state ')).pop() ?? ''));
	// (a click on the field, keys typed: through the page's textarea at its caret)
	const [x, y] = (await p.evaluate(() => window.log.find((l) => l.startsWith('ready ')))).split(' ').slice(1).map(Number);
	await p.mouse.click(x, y);
	await p.waitForTimeout(200);
	const mirror = await p.evaluate(() => document.activeElement?.tagName ?? '');
	if (mirror !== 'TEXTAREA') failed.push('the text mirror focused: ' + mirror);
	await p.keyboard.type('hi');
	await until('the field typed through the mirror', () => (window.log.filter((l) => l.startsWith('state ')).pop() ?? '').endsWith('value=hi'));
	if (errors.length > 0) failed.push('page errors: ' + errors.join('; '));
	console.log(failed.length === 0 ? 'web: the browser scrolled the container, the field typed through its mirror' : 'web: FAILED\n  ' + failed.join('\n  '));
} finally {
	await browser.close();
	server.close();
}
process.exit(failed.length === 0 ? 0 : 1);
