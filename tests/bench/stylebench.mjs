#!/usr/bin/env node
// StyleBench 0.3 benchmark runner for Helder, Chrome, and Ladybird.
//
// Usage:
//   node tests/bench/stylebench.mjs [--iterations=3] [--all | --helder --chrome --ladybird] [--skip-build] [--suite=...]

import { spawn, spawnSync } from "node:child_process";
import fs from "node:fs";
import http from "node:http";
import path from "node:path";

const ROOT = path.resolve(import.meta.dirname, "../..");
const CLI = path.join(ROOT, "helder/tools/cli/run.mjs");
const DEFAULT_PROBE = path.join(ROOT, process.platform === "win32" ? "bin/browser-probe.exe" : "bin/browser-probe");
const DEFAULT_DIR = path.join(ROOT, "bin/stylebench");
const CHROME_BIN = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome";
const LADYBIRD_BIN = "/Applications/Ladybird.app/Contents/MacOS/ladybird";

const MIME = {
	".html": "text/html; charset=utf-8",
	".js": "application/javascript; charset=utf-8",
	".css": "text/css; charset=utf-8",
};

function parseArgs(argv) {
	const opt = (name, def) => {
		const p = `--${name}=`;
		const hit = argv.find(a => a.startsWith(p));
		return hit ? hit.slice(p.length) : def;
	};
	const all = argv.includes("--all");
	let helder = argv.includes("--helder");
	let chrome = argv.includes("--chrome") || argv.includes("--vs-chrome");
	let ladybird = argv.includes("--ladybird") || argv.includes("--vs-ladybird");
	if (all) { helder = chrome = ladybird = true; }
	if (!helder && !chrome && !ladybird) helder = true;
	return {
		iterations: Math.max(1, parseInt(opt("iterations", "3"), 10) || 3),
		suite: opt("suite", ""),
		skipBuild: argv.includes("--skip-build"),
		probe: path.resolve(ROOT, opt("bin", DEFAULT_PROBE)),
		dir: path.resolve(ROOT, opt("dir", DEFAULT_DIR)),
		timeoutSec: Math.max(15, parseInt(opt("timeout", "180"), 10) || 180),
		helder,
		chrome,
		ladybird,
	};
}

function ensureProbeBuilt(probePath, skipBuild) {
	if (skipBuild && fs.existsSync(probePath)) return;
	fs.mkdirSync(path.dirname(probePath), { recursive: true });
	console.log(`Building ${path.relative(ROOT, probePath)}...`);
	const res = spawnSync("node", [CLI, "build", "apps/browser", "-o", probePath], {
		cwd: ROOT,
		encoding: "utf8",
		timeout: 180000,
	});
	if (res.status !== 0) throw new Error(`Build failed:\n${res.stdout}\n${res.stderr}`);
}

const HOOK_SCRIPT = `
<script>
window.addEventListener('error', function(e) {
  (window.__sbErrors = window.__sbErrors || []).push(String(e.message || e));
});
window.addEventListener('load', function() {
  var origDone = window.benchmarkClient.didFinishLastIteration.bind(window.benchmarkClient);
  window.benchmarkClient.didFinishLastIteration = function() {
    origDone();
    var res = window.benchmarkClient._computeResults(window.benchmarkClient._measuredValuesList, window.benchmarkClient.displayUnit);
    var payload = {
      mean: res.mean,
      formattedMean: res.formattedMean,
      formattedDelta: res.formattedDelta || null,
      measuredValuesList: window.benchmarkClient._measuredValuesList,
      errors: window.__sbErrors || []
    };
    fetch('/__report', { method: 'POST', headers: {'Content-Type': 'application/json'}, body: JSON.stringify(payload) });
  };
  setTimeout(function() { startTest(); }, 50);
});
</script>`;

