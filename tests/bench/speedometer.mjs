#!/usr/bin/env node
// Speedometer 3.1 benchmark harness for Helder's content process (bin/browser-probe).
//
// Usage:
//   node tests/bench/speedometer.mjs [--iterations=5] [--suites=...] [--skip-build] [--bin=path] [--dir=path] [--timeout=300] [--json=path] [--profile]
//
// --profile runs the probe with HELDER_JIT_STATS=1 (2 where set so: the kinds of values each slow operation had too)
// and prints its JIT stats (tiers, rejects, bailouts, slow helpers,
// natives) after the results: the probe ends on its input's end and reports as it exits.

import { spawn, spawnSync } from "node:child_process";
import crypto from "node:crypto";
import fs from "node:fs";
import http from "node:http";
import net from "node:net";
import os from "node:os";
import path from "node:path";

const ROOT = path.resolve(import.meta.dirname, "../..");
const CLI = path.join(ROOT, "helder/tools/cli/run.mjs");
const DEFAULT_PROBE = path.join(ROOT, process.platform === "win32" ? "bin/browser-probe.exe" : "bin/browser-probe");
const DEFAULT_DIR = path.join(ROOT, "bin/speedometer");
const REPO_URL = "https://github.com/WebKit/Speedometer.git";
const REPO_BRANCH = "release/3.1";

export const DEFAULT_SUITES = [
	"TodoMVC-JavaScript-ES5",
	"TodoMVC-JavaScript-ES6-Webpack-Complex-DOM",
	"TodoMVC-WebComponents",
	"TodoMVC-React-Complex-DOM",
	"TodoMVC-React-Redux",
	"TodoMVC-Backbone",
	"TodoMVC-Angular-Complex-DOM",
	"TodoMVC-Vue",
	"TodoMVC-jQuery",
	"TodoMVC-Preact-Complex-DOM",
	"TodoMVC-Svelte-Complex-DOM",
	"TodoMVC-Lit-Complex-DOM",
	"NewsSite-Next",
	"NewsSite-Nuxt",
	"Editor-CodeMirror",
	"Editor-TipTap",
	"Charts-observable-plot",
	"Charts-chartjs",
	"React-Stockcharts-SVG",
	"Perf-Dashboard",
];

const MIME = {
	".html": "text/html; charset=utf-8",
	".htm": "text/html; charset=utf-8",
	".js": "application/javascript; charset=utf-8",
	".mjs": "application/javascript; charset=utf-8",
	".cjs": "application/javascript; charset=utf-8",
	".css": "text/css; charset=utf-8",
	".json": "application/json; charset=utf-8",
	".svg": "image/svg+xml",
	".png": "image/png",
	".jpg": "image/jpeg",
	".jpeg": "image/jpeg",
	".gif": "image/gif",
	".webp": "image/webp",
	".ico": "image/x-icon",
	".woff": "font/woff",
	".woff2": "font/woff2",
	".ttf": "font/ttf",
	".otf": "font/otf",
	".wasm": "application/wasm",
	".map": "application/json",
	".txt": "text/plain; charset=utf-8",
};

const sleep = ms => new Promise(r => setTimeout(r, ms));

function parseArgs(argv) {
	const opt = (name, def) => {
		const prefix = `--${name}=`;
		const hit = argv.find(a => a.startsWith(prefix));
		return hit ? hit.slice(prefix.length) : def;
	};
	return {
		help: argv.includes("--help") || argv.includes("-h"),
		iterations: Math.max(1, parseInt(opt("iterations", "5"), 10) || 5),
		suites: opt("suites", ""),
		skipBuild: argv.includes("--skip-build"),
		symbols: argv.includes("--symbols"),
		probe: path.resolve(ROOT, opt("bin", DEFAULT_PROBE)),
		dir: path.resolve(ROOT, opt("dir", DEFAULT_DIR)),
		timeoutSec: Math.max(10, parseInt(opt("timeout", "300"), 10) || 300),
		jsonOut: opt("json", ""),
		quiet: argv.includes("--quiet"),
		profile: argv.includes("--profile"),
	};
}

function ensureSpeedometer(dir) {
	if (fs.existsSync(path.join(dir, "index.html"))) return;
	fs.mkdirSync(path.dirname(dir), { recursive: true });
	console.log(`Cloning WebKit/Speedometer (${REPO_BRANCH}) into ${path.relative(ROOT, dir)}...`);
	const res = spawnSync("git", ["clone", "--depth", "1", "--branch", REPO_BRANCH, REPO_URL, dir], {
		cwd: ROOT,
		stdio: "inherit",
	});
	if (res.status !== 0 || !fs.existsSync(path.join(dir, "index.html"))) {
		throw new Error(`Failed to clone ${REPO_URL} (${REPO_BRANCH}) into ${dir}`);
	}
}

