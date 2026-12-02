// `helder dev` of a hello world in a real window (macOS: in the dev host),
// each edit timed from its save to the window showing it, read from what
// the window server shows (the devtools' Ui.capture: the presented
// frame, not the program's own): a text literal patched, a CSS module's
// colour swapped, an element added (a build). The bounds: a patch or a
// sheet shown within a second, a build within its own time and a second.
//   node tests/cli/window.mjs <helder> <work dir>
import { spawn } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const [helder, work] = process.argv.slice(2);
const repo = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../..');
if (process.platform !== 'darwin') {
	console.log('window: macOS only (Ui.capture)');
	process.exit(0);
}
let failures = 0;
const check = (what, ok, detail = '') => {
	console.log((ok ? 'ok   ' : 'FAIL ') + what + (ok || !detail ? '' : ': ' + detail));
	if (!ok) failures++;
};

fs.rmSync(work, { recursive: true, force: true });
fs.mkdirSync(work, { recursive: true });
for (const f of ['test.tsx', 'app.module.css']) fs.copyFileSync(path.join(repo, 'tests/cli/hello', f), path.join(work, f));
// (written beside and renamed over, as editors save)
const edit = (name, f) => {
	const file = path.join(work, name), s = fs.readFileSync(file, 'utf8'), t = f(s);
	if (t === s) throw new Error('the edit changed nothing');
	fs.writeFileSync(file + '.tmp', t);
	fs.renameSync(file + '.tmp', file);
	return performance.now();
};

const lines = [];
const dev = spawn(path.resolve(helder), ['dev', 'test.tsx'], { cwd: work, stdio: ['ignore', 'pipe', 'pipe'], env: { ...process.env, HELDER_BACKGROUND: '1' } });
for (const s of [dev.stdout, dev.stderr]) {
	let buf = '';
	s.on('data', (d) => {
		buf += d;
		let nl;
		while ((nl = buf.indexOf('\n')) >= 0) {
			lines.push(buf.slice(0, nl));
			if (process.env.DEV_VERBOSE) console.log('  | ' + buf.slice(0, nl));
			buf = buf.slice(nl + 1);
		}
	});
}
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

// a tool on helder dev's devtools: requests by id
let ws = null, serial = 0;
const waiting = new Map();
const connect = async (port) => {
	ws = new WebSocket(`ws://127.0.0.1:${port}/__helder/devtools`);
	ws.onmessage = (e) => {
		const m = JSON.parse(e.data);
		if (m.id != null && waiting.has(m.id)) {
			waiting.get(m.id)(m);
			waiting.delete(m.id);
		}
		// (HELDER_DEV_PHASES=1: where a build's time went)
		if (m.method === 'Runtime.built' && m.params?.phases) console.log('  build phases: ' + JSON.stringify(m.params.phases));
	};
	await new Promise((r, j) => { ws.onopen = r; ws.onerror = () => j(new Error('the WebSocket failed')); });
	await call('Runtime.hello', { protocol: 1, client: 'window.mjs' });
};
const call = (method, params = {}) => new Promise((r, j) => {
	const n = ++serial;
	const timer = setTimeout(() => j(new Error(`no answer to ${method}`)), 20000);
	waiting.set(n, (m) => { clearTimeout(timer); r(m); });
	ws.send(JSON.stringify({ jsonrpc: '2.0', id: n, method, params }));
});

// the window as shown (Ui.capture: the window server's pixels of it), counted by kind (red, blue, dark: text)
const shot = path.resolve(work, 'shot.rgba');
let looks = 0, lookMs = 0;
const look = async () => {
	const t = performance.now();
	const r = await call('Ui.capture', { file: shot });
	looks++;
	lookMs += performance.now() - t;
	if (!r.result?.width) return null;
	const b = fs.readFileSync(shot), w = b.readUInt32LE(0), h = b.readUInt32LE(4);
	let red = 0, blue = 0, dark = 0;
	for (let p = 8; p < 8 + w * h * 4; p += 4) {
		const R = b[p], G = b[p + 1], B = b[p + 2];
		if (R > 200 && G < 60 && B < 60) red++;
		else if (B > 200 && R < 60 && G < 60) blue++;
		else if (R < 80 && G < 80 && B < 80) dark++;
	}
	return { red, blue, dark };
};
// (from t0 to the first look where shown(counts), in ms; null past ms)
const until = async (t0, shown, ms) => {
	while (performance.now() - t0 < ms) {
		const c = await look();
		if (c && shown(c)) return { ms: Math.round(performance.now() - t0), c };
		await sleep(20);
	}
	return null;
};

try {
	const t0 = performance.now();
	let port = null;
	while (performance.now() - t0 < 240000 && port == null) {
		port = lines.map((l) => /devtools ws:\/\/[^:]+:(\d+)\//.exec(l)).find(Boolean)?.[1];
		await sleep(100);
	}
	await connect(Number(port));
	const first = await until(performance.now(), (c) => c.red > 1000, 240000);
	check('the first frame: the div red', first != null, lines.slice(-20).join('\n'));
	if (first == null) throw new Error('no frame');
	const base = await look();
	await sleep(500);

	// a text literal: patched, nothing built
	let t = edit('test.tsx', (s) => s.replace('Hello world 123', 'Hello world 123 and quite a few more words'));
	const text = await until(t, (c) => c.dark > base.dark * 1.3, Number(process.env.WINDOW_WAIT ?? 10000));
	console.log(`  literal: shown in ${text?.ms} ms (${lines.filter((l) => /patched|shown|rebuilt/.test(l)).slice(-3).map((l) => l.trim()).join(' / ')})`);
	check('a literal: shown within a second', text != null && text.ms < 1000, String(text?.ms));
	await sleep(500);

	// a CSS module's colour: the sheet swapped, nothing built
	t = edit('app.module.css', (s) => s.replace('red', 'blue'));
	const blue = await until(t, (c) => c.blue > 1000 && c.red < 100, 10000);
	console.log(`  css: shown in ${blue?.ms} ms (${lines.filter((l) => /asset|swapped|rebuilt/.test(l)).slice(-2).map((l) => l.trim()).join(' / ')})`);
	check('a CSS module\'s colour: shown within a second', blue != null && blue.ms < 1000, String(blue?.ms));
	await sleep(500);

	// an element added: built, swapped in
	const before = await look();
	const rebuilt = lines.length;
	t = edit('test.tsx', (s) => s.replace('</h1>', '</h1><h2>Added</h2>'));
	const added = await until(t, (c) => c.blue > before.blue * 1.3, Number(process.env.WINDOW_WAIT ?? 60000));
	// (its build's time: the reload's line says it, "reloaded in 3.2 s · build 2904 ms")
	const built = lines.slice(rebuilt).find((l) => /reloaded in/.test(l))?.trim();
	const buildMs = Number(/build (\d+) ms/.exec(built ?? '')?.[1] ?? NaN);
	console.log(`  element: shown in ${added?.ms} ms (${built})`);
	check('an element: shown within its build and a second', added != null && (Number.isNaN(buildMs) ? added.ms < 15000 : added.ms < buildMs + 1000), `${added?.ms} ms, build ${buildMs} ms`);
	console.log(`  a look: ${Math.round(lookMs / looks)} ms on average (the times above are within one)`);
} catch (e) {
	check('the run', false, e.stack);
} finally {
	ws?.close();
	dev.kill('SIGINT');
	await new Promise((r) => { dev.on('exit', r); setTimeout(r, 5000); });
}
if (failures) process.exit(1);