function startServer(rootDir) {
	let reportResolve = null;
	const srv = http.createServer((req, res) => {
		const urlObj = new URL(req.url, "http://127.0.0.1");
		if (req.method === "POST" && urlObj.pathname === "/__report") {
			let body = "";
			req.on("data", c => { body += c; });
			req.on("end", () => {
				res.writeHead(200);
				res.end("ok");
				if (reportResolve) {
					const fn = reportResolve;
					reportResolve = null;
					try { fn(JSON.parse(body)); } catch (e) { fn({ error: String(e) }); }
				}
			});
			return;
		}
		let rel = decodeURIComponent(urlObj.pathname).replace(/^\/+/, "");
		if (!rel || rel === "") rel = "index.html";
		let full = path.resolve(rootDir, rel);
		if (!fs.existsSync(full) && rel === "style-bench.html") {
			full = path.resolve(rootDir, "resources/style-bench.html");
		}
		if (!fs.existsSync(full)) {
			res.writeHead(404);
			res.end("Not found: " + rel);
			return;
		}
		const ext = path.extname(full);
		let content = fs.readFileSync(full);
		if (rel === "index.html") {
			content = Buffer.from(content.toString("utf8").replace("</body>", HOOK_SCRIPT + "\n</body>"), "utf8");
		}
		res.writeHead(200, { "Content-Type": MIME[ext] || "application/octet-stream", "Cache-Control": "no-cache" });
		res.end(content);
	});
	return new Promise((resolve, reject) => {
		srv.on("error", reject);
		srv.listen(0, "127.0.0.1", () => {
			resolve({
				server: srv,
				baseUrl: `http://127.0.0.1:${srv.address().port}`,
				waitForReport(timeoutMs) {
					return new Promise((res2, rej2) => {
						const t = setTimeout(() => {
							reportResolve = null;
							rej2(new Error(`Timeout after ${timeoutMs}ms waiting for StyleBench report`));
						}, timeoutMs);
						reportResolve = (data) => {
							clearTimeout(t);
							res2(data);
						};
					});
				},
			});
		});
	});
}

function summarize(data) {
	const suites = new Map();
	for (const iter of data.measuredValuesList || []) {
		for (const [name, obj] of Object.entries(iter.tests || {})) {
			if (!suites.has(name)) suites.set(name, []);
			suites.get(name).push(obj.total);
		}
	}
	const perSuite = {};
	for (const [name, vals] of suites) {
		perSuite[name] = vals.reduce((a, b) => a + b, 0) / vals.length;
	}
	return { score: data.mean, perSuite, errors: data.errors || [] };
}

async function runOne(label, cmd, args, serverCtx, url, timeoutMs) {
	console.log(`Running StyleBench on ${label}...`);
	const t0 = performance.now();
	const reportPromise = serverCtx.waitForReport(timeoutMs);
	const child = spawn(cmd, [...args, url], { stdio: ["ignore", "pipe", "pipe"] });
	let stderr = "";
	child.stderr.on("data", d => { stderr += d.toString(); });
	try {
		const data = await reportPromise;
		const wall = ((performance.now() - t0) / 1000).toFixed(1);
		const s = summarize(data);
		console.log(`  ${label}: ${s.score.toFixed(2)} runs/min (${wall}s, errors: ${s.errors.length})`);
		return s;
	} finally {
		try { child.kill("SIGKILL"); } catch {}
	}
}

async function main() {
	const cfg = parseArgs(process.argv.slice(2));
	if (cfg.helder) ensureProbeBuilt(cfg.probe, cfg.skipBuild);

	const serverCtx = await startServer(cfg.dir);
	let query = `iterationCount=${cfg.iterations}`;
	if (cfg.suite) query += `&suite=${encodeURIComponent(cfg.suite)}`;
	const url = `${serverCtx.baseUrl}/index.html?${query}`;

	const results = {};
	try {
		if (cfg.helder) {
			results.Helder = await runOne("Helder", cfg.probe, ["--headless", "--width=1200", "--height=900", "--scale=1", "--devtools=0"], serverCtx, url, cfg.timeoutSec * 1000);
		}
		if (cfg.chrome && fs.existsSync(CHROME_BIN)) {
			results.Chrome = await runOne("Chrome", CHROME_BIN, ["--headless=new", "--disable-gpu-sandbox", "--window-size=1200,900", "--no-first-run"], serverCtx, url, cfg.timeoutSec * 1000);
		}
		if (cfg.ladybird && fs.existsSync(LADYBIRD_BIN)) {
			results.Ladybird = await runOne("Ladybird", LADYBIRD_BIN, ["--headless=manual", "--window-width=1200", "--window-height=900", "--temporary-profile"], serverCtx, url, cfg.timeoutSec * 1000);
		}
	} finally {
		serverCtx.server.close();
	}

	const names = Object.keys(results);
	if (names.length === 0) return;
	const first = results[names[0]];
	const suiteNames = Object.keys(first.perSuite);

	console.log("\n" + "Suite".padEnd(44) + names.map(n => n.padStart(12)).join(""));
	console.log("-".repeat(44 + 12 * names.length));
	for (const sn of suiteNames) {
		console.log(sn.padEnd(44) + names.map(n => `${(results[n].perSuite[sn] ?? 0).toFixed(1)}ms`.padStart(12)).join(""));
	}
	console.log("-".repeat(44 + 12 * names.length));
	console.log("Score (runs/min, higher is better)".padEnd(44) + names.map(n => results[n].score.toFixed(2).padStart(12)).join(""));
}

main().catch(e => { console.error(e); process.exit(1); });
