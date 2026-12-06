#!/usr/bin/env node
// Repeatable offline browser benchmark suite (Phase 1 Exit Gate):
//   Fixture A: Heavy page load (2,000+ elements, multi-rule CSS, JS hydration)
//              -> cold load (ms), warm/repeat load (ms), peak RSS (MB), RSS after 3 navigations (MB)
//   Fixture B: Compositor animation & scroll/hover (transform+opacity transitions + 2,000+ elements)
//              -> animation FPS, scroll wheel p50/p95 (ms), hover p50/p95 (ms)
//   Fixture C: Hot DOM bridges microbench via CDP
//              -> ops/sec for el.style.transform, el.classList, el.getBoundingClientRect, el.textContent
//
// Usage: node tests/bench/browser.mjs [--skip-build] [--json]

import { spawn, spawnSync } from "node:child_process";
import crypto from "node:crypto";
import fs from "node:fs";
import http from "node:http";
import net from "node:net";
import os from "node:os";
import path from "node:path";

const ROOT = path.resolve(import.meta.dirname, "../..");
const CLI = path.join(ROOT, "helder/tools/cli/run.mjs");
const PROBE_BIN = path.join(ROOT, "bin/browser-probe");

const ARGS = new Set(process.argv.slice(2));
if (ARGS.has("--help") || ARGS.has("-h")) {
	console.log("Usage: node tests/bench/browser.mjs [--skip-build] [--json]");
	process.exit(0);
}

const SKIP_BUILD = ARGS.has("--skip-build");
const JSON_OUT = ARGS.has("--json");

const TMP = fs.mkdtempSync(path.join(os.tmpdir(), "helder-browser-bench-"));
let server = null;
const children = new Set();

function log(msg) {
	if (!JSON_OUT) console.log(msg);
}

