#!/usr/bin/env node
// Live sites, Helder's content process against local Chrome: load, wheel scrolling as a mouse does it (eased notches),
// hover and typing latency (input to a forced layout), and what the page came to (elements, height, text, errors).
//
// Usage: node tests/bench/sites.mjs [--chrome] [--helder] [--shots=dir] [--scale=1] [--size=1280x900] [--bin=path] [--json=file] [name|url ...]
// Neither --chrome nor --helder: Helder alone. Build the probe first: node tests/browser/run.mjs (bin/browser-probe).

import { spawn, spawnSync } from "node:child_process";
import fs from "node:fs";
import http from "node:http";
import os from "node:os";
import path from "node:path";

const ROOT = path.resolve(import.meta.dirname, "../..");
const SITES = {
	example: "https://example.com/",
	hn: "https://news.ycombinator.com/",
	wikipedia: "https://en.wikipedia.org/wiki/Web_browser",
	github: "https://github.com/",
	repo: "https://github.com/facebook/react",
	w3schools: "https://www.w3schools.com/",
	mdn: "https://developer.mozilla.org/en-US/docs/Web/CSS/display",
	stackoverflow: "https://stackoverflow.com/questions",
	bbc: "https://www.bbc.com/",
	guardian: "https://www.theguardian.com/international",
	vrt: "https://www.vrt.be/vrtnws/nl/",
	apple: "https://www.apple.com/",
	microsoft: "https://www.microsoft.com/en-us/",
	stripe: "https://stripe.com/",
	linear: "https://linear.app/",
	react: "https://react.dev/",
	tailwind: "https://tailwindcss.com/",
	npm: "https://www.npmjs.com/package/react",
	google: "https://www.google.com/search?q=helder",
	duckduckgo: "https://duckduckgo.com/?q=web+browser",
	bing: "https://www.bing.com/search?q=web+browser",
	reddit: "https://www.reddit.com/",
	amazon: "https://www.amazon.com/",
	youtube: "https://www.youtube.com/",
	twitch: "https://www.twitch.tv/",
	x: "https://x.com/",
	codeurs: "https://codeurs.be/"
};

const argv = process.argv.slice(2);
const opt = (name, def) => {
	const a = argv.find(a => a.startsWith(`--${name}=`));
	return a ? a.slice(name.length + 3) : def;
};
const names = argv.filter(a => !a.startsWith("--"));
const SCALE = Number(opt("scale", "1"));
const [W, H] = opt("size", "1280x900").split("x").map(Number);
const SHOTS = opt("shots", "");
const engines = [argv.includes("--helder") || !argv.includes("--chrome") ? "helder" : "", argv.includes("--chrome") ? "chrome" : ""].filter(Boolean);
const PROBE = opt("bin", path.join(ROOT, process.platform === "win32" ? "bin/browser-probe.exe" : "bin/browser-probe"));
const PROFILE = opt("profile", "");
const SETTLE = Number(opt("settle", "3000"));
const TMP = fs.mkdtempSync(path.join(os.tmpdir(), "helder-sites-"));
if (SHOTS) fs.mkdirSync(SHOTS, { recursive: true });

const sleep = ms => new Promise(r => setTimeout(r, ms));
const round = n => Math.round(n * 10) / 10;
const pct = (list, p) => {
	const s = [...list].sort((a, b) => a - b);
	return s.length ? s[Math.min(s.length - 1, Math.floor(s.length * p))] : 0;
};

async function connect(url) {
	const ws = new WebSocket(url);
	await new Promise((ok, no) => {
		ws.onopen = ok;
		ws.onerror = () => no(new Error(`cannot connect to ${url}`));
	});
	let id = 0;
	const waiting = new Map();
	const listeners = [];
	ws.onmessage = e => {
		const m = JSON.parse(e.data);
		if (m.id && waiting.has(m.id)) {
			const w = waiting.get(m.id);
			waiting.delete(m.id);
			m.error ? w.no(new Error(JSON.stringify(m.error))) : w.ok(m.result);
		} else for (const l of listeners) l(m);
	};
	const call = (method, params = {}, timeout = 30000) => new Promise((ok, no) => {
		const n = ++id;
		const t = setTimeout(() => {
			waiting.delete(n);
			no(new Error(`${method} timed out`));
		}, timeout);
		waiting.set(n, { ok: r => (clearTimeout(t), ok(r)), no: e => (clearTimeout(t), no(e)) });
		ws.send(JSON.stringify({ id: n, method, params }));
	});
	const evaluate = async (expression, timeout) => {
		const r = await call("Runtime.evaluate", { expression, returnByValue: true, awaitPromise: true }, timeout);
		if (r.exceptionDetails) throw new Error(JSON.stringify(r.exceptionDetails).slice(0, 3000));
		return r.result?.value;
	};
	return { call, evaluate, listeners, close: () => ws.close() };
}

