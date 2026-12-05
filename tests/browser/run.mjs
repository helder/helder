#!/usr/bin/env node
// Offline automated quality gate for examples/browser:
//   1. Full-chrome headless smoke & input test (viewport/footer rects, new tab, omnibox typing, JS toggle)
//   2. Content-process interaction, scroll, rAF pacing, timer-starvation, WAAPI, cqw, & RSS stress test
//
// Usage: node tests/browser/run.mjs [--skip-build]

import { spawn, spawnSync } from "node:child_process";
import crypto from "node:crypto";
import fs from "node:fs";
import http from "node:http";
import net from "node:net";
import os from "node:os";
import path from "node:path";

const ROOT = path.resolve(import.meta.dirname, "../..");
const CLI = path.join(ROOT, "helder/tools/cli/run.mjs");
const SKIP_BUILD = process.argv.includes("--skip-build");
const PROBE_BIN = path.join(ROOT, "bin/browser-probe");

const TMP = fs.mkdtempSync(path.join(os.tmpdir(), "helder-browser-gate-"));

function fail(msg) {
	console.error(`FAIL: ${msg}`);
	cleanup();
	process.exit(1);
}

function assert(cond, msg) {
	if (!cond) fail(msg);
}

let server = null;
const children = [];

function cleanup() {
	for (const c of children) {
		try { c.kill("SIGTERM"); } catch {}
	}
	if (server) {
		try { server.close(); } catch {}
	}
	try { fs.rmSync(TMP, { recursive: true, force: true }); } catch {}
}

process.on("SIGINT", () => { cleanup(); process.exit(130); });
process.on("SIGTERM", () => { cleanup(); process.exit(143); });

// ---- Local deterministic HTTP fixture server ----

const HOME_HTML = `<!doctype html>
<html>
<head>
  <meta charset="utf-8">
  <title>Gate Home</title>
  <style>
    body { margin: 0; font-family: system-ui, sans-serif; background: #fff; color: #111; }
    main { padding: 32px; }
  </style>
</head>
<body>
  <main><h1>Gate Home</h1><p>Deterministic local fixture.</p></main>
</body>
</html>`;

const SECOND_HTML = `<!doctype html>
<html>
<head><meta charset="utf-8"><title>Second Page</title></head>
<body><h1>Second Page</h1></body>
</html>`;