function ensureProbeBuilt(probePath, skipBuild, symbols) {
	if (skipBuild && fs.existsSync(probePath)) return;
	fs.mkdirSync(path.dirname(probePath), { recursive: true });
	console.log(`Building ${path.relative(ROOT, probePath)}...`);
	const env = symbols ? { ...process.env, HXMC_SYMBOLS: "1" } : process.env;
	const res = spawnSync("node", [CLI, "build", "apps/browser", "-o", probePath], {
		cwd: ROOT,
		env,
		encoding: "utf8",
		timeout: 180000,
	});
	if (res.status !== 0) {
		throw new Error(`Failed to build ${probePath}:\n${res.stdout}\n${res.stderr}`);
	}
}

function startStaticServer(rootDir) {
	return new Promise((resolve, reject) => {
		const resolvedRoot = path.resolve(rootDir);
		const srv = http.createServer((req, res) => {
			try {
				const urlPath = decodeURIComponent((req.url || "/").split("?")[0]);
				const rel = urlPath.replace(/^\/+/, "");
				let full = path.resolve(resolvedRoot, rel);
				if (full !== resolvedRoot && !full.startsWith(resolvedRoot + path.sep)) {
					res.writeHead(403);
					res.end("Forbidden");
					return;
				}
				if (fs.existsSync(full) && fs.statSync(full).isDirectory()) {
					full = path.join(full, "index.html");
				}
				if (!fs.existsSync(full)) {
					res.writeHead(404);
					res.end("Not found: " + urlPath);
					return;
				}
				const ext = path.extname(full).toLowerCase();
				res.writeHead(200, {
					"Content-Type": MIME[ext] || "application/octet-stream",
					"Cache-Control": "no-cache",
				});
				fs.createReadStream(full).pipe(res);
			} catch (e) {
				res.writeHead(500);
				res.end(String(e));
			}
		});
		srv.on("error", reject);
		srv.listen(0, "127.0.0.1", () => {
			resolve({ server: srv, baseUrl: `http://127.0.0.1:${srv.address().port}` });
		});
	});
}

function cdpEval(port, wsPath, expression, timeoutMs = 15000) {
	return new Promise((resolve, reject) => {
		const sock = net.createConnection({ host: "127.0.0.1", port });
		const key = crypto.randomBytes(16).toString("base64");
		let buf = Buffer.alloc(0);
		let upgraded = false;
		let fragChunks = [];

		sock.setTimeout(timeoutMs, () => {
			sock.destroy();
			reject(new Error(`CDP timeout after ${timeoutMs}ms`));
		});
		sock.on("error", reject);
		sock.on("connect", () => {
			sock.write(
				`GET ${wsPath} HTTP/1.1\r\n` +
				`Host: 127.0.0.1:${port}\r\n` +
				`Upgrade: websocket\r\n` +
				`Connection: Upgrade\r\n` +
				`Sec-WebSocket-Key: ${key}\r\n` +
				`Sec-WebSocket-Version: 13\r\n\r\n`
			);
		});

		function sendFrame(obj) {
			const payload = Buffer.from(JSON.stringify(obj), "utf8");
			const mask = crypto.randomBytes(4);
			let hdr;
			if (payload.length < 126) {
				hdr = Buffer.from([0x81, 0x80 | payload.length]);
			} else if (payload.length < 65536) {
				hdr = Buffer.alloc(4);
				hdr[0] = 0x81;
				hdr[1] = 0x80 | 126;
				hdr.writeUInt16BE(payload.length, 2);
			} else {
				hdr = Buffer.alloc(10);
				hdr[0] = 0x81;
				hdr[1] = 0x80 | 127;
				hdr.writeBigUInt64BE(BigInt(payload.length), 2);
			}
			const masked = Buffer.alloc(payload.length);
			for (let i = 0; i < payload.length; i++) masked[i] = payload[i] ^ mask[i & 3];
			sock.write(Buffer.concat([hdr, mask, masked]));
		}

		sock.on("data", chunk => {
			buf = Buffer.concat([buf, chunk]);
			if (!upgraded) {
				const idx = buf.indexOf("\r\n\r\n");
				if (idx < 0) return;
				upgraded = true;
				buf = buf.subarray(idx + 4);
				sendFrame({ id: 1, method: "Runtime.evaluate", params: { expression, returnByValue: true } });
			}
			while (buf.length >= 2) {
				const fin = (buf[0] & 0x80) !== 0;
				const op = buf[0] & 0x0f;
				let len = buf[1] & 0x7f;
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
				if (buf.length < off + len) return;
				const payload = buf.subarray(off, off + len);
				buf = buf.subarray(off + len);
				if (op === 8) { sock.end(); return; }
				if (op === 9 || op === 10) continue;
				let text = null;
				if (op === 0) {
					fragChunks.push(payload);
					if (fin) {
						text = Buffer.concat(fragChunks).toString("utf8");
						fragChunks = [];
					}
				} else if (!fin) {
					fragChunks = [payload];
				} else {
					text = payload.toString("utf8");
				}
				if (text !== null) {
					const msg = JSON.parse(text);
					if (msg.id === 1) {
						sock.end();
						if (msg.result?.exceptionDetails) {
							reject(new Error(`CDP exception: ${JSON.stringify(msg.result.exceptionDetails)}`));
						} else {
							resolve(msg.result?.result?.value);
						}
						return;
					}
				}
			}
		});
	});
}