// ---- engines: {load, wheel, move, text, frames(): times, cdp, close}

async function helder(url) {
	const dir = fs.mkdtempSync(path.join(TMP, "frames-"));
	const proc = spawn(PROBE, ["--helder-web-content", "--no-net-proxy", "--remote-debugging-port=0", `--frame-dir=${dir}`, `--site=${url}`], { stdio: ["pipe", "pipe", "pipe"] });
	let out = "", port = 0, target = "", done = 0, exited = null;
	const frames = [], errors = [];
	let errs = 0, stderr = "";
	proc.stdin.on("error", () => {});
	proc.stderr.on("data", d => process.env.STDERR ? fs.appendFileSync(process.env.STDERR, d) : stderr = (stderr + d).slice(-4000));
	proc.on("exit", (code, sig) => exited = code ?? sig);
	const send = m => proc.stdin.writable && proc.stdin.write(JSON.stringify({ pid: 1, ...m }) + "\n");
	let first = 0;
	proc.stdout.on("data", d => {
		out += d;
		for (let nl; (nl = out.indexOf("\n")) >= 0;) {
			const line = out.slice(0, nl);
			out = out.slice(nl + 1);
			let m;
			try { m = JSON.parse(line); } catch { continue; }
			if (m.t === "devtools") { port = m.port; target = m.targetId; }
			else if (m.t === "frame") {
				if (!first) first = performance.now();
				frames.push(performance.now());
				send({ t: "ack", seq: m.seq });
			} else if (m.t === "err") errors.push(String(m.msg ?? m.err ?? line).slice(0, 3000));
			else if (m.t === "state") {
				errs = m.errs ?? errs;
				if (process.env.VERBOSE) console.log((performance.now() / 1000).toFixed(1), m.url, m.stage);
				if (m.loading === false && m.url !== "about:blank") done++;
			} else if (m.t === "log" && process.env.VERBOSE) console.log(line.slice(0, 3000));
		}
	});
	send({ t: "create", w: W, h: H, s: SCALE, js: !argv.includes("--no-js"), dark: false, vis: true });
	while (!port && exited === null) await sleep(5);
	const cdp = await connect(`ws://127.0.0.1:${port}/devtools/page/${target}`);
	return {
		cdp, pid: proc.pid,
		async load() {
			const t0 = performance.now(), before = done;
			first = 0;
			send({ t: "nav", url });
			while (done === before && exited === null && performance.now() - t0 < 45000) await sleep(5);
			return { load: performance.now() - t0, paint: first ? first - t0 : 0 };
		},
		wheel: dy => send({ t: "wheel", x: W / 2, y: H / 2, dx: 0, dy, eased: true, m: 0, phase: 0, momentum: 0 }),
		move: (x, y) => send({ t: "pmove", x, y }),
		text: async text => send({ t: "text", text }),
		frames: async () => frames,
		info: () => ({ errs, errors, exited, stderr: exited !== null ? stderr : "" }),
		close: () => { cdp.close(); proc.kill(); }
	};
}

function chromePath() {
	const list = process.platform === "win32" ? ["C:/Program Files/Google/Chrome/Application/chrome.exe"]
		: process.platform === "darwin" ? ["/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"] : ["/usr/bin/google-chrome", "/usr/bin/chromium"];
	return list.find(f => fs.existsSync(f));
}

