#!/usr/bin/env node
// Head-to-head headless renderer benchmark suite: @helder.build/headless vs Chrome CDP
//   Bench 1: Static OG Card Burst (1200x630 @ 2x, 50 cards, Flexbox/Grid/gradients/SVG)
//            -> cold start (ms), warm p50/p95 (ms), throughput (cards/sec), peak RSS (MB)
//   Bench 2: Paged PDF Invoice (1-page) & 20-Page Table Report
//            -> 1-page ms & KB, 20-page ms & KB, peak RSS (MB)
//   Bench 3: JS-Hydrated SPA Capture + Accessibility Tree & 4-Worker Concurrency RSS Density
//            -> load + hydrate + PNG + tree (ms), 4-worker total RSS (MB)
//   Bench 4: Deterministic 60fps Animation Export (60 frames @ 640x360)
//            -> total ms, ms/frame, SHA-256 byte-for-byte determinism across 2 runs
//
// Usage: node tests/bench/headless.mjs [--skip-build] [--json] [--vs-chrome] [--chrome-only]

import { spawn, spawnSync } from "node:child_process";
import crypto from "node:crypto";
import fs from "node:fs";
import http from "node:http";
import net from "node:net";
import os from "node:os";
import path from "node:path";
import { Renderer } from "../../apps/headless/index.mjs";

const ROOT = path.resolve(import.meta.dirname, "../..");
const CLI = path.join(ROOT, "helder/tools/cli/run.mjs");
const HEADLESS_BIN = path.join(
	ROOT,
	"apps/headless/bin",
	process.platform === "win32" ? "helder-headless.exe" : "helder-headless"
);

const ARGS = new Set(process.argv.slice(2));
if (ARGS.has("--help") || ARGS.has("-h")) {
	console.log("Usage: node tests/bench/headless.mjs [--skip-build] [--json] [--vs-chrome] [--chrome-only]");
	console.log("  --skip-build   Reuse existing apps/headless/bin/helder-headless if present");
	console.log("  --json         Emit machine-readable JSON");
	console.log("  --vs-chrome    Run both Helder and local Chrome head-to-head on all benchmarks");
	console.log("  --chrome-only  Run only local Chrome (skips Helder build/run)");
	process.exit(0);
}

const SKIP_BUILD = ARGS.has("--skip-build");
const JSON_OUT = ARGS.has("--json");
const VS_CHROME = ARGS.has("--vs-chrome");
const CHROME_ONLY = ARGS.has("--chrome-only");

const TMP = fs.mkdtempSync(path.join(os.tmpdir(), "helder-headless-bench-"));
let server = null;
const children = new Set();

function log(msg) {
	if (!JSON_OUT) console.log(msg);
}

const sleep = ms => new Promise(r => setTimeout(r, ms));
const round1 = n => Math.round(n * 10) / 10;
const round2 = n => Math.round(n * 100) / 100;

function percentile(values, p) {
	if (values.length === 0) return 0;
	const sorted = [...values].sort((a, b) => a - b);
	const idx = Math.min(sorted.length - 1, Math.floor(sorted.length * p));
	return sorted[idx];
}

function readRssMb(pid) {
	if (!pid) return 0;
	const ps = spawnSync("ps", ["-o", "rss=", "-p", String(pid)], { encoding: "utf8" });
	const kb = parseInt((ps.stdout || "0").trim(), 10) || 0;
	return round1(kb / 1024);
}

function readPidsRssMb(pids) {
	if (!pids || pids.length === 0) return 0;
	const ps = spawnSync("ps", ["-o", "rss=", "-p", pids.join(",")], { encoding: "utf8" });
	if (ps.status !== 0 || !ps.stdout) return 0;
	let totalKb = 0;
	for (const line of ps.stdout.split("\n")) {
		totalKb += parseInt(line.trim(), 10) || 0;
	}
	return round1(totalKb / 1024);
}

function readProcessTreeInfo(rootPid) {
	if (!rootPid) return { pids: [], rssMb: 0 };
	const ps = spawnSync("ps", ["-eo", "pid=,ppid=,rss="], { encoding: "utf8" });
	if (ps.status !== 0 || !ps.stdout) return { pids: [], rssMb: 0 };
	const childrenByPpid = new Map();
	const rssByPid = new Map();
	for (const line of ps.stdout.split("\n")) {
		const trimmed = line.trim();
		if (!trimmed) continue;
		const parts = trimmed.split(/\s+/);
		if (parts.length < 3) continue;
		const pid = parseInt(parts[0], 10);
		const ppid = parseInt(parts[1], 10);
		const rssKb = parseInt(parts[2], 10) || 0;
		if (!Number.isFinite(pid) || !Number.isFinite(ppid)) continue;
		rssByPid.set(pid, rssKb);
		let list = childrenByPpid.get(ppid);
		if (!list) {
			list = [];
			childrenByPpid.set(ppid, list);
		}
		list.push(pid);
	}
	if (!rssByPid.has(rootPid)) return { pids: [], rssMb: 0 };
	const pids = [];
	const seen = new Set([rootPid]);
	const queue = [rootPid];
	let totalKb = 0;
	while (queue.length > 0) {
		const p = queue.shift();
		pids.push(p);
		totalKb += rssByPid.get(p) || 0;
		const kids = childrenByPpid.get(p);
		if (kids) {
			for (const k of kids) {
				if (!seen.has(k)) {
					seen.add(k);
					queue.push(k);
				}
			}
		}
	}
	return { pids, rssMb: round1(totalKb / 1024) };
}

function killProcessTree(rootPid, signal = "SIGTERM") {
	if (!rootPid) return;
	const { pids } = readProcessTreeInfo(rootPid);
	for (let i = pids.length - 1; i >= 0; i--) {
		try { process.kill(pids[i], signal); } catch {}
	}
}

function cleanup() {
	for (const c of children) {
		try { killProcessTree(c.pid, "SIGTERM"); } catch {}
		try { c.kill("SIGTERM"); } catch {}
	}
	children.clear();
	if (server) {
		try { server.close(); } catch {}
		server = null;
	}
	try { fs.rmSync(TMP, { recursive: true, force: true }); } catch {}
}

process.on("SIGINT", () => { cleanup(); process.exit(130); });
process.on("SIGTERM", () => { cleanup(); process.exit(143); });

