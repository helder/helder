// The devtools as the clients drive them (the devtools-clients lane): the
// helder browser (tests/devtools/Browser.hx, -D helder.devtools) started with
// --remote-debugging-port=0 on a page this script serves, then
// - Puppeteer (puppeteer-core's connect): the page found, clicked, typed
//   into, its console read, a screenshot;
// - Playwright (playwright-core's chromium.connectOverCDP): the same;
// - chrome-devtools-mcp (--browserUrl), over MCP's stdio: list_pages,
//   take_snapshot (the accessibility tree), take_screenshot,
//   list_console_messages.
// Each client's methods are logged by the browser (HELDER_DEVTOOLS_LOG=1);
// the ones helder answers with an error ("not implemented") are listed at the
// end. The clients are installed into bin/devtools/clients (npm, pinned).
//   node tests/devtools/clients.mjs <browser> [puppeteer|playwright|mcp ...]
import { spawn, spawnSync } from 'node:child_process';
import fs from 'node:fs';
import http from 'node:http';
import path from 'node:path';
import { createRequire } from 'node:module';
import { fileURLToPath } from 'node:url';

const VERSIONS = { 'puppeteer-core': '26.0.0', 'playwright-core': '1.65.2', 'chrome-devtools-mcp': '1.15.0' };
const repo = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../..');
const [browserExe, ...only] = process.argv.slice(2);
const want = (c) => only.length === 0 || only.includes(c);
let failures = 0;
const check = (what, ok, detail = '') => {
	console.log((ok ? 'ok   ' : 'FAIL ') + what + (ok || !detail ? '' : ': ' + String(detail).slice(0, 400)));
	if (!ok) failures++;
};
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

// the clients, installed once
const clients = path.join(repo, 'bin/devtools/clients');
const require = createRequire(path.join(clients, 'package.json'));
function installed() {
	return Object.entries(VERSIONS).every(([p, v]) => {
		try { return JSON.parse(fs.readFileSync(path.join(clients, 'node_modules', p, 'package.json'), 'utf8')).version === v; } catch { return false; }
	});
}
if (!installed()) {
	fs.mkdirSync(clients, { recursive: true });
	fs.writeFileSync(path.join(clients, 'package.json'), '{"private": true}\n');
	const r = spawnSync(process.platform === 'win32' ? 'npm.cmd' : 'npm', ['install', '--no-audit', '--no-fund', '--prefix', clients,
		...Object.entries(VERSIONS).map(([p, v]) => `${p}@${v}`)], { stdio: 'inherit', shell: process.platform === 'win32' });
	if (r.status !== 0) throw new Error('npm install of the clients failed');
}

// the page, served
const pageDir = path.join(repo, 'tests/devtools/page');
const server = http.createServer((req, res) => {
	const file = path.join(pageDir, req.url === '/' ? 'index.html' : req.url.split('?')[0]);
	if (!file.startsWith(pageDir) || !fs.existsSync(file)) { res.writeHead(404); res.end('not found'); return; }
	const type = { '.html': 'text/html', '.css': 'text/css', '.js': 'text/javascript' }[path.extname(file)] ?? 'application/octet-stream';
	res.writeHead(200, { 'content-type': type });
	res.end(fs.readFileSync(file));
});
await new Promise((r) => server.listen(0, '127.0.0.1', r));
const site = `http://127.0.0.1:${server.address().port}/`;