const POLL_EXPR = `(() => {
	const bc = globalThis.benchmarkClient;
	if (!bc) return JSON.stringify({ state: "loading" });
	const label = document.getElementById("info-label")?.textContent || "";
	const progress = document.getElementById("info-progress")?.textContent || "";
	const resultNum = document.getElementById("result-number")?.textContent || "";
	if (!bc._hasResults) {
		return JSON.stringify({ state: bc._isRunning ? "running" : "idle", label, progress });
	}
	const metrics = {};
	for (const [k, v] of Object.entries(bc._metrics || {})) {
		metrics[k] = {
			mean: v.mean,
			geomean: v.geomean,
			min: v.min,
			max: v.max,
			delta: v.delta,
			percentDelta: v.percentDelta,
			values: v.values,
			unit: v.unit,
		};
	}
	return JSON.stringify({
		state: "done",
		resultNum,
		measuredValuesList: bc._measuredValuesList,
		metrics,
	});
})()`;

async function runHelder(probePath, url, timeoutMs, quiet, profile) {
	const frameDir = fs.mkdtempSync(path.join(os.tmpdir(), "helder-sp3-"));
	const proc = spawn(probePath, [
		"--helder-web-content",
		"--no-net-proxy",
		"--remote-debugging-port=0",
		`--frame-dir=${frameDir}`,
		`--site=${url}`,
	], { stdio: ["pipe", "pipe", "pipe"], env: profile ? { ...process.env, HELDER_JIT_STATS: process.env.HELDER_JIT_STATS || "1" } : process.env });

	let stdoutBuf = "";
	let stderrBuf = "";
	let devtoolsPort = 0;
	let devtoolsTarget = "";
	const consoleErrors = [];
	let exited = false;
	let exitCode = null;
	let exitSignal = null;

	const send = obj => {
		if (!exited && proc.stdin.writable) proc.stdin.write(JSON.stringify(obj) + "\n");
	};

	proc.stdin.on("error", () => {});
	proc.on("exit", (code, sig) => { exited = true; exitCode = code; exitSignal = sig; });
	// (the JIT stats, whole: from their heading on)
	let statsBuf = "";
	proc.stderr.on("data", c => {
		const text = c.toString("utf8");
		stderrBuf = (stderrBuf + text).slice(-4000);
		if (!profile) return;
		statsBuf += text;
		const at = statsBuf.indexOf(STATS_HEADING);
		statsBuf = at >= 0 ? statsBuf.slice(at) : statsBuf.slice(-STATS_HEADING.length);
	});
	// the probe ended on its input's end (its JIT stats written as it exits), or killed after `ms`
	const finish = async ms => {
		try { proc.stdin.end(); } catch {}
		const t = performance.now();
		while (!exited && performance.now() - t < ms) await sleep(50);
		return statsBuf.startsWith(STATS_HEADING) ? statsBuf.trimEnd() : null;
	};
	proc.stdout.on("data", c => {
		stdoutBuf += c.toString("utf8");
		let nl;
		while ((nl = stdoutBuf.indexOf("\n")) >= 0) {
			const line = stdoutBuf.slice(0, nl);
			stdoutBuf = stdoutBuf.slice(nl + 1);
			if (!line) continue;
			let msg;
			try { msg = JSON.parse(line); } catch { continue; }
			if (msg.t === "devtools") {
				devtoolsPort = msg.port;
				devtoolsTarget = msg.targetId;
			} else if (msg.t === "frame") {
				send({ t: "ack", pid: 1, seq: msg.seq });
			} else if (msg.t === "console") {
				const lvl = msg.level || msg.lvl || "log";
				const txt = msg.text || msg.msg || JSON.stringify(msg);
				if (lvl === "error") consoleErrors.push(txt);
			}
		}
	});

	try {
		send({ t: "create", pid: 1, w: 1200, h: 900, s: 1.0, js: true, dark: false, vis: true });
		send({ t: "nav", pid: 1, url });

		const t0 = performance.now();
		while ((devtoolsPort === 0 || !devtoolsTarget) && !exited && performance.now() - t0 < 15000) {
			await sleep(25);
		}
		if (exited) {
			return { ok: false, error: `Helder exited early (code=${exitCode}, sig=${exitSignal})`, consoleErrors, stderr: stderrBuf };
		}
		if (!devtoolsPort) {
			return { ok: false, error: "DevTools endpoint not reported", consoleErrors, stderr: stderrBuf };
		}

		let lastStatus = null;
		let lastProgressLog = "";
		while (performance.now() - t0 < timeoutMs) {
			if (exited) {
				return { ok: false, error: `Helder crashed mid-run (code=${exitCode}, sig=${exitSignal})`, lastStatus, consoleErrors, stderr: stderrBuf };
			}
			try {
				const raw = await cdpEval(devtoolsPort, `/devtools/page/${devtoolsTarget}`, POLL_EXPR, 10000);
				const st = JSON.parse(raw);
				lastStatus = st;
				if (!quiet && st.state === "running") {
					const prog = `${st.progress || ""} ${st.label || ""}`.trim();
					if (prog && prog !== lastProgressLog) {
						lastProgressLog = prog;
						process.stderr.write(`\r  [${prog.padEnd(64).slice(0, 64)}]`);
					}
				}
				if (st.state === "done") {
					if (!quiet && lastProgressLog) process.stderr.write("\r" + " ".repeat(70) + "\r");
					const ok = st.resultNum !== "Error" && st.metrics && Object.keys(st.metrics).length > 0;
					const jitStats = profile ? await finish(15000) : null;
					return { ok, ...st, consoleErrors, stderr: stderrBuf, jitStats };
				}
			} catch {
				// transient CDP timeout while main thread is busy
			}
			await sleep(250);
		}
		if (!quiet && lastProgressLog) process.stderr.write("\r" + " ".repeat(70) + "\r");
		return { ok: false, error: `Timeout after ${timeoutMs}ms`, lastStatus, consoleErrors, stderr: stderrBuf };
	} finally {
		try { proc.kill("SIGTERM"); } catch {}
		await sleep(100);
		try { proc.kill("SIGKILL"); } catch {}
		try { fs.rmSync(frameDir, { recursive: true, force: true }); } catch {}
	}
}