function findChromeBinary() {
	if (process.env.CHROME_BIN) {
		if (fs.existsSync(process.env.CHROME_BIN)) return process.env.CHROME_BIN;
		throw new Error(`CHROME_BIN is set to "${process.env.CHROME_BIN}" but the file does not exist.`);
	}
	const candidates = [
		"/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
		"/Applications/Chromium.app/Contents/MacOS/Chromium",
		"/usr/bin/google-chrome",
		"/usr/bin/google-chrome-stable",
		"/usr/bin/chromium",
		"/usr/bin/chromium-browser"
	];
	for (const p of candidates) {
		if (fs.existsSync(p)) return p;
	}
	for (const name of ["google-chrome", "google-chrome-stable", "chromium", "chromium-browser"]) {
		const r = spawnSync("which", [name], { encoding: "utf8" });
		if (r.status === 0 && r.stdout.trim()) return r.stdout.trim();
	}
	throw new Error(
		"Could not find a local Chrome or Chromium binary. " +
		"Set CHROME_BIN=/path/to/chrome to specify it explicitly."
	);
}

function gitShortSha() {
	const r = spawnSync("git", ["rev-parse", "--short", "HEAD"], { cwd: ROOT, encoding: "utf8" });
	return r.status === 0 ? r.stdout.trim() : "unknown";
}

function httpGetJson(url, timeoutMs = 5000) {
	return new Promise((resolve, reject) => {
		const req = http.get(url, res => {
			let body = "";
			res.on("data", chunk => { body += chunk.toString("utf8"); });
			res.on("end", () => {
				try { resolve(JSON.parse(body)); }
				catch (err) { reject(err); }
			});
		});
		req.setTimeout(timeoutMs, () => {
			req.destroy(new Error(`HTTP GET ${url} timed out`));
		});
		req.on("error", reject);
	});
}

// ---- Minimal Zero-Dep CDP WebSocket Client (modeled on tests/bench/browser.mjs) ----

class CdpClient {
	constructor(wsUrl) {
		const u = new URL(wsUrl);
		this.host = u.hostname;
		this.port = Number(u.port || 80);
		this.path = u.pathname + u.search;
		this.sock = null;
		this.nextId = 1;
		this.pending = new Map();
		this.listeners = new Map();
		this.closed = false;
	}

	connect(timeoutMs = 10000) {
		return new Promise((resolve, reject) => {
			const sock = net.createConnection({ host: this.host, port: this.port });
			this.sock = sock;
			const key = crypto.randomBytes(16).toString("base64");
			let buf = Buffer.alloc(0);
			let upgraded = false;
			let fragChunks = [];

			const timer = setTimeout(() => {
				sock.destroy();
				reject(new Error(`CDP WebSocket handshake timeout (${timeoutMs}ms)`));
			}, timeoutMs);

			sock.on("error", err => {
				clearTimeout(timer);
				this._failAll(err);
				if (!upgraded) reject(err);
			});

			sock.on("close", () => {
				clearTimeout(timer);
				this.closed = true;
				this._failAll(new Error("CDP WebSocket closed"));
			});

			sock.on("connect", () => {
				sock.write(
					`GET ${this.path} HTTP/1.1\r\n` +
					`Host: ${this.host}:${this.port}\r\n` +
					`Upgrade: websocket\r\n` +
					`Connection: Upgrade\r\n` +
					`Sec-WebSocket-Key: ${key}\r\n` +
					`Sec-WebSocket-Version: 13\r\n\r\n`
				);
			});

			sock.on("data", chunk => {
				buf = Buffer.concat([buf, chunk]);
				if (!upgraded) {
					const idx = buf.indexOf("\r\n\r\n");
					if (idx < 0) return;
					const hdr = buf.subarray(0, idx).toString("utf8");
					if (!hdr.startsWith("HTTP/1.1 101")) {
						clearTimeout(timer);
						sock.destroy();
						reject(new Error(`CDP WebSocket upgrade failed: ${hdr.split("\r\n")[0]}`));
						return;
					}
					upgraded = true;
					buf = buf.subarray(idx + 4);
					clearTimeout(timer);
					resolve();
				}

				while (buf.length >= 2) {
					const b0 = buf[0];
					const b1 = buf[1];
					const fin = (b0 & 0x80) !== 0;
					const opcode = b0 & 0x0f;
					const masked = (b1 & 0x80) !== 0;
					let len = b1 & 0x7f;
					let off = 2;
					if (len === 126) {
						if (buf.length < 4) return;
						len = buf.readUInt16BE(2);
						off = 4;
					} else if (len === 127) {
						if (buf.length < 10) return;
						len = Number(buf.readBigUInt64BE(2));
						off = 10;
					}
					const maskLen = masked ? 4 : 0;
					if (buf.length < off + maskLen + len) return;
					let payload = buf.subarray(off + maskLen, off + maskLen + len);
					if (masked) {
						const mask = buf.subarray(off, off + 4);
						const unmasked = Buffer.alloc(len);
						for (let i = 0; i < len; i++) unmasked[i] = payload[i] ^ mask[i & 3];
						payload = unmasked;
					}
					buf = buf.subarray(off + maskLen + len);

					if (opcode === 0x8) {
						sock.end();
						return;
					}
					if (opcode === 0x9) {
						this._writeFrame(0xA, payload);
						continue;
					}
					if (opcode === 0xA) continue;
					if (opcode === 0x1 || opcode === 0x2 || opcode === 0x0) {
						fragChunks.push(payload);
						if (fin) {
							const text = Buffer.concat(fragChunks).toString("utf8");
							fragChunks = [];
							this._onMessage(text);
						}
					}
				}
			});
		});
	}

	_writeFrame(opcode, payloadBuf) {
		if (!this.sock || this.closed) return;
		const payload = Buffer.isBuffer(payloadBuf) ? payloadBuf : Buffer.from(payloadBuf, "utf8");
		const mask = crypto.randomBytes(4);
		let hdr;
		if (payload.length < 126) {
			hdr = Buffer.from([0x80 | opcode, 0x80 | payload.length]);
		} else if (payload.length < 65536) {
			hdr = Buffer.alloc(4);
			hdr[0] = 0x80 | opcode;
			hdr[1] = 0x80 | 126;
			hdr.writeUInt16BE(payload.length, 2);
		} else {
			hdr = Buffer.alloc(10);
			hdr[0] = 0x80 | opcode;
			hdr[1] = 0x80 | 127;
			hdr.writeBigUInt64BE(BigInt(payload.length), 2);
		}
		const masked = Buffer.alloc(payload.length);
		for (let i = 0; i < payload.length; i++) masked[i] = payload[i] ^ mask[i & 3];
		this.sock.write(Buffer.concat([hdr, mask, masked]));
	}