// the browser: its endpoint from its line, its methods logged
let log = [];
let browser;
async function start() {
	log = [];
	browser = spawn(browserExe, ['--remote-debugging-port=0', site], { env: { ...process.env, HELDER_DEVTOOLS_LOG: '1' }, stdio: ['ignore', 'pipe', 'pipe'] });
	let buf = '';
	const endpoint = new Promise((resolve, reject) => {
		const t = setTimeout(() => reject(new Error('no "DevTools listening" line; the browser said:\n' + buf.slice(-2000))), 60000);
		for (const s of [browser.stdout, browser.stderr]) s.on('data', (d) => {
			buf += d;
			for (const l of String(d).split('\n')) {
				if (l.startsWith('devtools')) log.push(l);
				if (process.env.DEVTOOLS_VERBOSE) console.log('  | ' + l);
			}
			const m = /DevTools listening on (ws:\/\/[^\s]+)/.exec(buf);
			if (m) { clearTimeout(t); resolve(m[1]); }
		});
		browser.on('exit', (c) => reject(new Error(`the browser ended (${c}):\n` + buf.slice(-2000))));
	});
	const ws = await endpoint;
	return { ws, url: 'http://' + new URL(ws).host };
}
function stop() {
	if (browser && browser.exitCode === null) browser.kill();
}
// (what a client asked that helder has not: the browser's "not implemented" lines)
function stubs(name) {
	const missing = [...new Set(log.filter((l) => / is not implemented/.test(l)).map((l) => l.replace(/^devtools: | is not implemented$/g, '')))];
	const asked = [...new Set(log.filter((l) => l.startsWith('devtools< ')).map((l) => l.split(' ')[1]))];
	console.log(`  ${name}: ${asked.length} methods asked${missing.length ? `, ${missing.length} not implemented: ${missing.join(', ')}` : ', all answered'}`);
	if (process.env.DEVTOOLS_METHODS) console.log('    ' + asked.join('\n    '));
}
const pngOk = (b) => b.length > 1000 && b[0] === 0x89 && b[1] === 0x50 && b[2] === 0x4e && b[3] === 0x47;

async function puppeteer() {
	const { url } = await start();
	const pptr = require('puppeteer-core');
	const b = await pptr.connect({ browserURL: url, defaultViewport: null, protocolTimeout: 30000 });
	const pages = await b.pages();
	check('puppeteer: connected, the page found', pages.length === 1 && pages[0].url() === site, pages.map((p) => p.url()).join());
	const page = pages[0];
	const logs = [];
	page.on('console', (m) => logs.push(m.type() + ' ' + m.text()));
	const errors = [];
	page.on('pageerror', (e) => errors.push(e.message));
	await page.goto(site, { waitUntil: 'load', timeout: 30000 });
	check('puppeteer: goto (load)', page.url() === site);
	check('puppeteer: the title', (await page.title()) === 'Devtools page');
	check('puppeteer: the console after goto', logs.some((l) => /^log page loaded/.test(l)) && logs.some((l) => /^warn(ing)? app\.js ran/.test(l)), logs.join(' | '));
	check('puppeteer: the uncaught error', errors.some((e) => /app\.js failed on purpose/.test(e)), errors.join(' | '));
	await page.click('#b');
	check('puppeteer: a click', (await page.$eval('#out', (e) => e.textContent)) === 'clicked 1');
	await page.type('#i', 'hello');
	check('puppeteer: typed into the input', (await page.$eval('#i', (e) => e.value)) === 'hello', await page.$eval('#i', (e) => e.value).catch((e) => e.message));
	check('puppeteer: the input events in the console', logs.some((l) => /typed hello/.test(l)), logs.join(' | '));
	const shot = await page.screenshot();
	check(`puppeteer: a screenshot (${shot.length} bytes)`, pngOk(shot));
	const ax = await page.accessibility.snapshot();
	check('puppeteer: the accessibility tree', JSON.stringify(ax).includes('Click me'), JSON.stringify(ax).slice(0, 300));
	await b.disconnect();
	stubs('puppeteer');
	stop();
}

async function playwright() {
	const { url } = await start();
	const { chromium } = require('playwright-core');
	const b = await chromium.connectOverCDP(url, { timeout: 30000 });
	const ctx = b.contexts()[0];
	const page = ctx?.pages()[0];
	check('playwright: connected, the page found', page && page.url() === site, ctx?.pages().map((p) => p.url()).join());
	const logs = [];
	page.on('console', (m) => logs.push(m.type() + ' ' + m.text()));
	const errors = [];
	page.on('pageerror', (e) => errors.push(e.message));
	await page.goto(site, { waitUntil: 'load', timeout: 30000 });
	check('playwright: the title', (await page.title()) === 'Devtools page');
	check('playwright: the console after goto', logs.some((l) => /^log page loaded/.test(l)), logs.join(' | '));
	check('playwright: the uncaught error', errors.some((e) => /app\.js failed on purpose/.test(e)), errors.join(' | '));
	await page.click('#b', { timeout: 15000 });
	check('playwright: a click', (await page.textContent('#out')) === 'clicked 1');
	await page.fill('#i', 'hello', { timeout: 15000 });
	check('playwright: filled the input', (await page.inputValue('#i')) === 'hello');
	await page.locator('#i').pressSequentially('!', { timeout: 15000 });
	check('playwright: typed into the input', (await page.inputValue('#i')) === 'hello!');
	const shot = await page.screenshot({ timeout: 15000 });
	check(`playwright: a screenshot (${shot.length} bytes)`, pngOk(shot));
	await b.close();
	stubs('playwright');
	stop();
}

