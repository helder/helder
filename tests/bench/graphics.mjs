#!/usr/bin/env node
// MotionMark's kind of benchmark, offline: DOM sprites, cards, canvas paths
// and arcs, SVG shapes (graphics/suites.js), in Helder's content process
// (bin/browser-probe) and in Chrome. Per suite: the frames per second and the
// 95th percentile of a frame's time at a fixed number of things, and the
// score, the most drawn at 60 fps; overall their geometric mean.
//
//   node tests/bench/graphics.mjs [--vs-chrome] [--chrome-only] [--suites=leaves,arcs]
//     [--runs=3] [--frames=120] [--scale=1] [--skip-build] [--bin=path] [--json=path]
import {spawn, spawnSync} from 'node:child_process'
import fs from 'node:fs'
import http from 'node:http'
import os from 'node:os'
import path from 'node:path'

const root = path.resolve(import.meta.dirname, '../..')
const pages = path.join(import.meta.dirname, 'graphics')
const SUITES = ['leaves', 'cards', 'paths', 'arcs', 'suits']
const WIDTH = 1200, HEIGHT = 800
const flag = name => process.argv.includes(`--${name}`)
const option = (name, otherwise) => process.argv.find(a => a.startsWith(`--${name}=`))?.slice(name.length + 3) ?? otherwise
const sleep = ms => new Promise(r => setTimeout(r, ms))

const names = option('suites', SUITES.join()).split(',')
const runs = Number(option('runs', 3)), frames = Number(option('frames', 120)), scale = Number(option('scale', 1))
const bin = path.resolve(root, option('bin', process.platform === 'win32' ? 'bin/browser-probe.exe' : 'bin/browser-probe'))
for (const n of names) if (!SUITES.includes(n)) throw new Error(`No suite ${n} (${SUITES.join(', ')})`)

function build() {
	if (flag('skip-build') && fs.existsSync(bin)) return
	const r = spawnSync('node', ['helder/tools/cli/run.mjs', 'build', 'apps/browser', '-o', bin], {cwd: root, encoding: 'utf8'})
	if (r.status !== 0) throw new Error(r.stdout + r.stderr)
}

function serve() {
	const server = http.createServer((req, res) => {
		const file = path.join(pages, path.basename(new URL(req.url, 'http://x').pathname) || 'index.html')
		if (!fs.existsSync(file)) return res.writeHead(404).end()
		res.writeHead(200, {'content-type': file.endsWith('.js') ? 'text/javascript' : 'text/html; charset=utf-8'}).end(fs.readFileSync(file))
	})
	return new Promise(done => server.listen(0, '127.0.0.1', () => done(server)))
}

// evaluates in the page at a DevTools socket's address
async function connect(url) {
	const ws = new WebSocket(url), waiting = new Map()
	let id = 0
	await new Promise((ok, fail) => {
		ws.onopen = ok
		ws.onerror = () => fail(new Error(`No DevTools at ${url}`))
	})
	ws.onmessage = e => {
		const m = JSON.parse(e.data)
		waiting.get(m.id)?.(m)
		waiting.delete(m.id)
	}
	ws.onclose = () => {
		for (const f of waiting.values()) f({error: {message: 'The browser closed'}})
	}
	const send = (method, params = {}) => new Promise((ok, fail) => {
		if (ws.readyState !== WebSocket.OPEN) return fail(new Error('The browser closed'))
		waiting.set(++id, m => m.error ? fail(new Error(m.error.message)) : ok(m.result))
		ws.send(JSON.stringify({id, method, params}))
	})
	const evaluate = async expression => {
		const r = await send('Runtime.evaluate', {expression, returnByValue: true})
		if (r.exceptionDetails) throw new Error(r.exceptionDetails.exception?.description ?? r.exceptionDetails.text)
		return r.result.value
	}
	return {send, evaluate, close: () => ws.close()}
}

async function until(what, f, ms = 15000) {
	for (const end = Date.now() + ms; Date.now() < end; await sleep(50)) {
		const v = await f()
		if (v) return v
	}
	throw new Error(`Timeout: ${what}`)
}

async function ended(proc) {
	if (proc.exitCode != null || proc.signalCode != null) return
	const exit = new Promise(r => proc.once('exit', r))
	proc.kill('SIGTERM')
	const timer = setTimeout(() => proc.kill('SIGKILL'), 2000)
	await exit
	clearTimeout(timer)
}