const STATS_HEADING = "== JIT stats";

// the stats' "op N" by Op.hx's names (the probe keeps none)
function nameOps(text) {
	const names = new Map();
	const src = fs.readFileSync(path.join(ROOT, "helder/js/eval/Op.hx"), "utf8");
	for (const m of src.matchAll(/public static inline var (\w+) = (\d+);/g)) if (m[1] !== "COUNT") names.set(m[2], m[1]);
	return text.replace(/\bop (\d+)\b/g, (all, n) => names.has(n) ? names.get(n) : all);
}

function summarizeSuites(res, suiteList) {
	const rows = [];
	const iters = Array.isArray(res.measuredValuesList) ? res.measuredValuesList : [];
	for (const suite of suiteList) {
		const m = res.metrics?.[suite];
		if (!m) continue;
		let syncSum = 0;
		let asyncSum = 0;
		let iterCount = 0;
		for (const it of iters) {
			const s = it?.tests?.[suite];
			if (!s?.tests) continue;
			let itSync = 0;
			let itAsync = 0;
			for (const sub of Object.values(s.tests)) {
				itSync += sub?.tests?.Sync ?? 0;
				itAsync += sub?.tests?.Async ?? 0;
			}
			syncSum += itSync;
			asyncSum += itAsync;
			iterCount++;
		}
		const syncMs = iterCount > 0 ? syncSum / iterCount : 0;
		const asyncMs = iterCount > 0 ? asyncSum / iterCount : 0;
		rows.push({
			suite,
			mean: m.mean,
			min: m.min,
			max: m.max,
			sync: syncMs,
			async: asyncMs,
		});
	}
	return rows;
}