// MCP over stdio: one JSON-RPC message a line
async function mcp() {
	const { url } = await start();
	const pkg = path.join(clients, 'node_modules/chrome-devtools-mcp');
	const bin = JSON.parse(fs.readFileSync(path.join(pkg, 'package.json'), 'utf8')).bin;
	const main = path.join(pkg, typeof bin === 'string' ? bin : Object.values(bin)[0]);
	const p = spawn(process.execPath, [main, '--browserUrl', url], { stdio: ['pipe', 'pipe', 'pipe'] });
	let buf = '', id = 0, err = '';
	const waiting = new Map();
	p.stderr.on('data', (d) => { err += d; });
	p.stdout.on('data', (d) => {
		buf += d;
		let nl;
		while ((nl = buf.indexOf('\n')) >= 0) {
			const l = buf.slice(0, nl);
			buf = buf.slice(nl + 1);
			const m = JSON.parse(l);
			if (m.id != null && waiting.has(m.id)) { waiting.get(m.id)(m); waiting.delete(m.id); }
		}
	});
	const call = (method, params = {}) => new Promise((r, j) => {
		const n = ++id;
		const t = setTimeout(() => j(new Error(`mcp: no answer to ${method}; its stderr:\n${err.slice(-1500)}`)), 60000);
		waiting.set(n, (m) => { clearTimeout(t); r(m); });
		p.stdin.write(JSON.stringify({ jsonrpc: '2.0', id: n, method, params }) + '\n');
	});
	const tool = async (name, args = {}) => {
		const r = await call('tools/call', { name, arguments: args });
		return { error: r.error ?? (r.result?.isError ? r.result.content : null), text: (r.result?.content ?? []).filter((c) => c.type === 'text').map((c) => c.text).join('\n'),
			images: (r.result?.content ?? []).filter((c) => c.type === 'image') };
	};
	await call('initialize', { protocolVersion: '2025-06-18', capabilities: {}, clientInfo: { name: 'helder-clients', version: '1' } });
	p.stdin.write(JSON.stringify({ jsonrpc: '2.0', method: 'notifications/initialized' }) + '\n');
	const tools = (await call('tools/list')).result?.tools?.map((t) => t.name) ?? [];
	check('mcp: its tools', ['list_pages', 'take_snapshot', 'take_screenshot', 'list_console_messages'].every((t) => tools.includes(t)), tools.join());
	const pages = await tool('list_pages');
	check('mcp: list_pages', !pages.error && pages.text.includes(site), pages.error ? JSON.stringify(pages.error) : pages.text);
	if (process.env.DEVTOOLS_VERBOSE) console.log(pages.text);
	// (the page's id as list_pages gives it: "<id>: <url>")
	const pageId = Number(new RegExp('(\\d+): ' + site.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')).exec(pages.text)?.[1] ?? 1);
	const snap = await tool('take_snapshot', { pageId });
	check('mcp: take_snapshot (the accessibility tree)', !snap.error && /button "Click me"/.test(snap.text), snap.error ? JSON.stringify(snap.error) : snap.text);
	const shot = await tool('take_screenshot', { pageId });
	check('mcp: take_screenshot', !shot.error && shot.images.length === 1 && shot.images[0].data.length > 1000, shot.error ? JSON.stringify(shot.error) : shot.text);
	const cons = await tool('list_console_messages', { pageId });
	check('mcp: list_console_messages', !cons.error && /page loaded/.test(cons.text), cons.error ? JSON.stringify(cons.error) : cons.text);
	p.kill();
	stubs('mcp');
	stop();
}

try {
	for (const [name, f] of [['puppeteer', puppeteer], ['playwright', playwright], ['mcp', mcp]]) {
		if (!want(name)) continue;
		try { await f(); } catch (e) {
			check(`${name}: ran through`, false, e.stack ?? e);
			stubs(name);
			stop();
		}
	}
} finally {
	stop();
	server.close();
}
if (failures > 0) {
	console.log(`devtools clients: ${failures} failed`);
	process.exit(1);
}
console.log('devtools clients: all passed');