	_onMessage(text) {
		let msg;
		try { msg = JSON.parse(text); } catch { return; }
		if (msg.id !== undefined) {
			const entry = this.pending.get(msg.id);
			if (entry) {
				this.pending.delete(msg.id);
				clearTimeout(entry.timer);
				if (msg.error) {
					entry.reject(new Error(`CDP ${entry.method} error: ${msg.error.message || JSON.stringify(msg.error)}`));
				} else {
					entry.resolve(msg.result);
				}
			}
		} else if (msg.method) {
			const set = this.listeners.get(msg.method);
			if (set) {
				for (const fn of [...set]) {
					try { fn(msg.params || {}); } catch {}
				}
			}
		}
	}

	_failAll(err) {
		for (const [, entry] of this.pending) {
			clearTimeout(entry.timer);
			entry.reject(err);
		}
		this.pending.clear();
	}

	on(method, fn) {
		let set = this.listeners.get(method);
		if (!set) {
			set = new Set();
			this.listeners.set(method, set);
		}
		set.add(fn);
		return () => set.delete(fn);
	}

	waitForEvent(method, timeoutMs = 15000, predicate = null) {
		return new Promise((resolve, reject) => {
			let off = null;
			const timer = setTimeout(() => {
				if (off) off();
				reject(new Error(`Timed out waiting for CDP event ${method} (${timeoutMs}ms)`));
			}, timeoutMs);
			off = this.on(method, params => {
				if (predicate && !predicate(params)) return;
				clearTimeout(timer);
				if (off) off();
				resolve(params);
			});
		});
	}

	send(method, params = {}, timeoutMs = 30000) {
		if (this.closed || !this.sock) {
			return Promise.reject(new Error(`CDP client is closed (calling ${method})`));
		}
		const id = this.nextId++;
		return new Promise((resolve, reject) => {
			const timer = setTimeout(() => {
				this.pending.delete(id);
				reject(new Error(`CDP ${method} timed out after ${timeoutMs}ms`));
			}, timeoutMs);
			this.pending.set(id, { resolve, reject, timer, method });
			this._writeFrame(0x1, JSON.stringify({ id, method, params }));
		});
	}

	async evalJs(expression, timeoutMs = 30000) {
		const res = await this.send("Runtime.evaluate", {
			expression,
			returnByValue: true
		}, timeoutMs);
		if (res?.exceptionDetails) {
			throw new Error(`Chrome JS exception: ${JSON.stringify(res.exceptionDetails)}`);
		}
		return res?.result?.value;
	}

	close() {
		this.closed = true;
		this._failAll(new Error("CDP client closed"));
		if (this.sock) {
			try { this.sock.end(); } catch {}
			try { this.sock.destroy(); } catch {}
			this.sock = null;
		}
	}
}