async function main() {
	const cfg = parseArgs(process.argv.slice(2));
	if (cfg.help) {
		console.log("Usage: node tests/bench/speedometer.mjs [--iterations=5] [--suites=A,B] [--skip-build] [--symbols] [--bin=path] [--dir=path] [--timeout=300] [--json=path] [--profile]");
		process.exit(0);
	}

	ensureSpeedometer(cfg.dir);
	ensureProbeBuilt(cfg.probe, cfg.skipBuild, cfg.symbols);

	const selectedSuites = cfg.suites
		? cfg.suites.split(",").map(s => s.trim()).filter(Boolean)
		: DEFAULT_SUITES;

	const { server, baseUrl } = await startStaticServer(cfg.dir);
	try {
		let query = `startAutomatically&iterationCount=${cfg.iterations}`;
		if (cfg.suites) query += `&suites=${encodeURIComponent(selectedSuites.join(","))}`;
		const url = `${baseUrl}/index.html?${query}`;
		console.log(`Speedometer 3.1 (${selectedSuites.length} suites, ${cfg.iterations} iterations)...`);
		const t0 = performance.now();
		const res = await runHelder(cfg.probe, url, cfg.timeoutSec * 1000, cfg.quiet, cfg.profile);
		const wallSec = (performance.now() - t0) / 1000;

		if (!res.ok) {
			console.error(`FAILED after ${wallSec.toFixed(1)}s: ${res.error || res.resultNum || "unknown error"}`);
			if (res.lastStatus) console.error("Last status:", res.lastStatus);
			if (res.consoleErrors?.length) console.error("Console errors:", res.consoleErrors.slice(0, 10));
			if (res.stderr) console.error("Stderr:\n" + res.stderr);
			process.exit(1);
		}

		const rows = summarizeSuites(res, selectedSuites);
		const totalSync = rows.reduce((a, r) => a + r.sync, 0);
		const totalAsync = rows.reduce((a, r) => a + r.async, 0);
		const totalMean = rows.reduce((a, r) => a + r.mean, 0);

		console.log("");
		console.log(
			"Suite".padEnd(44) +
			"Mean".padStart(9) +
			"Sync".padStart(9) +
			"Async".padStart(9) +
			"Sync%".padStart(8) +
			"Min".padStart(9) +
			"Max".padStart(9)
		);
		console.log("-".repeat(97));
		for (const r of rows) {
			const syncPct = r.mean > 0 ? (100 * r.sync / r.mean) : 0;
			console.log(
				r.suite.padEnd(44) +
				`${r.mean.toFixed(1)}ms`.padStart(9) +
				`${r.sync.toFixed(1)}ms`.padStart(9) +
				`${r.async.toFixed(1)}ms`.padStart(9) +
				`${syncPct.toFixed(0)}%`.padStart(8) +
				`${r.min.toFixed(1)}ms`.padStart(9) +
				`${r.max.toFixed(1)}ms`.padStart(9)
			);
		}
		console.log("-".repeat(97));
		const overallSyncPct = totalMean > 0 ? (100 * totalSync / totalMean) : 0;
		console.log(
			"Total (sum of means)".padEnd(44) +
			`${totalMean.toFixed(1)}ms`.padStart(9) +
			`${totalSync.toFixed(1)}ms`.padStart(9) +
			`${totalAsync.toFixed(1)}ms`.padStart(9) +
			`${overallSyncPct.toFixed(0)}%`.padStart(8)
		);

		const score = res.metrics?.Score?.mean;
		const geomean = res.metrics?.Geomean?.mean;
		console.log("");
		console.log(`Score:   ${score != null ? score.toFixed(2) : "N/A"}  (Geomean: ${geomean != null ? geomean.toFixed(2) + " ms" : "N/A"}, wall: ${wallSec.toFixed(1)}s, errors: ${res.consoleErrors?.length || 0})`);
		if (cfg.profile) {
			console.log("");
			console.log(res.jitStats ? nameOps(res.jitStats) : "JIT stats: none reported (the probe did not exit on its input's end)");
		}

		if (cfg.jsonOut) {
			fs.mkdirSync(path.dirname(path.resolve(cfg.jsonOut)), { recursive: true });
			fs.writeFileSync(cfg.jsonOut, JSON.stringify({
				iterations: cfg.iterations,
				suites: selectedSuites,
				wallSec,
				score,
				geomean,
				rows,
				metrics: res.metrics,
				measuredValuesList: res.measuredValuesList,
				consoleErrors: res.consoleErrors,
				jitStats: res.jitStats ?? undefined,
			}, null, 2));
		}
	} finally {
		server.close();
	}
}

main().catch(err => {
	console.error(err);
	process.exit(1);
});