async function chrome(url) {
	const profile = fs.mkdtempSync(path.join(TMP, "chrome-"));
	const proc = spawn(chromePath(), ["--headless=new", "--remote-debugging-port=0", `--user-data-dir=${profile}`, `--window-size=${W},${H}`,
		`--force-device-scale-factor=${SCALE}`, "--no-first-run", "--mute-audio", "--disable-blink-features=AutomationControlled", "about:blank"], { stdio: ["ignore", "ignore", "pipe"] });
	const port = await new Promise((ok, no) => {
		let s = "";
		proc.stderr.on("data", d => {
			s += d;
			const m = s.match(/127\.0\.0\.1:(\d+)/);
			if (m) ok(m[1]);
		});
		setTimeout(() => no(new Error("no Chrome: " + s)), 20000);
	});
	const list = await new Promise(ok => http.get(`http://127.0.0.1:${port}/json/list`, r => {
		let s = "";
		r.on("data", d => s += d);
		r.on("end", () => ok(JSON.parse(s)));
	}));
	const cdp = await connect(list.find(t => t.type === "page").webSocketDebuggerUrl);
	let loaded = false, errs = 0;
	cdp.listeners.push(m => {
		if (m.method === "Page.loadEventFired") loaded = true;
		if (m.method === "Runtime.exceptionThrown") errs++;
	});
	await cdp.call("Page.enable");
	await cdp.call("Runtime.enable");
	await cdp.call("Emulation.setDeviceMetricsOverride", { width: W, height: H, deviceScaleFactor: SCALE, mobile: false });
	const ua = (await cdp.evaluate("navigator.userAgent")).replace("HeadlessChrome", "Chrome");
	await cdp.call("Emulation.setUserAgentOverride", { userAgent: ua });
	return {
		cdp, pid: proc.pid,
		async load() {
			const t0 = performance.now();
			loaded = false;
			cdp.call("Page.navigate", { url }).catch(() => {});
			while (!loaded && performance.now() - t0 < 45000) await sleep(5);
			const load = performance.now() - t0;
			const paint = await cdp.evaluate("performance.getEntriesByName('first-contentful-paint')[0]?.startTime ?? 0");
			return { load, paint };
		},
		wheel: dy => cdp.call("Input.dispatchMouseEvent", { type: "mouseWheel", x: W / 2, y: H / 2, deltaX: 0, deltaY: dy }).catch(() => {}),
		move: (x, y) => cdp.call("Input.dispatchMouseEvent", { type: "mouseMoved", x, y }),
		text: text => cdp.call("Input.insertText", { text }),
		startFrames: () => cdp.evaluate("window.__f=[];(function f(t){__f.push(performance.now());window.__r=requestAnimationFrame(f)})();0"),
		frames: () => cdp.evaluate("cancelAnimationFrame(window.__r),window.__f"),
		info: () => ({ errs, errors: [], exited: null }),
		close: () => { cdp.close(); process.platform === "win32" ? spawnSync("taskkill", ["/PID", String(proc.pid), "/T", "/F"]) : proc.kill("SIGKILL"); }
	};
}

// ---- what is measured

// `seconds` of wheel notches, one each `every` ms; the frames from the first notch on
async function scroll(e, seconds, every, dy) {
	await e.startFrames?.();
	await sleep(100);
	const skip = e.startFrames ? 0 : (await e.frames()).length;
	const notches = [];
	const t0 = performance.now();
	for (let i = 0; performance.now() - t0 < seconds * 1000; i++) {
		notches.push(performance.now());
		e.wheel(dy);
		await sleep(Math.max(0, t0 + (i + 1) * every - performance.now()));
	}
	const span = performance.now() - t0;
	// (from the first notch on: what came before it aside, a wait for the first frame counted)
	const all = await e.frames(), f = e.startFrames ? all : [t0, ...all.slice(skip)];
	if (f.length === 1) f.length = 0;
	const gaps = f.slice(1).map((t, i) => t - f[i]);
	// (GAPS=1: each gap between frames, the notches marked)
	if (process.env.GAPS && !e.startFrames) {
		let n = 0;
		console.log(f.slice(1, 120).map((t, i) => { let m = ''; while (notches[n] < t) { if (notches[n] >= f[i]) m += '|'; n++; } return m + Math.round(t - f[i]); }).join(' '));
	}
	return { fps: round(f.length / span * 1000), p50: round(pct(gaps, 0.5)), p95: round(pct(gaps, 0.95)), max: round(pct(gaps, 1)), late: gaps.filter(g => g > 25).length };
}

async function hover(e) {
	const list = [];
	for (let i = 0; i < 40; i++) {
		const t0 = performance.now();
		const moved = e.move(60 + (W - 120) * ((i * 7 % 40) / 40), 20 + (H - 60) * (i / 40));
		await moved;
		await e.cdp.evaluate("document.documentElement.offsetHeight");
		list.push(performance.now() - t0);
		await sleep(16);
	}
	return { p50: round(pct(list, 0.5)), p95: round(pct(list, 0.95)) };
}

async function type(e) {
	const found = await e.cdp.evaluate(`(() => { const i = [...document.querySelectorAll('input[type=text],input[type=search],input:not([type]),textarea')]
		.find(i => { const r = i.getBoundingClientRect(); return r.width > 20 && r.height > 5 && !i.disabled }); if (!i) return false; i.focus(); window.__i = i; return document.activeElement === i })()`);
	if (!found) return null;
	const list = [];
	for (const c of "helder browser") {
		const t0 = performance.now();
		await e.text(c);
		await e.cdp.evaluate("document.documentElement.offsetHeight");
		list.push(performance.now() - t0);
		await sleep(16);
	}
	return { p50: round(pct(list, 0.5)), p95: round(pct(list, 0.95)), value: await e.cdp.evaluate("window.__i.value") };
}