const STRESS_HTML = `<!doctype html>
<html>
<head>
  <meta charset="utf-8">
  <title>Stress Fixture</title>
  <style>
    * { box-sizing: border-box; }
    body { margin: 0; font-family: system-ui, sans-serif; background: #f8f9fa; color: #111; }
    /* Wrapper with overflow-x: auto; overflow-y: hidden must NOT swallow vertical mouse wheel */
    .x-wrap { overflow-x: auto; overflow-y: hidden; width: 100%; }
    .hero { padding: 48px 32px; background: #fff; border-bottom: 1px solid #ddd; }
    .grid { display: grid; grid-template-columns: 1fr 1fr; gap: 24px; padding: 24px; max-width: 960px; margin: 0 auto; }
    .card {
      background: #fff; border: 1px solid #d0d7de; border-radius: 12px; padding: 16px;
      overflow: hidden; transition: background-color 120ms ease, border-color 120ms ease;
    }
    .card:hover { background: #eef4ff; border-color: #0969da; }
    .card-visual {
      inline-size: calc(100cqw - 32px);
      aspect-ratio: 2 / 1;
      background: #dbeafe;
      border-radius: 8px;
      margin-bottom: 12px;
    }
    .spacer { height: 220px; border-bottom: 1px solid #eee; padding: 16px 24px; }
  </style>
</head>
<body>
  <div class="x-wrap">
    <section class="hero">
      <div id="waapi-hero" style="opacity:0"><h1>Hero Revealed</h1></div>
      <div id="raf-pulse" style="width:16px;height:4px;background:#0969da"></div>
    </section>
    <section class="grid">
      <div class="card" id="card-0"><div class="card-visual" id="cqw-box"></div><h3>Card 1</h3></div>
      <div class="card" id="card-1"><div class="card-visual"></div><h3>Card 2</h3></div>
    </section>
    <div id="items"></div>
  </div>
  <script>
    window.__gate = { rafCount: 0, rafMaxTs: 0, scrollEvents: 0, intervalTicks: 0, ioCalls: 0 };
    const items = document.getElementById("items");
    for (let i = 0; i < 40; i++) {
      const d = document.createElement("div");
      d.className = "spacer";
      d.textContent = "Section " + i;
      items.appendChild(d);
    }

    // Continuous rAF loop (catches Clock.tick infinite loop & tests rAF pacing + timeOrigin)
    const pulse = document.getElementById("raf-pulse");
    function tick(ts) {
      window.__gate.rafCount++;
      if (ts > window.__gate.rafMaxTs) window.__gate.rafMaxTs = ts;
      pulse.style.transform = "translateX(" + (window.__gate.rafCount % 20) + "px)";
      requestAnimationFrame(tick);
    }
    requestAnimationFrame(tick);

    // Zero-delay setInterval (catches Loop.fire timer starvation)
    setInterval(() => { window.__gate.intervalTicks++; }, 0);

    // Many matchMedia lists + IntersectionObserver + ResizeObserver targets
    for (let i = 0; i < 20; i++) {
      window.matchMedia("(min-width: " + (400 + i * 20) + "px)").addEventListener("change", () => {});
    }
    const io = new IntersectionObserver(entries => { window.__gate.ioCalls += entries.length; });
    const ro = new ResizeObserver(() => {});
    for (const el of items.children) {
      io.observe(el);
      ro.observe(el);
    }

    // Track scroll events
    window.addEventListener("scroll", () => { window.__gate.scrollEvents++; });

    // WAAPI forwards reveal
    document.getElementById("waapi-hero").animate(
      [{ opacity: 0 }, { opacity: 1 }],
      { duration: 30, fill: "forwards" }
    );
  </script>
</body>
</html>`;

function startServer() {
	return new Promise(resolve => {
		server = http.createServer((req, res) => {
			if (req.url === "/second") {
				res.writeHead(200, { "Content-Type": "text/html; charset=utf-8" });
				res.end(SECOND_HTML);
			} else if (req.url === "/stress") {
				res.writeHead(200, { "Content-Type": "text/html; charset=utf-8" });
				res.end(STRESS_HTML);
			} else {
				res.writeHead(200, { "Content-Type": "text/html; charset=utf-8" });
				res.end(HOME_HTML);
			}
		});
		server.listen(0, "127.0.0.1", () => {
			const addr = server.address();
			resolve(`http://127.0.0.1:${addr.port}`);
		});
	});
}

// ---- Test 1: Full-chrome headless smoke & input test ----