function cleanup() {
	for (const c of children) {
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

const sleep = ms => new Promise(r => setTimeout(r, ms));

function percentile(sorted, p) {
	if (sorted.length === 0) return 0;
	const idx = Math.min(sorted.length - 1, Math.floor(sorted.length * p));
	return sorted[idx];
}

function median(values) {
	if (values.length === 0) return 0;
	const s = [...values].sort((a, b) => a - b);
	const mid = Math.floor(s.length / 2);
	return s.length % 2 === 0 ? (s[mid - 1] + s[mid]) / 2 : s[mid];
}

function round1(n) {
	return Math.round(n * 10) / 10;
}

function readRssMb(pid) {
	if (!pid) return 0;
	const ps = spawnSync("ps", ["-o", "rss=", "-p", String(pid)], { encoding: "utf8" });
	const kb = parseInt((ps.stdout || "0").trim(), 10) || 0;
	return round1(kb / 1024);
}

function gitShortSha() {
	const r = spawnSync("git", ["rev-parse", "--short", "HEAD"], { cwd: ROOT, encoding: "utf8" });
	return r.status === 0 ? r.stdout.trim() : "unknown";
}

// ---- Fixture A: Heavy Page Load (2,000+ elements, multi-rule CSS, JS hydration) ----

function buildHeavyCss() {
	const rules = [
		`:root { --bg: #f6f8fa; --surface: #ffffff; --border: #d0d7de; --ink: #1f2328; --muted: #656d76; --accent: #0969da; --ok: #1a7f37; --warn: #9a6700; --err: #cf222e; }`,
		`* { box-sizing: border-box; }`,
		`body { margin: 0; font-family: system-ui, -apple-system, sans-serif; background: var(--bg); color: var(--ink); line-height: 1.45; }`,
		`.topbar { position: sticky; top: 0; z-index: 10; display: flex; align-items: center; justify-content: space-between; padding: 12px 24px; background: #24292f; color: #fff; border-bottom: 1px solid #30363d; }`,
		`.topbar .brand { font-weight: 700; font-size: 16px; letter-spacing: -0.01em; }`,
		`.topbar nav { display: flex; gap: 16px; }`,
		`.topbar nav a { color: #c9d1d9; text-decoration: none; font-size: 13px; padding: 4px 8px; border-radius: 6px; }`,
		`.topbar nav a:hover { background: rgba(255,255,255,0.12); color: #fff; }`,
		`.layout { display: grid; grid-template-columns: 240px 1fr; gap: 20px; max-width: 1200px; margin: 20px auto; padding: 0 20px; }`,
		`.sidebar { background: var(--surface); border: 1px solid var(--border); border-radius: 8px; padding: 14px; align-self: start; }`,
		`.sidebar h2 { margin: 0 0 10px; font-size: 13px; text-transform: uppercase; color: var(--muted); }`,
		`.sidebar ul { list-style: none; margin: 0; padding: 0; }`,
		`.sidebar li { display: flex; justify-content: space-between; padding: 6px 8px; border-radius: 6px; font-size: 13px; }`,
		`.sidebar li:nth-child(odd) { background: #f6f8fa; }`,
		`.sidebar li .count { font-weight: 600; color: var(--muted); }`,
		`.content .summary { display: flex; gap: 12px; margin-bottom: 16px; }`,
		`.stat { flex: 1; background: var(--surface); border: 1px solid var(--border); border-radius: 8px; padding: 12px 14px; }`,
		`.stat .label { font-size: 12px; color: var(--muted); }`,
		`.stat .value { font-size: 20px; font-weight: 700; margin-top: 2px; }`,
		`.cards { display: grid; grid-template-columns: repeat(2, minmax(0, 1fr)); gap: 12px; }`,
		`.card { background: var(--surface); border: 1px solid var(--border); border-radius: 8px; padding: 12px 14px; display: flex; flex-direction: column; gap: 8px; }`,
		`.card[data-priority="high"] { border-left: 3px solid var(--err); }`,
		`.card[data-priority="med"] { border-left: 3px solid var(--warn); }`,
		`.card[data-priority="low"] { border-left: 3px solid var(--ok); }`,
		`.card.hydrated { box-shadow: 0 1px 2px rgba(0,0,0,0.04); }`,
		`.card-head { display: flex; align-items: center; justify-content: space-between; gap: 8px; }`,
		`.card-title { margin: 0; font-size: 14px; font-weight: 600; color: var(--ink); }`,
		`.badge { display: inline-block; padding: 2px 8px; border-radius: 999px; font-size: 11px; font-weight: 600; background: #ddf4ff; color: var(--accent); }`,
		`.badge[data-status="open"] { background: #dafbe1; color: var(--ok); }`,
		`.badge[data-status="review"] { background: #fff8c5; color: var(--warn); }`,
		`.badge[data-status="blocked"] { background: #ffebe9; color: var(--err); }`,
		`.card-body { margin: 0; font-size: 13px; color: var(--muted); }`,
		`.card-meta { display: flex; gap: 8px; align-items: center; flex-wrap: wrap; font-size: 12px; color: var(--muted); }`,
		`.card-meta .tag { padding: 1px 6px; border: 1px solid var(--border); border-radius: 4px; background: #f6f8fa; }`,
		`.card-meta .author { margin-left: auto; font-weight: 500; color: var(--ink); }`,
		`footer { text-align: center; padding: 24px; font-size: 12px; color: var(--muted); }`,
	];
	// Add realistic multi-rule selector pressure (theme variants, utility classes, descendant rules)
	for (let i = 0; i < 60; i++) {
		rules.push(`.content .cards .card.theme-${i} .card-head .badge { letter-spacing: 0.01em; }`);
		rules.push(`.card[data-group="g${i}"] > .card-meta > .tag.t-${i} { font-weight: 500; }`);
	}
	return rules.join("\n");
}

function buildHeavyHtml() {
	const priorities = ["high", "med", "low"];
	const statuses = ["open", "review", "blocked"];
	const authors = ["alice", "bob", "carol", "dave", "erin", "frank"];
	const tags = ["engine", "css", "layout", "js", "gfx", "dom", "perf", "net"];

	// 250 cards * 9 elements/card = 2,250 elements + chrome (~100) => ~2,350 elements
	const cardParts = [];
	for (let i = 0; i < 250; i++) {
		const prio = priorities[i % priorities.length];
		const status = statuses[i % statuses.length];
		const author = authors[i % authors.length];
		const t1 = tags[i % tags.length];
		const t2 = tags[(i + 3) % tags.length];
		cardParts.push(
			`<article class="card theme-${i % 60}" data-id="${i}" data-priority="${prio}" data-group="g${i % 60}">` +
			`<div class="card-head"><h3 class="card-title">Issue #${1000 + i}: Optimize ${t1} pipeline stage ${i % 12}</h3>` +
			`<span class="badge" data-status="${status}">${status}</span></div>` +
			`<p class="card-body">Deterministic benchmark card ${i} exercising CSS selector matching, flex/grid layout, and text shaping across a realistic document.</p>` +
			`<div class="card-meta"><span class="tag t-${i % 60}">${t1}</span><span class="tag">${t2}</span><span class="author">@${author}</span></div>` +
			`</article>`
		);
	}

	const sidebarItems = [];
	for (let i = 0; i < 24; i++) {
		sidebarItems.push(`<li><span>Filter group ${i + 1}</span><span class="count">${(i * 7 + 13) % 97}</span></li>`);
	}

	return `<!doctype html>
<html>
<head>
  <meta charset="utf-8">
  <title>Helder Bench — Heavy Page</title>
  <link rel="stylesheet" href="/heavy.css">
</head>
<body>
  <header class="topbar">
    <div class="brand">Helder Bench Workspace</div>
    <nav>
      <a href="#overview">Overview</a>
      <a href="#issues">Issues</a>
      <a href="#prs">Pull Requests</a>
      <a href="#metrics">Metrics</a>
      <a href="#settings">Settings</a>
    </nav>
  </header>
  <div class="layout">
    <aside class="sidebar">
      <h2>Filters</h2>
      <ul>${sidebarItems.join("")}</ul>
    </aside>
    <main class="content">
      <section class="summary">
        <div class="stat"><div class="label">Total Items</div><div class="value" id="stat-total">0</div></div>
        <div class="stat"><div class="label">High Priority</div><div class="value" id="stat-high">0</div></div>
        <div class="stat"><div class="label">Open</div><div class="value" id="stat-open">0</div></div>
      </section>
      <section class="cards" id="cards">${cardParts.join("")}</section>
    </main>
  </div>
  <footer>Helder Phase 1 Benchmark Fixture A</footer>
  <script>
    (function hydrate() {
      const cards = document.querySelectorAll(".card");
      let high = 0;
      let open = 0;
      for (let i = 0; i < cards.length; i++) {
        const c = cards[i];
        c.classList.add("hydrated");
        if (c.getAttribute("data-priority") === "high") high++;
        const badge = c.querySelector(".badge");
        if (badge && badge.getAttribute("data-status") === "open") open++;
        c.addEventListener("click", () => { c.classList.toggle("selected"); });
      }
      document.getElementById("stat-total").textContent = String(cards.length);
      document.getElementById("stat-high").textContent = String(high);
      document.getElementById("stat-open").textContent = String(open);
      window.__benchHeavy = {
        hydrated: true,
        cards: cards.length,
        elementCount: document.querySelectorAll("*").length
      };
    })();
  </script>
</body>
</html>`;
}

// ---- Fixture B: Compositor Animation & Scroll/Hover (2,000+ elements) ----

function buildInteractionHtml() {
	// 12 animated tiles + 250 hoverable cards * 8 elements = ~2,050+ elements
	const tiles = [];
	for (let i = 0; i < 12; i++) {
		tiles.push(`<div class="anim-tile" id="tile-${i}"><span class="tile-label">Layer ${i + 1}</span></div>`);
	}

	const cards = [];
	for (let i = 0; i < 250; i++) {
		cards.push(
			`<div class="hover-card" id="hcard-${i}">` +
			`<div class="hc-bar"><span class="hc-dot"></span><span class="hc-title">Card ${i}</span><span class="hc-num">#${i}</span></div>` +
			`<p class="hc-desc">Hover and scroll latency test row ${i} on a 2,000+ element document.</p>` +
			`<div class="hc-foot"><span class="hc-pill">transform</span><span class="hc-pill">opacity</span></div>` +
			`</div>`
		);
	}

	return `<!doctype html>
<html>
<head>
  <meta charset="utf-8">
  <title>Helder Bench — Interaction</title>
  <style>
    * { box-sizing: border-box; }
    body { margin: 0; font-family: system-ui, sans-serif; background: #f4f6f8; color: #111; }
    .stage {
      padding: 16px 24px; background: #fff; border-bottom: 1px solid #d0d7de;
      display: grid; grid-template-columns: repeat(6, 1fr); gap: 10px;
    }
    .anim-tile {
      height: 52px; border-radius: 8px; background: #0969da; color: #fff;
      display: flex; align-items: center; justify-content: center; font-size: 12px; font-weight: 600;
      transform: translate3d(0px, 0px, 0px);
      opacity: 1;
      transition: transform 320ms ease-in-out, opacity 320ms ease-in-out;
    }
    .anim-tile.alt {
      transform: translate3d(18px, 6px, 0px);
      opacity: 0.45;
    }
    .grid {
      display: grid; grid-template-columns: repeat(4, 1fr); gap: 12px;
      padding: 16px 24px; max-width: 1200px; margin: 0 auto;
    }
    .hover-card {
      background: #fff; border: 1px solid #d0d7de; border-radius: 10px; padding: 12px;
    }
    .hover-card:hover {
      background: #eef4ff; border-color: #0969da;
    }
    .hc-bar { display: flex; align-items: center; gap: 6px; margin-bottom: 6px; }
    .hc-dot { width: 8px; height: 8px; border-radius: 50%; background: #1a7f37; display: inline-block; }
    .hc-title { font-weight: 600; font-size: 13px; }
    .hc-num { margin-left: auto; font-size: 11px; color: #656d76; }
    .hc-desc { margin: 0 0 8px; font-size: 12px; color: #57606a; }
    .hc-foot { display: flex; gap: 6px; }
    .hc-pill { font-size: 11px; padding: 2px 6px; border-radius: 4px; background: #f0f3f6; color: #24292f; }
  </style>
</head>
<body>
  <section class="stage" id="stage">${tiles.join("")}</section>
  <section class="grid" id="grid">${cards.join("")}</section>
  <script>
    const tiles = document.querySelectorAll(".anim-tile");
    let animating = false;
    let rafId = 0;
    let toggleTimer = 0;
    let toggled = false;

    function flipTiles() {
      toggled = !toggled;
      for (let i = 0; i < tiles.length; i++) {
        tiles[i].classList.toggle("alt", toggled);
      }
    }

    function onRaf() {
      if (!animating) return;
      window.__bench.rafCount++;
      rafId = requestAnimationFrame(onRaf);
    }

    window.__bench = {
      rafCount: 0,
      scrollEvents: 0,
      elementCount: document.querySelectorAll("*").length,
      setAnimating(on) {
        if (on === animating) return;
        animating = !!on;
        if (animating) {
          flipTiles();
          toggleTimer = setInterval(flipTiles, 320);
          rafId = requestAnimationFrame(onRaf);
        } else {
          clearInterval(toggleTimer);
          cancelAnimationFrame(rafId);
          for (let i = 0; i < tiles.length; i++) tiles[i].classList.remove("alt");
        }
      }
    };
    window.addEventListener("scroll", () => { window.__bench.scrollEvents++; });
  </script>
</body>
</html>`;
}

// ---- Fixture C: Hot DOM Bridges Microbench ----

function buildDomBridgesHtml() {
	return `<!doctype html>
<html>
<head>
  <meta charset="utf-8">
  <title>Helder Bench — Hot DOM Bridges</title>
  <style>
    body { margin: 0; padding: 24px; font-family: system-ui, sans-serif; }
    #target { width: 200px; height: 80px; background: #0969da; color: #fff; padding: 12px; }
    .active { opacity: 0.9; }
    .highlight { border: 1px solid #111; }
  </style>
</head>
<body>
  <div id="target" class="base item">Initial</div>
  <script>
    function benchOp(fn, minMs) {
      // Warmup
      for (let i = 0; i < 200; i++) fn(i);
      let iters = 0;
      const batch = 500;
      const t0 = performance.now();
      let elapsed = 0;
      while (elapsed < minMs) {
        for (let i = 0; i < batch; i++) fn(iters + i);
        iters += batch;
        elapsed = performance.now() - t0;
      }
      const opsPerSec = Math.round((iters / elapsed) * 1000);
      const nsPerOp = Math.round((elapsed * 1e6) / iters);
      return { opsPerSec, nsPerOp, iters, elapsedMs: Math.round(elapsed * 10) / 10 };
    }

    window.__runDomBench = function() {
      const el = document.getElementById("target");
      const transforms = ["translate3d(10px, 0px, 0px)", "translate3d(20px, 4px, 0px)"];
      const texts = ["Alpha value 0", "Beta value 1"];
      let sink = 0;

      const styleTransform = benchOp(i => {
        el.style.transform = transforms[i & 1];
      }, 150);

      const classList = benchOp(i => {
        if (el.classList.contains("active")) sink++;
        el.classList.toggle("active");
      }, 150);

      const getBoundingClientRect = benchOp(() => {
        const r = el.getBoundingClientRect();
        sink += r.width + r.top;
      }, 150);

      const textContent = benchOp(i => {
        el.textContent = texts[i & 1];
      }, 150);

      return JSON.stringify({
        styleTransform,
        classList,
        getBoundingClientRect,
        textContent,
        sink
      });
    };
  </script>
</body>
</html>`;
}

// ---- Local HTTP Server ----

function startServer() {
	const heavyCss = buildHeavyCss();
	const heavyHtml = buildHeavyHtml();
	const interactionHtml = buildInteractionHtml();
	const domBridgesHtml = buildDomBridgesHtml();

	return new Promise(resolve => {
		server = http.createServer((req, res) => {
			const urlPath = (req.url || "/").split("?")[0];
			if (urlPath === "/heavy.css") {
				res.writeHead(200, {
					"Content-Type": "text/css; charset=utf-8",
					"Cache-Control": "public, max-age=3600",
				});
				res.end(heavyCss);
			} else if (urlPath === "/heavy") {
				res.writeHead(200, {
					"Content-Type": "text/html; charset=utf-8",
					"Cache-Control": "public, max-age=3600",
				});
				res.end(heavyHtml);
			} else if (urlPath === "/interaction") {
				res.writeHead(200, { "Content-Type": "text/html; charset=utf-8" });
				res.end(interactionHtml);
			} else if (urlPath === "/dom-bridges") {
				res.writeHead(200, { "Content-Type": "text/html; charset=utf-8" });
				res.end(domBridgesHtml);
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

// ---- Minimal WebSocket client for built-in DevTools CDP ----

function cdpEval(port, targetId, expression, timeoutMs = 30000) {
	return new Promise((resolve, reject) => {
		const sock = net.createConnection({ host: "127.0.0.1", port });
		const key = crypto.randomBytes(16).toString("base64");
		let buf = Buffer.alloc(0);
		let upgraded = false;

		sock.setTimeout(timeoutMs, () => {
			sock.destroy();
			reject(new Error(`CDP timeout after ${timeoutMs}ms`));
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
					if (msg.result?.exceptionDetails) {
						reject(new Error(`CDP exception: ${JSON.stringify(msg.result.exceptionDetails)}`));
					} else {
						resolve(msg.result?.result?.value);
					}
					return;
				}
			}
		});
	});
}

// ---- Content Process Harness ----

function spawnProbe(siteUrl, label) {
	const frameDir = path.join(TMP, `frames-${label}`);
	fs.mkdirSync(frameDir, { recursive: true });

	const proc = spawn(PROBE_BIN, [
		"--helder-web-content", "--no-net-proxy",
		`--frame-dir=${frameDir}`,
		`--site=${siteUrl}`
	], { stdio: ["pipe", "pipe", "pipe"] });
	children.add(proc);

	let stdoutBuf = "";
	let stderrBuf = "";
	const frames = [];
	let devtoolsPort = 0;
	let devtoolsTarget = "";
	let loading = false;
	let loadDoneCount = 0;
	let lastErrors = 0;
	const jsErrors = [];
	let peakRssMb = 0;

	const rssSampler = setInterval(() => {
		const mb = readRssMb(proc.pid);
		if (mb > peakRssMb) peakRssMb = mb;
	}, 50);

	function send(obj) {
		proc.stdin.write(JSON.stringify(obj) + "\n");
	}

	proc.stderr.on("data", chunk => { stderrBuf += chunk.toString("utf8"); });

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
			} else if (msg.t === "console" && (msg.level === "error" || msg.lvl === "error")) {
				jsErrors.push(msg.text || msg.msg || JSON.stringify(msg));
			} else if (msg.t === "state") {
				if (msg.loading === true) {
					loading = true;
				} else if (msg.loading === false) {
					loading = false;
					loadDoneCount++;
					lastErrors = msg.errs ?? 0;
				}
			}
		}
	});

	async function navigate(url, timeoutMs = 15000) {
		const prevDone = loadDoneCount;
		const prevFrames = frames.length;
		const t0 = performance.now();
		send({ t: "nav", pid: 1, url });
		while ((loadDoneCount <= prevDone || frames.length <= prevFrames) && performance.now() - t0 < timeoutMs) {
			await sleep(5);
		}
		const elapsedMs = round1(performance.now() - t0);
		if (loadDoneCount <= prevDone) {
			throw new Error(`Navigation to ${url} timed out after ${timeoutMs}ms\n${stderrBuf}`);
		}
		const mb = readRssMb(proc.pid);
		if (mb > peakRssMb) peakRssMb = mb;
		return { elapsedMs, errors: lastErrors, jsErrors: [...jsErrors], stderr: stderrBuf, rssMb: mb };
	}

	async function evalJs(expr, timeoutMs = 30000) {
		const t0 = performance.now();
		while ((devtoolsPort === 0 || devtoolsTarget === "") && performance.now() - t0 < 5000) {
			await sleep(10);
		}
		if (!devtoolsPort || !devtoolsTarget) {
			throw new Error("DevTools endpoint was not reported by content process");
		}
		return cdpEval(devtoolsPort, devtoolsTarget, expr, timeoutMs);
	}

	async function close() {
		clearInterval(rssSampler);
		const mb = readRssMb(proc.pid);
		if (mb > peakRssMb) peakRssMb = mb;
		children.delete(proc);
		try { proc.kill("SIGTERM"); } catch {}
		await new Promise(resolve => {
			const timer = setTimeout(() => {
				try { proc.kill("SIGKILL"); } catch {}
				resolve();
			}, 1500);
			proc.once("close", () => { clearTimeout(timer); resolve(); });
		});
	}

	return {
		proc,
		frames,
		send,
		navigate,
		evalJs,
		close,
		get peakRssMb() { return peakRssMb; },
		sampleRssMb() {
			const mb = readRssMb(proc.pid);
			if (mb > peakRssMb) peakRssMb = mb;
			return mb;
		}
	};
}

// ---- Build browser-probe if needed ----

function ensureProbeBuilt() {
	if (!SKIP_BUILD || !fs.existsSync(PROBE_BIN)) {
		log("Building bin/browser-probe...");
		const b = spawnSync("node", [CLI, "build", "examples/browser", "-o", PROBE_BIN], {
			cwd: ROOT, encoding: "utf8", timeout: 180000
		});
		if (b.status !== 0) {
			throw new Error(`Failed to build browser-probe:\n${b.stdout}\n${b.stderr}`);
		}
	} else {
		log("Reusing existing bin/browser-probe (--skip-build).");
	}
}

// ---- Fixture A Runner ----

async function runFixtureA(baseUrl) {
	log("Running Fixture A (Heavy Page Load: 2,000+ elements, multi-rule CSS, JS hydration)...");
	const url = `${baseUrl}/heavy`;
	const p = spawnProbe(url, "heavy");
	try {
		p.send({ t: "create", pid: 1, w: 1240, h: 736, s: 2.0, js: true, dark: false, vis: true });
		const cold = await p.navigate(url);
		if (cold.errors > 0) throw new Error(`Fixture A cold load had ${cold.errors} JS errors`);
		const rssColdMb = p.sampleRssMb();

		const infoJson = await p.evalJs(`JSON.stringify(window.__benchHeavy)`);
		const info = JSON.parse(infoJson);
		if (!info?.hydrated) throw new Error("Fixture A hydration did not complete");

		// 3 repeat navigations to measure warm load and RSS retention
		const warmLoadsMs = [];
		const rssPerNavMb = [];
		for (let i = 0; i < 3; i++) {
			const r = await p.navigate(url);
			if (r.errors > 0) throw new Error(`Fixture A warm load #${i + 1} had ${r.errors} JS errors`);
			warmLoadsMs.push(r.elapsedMs);
			rssPerNavMb.push(p.sampleRssMb());
		}

		const rssAfter3NavsMb = rssPerNavMb[rssPerNavMb.length - 1];
		const peakRssMb = p.peakRssMb;

		return {
			elements: info.elementCount,
			cards: info.cards,
			coldLoadMs: cold.elapsedMs,
			warmLoadMs: round1(median(warmLoadsMs)),
			warmLoadsMs,
			rssColdMb,
			rssAfter3NavsMb,
			peakRssMb
		};
	} finally {
		await p.close();
	}
}

// ---- Fixture B Runner ----

async function runFixtureB(baseUrl) {
	log("Running Fixture B (Compositor Animation & Scroll/Hover on 2,000+ elements)...");
	const url = `${baseUrl}/interaction`;
	const p = spawnProbe(url, "interaction");
	try {
		p.send({ t: "create", pid: 1, w: 1240, h: 736, s: 2.0, js: true, dark: false, vis: true });
		const load = await p.navigate(url);
		if (load.errors > 0) throw new Error(`Fixture B had ${load.errors} JS errors: ${load.jsErrors.join("; ")} ${load.stderr}`);

		const elementCount = Number(await p.evalJs(`window.__bench.elementCount`));

		// B1: Continuous transform + opacity CSS transitions -> measure animation FPS
		await p.evalJs(`window.__bench.setAnimating(true)`);
		await sleep(200);
		const framesBefore = p.frames.length;
		const tAnim0 = performance.now();
		await sleep(1000);
		const animElapsed = (performance.now() - tAnim0) / 1000;
		const animationFps = round1((p.frames.length - framesBefore) / animElapsed);

		// Stop background animation so scroll & hover measure true input-to-frame latency
		await p.evalJs(`window.__bench.setAnimating(false)`);
		await sleep(300);

		// B2: Scroll wheel latency (24 trackpad wheel events)
		const wheelLatencies = [];
		for (let i = 0; i < 24; i++) {
			const countBefore = p.frames.length;
			const syBefore = countBefore > 0 ? p.frames[countBefore - 1].sy : 0;
			const ts = performance.now();
			p.send({ t: "wheel", pid: 1, x: 600, y: 360, dx: 0, dy: 45, eased: false, m: 0, phase: i === 0 ? 1 : 2, momentum: 0 });
			while (performance.now() - ts < 200) {
				if (p.frames.length > countBefore && p.frames[p.frames.length - 1].sy !== syBefore) break;
				await sleep(2);
			}
			wheelLatencies.push(round1(performance.now() - ts));
			await sleep(16);
		}
		p.send({ t: "wheel", pid: 1, x: 600, y: 360, dx: 0, dy: 0, eased: false, m: 0, phase: 3, momentum: 0 });
		await sleep(60);

		wheelLatencies.sort((a, b) => a - b);
		const scrollWheelP50Ms = percentile(wheelLatencies, 0.5);
		const scrollWheelP95Ms = percentile(wheelLatencies, 0.95);

		// B3: Hover latency (20 pointer moves sweeping across distinct .hover-card targets)
		const hoverLatencies = [];
		for (let i = 0; i < 20; i++) {
			const col = i % 4;
			const row = Math.floor(i / 4) % 4;
			const x = 160 + col * 280;
			const y = 140 + row * 130;
			const countBefore = p.frames.length;
			const ts = performance.now();
			p.send({ t: "pmove", pid: 1, x, y });
			while (p.frames.length === countBefore && performance.now() - ts < 200) {
				await sleep(2);
			}
			hoverLatencies.push(round1(performance.now() - ts));
			await sleep(16);
		}
		hoverLatencies.sort((a, b) => a - b);
		const hoverP50Ms = percentile(hoverLatencies, 0.5);
		const hoverP95Ms = percentile(hoverLatencies, 0.95);

		const scrollY = Math.round(Number(await p.evalJs(`window.scrollY`)));
		const peakRssMb = p.peakRssMb;

		return {
			elements: elementCount,
			animationFps,
			scrollWheelP50Ms,
			scrollWheelP95Ms,
			hoverP50Ms,
			hoverP95Ms,
			scrollY,
			peakRssMb
		};
	} finally {
		await p.close();
	}
}

// ---- Fixture C Runner ----

async function runFixtureC(baseUrl) {
	log("Running Fixture C (Hot DOM Bridges microbench via CDP)...");
	const url = `${baseUrl}/dom-bridges`;
	const p = spawnProbe(url, "dom-bridges");
	try {
		p.send({ t: "create", pid: 1, w: 800, h: 600, s: 1.0, js: true, dark: false, vis: true });
		const load = await p.navigate(url);
		if (load.errors > 0) throw new Error(`Fixture C had ${load.errors} JS errors`);

		const raw = await p.evalJs(`window.__runDomBench()`, 60000);
		const data = JSON.parse(raw);
		return {
			styleTransform: data.styleTransform,
			classList: data.classList,
			getBoundingClientRect: data.getBoundingClientRect,
			textContent: data.textContent
		};
	} finally {
		await p.close();
	}
}

// ---- Terminal Table Formatter ----

function formatNum(n) {
	return n.toLocaleString("en-US");
}

function printTable(result) {
	const { heavy, interaction, domBridges } = result.fixtures;
	const rows = [
		["Fixture A — Heavy Page Load", `${formatNum(heavy.elements)} elements`, ""],
		["  Cold load", `${heavy.coldLoadMs} ms`, "first nav on fresh process"],
		["  Warm load (median of 3)", `${heavy.warmLoadMs} ms`, `[${heavy.warmLoadsMs.join(", ")}] ms`],
		["  Peak RSS", `${heavy.peakRssMb} MB`, `cold=${heavy.rssColdMb} MB`],
		["  RSS after 3 navigations", `${heavy.rssAfter3NavsMb} MB`, `delta=${round1(heavy.rssAfter3NavsMb - heavy.rssColdMb)} MB`],
		["", "", ""],
		["Fixture B — Compositor & Interaction", `${formatNum(interaction.elements)} elements`, ""],
		["  Animation FPS (transform+opacity)", `${interaction.animationFps} fps`, "continuous CSS transitions"],
		["  Scroll wheel latency (p50 / p95)", `${interaction.scrollWheelP50Ms} / ${interaction.scrollWheelP95Ms} ms`, `scrollY=${interaction.scrollY}px`],
		["  Hover latency (p50 / p95)", `${interaction.hoverP50Ms} / ${interaction.hoverP95Ms} ms`, "20 card sweep"],
		["  Peak RSS", `${interaction.peakRssMb} MB`, ""],
		["", "", ""],
		["Fixture C — Hot DOM Bridges", "ops/sec", "ns/op"],
		["  el.style.transform = ...", `${formatNum(domBridges.styleTransform.opsPerSec)} ops/s`, `${formatNum(domBridges.styleTransform.nsPerOp)} ns/op`],
		["  el.classList.contains/toggle", `${formatNum(domBridges.classList.opsPerSec)} ops/s`, `${formatNum(domBridges.classList.nsPerOp)} ns/op`],
		["  el.getBoundingClientRect()", `${formatNum(domBridges.getBoundingClientRect.opsPerSec)} ops/s`, `${formatNum(domBridges.getBoundingClientRect.nsPerOp)} ns/op`],
		["  el.textContent = ...", `${formatNum(domBridges.textContent.opsPerSec)} ops/s`, `${formatNum(domBridges.textContent.nsPerOp)} ns/op`],
	];

	const w0 = Math.max(38, ...rows.map(r => r[0].length));
	const w1 = Math.max(22, ...rows.map(r => r[1].length));
	const w2 = Math.max(26, ...rows.map(r => r[2].length));
	const sep = `${"-".repeat(w0 + 2)}+${"-".repeat(w1 + 2)}+${"-".repeat(w2 + 2)}`;

	console.log("");
	console.log(`Helder Browser Benchmark Suite  (commit=${result.commit}, ${result.platform}, node ${result.node})`);
	console.log(sep);
	console.log(` ${"Metric".padEnd(w0)} | ${"Value".padEnd(w1)} | ${"Notes".padEnd(w2)}`);
	console.log(sep);
	for (const [c0, c1, c2] of rows) {
		if (c0 === "" && c1 === "" && c2 === "") {
			console.log(sep);
			continue;
		}
		console.log(` ${c0.padEnd(w0)} | ${c1.padEnd(w1)} | ${c2.padEnd(w2)}`);
	}
	console.log(sep);
}

// ---- Main ----

try {
	ensureProbeBuilt();
	const baseUrl = await startServer();

	const heavy = await runFixtureA(baseUrl);
	const interaction = await runFixtureB(baseUrl);
	const domBridges = await runFixtureC(baseUrl);

	const result = {
		timestamp: new Date().toISOString(),
		commit: gitShortSha(),
		platform: `${process.platform}-${process.arch}`,
		node: process.version,
		fixtures: {
			heavy,
			interaction,
			domBridges
		}
	};

	if (JSON_OUT) {
		console.log(JSON.stringify(result, null, 2));
	} else {
		printTable(result);
	}
} catch (err) {
	console.error(`BENCH ERROR: ${err?.stack || err}`);
	process.exitCode = 1;
} finally {
	cleanup();
}