function rss(pid) {
	if (process.platform !== "win32") return Math.round(parseInt(spawnSync("ps", ["-o", "rss=", "-p", String(pid)], { encoding: "utf8" }).stdout || "0") / 1024);
	const t = spawnSync("tasklist", ["/FI", `PID eq ${pid}`, "/FO", "CSV", "/NH"], { encoding: "utf8" }).stdout.split('","');
	return Math.round(parseInt((t[4] ?? "0").replace(/[^0-9]/g, "")) / 1024);
}

async function shoot(e, file) {
	const r = await e.cdp.call("Page.captureScreenshot", {}, 60000);
	fs.writeFileSync(file, Buffer.from(r.data, "base64"));
}

async function run(engine, name, url) {
	const e = await (engine === "helder" ? helder : chrome)(url);
	const r = { engine, name };
	const part = async (key, f) => {
		try { r[key] = await f(); } catch (err) { r[key] = null; (r.failed ??= []).push(`${key}: ${err.message}`); }
	};
	try {
		Object.assign(r, await e.load());
		r.load = Math.round(r.load);
		r.paint = Math.round(r.paint);
		await sleep(SETTLE);
		await part("page", () => e.cdp.evaluate("({els: document.getElementsByTagName('*').length, height: document.documentElement.scrollHeight, text: document.body.innerText.length, y: scrollY})"));
		if (SHOTS) await part("shot", () => shoot(e, path.join(SHOTS, `${name}-${engine}.png`)));
		// (--profile=scroll,typing: that part sampled by PROF, a program taking a pid and seconds)
		const during = async (key, f) => {
			const p = process.env.PROF && engine === "helder" && PROFILE.split(",").includes(key) ? spawn(process.env.PROF, [String(e.pid), "3"], { stdio: "inherit" }) : null;
			await part(key, f);
			if (p && p.exitCode === null) await new Promise(ok => p.on("exit", ok));
		};
		// (--eval=script: run before the interactions)
		// (--eval=@file: the expression in it, past a shell's quoting)
		const expr = opt("eval", "");
		if (expr) await part("eval", () => e.cdp.evaluate(expr[0] === "@" ? fs.readFileSync(expr.slice(1), "utf8") : expr));
		await during("hover", () => hover(e));
		await during("scroll", () => scroll(e, 4, 120, 100));
		await during("fast", () => scroll(e, 3, 40, 100));
		await part("y", () => e.cdp.evaluate("Math.round(scrollY)"));
		await sleep(400);
		if (SHOTS) await part("shot", () => shoot(e, path.join(SHOTS, `${name}-${engine}-scrolled.png`)));
		await during("typing", () => type(e));
		r.rss = engine === "helder" ? rss(e.pid) : 0;
		Object.assign(r, e.info());
	} finally {
		e.close();
	}
	return r;
}

const results = [];
const f = s => s ? `${String(s.fps).padStart(5)} fps ${s.p50}/${s.p95}/${s.max} ms late ${s.late}` : "-";
for (const n of names.length ? names : Object.keys(SITES)) {
	const url = SITES[n] ?? n;
	const name = SITES[n] ? n : n.replace(/^https?:\/\//, "").replace(/[^a-z0-9]+/gi, "-").slice(0, 40);
	for (const engine of engines) {
		try {
			const r = await run(engine, name, url);
			results.push(r);
			console.log(`${name.padEnd(13)} ${engine.padEnd(6)} load ${r.load} paint ${r.paint} | scroll ${f(r.scroll)} | fast ${f(r.fast)} | hover ${r.hover?.p50}/${r.hover?.p95} | type ${r.typing ? r.typing.p50 + "/" + r.typing.p95 + (r.typing.value?.includes("helder browser") ? "" : " LOST") : "-"}`
				+ ` | els ${r.page?.els} h ${r.page?.height} text ${r.page?.text} y ${r.y} errs ${r.errs} rss ${r.rss}${r.exited !== null ? " EXITED " + r.exited + " " + r.stderr : ""}`);
			if (r.eval) console.log("    eval: " + JSON.stringify(r.eval));
			for (const m of [...(r.failed ?? []), ...(argv.includes("--errors") ? r.errors : [])]) console.log("    " + m);
		} catch (err) {
			console.log(`${name.padEnd(13)} ${engine} failed: ${err.message}`);
		}
	}
}
const json = opt("json", "");
if (json) fs.writeFileSync(json, JSON.stringify(results, null, 1));
for (let i = 0; i < 5; i++) try { fs.rmSync(TMP, { recursive: true, force: true }); break; } catch { await sleep(300); }
process.exit(0);