async function runChromeSmoke(baseUrl) {
	console.log("1/2 Running full-chrome headless smoke & input test...");
	const scriptPath = path.join(TMP, "chrome-script.json");
	const treePath = path.join(TMP, "chrome-tree.json");
	const snapPath = path.join(TMP, "chrome-snap.png");
	fs.writeFileSync(scriptPath, JSON.stringify([
		{ t: 0.6, type: "tap", x: 220, y: 18 }, // New tab (+)
		{ t: 0.8, type: "tap", x: 300, y: 57 }, // Focus #url-input
		{ t: 0.9, type: "type", text: `${baseUrl}/second` },
		{ t: 1.1, type: "key", name: "Enter" },
		{ t: 1.6, type: "tap", x: 1115, y: 827 } // Toggle JS On -> JS Off
	]));

	const res = await new Promise((resolve, reject) => {
		const p = spawn("node", [
			CLI, "run", "examples/browser", "--headless",
			"--script", scriptPath,
			"--tree", treePath,
			"--snap", snapPath,
			"--at", "2.0",
			"--", `${baseUrl}/home`
		], { cwd: ROOT, stdio: ["ignore", "pipe", "pipe"] });
		children.push(p);
		let stdout = "";
		let stderr = "";
		p.stdout.on("data", d => { stdout += d.toString(); });
		p.stderr.on("data", d => { stderr += d.toString(); });
		const timer = setTimeout(() => {
			try { p.kill("SIGTERM"); } catch {}
			reject(new Error("Chrome headless smoke timed out after 90s"));
		}, 90000);
		p.on("close", code => {
			clearTimeout(timer);
			resolve({ status: code, stdout, stderr });
		});
		p.on("error", err => {
			clearTimeout(timer);
			reject(err);
		});
	});

	if (res.status !== 0) {
		fail(`Chrome headless smoke exited with ${res.status}:\n${res.stdout}\n${res.stderr}`);
	}

	const tree = JSON.parse(fs.readFileSync(treePath, "utf8"));
	const nodes = tree.nodes || [];

	// Viewport canvas must have finite, non-zero bounds (guards against NaN layout collapse)
	const vp = nodes.find(n => n.role === "group" && n.rect[2] >= 1000);
	assert(vp != null, "Viewport canvas node missing from accessibility tree");
	assert(vp.rect[1] >= 70 && vp.rect[1] <= 90, `Unexpected viewport y=${vp.rect[1]}`);
	assert(vp.rect[3] >= 650, `Viewport collapsed! height=${vp.rect[3]}`);

	// Footer buttons must be at the bottom of the 840px window (not y=0)
	const jsBtn = nodes.find(n => n.role === "button" && (n.label === "JS Off" || n.label === "JS On"));
	assert(jsBtn != null, "Footer JS toggle button missing");
	assert(jsBtn.rect[1] >= 800, `Footer displaced to y=${jsBtn.rect[1]}`);
	assert(jsBtn.label === "JS Off", `Expected JS toggle to become 'JS Off', got '${jsBtn.label}'`);

	// Both tabs should be present and second tab should have navigated to Second Page
	const texts = nodes.filter(n => n.role === "text").map(n => n.text);
	assert(texts.includes("Gate Home"), `Missing first tab title 'Gate Home' in ${JSON.stringify(texts)}`);
	assert(texts.includes("Second Page"), `Missing second tab title 'Second Page' in ${JSON.stringify(texts)}`);

	console.log(`    PASS chrome smoke (viewport=${vp.rect.join(",")}, tabs=[Gate Home, Second Page], footer=${jsBtn.label} @ y=${jsBtn.rect[1]})`);
}

// ---- Minimal WebSocket client for built-in DevTools CDP ----

function cdpEval(port, targetId, expression) {
	return new Promise((resolve, reject) => {
		const sock = net.createConnection({ host: "127.0.0.1", port });
		const key = crypto.randomBytes(16).toString("base64");
		let buf = Buffer.alloc(0);
		let upgraded = false;

		sock.setTimeout(5000, () => {
			sock.destroy();
			reject(new Error("CDP timeout"));
		});
		sock.on("error", reject);

		sock.on("connect", () => {
			sock.write(
				`GET /devtools/page/${targetId} HTTP/1.1\r\n` +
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
				hdr[0] = 0x81; hdr[1] = 0x80 | 126;
				hdr.writeUInt16BE(payload.length, 2);
			} else {
				hdr = Buffer.alloc(10);
				hdr[0] = 0x81; hdr[1] = 0x80 | 127;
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
				const text = buf.subarray(off, off + len).toString("utf8");
				buf = buf.subarray(off + len);
				const msg = JSON.parse(text);
				if (msg.id === 1) {
					sock.end();
					resolve(msg.result?.result?.value);
					return;
				}
			}
		});
	});
}

// ---- Test 2: Scroll, hover, rAF pacing, WAAPI, cqw, & RSS stress gate ----