async function spawnChrome(chromeBin, label, width = 1200, height = 630, scale = 2.0) {
	const profileDir = path.join(TMP, `chrome-profile-${label}`);
	fs.mkdirSync(profileDir, { recursive: true });

	const proc = spawn(chromeBin, [
		"--headless=new",
		"--remote-debugging-port=0",
		`--user-data-dir=${profileDir}`,
		"--no-first-run",
		"--no-default-browser-check",
		`--window-size=${width},${height}`,
		"--disable-background-networking",
		"--disable-component-update",
		"--disable-sync",
		"--metrics-recording-only",
		"--mute-audio",
		"--no-pings",
		"about:blank"
	], { stdio: ["ignore", "pipe", "pipe"] });
	children.add(proc);

	let stderrBuf = "";
	let debugPort = 0;
	let exited = false;
	proc.on("exit", () => { exited = true; });
	proc.stderr.on("data", chunk => {
		stderrBuf += chunk.toString("utf8");
		if (!debugPort) {
			const m = stderrBuf.match(/DevTools listening on ws:\/\/[^:]+:(\d+)\//);
			if (m) debugPort = parseInt(m[1], 10);
		}
	});

	const activePortFile = path.join(profileDir, "DevToolsActivePort");
	const tStart = performance.now();
	while (!debugPort && !exited && performance.now() - tStart < 15000) {
		if (fs.existsSync(activePortFile)) {
			try {
				const firstLine = fs.readFileSync(activePortFile, "utf8").split("\n")[0].trim();
				const p = parseInt(firstLine, 10);
				if (p > 0) debugPort = p;
			} catch {}
		}
		if (!debugPort) await sleep(20);
	}
	if (!debugPort) {
		killProcessTree(proc.pid, "SIGKILL");
		throw new Error(`Chrome did not open a DevTools port within 15s.\n${stderrBuf}`);
	}

	let versionInfo = null;
	let pageTarget = null;
	const tTarget = performance.now();
	while (!pageTarget && performance.now() - tTarget < 10000) {
		try {
			if (!versionInfo) versionInfo = await httpGetJson(`http://127.0.0.1:${debugPort}/json/version`, 2000);
			const targets = await httpGetJson(`http://127.0.0.1:${debugPort}/json/list`, 2000);
			pageTarget = targets.find(t => t.type === "page" && t.webSocketDebuggerUrl);
		} catch {}
		if (!pageTarget) await sleep(25);
	}
	if (!pageTarget) {
		killProcessTree(proc.pid, "SIGKILL");
		throw new Error(`Chrome did not expose a page target on port ${debugPort}.\n${stderrBuf}`);
	}

	const cdp = new CdpClient(pageTarget.webSocketDebuggerUrl);
	await cdp.connect();
	await cdp.send("Page.enable");
	await cdp.send("Runtime.enable");
	await cdp.send("Emulation.setDeviceMetricsOverride", {
		width,
		height,
		deviceScaleFactor: scale,
		mobile: false
	});

	let peakRssMb = readProcessTreeInfo(proc.pid).rssMb;
	const sampleRss = () => {
		const mb = readProcessTreeInfo(proc.pid).rssMb;
		if (mb > peakRssMb) peakRssMb = mb;
		return mb;
	};
	const rssTimer = setInterval(sampleRss, 100);
	rssTimer.unref?.();

	async function navigate(url) {
		const loadWait = cdp.waitForEvent("Page.loadEventFired", 15000);
		await cdp.send("Page.navigate", { url });
		await loadWait;
		sampleRss();
	}

	async function setHtml(html) {
		const treeRes = await cdp.send("Page.getFrameTree");
		const frameId = treeRes.frameTree.frame.id;
		const loadWait = cdp.waitForEvent("Page.loadEventFired", 15000);
		await cdp.send("Page.setDocumentContent", { frameId, html });
		await loadWait;
		sampleRss();
	}

	async function close() {
		clearInterval(rssTimer);
		sampleRss();
		cdp.close();
		children.delete(proc);
		killProcessTree(proc.pid, "SIGTERM");
		await new Promise(resolve => {
			if (exited) return resolve();
			const timer = setTimeout(() => {
				killProcessTree(proc.pid, "SIGKILL");
				resolve();
			}, 2000);
			proc.once("exit", () => { clearTimeout(timer); resolve(); });
		});
	}

	return {
		proc,
		cdp,
		debugPort,
		version: versionInfo?.Browser || "Chrome",
		navigate,
		setHtml,
		sampleRss,
		get peakRssMb() { return peakRssMb; },
		close
	};
}

// ---- Fixtures ----

function buildOgCardHtml(index) {
	const hues = [210, 260, 165, 340, 32];
	const h1 = hues[index % hues.length];
	const h2 = (h1 + 45) % 360;
	const latency = (4.2 + (index % 17) * 0.3).toFixed(1);
	const rss = (22 + (index % 9) * 1.1).toFixed(1);
	return `<!doctype html>
<html>
<head>
<meta charset="utf-8">
<style>
  * { box-sizing: border-box; }
  html, body { margin: 0; padding: 0; width: 1200px; height: 630px; overflow: hidden; font-family: system-ui, -apple-system, sans-serif; }
  .card {
    width: 1200px; height: 630px; padding: 56px;
    background: linear-gradient(135deg, hsl(${h1}, 42%, 12%) 0%, hsl(${h2}, 48%, 18%) 100%);
    color: #f8fafc; display: flex; flex-direction: column; justify-content: space-between;
  }
  .top { display: flex; align-items: center; justify-content: space-between; }
  .brand { display: flex; align-items: center; gap: 14px; font-size: 24px; font-weight: 700; letter-spacing: -0.02em; }
  .pill { padding: 8px 18px; border-radius: 999px; background: rgba(255,255,255,0.12); border: 1px solid rgba(255,255,255,0.2); font-size: 16px; font-weight: 600; }
  .hero h1 { margin: 0 0 18px; font-size: 56px; line-height: 1.08; letter-spacing: -0.03em; max-width: 960px; }
  .hero p { margin: 0; font-size: 24px; color: rgba(248,250,252,0.78); max-width: 860px; }
  .grid { display: grid; grid-template-columns: repeat(3, 1fr); gap: 20px; }
  .metric { background: rgba(15,23,42,0.45); border: 1px solid rgba(255,255,255,0.14); border-radius: 16px; padding: 20px 24px; }
  .metric .k { font-size: 14px; text-transform: uppercase; letter-spacing: 0.08em; color: rgba(248,250,252,0.65); }
  .metric .v { font-size: 34px; font-weight: 700; margin-top: 6px; }
</style>
</head>
<body>
  <div class="card">
    <div class="top">
      <div class="brand">
        <svg width="36" height="36" viewBox="0 0 36 36" fill="none">
          <rect width="36" height="36" rx="10" fill="hsl(${h1}, 85%, 60%)"/>
          <path d="M10 10h5v16h-5zM21 10h5v16h-5zM15 16h6v4h-6z" fill="#0f172a"/>
        </svg>
        <span>Helder Headless</span>
      </div>
      <div class="pill">Release #${index + 1}</div>
    </div>
    <div class="hero">
      <h1>Zero-Chromium Rendering for Card #${index + 100}</h1>
      <p>Flexbox, CSS Grid, linear gradients, and inline SVG rendered deterministically at 2400x1260.</p>
    </div>
    <div class="grid">
      <div class="metric"><div class="k">Warm Latency</div><div class="v">${latency} ms</div></div>
      <div class="metric"><div class="k">Worker RSS</div><div class="v">${rss} MB</div></div>
      <div class="metric"><div class="k">Determinism</div><div class="v">100%</div></div>
    </div>
  </div>
</body>
</html>`;
}

function buildInvoiceHtml() {
	const items = [
		["Helder Engine Pro License", 4, 299],
		["Dedicated Build Runners", 2, 180],
		["Deterministic PDF Pipeline", 1, 450],
		["Priority Engineering Support", 1, 600],
		["Enterprise Audit & SLA", 1, 350]
	];
	let subtotal = 0;
	const rows = items.map(([name, qty, unit], i) => {
		const total = qty * unit;
		subtotal += total;
		return `<tr><td>${i + 1}</td><td>${name}</td><td class="num">${qty}</td><td class="num">$${unit.toFixed(2)}</td><td class="num">$${total.toFixed(2)}</td></tr>`;
	}).join("");
	const tax = subtotal * 0.08;
	const grand = subtotal + tax;
	return `<!doctype html>
<html>
<head>
<meta charset="utf-8">
<style>
  @page { size: A4; margin: 18mm; }
  * { box-sizing: border-box; }
  body { margin: 0; font-family: system-ui, -apple-system, sans-serif; color: #0f172a; font-size: 13px; line-height: 1.5; }
  header { display: flex; justify-content: space-between; align-items: flex-start; border-bottom: 2px solid #0f172a; padding-bottom: 16px; margin-bottom: 24px; }
  h1 { margin: 0; font-size: 26px; letter-spacing: -0.02em; }
  .meta { text-align: right; color: #475569; }
  .parties { display: grid; grid-template-columns: 1fr 1fr; gap: 24px; margin-bottom: 24px; }
  .box { background: #f8fafc; border: 1px solid #e2e8f0; border-radius: 8px; padding: 14px; }
  .box h2 { margin: 0 0 6px; font-size: 11px; text-transform: uppercase; letter-spacing: 0.08em; color: #64748b; }
  table { width: 100%; border-collapse: collapse; margin-bottom: 24px; }
  th { text-align: left; background: #0f172a; color: #fff; padding: 10px 12px; font-size: 12px; }
  td { padding: 10px 12px; border-bottom: 1px solid #e2e8f0; }
  tr:nth-child(even) td { background: #f8fafc; }
  .num { text-align: right; font-variant-numeric: tabular-nums; }
  .totals { margin-left: auto; width: 280px; }
  .totals div { display: flex; justify-content: space-between; padding: 6px 0; border-bottom: 1px solid #e2e8f0; }
  .totals .grand { font-size: 16px; font-weight: 700; border-top: 2px solid #0f172a; border-bottom: none; padding-top: 10px; }
</style>
</head>
<body>
  <header>
    <div><h1>INVOICE #INV-2026-0042</h1><div>Issued December 6, 2026</div></div>
    <div class="meta"><strong>Helder Systems Inc.</strong><br>billing@helder.build<br>VAT BE0123.456.789</div>
  </header>
  <section class="parties">
    <div class="box"><h2>Bill To</h2><strong>Acme Cloud Corp.</strong><br>400 Market Street, Suite 900<br>San Francisco, CA 94105</div>
    <div class="box"><h2>Payment Terms</h2>Net 30 Days<br>Due January 5, 2027<br>Wire / ACH Reference: INV-0042</div>
  </section>
  <table>
    <thead><tr><th>#</th><th>Description</th><th class="num">Qty</th><th class="num">Unit Price</th><th class="num">Amount</th></tr></thead>
    <tbody>${rows}</tbody>
  </table>
  <section class="totals">
    <div><span>Subtotal</span><span>$${subtotal.toFixed(2)}</span></div>
    <div><span>Tax (8%)</span><span>$${tax.toFixed(2)}</span></div>
    <div class="grand"><span>Total Due</span><span>$${grand.toFixed(2)}</span></div>
  </section>
</body>
</html>`;
}

function build20PageReportHtml() {
	// ~600 rows across ~20 A4 pages
	const rows = [];
	const regions = ["us-east", "us-west", "eu-central", "ap-south"];
	const services = ["render-api", "pdf-worker", "og-edge", "cdp-pool", "asset-cdn"];
	for (let i = 0; i < 640; i++) {
		const region = regions[i % regions.length];
		const svc = services[i % services.length];
		const p50 = (3.5 + (i % 25) * 0.4).toFixed(1);
		const p95 = (8.2 + (i % 30) * 0.7).toFixed(1);
		const reqs = 12000 + (i * 379) % 85000;
		rows.push(
			`<tr><td>#${10000 + i}</td><td>${svc}</td><td>${region}</td>` +
			`<td class="num">${reqs.toLocaleString("en-US")}</td>` +
			`<td class="num">${p50} ms</td><td class="num">${p95} ms</td>` +
			`<td><span class="ok">PASS</span></td></tr>`
		);
	}
	return `<!doctype html>
<html>
<head>
<meta charset="utf-8">
<style>
  @page { size: A4; margin: 14mm; }
  * { box-sizing: border-box; }
  body { margin: 0; font-family: system-ui, -apple-system, sans-serif; color: #0f172a; font-size: 11px; line-height: 1.35; }
  h1 { margin: 0 0 4px; font-size: 20px; }
  .sub { color: #64748b; margin-bottom: 14px; }
  table { width: 100%; border-collapse: collapse; }
  thead { display: table-header-group; }
  tr { break-inside: avoid; }
  th { text-align: left; background: #1e293b; color: #fff; padding: 6px 8px; font-size: 10px; text-transform: uppercase; }
  td { padding: 5px 8px; border-bottom: 1px solid #e2e8f0; }
  tbody tr:nth-child(even) td { background: #f8fafc; }
  .num { text-align: right; font-variant-numeric: tabular-nums; }
  .ok { display: inline-block; padding: 1px 6px; border-radius: 4px; background: #dcfce7; color: #166534; font-weight: 600; font-size: 9px; }
</style>
</head>
<body>
  <h1>Quarterly Fleet Performance Report</h1>
  <div class="sub">640 deterministic service-window records (~20 A4 pages)</div>
  <table>
    <thead><tr><th>ID</th><th>Service</th><th>Region</th><th class="num">Requests</th><th class="num">p50</th><th class="num">p95</th><th>Status</th></tr></thead>
    <tbody>${rows.join("")}</tbody>
  </table>
</body>
</html>`;
}

function buildSpaHtml() {
	return `<!doctype html>
<html>
<head>
<meta charset="utf-8">
<title>Helder SPA Dashboard</title>
<style>
  * { box-sizing: border-box; }
  body { margin: 0; font-family: system-ui, -apple-system, sans-serif; background: #f1f5f9; color: #0f172a; }
  header { background: #0f172a; color: #fff; padding: 14px 24px; display: flex; justify-content: space-between; align-items: center; }
  main { max-width: 1180px; margin: 20px auto; padding: 0 20px; }
  .kpis { display: grid; grid-template-columns: repeat(4, 1fr); gap: 14px; margin-bottom: 20px; }
  .kpi { background: #fff; border: 1px solid #e2e8f0; border-radius: 10px; padding: 16px; }
  .kpi .label { font-size: 12px; color: #64748b; }
  .kpi .val { font-size: 26px; font-weight: 700; margin-top: 4px; }
  .list { display: grid; grid-template-columns: repeat(3, 1fr); gap: 12px; }
  .item { background: #fff; border: 1px solid #e2e8f0; border-radius: 10px; padding: 14px; }
  .item h3 { margin: 0 0 6px; font-size: 14px; }
  .item p { margin: 0; font-size: 12px; color: #475569; }
</style>
</head>
<body>
  <header><strong>Helder Cloud Console</strong><span id="status">Loading...</span></header>
  <main>
    <section class="kpis" id="kpis"></section>
    <section class="list" id="list"></section>
  </main>
  <script>
    (function hydrate() {
      const kpis = [
        ["Active Workers", "128"],
        ["p95 Render", "6.4 ms"],
        ["Avg RSS", "24.8 MB"],
        ["Error Rate", "0.00%"]
      ];
      const kpiEl = document.getElementById("kpis");
      for (const [label, val] of kpis) {
        const d = document.createElement("div");
        d.className = "kpi";
        d.innerHTML = '<div class="label">' + label + '</div><div class="val">' + val + '</div>';
        kpiEl.appendChild(d);
      }
      const listEl = document.getElementById("list");
      for (let i = 0; i < 48; i++) {
        const art = document.createElement("article");
        art.className = "item";
        art.innerHTML = '<h3>Worker Node #' + (i + 1) + '</h3><p>Healthy &middot; Queue depth ' + (i % 5) + ' &middot; Region eu-west</p>';
        listEl.appendChild(art);
      }
      document.getElementById("status").textContent = "Hydrated (48 nodes)";
      window.__spaHydrated = true;
    })();
  </script>
</body>
</html>`;
}

function buildAnimationHtml() {
	return `<!doctype html>
<html>
<head>
<meta charset="utf-8">
<style>
  * { box-sizing: border-box; }
  html, body { margin: 0; padding: 0; width: 640px; height: 360px; overflow: hidden; background: #0f172a; font-family: system-ui, sans-serif; }
  @keyframes orbit {
    0%   { transform: translate(0px, 0px) scale(1); opacity: 0.7; }
    50%  { transform: translate(320px, 90px) scale(1.25); opacity: 1; }
    100% { transform: translate(0px, 0px) scale(1); opacity: 0.7; }
  }
  @keyframes bar {
    0%   { transform: scaleX(0.1); }
    100% { transform: scaleX(1); }
  }
  .stage { position: relative; width: 640px; height: 360px; padding: 32px; color: #f8fafc; }
  .orb {
    position: absolute; top: 80px; left: 60px; width: 96px; height: 96px; border-radius: 999px;
    background: linear-gradient(135deg, #38bdf8, #818cf8);
    animation: orbit 1s linear infinite;
  }
  .track { position: absolute; left: 32px; right: 32px; bottom: 40px; height: 12px; border-radius: 6px; background: rgba(255,255,255,0.12); overflow: hidden; }
  .fill { width: 100%; height: 100%; background: #38bdf8; transform-origin: left center; animation: bar 1s linear infinite; }
  h1 { margin: 0; font-size: 28px; }
</style>
</head>
<body>
  <div class="stage">
    <h1>Deterministic 60fps Export</h1>
    <div class="orb"></div>
    <div class="track"><div class="fill"></div></div>
  </div>
</body>
</html>`;
}

// ---- Local Fixture HTTP Server ----

function startFixtureServer(spaHtml) {
	return new Promise(resolve => {
		server = http.createServer((req, res) => {
			if (req.url === "/spa") {
				res.writeHead(200, { "Content-Type": "text/html; charset=utf-8" });
				res.end(spaHtml);
			} else {
				res.writeHead(404, { "Content-Type": "text/plain" });
				res.end("Not found");
			}
		});
		server.listen(0, "127.0.0.1", () => {
			const addr = server.address();
			resolve(`http://127.0.0.1:${addr.port}`);
		});
	});
}

// ---- Build Helder Headless Binary if Needed ----

function ensureHeadlessBuilt() {
	if (process.env.HELDER_HEADLESS_BIN && fs.existsSync(process.env.HELDER_HEADLESS_BIN)) {
		log(`Using HELDER_HEADLESS_BIN=${process.env.HELDER_HEADLESS_BIN}`);
		return process.env.HELDER_HEADLESS_BIN;
	}
	if (!SKIP_BUILD || !fs.existsSync(HEADLESS_BIN)) {
		log("Building apps/headless/bin/helder-headless...");
		const b = spawnSync("node", [CLI, "build", "apps/headless", "-o", HEADLESS_BIN], {
			cwd: ROOT, encoding: "utf8", timeout: 180000
		});
		if (b.status !== 0) {
			throw new Error(`Failed to build helder-headless:\n${b.stdout}\n${b.stderr}`);
		}
	} else {
		log("Reusing existing apps/headless/bin/helder-headless (--skip-build).");
	}
	return HEADLESS_BIN;
}

// ---- Helder Benchmarks ----

async function runHelderBenchmarks(binaryPath, baseUrl) {
	const results = {};

	// Bench 1: Static OG Card Burst (50 cards @ 1200x630 @ 2x)
	log("Helder Bench 1: Static OG Card Burst (50 cards, 1200x630 @ 2x)...");
	{
		const r = new Renderer({ binaryPath, concurrency: 1 });
		try {
			const tCold0 = performance.now();
			const first = await r.png(buildOgCardHtml(0), { width: 1200, height: 630, scale: 2, js: false });
			const coldMs = round1(performance.now() - tCold0);

			let peakRssMb = readPidsRssMb(r.workerPids);
			const warmTimes = [];
			let totalBytes = first.length;
			const tBurst0 = performance.now();
			for (let i = 1; i < 50; i++) {
				const t0 = performance.now();
				const buf = await r.png(buildOgCardHtml(i), { width: 1200, height: 630, scale: 2, js: false });
				warmTimes.push(performance.now() - t0);
				totalBytes += buf.length;
				if (i % 10 === 0) {
					const mb = readPidsRssMb(r.workerPids);
					if (mb > peakRssMb) peakRssMb = mb;
				}
			}
			const burstMs = performance.now() - tBurst0;
			peakRssMb = Math.max(peakRssMb, readPidsRssMb(r.workerPids));

			results.ogBurst = {
				cards: 50,
				coldMs,
				warmP50Ms: round1(percentile(warmTimes, 0.5)),
				warmP95Ms: round1(percentile(warmTimes, 0.95)),
				throughputCps: round1(49 / (burstMs / 1000)),
				avgKb: round1(totalBytes / 50 / 1024),
				peakRssMb
			};
		} finally {
			await r.close();
		}
	}

	// Bench 2: Paged PDF Invoice & 20-Page Table Report
	log("Helder Bench 2: Paged PDF Invoice (1-page) & 20-Page Table Report...");
	{
		const r = new Renderer({ binaryPath, concurrency: 1 });
		try {
			const invoiceHtml = buildInvoiceHtml();
			const reportHtml = build20PageReportHtml();
			// Warm worker once
			await r.pdf(invoiceHtml, { format: "A4", js: false });

			const tInv0 = performance.now();
			const invBuf = await r.pdf(invoiceHtml, { format: "A4", js: false });
			const invoiceMs = round1(performance.now() - tInv0);

			const tRep0 = performance.now();
			const repBuf = await r.pdf(reportHtml, { format: "A4", js: false });
			const reportMs = round1(performance.now() - tRep0);

			const peakRssMb = readPidsRssMb(r.workerPids);
			results.pdf = {
				invoiceMs,
				invoiceKb: round1(invBuf.length / 1024),
				report20pMs: reportMs,
				report20pKb: round1(repBuf.length / 1024),
				peakRssMb
			};
		} finally {
			await r.close();
		}
	}

	// Bench 3: JS-Hydrated SPA Capture + Accessibility Tree & 4-Worker Concurrency RSS Density
	log("Helder Bench 3: JS-Hydrated SPA + Tree & 4-Worker Concurrency RSS...");
	{
		const spaUrl = `${baseUrl}/spa`;
		const r = new Renderer({ binaryPath, concurrency: 4 });
		try {
			const t0 = performance.now();
			const pngBuf = await r.png(spaUrl, { width: 1280, height: 800, scale: 1, js: true });
			const treeData = await r.tree(spaUrl, { width: 1280, height: 800, js: true });
			const singleMs = round1(performance.now() - t0);

			// Drive 4 concurrent workers simultaneously
			const tConc0 = performance.now();
			await Promise.all([
				r.png(spaUrl, { width: 1280, height: 800, js: true }),
				r.png(spaUrl, { width: 1280, height: 800, js: true }),
				r.png(spaUrl, { width: 1280, height: 800, js: true }),
				r.png(spaUrl, { width: 1280, height: 800, js: true })
			]);
			const concurrent4Ms = round1(performance.now() - tConc0);
			const total4WorkerRssMb = readPidsRssMb(r.workerPids);

			results.spaAndDensity = {
				captureAndTreeMs: singleMs,
				pngKb: round1(pngBuf.length / 1024),
				treeNodes: Array.isArray(treeData?.nodes) ? treeData.nodes.length : 0,
				concurrent4Ms,
				workerCount: r.workerPids.length,
				total4WorkerRssMb
			};
		} finally {
			await r.close();
		}
	}

	// Bench 4: Deterministic 60fps Animation Export (60 frames @ 640x360)
	log("Helder Bench 4: Deterministic 60fps Animation Export (60 frames @ 640x360)...");
	{
		const animHtml = buildAnimationHtml();
		const r = new Renderer({ binaryPath, concurrency: 1 });
		try {
			const runOnce = async () => {
				const h = crypto.createHash("sha256");
				let count = 0;
				let bytes = 0;
				const t0 = performance.now();
				for await (const frame of r.frames(animHtml, { width: 640, height: 360, fps: 60, count: 60, scale: 1 })) {
					h.update(frame.png);
					bytes += frame.png.length;
					count++;
				}
				return {
					totalMs: round1(performance.now() - t0),
					count,
					bytes,
					sha256: h.digest("hex")
				};
			};

			const run1 = await runOnce();
			const run2 = await runOnce();
			const peakRssMb = readPidsRssMb(r.workerPids);

			results.animation60fps = {
				frames: run1.count,
				totalMs: run1.totalMs,
				msPerFrame: round2(run1.totalMs / Math.max(1, run1.count)),
				fps: round1(run1.count / (run1.totalMs / 1000)),
				totalKb: round1(run1.bytes / 1024),
				deterministic: run1.sha256 === run2.sha256,
				sha256: run1.sha256.slice(0, 16),
				peakRssMb
			};
		} finally {
			await r.close();
		}
	}

	return results;
}

// ---- Chrome Head-to-Head Benchmarks ----

async function runChromeBenchmarks(chromeBin, baseUrl) {
	const results = {};
	let browserVersion = "Chrome";

	// Bench 1: Static OG Card Burst
	log("Chrome Bench 1: Static OG Card Burst (50 cards, 1200x630 @ 2x)...");
	{
		const tCold0 = performance.now();
		const ch = await spawnChrome(chromeBin, "og", 1200, 630, 2.0);
		browserVersion = ch.version;
		try {
			await ch.setHtml(buildOgCardHtml(0));
			const firstShot = await ch.cdp.send("Page.captureScreenshot", { format: "png" });
			const coldMs = round1(performance.now() - tCold0);
			let totalBytes = Buffer.from(firstShot.data, "base64").length;

			const warmTimes = [];
			const tBurst0 = performance.now();
			for (let i = 1; i < 50; i++) {
				const t0 = performance.now();
				await ch.setHtml(buildOgCardHtml(i));
				const shot = await ch.cdp.send("Page.captureScreenshot", { format: "png" });
				warmTimes.push(performance.now() - t0);
				totalBytes += Buffer.from(shot.data, "base64").length;
			}
			const burstMs = performance.now() - tBurst0;
			ch.sampleRss();

			results.ogBurst = {
				cards: 50,
				coldMs,
				warmP50Ms: round1(percentile(warmTimes, 0.5)),
				warmP95Ms: round1(percentile(warmTimes, 0.95)),
				throughputCps: round1(49 / (burstMs / 1000)),
				avgKb: round1(totalBytes / 50 / 1024),
				peakRssMb: ch.peakRssMb
			};
		} finally {
			await ch.close();
		}
	}

	// Bench 2: Paged PDF Invoice & 20-Page Report
	log("Chrome Bench 2: Paged PDF Invoice (1-page) & 20-Page Table Report...");
	{
		const ch = await spawnChrome(chromeBin, "pdf", 1200, 800, 1.0);
		try {
			const invoiceHtml = buildInvoiceHtml();
			const reportHtml = build20PageReportHtml();
			await ch.setHtml(invoiceHtml);
			await ch.cdp.send("Page.printToPDF", { printBackground: true, preferCSSPageSize: true });

			const tInv0 = performance.now();
			await ch.setHtml(invoiceHtml);
			const invRes = await ch.cdp.send("Page.printToPDF", { printBackground: true, preferCSSPageSize: true });
			const invoiceMs = round1(performance.now() - tInv0);
			const invBuf = Buffer.from(invRes.data, "base64");

			const tRep0 = performance.now();
			await ch.setHtml(reportHtml);
			const repRes = await ch.cdp.send("Page.printToPDF", { printBackground: true, preferCSSPageSize: true });
			const reportMs = round1(performance.now() - tRep0);
			const repBuf = Buffer.from(repRes.data, "base64");

			ch.sampleRss();
			results.pdf = {
				invoiceMs,
				invoiceKb: round1(invBuf.length / 1024),
				report20pMs: reportMs,
				report20pKb: round1(repBuf.length / 1024),
				peakRssMb: ch.peakRssMb
			};
		} finally {
			await ch.close();
		}
	}

	// Bench 3: JS-Hydrated SPA Capture + Accessibility Tree & 4-Instance RSS Density
	log("Chrome Bench 3: JS-Hydrated SPA + Tree & 4-Instance RSS Density...");
	{
		const spaUrl = `${baseUrl}/spa`;
		const instances = await Promise.all([
			spawnChrome(chromeBin, "spa-1", 1280, 800, 1.0),
			spawnChrome(chromeBin, "spa-2", 1280, 800, 1.0),
			spawnChrome(chromeBin, "spa-3", 1280, 800, 1.0),
			spawnChrome(chromeBin, "spa-4", 1280, 800, 1.0)
		]);
		try {
			const c0 = instances[0];
			const t0 = performance.now();
			await c0.navigate(spaUrl);
			const shot = await c0.cdp.send("Page.captureScreenshot", { format: "png" });
			const ax = await c0.cdp.send("Accessibility.getFullAXTree");
			const singleMs = round1(performance.now() - t0);

			const tConc0 = performance.now();
			await Promise.all(instances.map(async inst => {
				await inst.navigate(spaUrl);
				await inst.cdp.send("Page.captureScreenshot", { format: "png" });
			}));
			const concurrent4Ms = round1(performance.now() - tConc0);

			let total4RssMb = 0;
			for (const inst of instances) {
				total4RssMb += inst.sampleRss();
			}

			results.spaAndDensity = {
				captureAndTreeMs: singleMs,
				pngKb: round1(Buffer.from(shot.data, "base64").length / 1024),
				treeNodes: Array.isArray(ax?.nodes) ? ax.nodes.length : 0,
				concurrent4Ms,
				workerCount: instances.length,
				total4WorkerRssMb: round1(total4RssMb)
			};
		} finally {
			await Promise.all(instances.map(inst => inst.close()));
		}
	}

	// Bench 4: 60-frame capture reference
	log("Chrome Bench 4: 60-frame Screenshot Capture Reference (640x360)...");
	{
		const ch = await spawnChrome(chromeBin, "anim", 640, 360, 1.0);
		try {
			await ch.setHtml(buildAnimationHtml());
			let totalBytes = 0;
			const t0 = performance.now();
			for (let i = 0; i < 60; i++) {
				const shot = await ch.cdp.send("Page.captureScreenshot", { format: "png" });
				totalBytes += Buffer.from(shot.data, "base64").length;
			}
			const totalMs = round1(performance.now() - t0);
			ch.sampleRss();
			results.animation60fps = {
				frames: 60,
				totalMs,
				msPerFrame: round2(totalMs / 60),
				fps: round1(60 / (totalMs / 1000)),
				totalKb: round1(totalBytes / 1024),
				deterministic: null,
				peakRssMb: ch.peakRssMb
			};
		} finally {
			await ch.close();
		}
	}

	return { version: browserVersion, results };
}

// ---- Summary Printer ----

function printSummary(report) {
	console.log(`\n=== @helder.build/headless Benchmark (${report.platform}, sha ${report.sha}) ===`);
	const h = report.helder;
	const c = report.chrome?.results;

	if (h) {
		console.log("\n[Bench 1] Static OG Card Burst (50 cards, 1200x630 @ 2x)");
		console.log(`  Helder: cold=${h.ogBurst.coldMs}ms  p50=${h.ogBurst.warmP50Ms}ms  p95=${h.ogBurst.warmP95Ms}ms  ${h.ogBurst.throughputCps} cards/s  peakRSS=${h.ogBurst.peakRssMb}MB`);
		if (c) {
			console.log(`  Chrome: cold=${c.ogBurst.coldMs}ms  p50=${c.ogBurst.warmP50Ms}ms  p95=${c.ogBurst.warmP95Ms}ms  ${c.ogBurst.throughputCps} cards/s  peakRSS=${c.ogBurst.peakRssMb}MB`);
		}

		console.log("\n[Bench 2] Paged PDF (1-page Invoice & 20-page Table Report)");
		console.log(`  Helder: 1p=${h.pdf.invoiceMs}ms (${h.pdf.invoiceKb}KB)  20p=${h.pdf.report20pMs}ms (${h.pdf.report20pKb}KB)  peakRSS=${h.pdf.peakRssMb}MB`);
		if (c) {
			console.log(`  Chrome: 1p=${c.pdf.invoiceMs}ms (${c.pdf.invoiceKb}KB)  20p=${c.pdf.report20pMs}ms (${c.pdf.report20pKb}KB)  peakRSS=${c.pdf.peakRssMb}MB`);
		}

		console.log("\n[Bench 3] JS-Hydrated SPA + Tree & 4-Worker Concurrency RSS");
		console.log(`  Helder: capture+tree=${h.spaAndDensity.captureAndTreeMs}ms (${h.spaAndDensity.treeNodes} nodes)  4x-concurrent=${h.spaAndDensity.concurrent4Ms}ms  4x-RSS=${h.spaAndDensity.total4WorkerRssMb}MB`);
		if (c) {
			console.log(`  Chrome: capture+tree=${c.spaAndDensity.captureAndTreeMs}ms (${c.spaAndDensity.treeNodes} nodes)  4x-concurrent=${c.spaAndDensity.concurrent4Ms}ms  4x-RSS=${c.spaAndDensity.total4WorkerRssMb}MB`);
		}

		console.log("\n[Bench 4] Deterministic 60fps Animation Export (60 frames @ 640x360)");
		console.log(`  Helder: total=${h.animation60fps.totalMs}ms  ${h.animation60fps.msPerFrame}ms/frame (${h.animation60fps.fps} fps)  deterministic=${h.animation60fps.deterministic} (${h.animation60fps.sha256})  peakRSS=${h.animation60fps.peakRssMb}MB`);
		if (c) {
			console.log(`  Chrome: total=${c.animation60fps.totalMs}ms  ${c.animation60fps.msPerFrame}ms/frame (${c.animation60fps.fps} fps)  peakRSS=${c.animation60fps.peakRssMb}MB`);
		}
	} else if (c) {
		console.log("\nChrome-only results:");
		console.log(JSON.stringify(report.chrome, null, 2));
	}
}

// ---- Main ----

try {
	const baseUrl = await startFixtureServer(buildSpaHtml());
	const report = {
		timestamp: new Date().toISOString(),
		sha: gitShortSha(),
		platform: `${process.platform}-${process.arch}`,
		helder: null,
		chrome: null
	};

	if (!CHROME_ONLY) {
		const bin = ensureHeadlessBuilt();
		report.helder = await runHelderBenchmarks(bin, baseUrl);
	}

	if (VS_CHROME || CHROME_ONLY) {
		const chromeBin = findChromeBinary();
		report.chrome = await runChromeBenchmarks(chromeBin, baseUrl);
	}

	if (JSON_OUT) {
		console.log(JSON.stringify(report, null, 2));
	} else {
		printSummary(report);
	}
} finally {
	cleanup();
}