async function helder(url, dir, use) {
	const proc = spawn(bin, ['--helder-web-content', '--no-net-proxy', '--remote-debugging-port=0', `--frame-dir=${dir}`, `--site=${url}`], {stdio: ['pipe', 'pipe', 'ignore']})
	const send = m => proc.stdin.write(JSON.stringify(m) + '\n')
	let rest = '', devtools = null
	proc.stdin.on('error', () => {})
	proc.stdout.on('data', chunk => {
		const lines = (rest + chunk).split('\n')
		rest = lines.pop()
		for (const line of lines) {
			if (!line.startsWith('{')) continue
			const m = JSON.parse(line)
			if (m.t === 'frame') send({t: 'ack', pid: 1, seq: m.seq})
			else if (m.t === 'devtools') devtools = m
		}
	})
	try {
		send({t: 'create', pid: 1, w: WIDTH, h: HEIGHT, s: scale, js: true, dark: false, vis: true})
		send({t: 'nav', pid: 1, url})
		const d = await until('Helder\'s DevTools', () => devtools)
		return await use(await connect(`ws://127.0.0.1:${d.port}/devtools/page/${d.targetId}`))
	} finally {
		await ended(proc)
	}
}

function findChrome() {
	const known = [process.env.CHROME_BIN, '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome', '/Applications/Chromium.app/Contents/MacOS/Chromium',
		'/usr/bin/google-chrome', '/usr/bin/chromium', '/usr/bin/chromium-browser', 'C:/Program Files/Google/Chrome/Application/chrome.exe']
	const found = known.find(f => f && fs.existsSync(f))
	if (!found) throw new Error('No Chrome found: set CHROME_BIN')
	return found
}

async function chrome(url, dir, use) {
	const proc = spawn(findChrome(), ['--headless=new', '--remote-debugging-port=0', `--user-data-dir=${dir}`, '--no-first-run', '--no-default-browser-check',
		'--disable-background-networking', '--disable-component-update', '--disable-sync', '--mute-audio', `--window-size=${WIDTH},${HEIGHT}`,
		`--force-device-scale-factor=${scale}`, url], {stdio: 'ignore'})
	try {
		const file = path.join(dir, 'DevToolsActivePort')
		const port = await until('Chrome\'s DevTools', () => fs.existsSync(file) && Number(fs.readFileSync(file, 'utf8').split('\n')[0]))
		const page = await until('Chrome\'s page', async () => (await (await fetch(`http://127.0.0.1:${port}/json/list`)).json()).find(t => t.type === 'page'))
		return await use(await connect(page.webSocketDebuggerUrl))
	} finally {
		await ended(proc)
	}
}

// each run a process of its own, each number the median of the runs
async function bench(open, url) {
	const all = []
	for (let i = 0; i < runs; i++) {
		const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'helder-graphics-'))
		try {
			all.push(await open(url, dir, async page => {
				await until('the page', () => page.evaluate('typeof run === "function" && document.readyState === "complete"'))
				await page.evaluate(`window.failed = null, run(${JSON.stringify(names)}, ${frames}).catch(e => window.failed = String(e)), 0`)
				const json = await until('the suites', () => page.evaluate('window.failed ? "!" + window.failed : window.result ? JSON.stringify(window.result) : ""'), 300000)
				page.close()
				if (json.startsWith('!')) throw new Error(json.slice(1))
				return JSON.parse(json)
			}))
		} finally {
			fs.rmSync(dir, {recursive: true, force: true, maxRetries: 5, retryDelay: 100})
		}
	}
	const median = f => all.map(f).sort((a, b) => a - b)[all.length >> 1]
	const suites = Object.fromEntries(names.map(n => [n, Object.fromEntries(Object.keys(all[0][n]).map(k => [k, median(r => r[n][k])]))]))
	return {suites, score: Math.exp(names.reduce((s, n) => s + Math.log(Math.max(1, suites[n].score)), 0) / names.length)}
}

function print(title, {suites, score}, other) {
	const row = cells => console.log(cells.map((c, i) => i ? String(c).padStart(10) : c.padEnd(10)).join(''))
	const ratio = (a, b) => other ? [`${(a / b).toFixed(2)}x`] : []
	console.log(`\n${title}`)
	row(['suite', 'things', 'fps', 'p50 ms', 'p95 ms', 'score', ...(other ? ['vs Chrome'] : [])])
	for (const n of names) {
		const s = suites[n]
		row([n, s.at, s.fps.toFixed(1), s.p50.toFixed(1), s.p95.toFixed(1), s.score, ...ratio(s.score, other?.suites[n].score)])
	}
	row(['score', '', '', '', '', score.toFixed(0), ...ratio(score, other?.score)])
}

const server = await serve()
try {
	const url = `http://127.0.0.1:${server.address().port}/index.html`, out = {}
	if (!flag('chrome-only')) {
		build()
		out.helder = await bench(helder, url)
	}
	if (flag('vs-chrome') || flag('chrome-only')) out.chrome = await bench(chrome, url)
	console.log(`${WIDTH}x${HEIGHT} at ${scale}x, the median of ${runs} runs`)
	if (out.helder) print('Helder', out.helder, out.chrome)
	if (out.chrome) print('Chrome (headless)', out.chrome)
	if (option('json')) fs.writeFileSync(option('json'), JSON.stringify(out, null, 2))
} finally {
	server.close()
	server.closeAllConnections()
}