async function runStressGate(baseUrl) {
	if (!SKIP_BUILD || !fs.existsSync(PROBE_BIN)) {
		console.log("2/2 Building browser-probe for interaction & pacing stress gate...");
		const b = spawnSync("node", [CLI, "build", "examples/browser", "-o", PROBE_BIN], {
			cwd: ROOT, encoding: "utf8", timeout: 120000
		});
		if (b.status !== 0) fail(`Build failed:\n${b.stdout}\n${b.stderr}`);
	} else {
		console.log("2/2 Running interaction & pacing stress gate (reusing bin/browser-probe)...");
	}

	const frameDir = path.join(TMP, "frames");
	fs.mkdirSync(frameDir, { recursive: true });
	const stressUrl = `${baseUrl}/stress`;

	const proc = spawn(PROBE_BIN, [
		"--helder-web-content", "--no-net-proxy",
		`--frame-dir=${frameDir}`,
		`--site=${stressUrl}`
	], { stdio: ["pipe", "pipe", "pipe"] });
	children.push(proc);

	let stdoutBuf = "";
	const frames = [];
	let loaded = false;
	let loadErrors = 0;
	let devtoolsPort = 0;
	let devtoolsTarget = "";

	function send(obj) {
		proc.stdin.write(JSON.stringify(obj) + "\n");
	}

	proc.stdout.on("data", chunk => {
		stdoutBuf += chunk.toString("utf8");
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
				frames.push({ at: performance.now(), seq: msg.seq, sy: msg.sy ?? 0, dh: msg.dh ?? 0 });
				send({ t: "ack", pid: 1, seq: msg.seq });
			} else if (msg.t === "state" && msg.loading === false) {
				loaded = true;
				loadErrors = msg.errs ?? 0;
			}
		}
	});

	const t0 = performance.now();
	send({ t: "create", pid: 1, w: 1240, h: 736, s: 2.0, js: true, dark: false, vis: true });
	send({ t: "nav", pid: 1, url: stressUrl });

	const sleep = ms => new Promise(r => setTimeout(r, ms));
	while (!loaded && performance.now() - t0 < 8000) await sleep(20);
	const loadMs = Math.round(performance.now() - t0);
	assert(loaded, "Stress fixture did not finish loading within 8s");
	assert(loadErrors === 0, `Stress fixture had ${loadErrors} JS errors`);

	// 2a. Measure 1s steady-state rAF frame pacing (must not freeze AND must not flood >75 FPS)
	await sleep(200);
	const fBefore = frames.length;
	await sleep(1000);
	const steadyFps = frames.length - fBefore;
	assert(steadyFps >= 20 && steadyFps <= 75, `Bad rAF frame pacing: ${steadyFps} frames/s (expected 20..75)`);

	// 2b. Mouse wheel (phase=0, eased=true) over overflow-x:auto; overflow-y:hidden wrapper
	const syBeforeMouse = frames.length > 0 ? frames[frames.length - 1].sy : 0;
	for (let i = 0; i < 4; i++) {
		send({ t: "wheel", pid: 1, x: 500, y: 300, dx: 0, dy: 120, eased: true, m: 0, phase: 0, momentum: 0 });
		await sleep(40);
	}
	await sleep(350);
	const syAfterMouse = frames.length > 0 ? frames[frames.length - 1].sy : 0;
	assert(syAfterMouse > syBeforeMouse + 150, `Mouse wheel (phase=0, eased=true) did not scroll! sy ${syBeforeMouse} -> ${syAfterMouse}`);

	// 2c. Trackpad wheel burst + latency check
	const wheelLatencies = [];
	for (let i = 0; i < 12; i++) {
		const countBefore = frames.length;
		const ts = performance.now();
		send({ t: "wheel", pid: 1, x: 500, y: 300, dx: 0, dy: 40, eased: false, m: 0, phase: i === 0 ? 1 : 2, momentum: 0 });
		while (frames.length === countBefore && performance.now() - ts < 150) await sleep(4);
		wheelLatencies.push(performance.now() - ts);
		await sleep(16);
	}
	send({ t: "wheel", pid: 1, x: 500, y: 300, dx: 0, dy: 0, eased: false, m: 0, phase: 3, momentum: 0 });
	wheelLatencies.sort((a, b) => a - b);
	const p95Wheel = Math.round(wheelLatencies[Math.floor(wheelLatencies.length * 0.95)]);
	assert(p95Wheel < 90, `Trackpad wheel p95 frame latency too high: ${p95Wheel}ms`);

	// 2d. Hover sweep responsiveness
	const hoverLatencies = [];
	for (let i = 0; i < 10; i++) {
		const countBefore = frames.length;
		const ts = performance.now();
		send({ t: "pmove", pid: 1, x: 250 + i * 60, y: 200 });
		while (frames.length === countBefore && performance.now() - ts < 150) await sleep(4);
		hoverLatencies.push(performance.now() - ts);
		await sleep(16);
	}
	hoverLatencies.sort((a, b) => a - b);
	const p95Hover = Math.round(hoverLatencies[Math.floor(hoverLatencies.length * 0.95)]);
	assert(p95Hover < 90, `Hover p95 frame latency too high: ${p95Hover}ms`);

	// 2e. Verify live DOM state via DevTools CDP (scrollY, scroll events, rAF timeOrigin, WAAPI, cqw)
	assert(devtoolsPort > 0 && devtoolsTarget !== "", "DevTools endpoint not reported");
	const domJson = await cdpEval(devtoolsPort, devtoolsTarget, `JSON.stringify({
		scrollY: window.scrollY,
		scrollEvents: window.__gate.scrollEvents,
		rafCount: window.__gate.rafCount,
		rafMaxTs: window.__gate.rafMaxTs,
		heroOpacity: getComputedStyle(document.getElementById("waapi-hero")).opacity,
		cqwWidth: Math.round(document.getElementById("cqw-box").getBoundingClientRect().width),
		cardWidth: Math.round(document.getElementById("card-0").getBoundingClientRect().width)
	})`);
	const dom = JSON.parse(domJson);
	assert(dom.scrollY > 400, `window.scrollY not synced with Page.scrollY: ${dom.scrollY}`);
	assert(dom.scrollEvents > 0, `No DOM scroll events dispatched (${dom.scrollEvents})`);
	assert(dom.rafCount >= 15, `rAF stalled: only ${dom.rafCount} ticks`);
	assert(dom.rafMaxTs > 0 && dom.rafMaxTs < 1e9, `rAF timestamp not rebased to timeOrigin: ${dom.rafMaxTs}`);
	assert(dom.heroOpacity === "1", `WAAPI fill:forwards hero still invisible: opacity=${dom.heroOpacity}`);
	assert(dom.cqwWidth > 200 && dom.cqwWidth <= dom.cardWidth, `cqw box (${dom.cqwWidth}px) overflowed card (${dom.cardWidth}px)`);

	// 2f. Memory ceiling check (macOS/Linux ps RSS)
	const ps = spawnSync("ps", ["-o", "rss=", "-p", String(proc.pid)], { encoding: "utf8" });
	const rssMb = Math.round((parseInt((ps.stdout || "0").trim(), 10) || 0) / 1024);
	assert(rssMb < 450, `Content process RSS exceeded 450 MB ceiling: ${rssMb} MB`);

	proc.kill("SIGTERM");
	console.log(
		`    PASS stress gate (load=${loadMs}ms, rAF=${steadyFps}fps, wheelP95=${p95Wheel}ms, ` +
		`hoverP95=${p95Hover}ms, scrollY=${Math.round(dom.scrollY)}, scrollEv=${dom.scrollEvents}, ` +
		`cqw=${dom.cqwWidth}/${dom.cardWidth}px, heroOp=${dom.heroOpacity}, RSS=${rssMb}MB)`
	);
}

try {
	const baseUrl = await startServer();
	await runChromeSmoke(baseUrl);
	await runStressGate(baseUrl);
	console.log("ALL BROWSER QUALITY GATES PASSED");
} finally {
	cleanup();
}
