#!/usr/bin/env node
// Repeatable offline browser benchmark suite (Phase 1 Exit Gate):
//   Fixture A: Heavy page load (2,000+ elements, multi-rule CSS, JS hydration)
//              -> cold load (ms), warm/repeat load (ms), peak RSS (MB), RSS after 3 navigations (MB)
//   Fixture B: Compositor animation & scroll/hover (transform+opacity transitions + 2,000+ elements)
//              -> animation FPS, scroll wheel p50/p95 (ms), hover p50/p95 (ms)
//   Fixture C: Hot DOM bridges microbench via CDP
//              -> ops/sec for el.style.transform, el.classList, el.getBoundingClientRect, el.textContent
//
// Usage: node tests/bench/browser.mjs [--skip-build] [--json] [--vs-chrome] [--chrome-only]

import { spawn, spawnSync } from "node:child_process";
import crypto from "node:crypto";
import fs from "node:fs";
import http from "node:http";
import net from "node:net";
import os from "node:os";
import path from "node:path";
import zlib from "node:zlib";

const ROOT = path.resolve(import.meta.dirname, "../..");
const CLI = path.join(ROOT, "helder/tools/cli/run.mjs");
const PROBE_BIN = path.join(ROOT, "bin/browser-probe");

const ARGS = new Set(process.argv.slice(2));
if (ARGS.has("--help") || ARGS.has("-h")) {
	console.log("Usage: node tests/bench/browser.mjs [--skip-build] [--json] [--vs-chrome] [--chrome-only]");
	console.log("  --skip-build   Reuse existing bin/browser-probe if present");
	console.log("  --json         Emit machine-readable JSON");
	console.log("  --vs-chrome    Run both Helder and local Chrome head-to-head on the same fixtures");
	console.log("  --chrome-only  Run only local Chrome on the fixtures (skips Helder build/run)");
	process.exit(0);
}

const SKIP_BUILD = ARGS.has("--skip-build");
const JSON_OUT = ARGS.has("--json");
const VS_CHROME = ARGS.has("--vs-chrome");
const CHROME_ONLY = ARGS.has("--chrome-only");

const TMP = fs.mkdtempSync(path.join(os.tmpdir(), "helder-browser-bench-"));
let server = null;
const children = new Set();

function log(msg) {
	if (!JSON_OUT) console.log(msg);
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
		"/usr/bin/chromium-browser",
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
		"Checked CHROME_BIN, standard macOS/Linux paths, and PATH (google-chrome, chromium). " +
		"Set CHROME_BIN=/path/to/chrome to specify it explicitly."
	);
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

// ---- Fixture D: Cross-Site Multi-Navigation RSS (3 distinct pages with images & scroll containers) ----

const CRC32_TABLE = (() => {
	const t = new Uint32Array(256);
	for (let i = 0; i < 256; i++) {
		let c = i;
		for (let k = 0; k < 8; k++) c = (c & 1) ? (0xedb88320 ^ (c >>> 1)) : (c >>> 1);
		t[i] = c >>> 0;
	}
	return t;
})();

function crc32(buf) {
	let c = 0xffffffff;
	for (let i = 0; i < buf.length; i++) c = CRC32_TABLE[(c ^ buf[i]) & 0xff] ^ (c >>> 8);
	return (c ^ 0xffffffff) >>> 0;
}

function pngChunk(type, data) {
	const typeBuf = Buffer.from(type, "ascii");
	const lenBuf = Buffer.alloc(4);
	lenBuf.writeUInt32BE(data.length, 0);
	const crcBuf = Buffer.alloc(4);
	crcBuf.writeUInt32BE(crc32(Buffer.concat([typeBuf, data])), 0);
	return Buffer.concat([lenBuf, typeBuf, data, crcBuf]);
}

function makeTestPng(width, height, rBase, gBase, bBase, seed) {
	const stride = width * 4 + 1;
	const raw = Buffer.alloc(stride * height);
	for (let y = 0; y < height; y++) {
		const rowOff = y * stride;
		raw[rowOff] = 0; // filter: None
		for (let x = 0; x < width; x++) {
			const off = rowOff + 1 + x * 4;
			const pat = ((x * 3 + y * 5 + seed * 37) & 63);
			raw[off] = (rBase + pat) & 255;
			raw[off + 1] = (gBase + ((x ^ y) & 63)) & 255;
			raw[off + 2] = (bBase + ((y * 2 + seed * 19) & 63)) & 255;
			raw[off + 3] = 255;
		}
	}
	const ihdr = Buffer.alloc(13);
	ihdr.writeUInt32BE(width, 0);
	ihdr.writeUInt32BE(height, 4);
	ihdr[8] = 8; // bit depth
	ihdr[9] = 6; // RGBA
	ihdr[10] = 0;
	ihdr[11] = 0;
	ihdr[12] = 0;
	const idat = zlib.deflateSync(raw, { level: 1 });
	return Buffer.concat([
		Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]),
		pngChunk("IHDR", ihdr),
		pngChunk("IDAT", idat),
		pngChunk("IEND", Buffer.alloc(0))
	]);
}

function buildCrossSitePage(siteKey, title, accent, imgPrefix) {
	const imgs = [];
	for (let i = 0; i < 4; i++) {
		imgs.push(
			`<figure class="media-card">` +
			`<img src="/img/${imgPrefix}-${i}.png" width="256" height="256" alt="${siteKey} image ${i}">` +
			`<figcaption>${title} media asset #${i + 1}</figcaption>` +
			`</figure>`
		);
	}
	const scrollerRows = [];
	for (let i = 0; i < 45; i++) {
		scrollerRows.push(
			`<div class="srow"><span class="snum">${i + 1}</span>` +
			`<span class="stitle">${title} nested scroll item ${i}</span>` +
			`<span class="smeta">${siteKey}-${(i * 17) % 99}</span></div>`
		);
	}
	const feedCards = [];
	for (let i = 0; i < 80; i++) {
		feedCards.push(
			`<article class="fcard">` +
			`<h3>${title} entry #${i + 1}</h3>` +
			`<p>Cross-navigation memory retention test item ${i} on ${siteKey} with scroll container and decoded images.</p>` +
			`</article>`
		);
	}
	return `<!doctype html>
<html>
<head>
  <meta charset="utf-8">
  <title>Helder Bench — ${title}</title>
  <style>
    * { box-sizing: border-box; }
    body { margin: 0; font-family: system-ui, sans-serif; background: #f5f7fa; color: #1b1f24; }
    header { position: sticky; top: 0; background: ${accent}; color: #fff; padding: 14px 24px; font-weight: 700; }
    .wrap { max-width: 1180px; margin: 18px auto; padding: 0 20px; display: grid; grid-template-columns: 320px 1fr; gap: 18px; }
    .scroll-box { height: 420px; overflow-y: auto; background: #fff; border: 1px solid #d0d7de; border-radius: 10px; padding: 10px; }
    .srow { display: flex; justify-content: space-between; padding: 6px 8px; border-bottom: 1px solid #eee; font-size: 12px; }
    .gallery { display: grid; grid-template-columns: repeat(4, 1fr); gap: 12px; margin-bottom: 16px; }
    .media-card { margin: 0; background: #fff; border: 1px solid #d0d7de; border-radius: 8px; overflow: hidden; }
    .media-card img { display: block; width: 100%; height: 140px; object-fit: cover; }
    .media-card figcaption { padding: 8px; font-size: 12px; color: #57606a; }
    .feed { display: grid; grid-template-columns: repeat(2, 1fr); gap: 10px; }
    .fcard { background: #fff; border: 1px solid #d0d7de; border-radius: 8px; padding: 10px 12px; }
    .fcard h3 { margin: 0 0 6px; font-size: 14px; }
    .fcard p { margin: 0; font-size: 12px; color: #57606a; }
  </style>
</head>
<body>
  <header>${title}</header>
  <div class="wrap">
    <aside class="scroll-box">${scrollerRows.join("")}</aside>
    <main>
      <section class="gallery">${imgs.join("")}</section>
      <section class="feed">${feedCards.join("")}</section>
    </main>
  </div>
</body>
</html>`;
}

// ---- Local HTTP Server ----

function startServer() {
	const heavyCss = buildHeavyCss();
	const heavyHtml = buildHeavyHtml();
	const interactionHtml = buildInteractionHtml();
	const domBridgesHtml = buildDomBridgesHtml();
	const siteAHtml = buildCrossSitePage("site-a", "Site A — Dashboard", "#0969da", "a");
	const siteBHtml = buildCrossSitePage("site-b", "Site B — Gallery", "#1a7f37", "b");
	const siteCHtml = buildCrossSitePage("site-c", "Site C — Feed", "#8250df", "c");
	const pngs = new Map();
	const palettes = [
		["a", 40, 110, 200],
		["b", 40, 160, 90],
		["c", 140, 80, 200],
	];
	for (const [prefix, r, g, b] of palettes) {
		for (let i = 0; i < 4; i++) {
			pngs.set(`/img/${prefix}-${i}.png`, makeTestPng(256, 256, (r + i * 23) & 255, (g + i * 17) & 255, (b + i * 31) & 255, i + 1));
		}
	}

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
			} else if (urlPath === "/site-a") {
				res.writeHead(200, { "Content-Type": "text/html; charset=utf-8" });
				res.end(siteAHtml);
			} else if (urlPath === "/site-b") {
				res.writeHead(200, { "Content-Type": "text/html; charset=utf-8" });
				res.end(siteBHtml);
			} else if (urlPath === "/site-c") {
				res.writeHead(200, { "Content-Type": "text/html; charset=utf-8" });
				res.end(siteCHtml);
			} else if (pngs.has(urlPath)) {
				res.writeHead(200, { "Content-Type": "image/png" });
				res.end(pngs.get(urlPath));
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
		"--helder-web-content", "--no-net-proxy", "--remote-debugging-port=0",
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
		const b = spawnSync("node", [CLI, "build", "apps/browser", "-o", PROBE_BIN], {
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
		// macOS trackpad gestures emit phase=1 (began, dy=0) before phase=2 scroll deltas
		p.send({ t: "wheel", pid: 1, x: 600, y: 360, dx: 0, dy: 0, eased: false, m: 0, phase: 1, momentum: 0 });
		await sleep(16);
		for (let i = 0; i < 24; i++) {
			const countBefore = p.frames.length;
			const syBefore = countBefore > 0 ? p.frames[countBefore - 1].sy : 0;
			const ts = performance.now();
			p.send({ t: "wheel", pid: 1, x: 600, y: 360, dx: 0, dy: 45, eased: false, m: 0, phase: 2, momentum: 0 });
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
		const scrollMaxMs = wheelLatencies.length > 0 ? wheelLatencies[wheelLatencies.length - 1] : 0;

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
		const hoverMaxMs = hoverLatencies.length > 0 ? hoverLatencies[hoverLatencies.length - 1] : 0;
		const jankFrames =
			wheelLatencies.filter(ms => ms > 32).length +
			hoverLatencies.filter(ms => ms > 32).length;

		const scrollY = Math.round(Number(await p.evalJs(`window.scrollY`)));
		const peakRssMb = p.peakRssMb;

		return {
			elements: elementCount,
			animationFps,
			scrollWheelP50Ms,
			scrollWheelP95Ms,
			scrollMaxMs,
			hoverP50Ms,
			hoverP95Ms,
			hoverMaxMs,
			jankFrames,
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

// ---- Fixture D Runner (Cross-Site Multi-Nav RSS) ----

async function runFixtureD(baseUrl) {
	log("Running Fixture D (Cross-Site Multi-Nav RSS: 3 distinct pages with images & scroll containers)...");
	const urls = [`${baseUrl}/site-a`, `${baseUrl}/site-b`, `${baseUrl}/site-c`];
	const p = spawnProbe(urls[0], "cross-site");
	try {
		p.send({ t: "create", pid: 1, w: 1240, h: 736, s: 2.0, js: true, dark: false, vis: true });
		const rssPerNavMb = [];
		for (const u of urls) {
			const r = await p.navigate(u);
			if (r.errors > 0) throw new Error(`Fixture D nav ${u} had ${r.errors} JS errors`);
			// Wait briefly for async image decodes, then scroll both main view and nested container
			await sleep(120);
			for (let i = 0; i < 6; i++) {
				p.send({ t: "wheel", pid: 1, x: 700, y: 360, dx: 0, dy: 60, eased: false, m: 0, phase: i === 0 ? 1 : 2, momentum: 0 });
				await sleep(16);
			}
			p.send({ t: "wheel", pid: 1, x: 700, y: 360, dx: 0, dy: 0, eased: false, m: 0, phase: 3, momentum: 0 });
			await sleep(40);
			rssPerNavMb.push(p.sampleRssMb());
		}
		// Allow post-navigation idle GC to settle
		await sleep(600);
		const settledRssMb = p.sampleRssMb();
		const peakRssMb = p.peakRssMb;
		return {
			navigations: urls.length,
			rssPerNavMb,
			settledRssMb,
			peakRssMb,
			growthMb: round1(settledRssMb - rssPerNavMb[0])
		};
	} finally {
		await p.close();
	}
}

// ---- Persistent WebSocket CDP Client (for Chrome) ----

function httpGetJson(url, timeoutMs = 5000) {
	return new Promise((resolve, reject) => {
		const req = http.get(url, res => {
			let data = "";
			res.setEncoding("utf8");
			res.on("data", chunk => { data += chunk; });
			res.on("end", () => {
				try {
					resolve(JSON.parse(data));
				} catch (err) {
					reject(new Error(`Invalid JSON from ${url}: ${err.message}`));
				}
			});
		});
		req.setTimeout(timeoutMs, () => {
			req.destroy(new Error(`HTTP GET timeout for ${url}`));
		});
		req.on("error", reject);
	});
}

class CdpClient {
	constructor(wsUrl) {
		const u = new URL(wsUrl);
		this.host = u.hostname || "127.0.0.1";
		this.port = Number(u.port);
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

	async evalJs(expression, timeoutMs = 30000, awaitPromise = false) {
		const res = await this.send("Runtime.evaluate", {
			expression,
			returnByValue: true,
			awaitPromise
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

// ---- Chrome Process Harness ----

async function spawnChrome(chromeBin, label, width = 1240, height = 736, scale = 2.0) {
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
		const text = chunk.toString("utf8");
		stderrBuf += text;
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

	const jsErrors = [];
	cdp.on("Runtime.exceptionThrown", params => {
		const desc = params?.exceptionDetails?.exception?.description || params?.exceptionDetails?.text || "JS exception";
		jsErrors.push(desc);
	});

	let peakRssMb = 0;
	let lastProcCount = 1;
	function sampleRssMb() {
		const info = readProcessTreeInfo(proc.pid);
		if (info.rssMb > peakRssMb) peakRssMb = info.rssMb;
		if (info.pids.length > 0) lastProcCount = info.pids.length;
		return info.rssMb;
	}
	const rssSampler = setInterval(sampleRssMb, 50);

	async function navigate(url, timeoutMs = 15000) {
		jsErrors.length = 0;
		const loadPromise = cdp.waitForEvent("Page.loadEventFired", timeoutMs);
		const t0 = performance.now();
		await cdp.send("Page.navigate", { url }, timeoutMs);
		await loadPromise;
		// Wait for first painted frame after load, matching Helder's nav+frame gate
		await cdp.evalJs(`new Promise(r => requestAnimationFrame(() => r(true)))`, timeoutMs, true);
		const elapsedMs = round1(performance.now() - t0);
		const rssMb = sampleRssMb();
		return { elapsedMs, errors: jsErrors.length, jsErrors: [...jsErrors], rssMb };
	}

	async function reload(timeoutMs = 15000) {
		jsErrors.length = 0;
		const loadPromise = cdp.waitForEvent("Page.loadEventFired", timeoutMs);
		const t0 = performance.now();
		await cdp.send("Page.reload", { ignoreCache: false }, timeoutMs);
		await loadPromise;
		await cdp.evalJs(`new Promise(r => requestAnimationFrame(() => r(true)))`, timeoutMs, true);
		const elapsedMs = round1(performance.now() - t0);
		const rssMb = sampleRssMb();
		return { elapsedMs, errors: jsErrors.length, jsErrors: [...jsErrors], rssMb };
	}

	async function close() {
		clearInterval(rssSampler);
		sampleRssMb();
		try { await cdp.send("Browser.close", {}, 1500); } catch {}
		cdp.close();
		children.delete(proc);
		killProcessTree(proc.pid, "SIGTERM");
		await new Promise(resolve => {
			if (exited) return resolve();
			const timer = setTimeout(() => {
				killProcessTree(proc.pid, "SIGKILL");
				resolve();
			}, 1500);
			proc.once("close", () => { clearTimeout(timer); resolve(); });
		});
		try { fs.rmSync(profileDir, { recursive: true, force: true }); } catch {}
	}

	return {
		proc,
		cdp,
		chromeVersion: versionInfo?.Browser || "Chrome",
		navigate,
		reload,
		evalJs: (expr, timeoutMs = 30000) => cdp.evalJs(expr, timeoutMs, false),
		evalAsync: (expr, timeoutMs = 30000) => cdp.evalJs(expr, timeoutMs, true),
		send: (method, params, timeoutMs = 30000) => cdp.send(method, params, timeoutMs),
		sampleRssMb,
		close,
		get peakRssMb() { return peakRssMb; },
		get processCount() { return lastProcCount; }
	};
}

// ---- Chrome Fixture Runners ----

async function runChromeFixtureA(baseUrl, chromeBin) {
	log("Running Chrome Fixture A (Heavy Page Load: 2,000+ elements, multi-rule CSS, JS hydration)...");
	const url = `${baseUrl}/heavy`;
	const ch = await spawnChrome(chromeBin, "heavy", 1240, 736, 2.0);
	try {
		const cold = await ch.navigate(url);
		if (cold.errors > 0) throw new Error(`Chrome Fixture A cold load had ${cold.errors} JS errors: ${cold.jsErrors.join("; ")}`);
		const rssColdMb = ch.sampleRssMb();

		const infoJson = await ch.evalJs(`JSON.stringify(window.__benchHeavy)`);
		const info = JSON.parse(infoJson);
		if (!info?.hydrated) throw new Error("Chrome Fixture A hydration did not complete");

		const warmLoadsMs = [];
		const rssPerNavMb = [];
		for (let i = 0; i < 3; i++) {
			const r = await ch.reload();
			if (r.errors > 0) throw new Error(`Chrome Fixture A warm load #${i + 1} had ${r.errors} JS errors`);
			warmLoadsMs.push(r.elapsedMs);
			rssPerNavMb.push(ch.sampleRssMb());
		}

		const rssAfter3NavsMb = rssPerNavMb[rssPerNavMb.length - 1];
		const peakRssMb = ch.peakRssMb;

		return {
			chromeVersion: ch.chromeVersion,
			elements: info.elementCount,
			cards: info.cards,
			coldLoadMs: cold.elapsedMs,
			warmLoadMs: round1(median(warmLoadsMs)),
			warmLoadsMs,
			rssColdMb,
			rssAfter3NavsMb,
			peakRssMb,
			processCount: ch.processCount
		};
	} finally {
		await ch.close();
	}
}

async function runChromeFixtureB(baseUrl, chromeBin) {
	log("Running Chrome Fixture B (Compositor Animation & Scroll/Hover on 2,000+ elements)...");
	const url = `${baseUrl}/interaction`;
	const ch = await spawnChrome(chromeBin, "interaction", 1240, 736, 2.0);
	try {
		const load = await ch.navigate(url);
		if (load.errors > 0) throw new Error(`Chrome Fixture B had ${load.errors} JS errors: ${load.jsErrors.join("; ")}`);

		const elementCount = Number(await ch.evalJs(`window.__bench.elementCount`));

		// B1: Continuous transform + opacity CSS transitions -> measure animation FPS via rAF counter
		await ch.evalJs(`window.__bench.setAnimating(true)`);
		await sleep(200);
		const rafBefore = Number(await ch.evalJs(`window.__bench.rafCount`));
		const tAnim0 = performance.now();
		await sleep(1000);
		const rafAfter = Number(await ch.evalJs(`window.__bench.rafCount`));
		const animElapsed = (performance.now() - tAnim0) / 1000;
		const animationFps = round1((rafAfter - rafBefore) / animElapsed);

		await ch.evalJs(`window.__bench.setAnimating(false)`);
		await sleep(300);

		// B2: Scroll wheel latency (24 wheel events via CDP Input.dispatchMouseEvent + next-frame measurement)
		const wheelLatencies = [];
		for (let i = 0; i < 24; i++) {
			const syBefore = Number(await ch.evalJs(`window.scrollY`));
			const ts = performance.now();
			await ch.send("Input.dispatchMouseEvent", {
				type: "mouseWheel",
				x: 600,
				y: 360,
				deltaX: 0,
				deltaY: 45
			});
			await ch.evalAsync(`new Promise(resolve => {
				const start = performance.now();
				function check() {
					if (window.scrollY !== ${syBefore} || performance.now() - start >= 200) return resolve(window.scrollY);
					requestAnimationFrame(check);
				}
				requestAnimationFrame(check);
			})`, 5000);
			wheelLatencies.push(round1(performance.now() - ts));
			await sleep(16);
		}
		await sleep(60);

		wheelLatencies.sort((a, b) => a - b);
		const scrollWheelP50Ms = percentile(wheelLatencies, 0.5);
		const scrollWheelP95Ms = percentile(wheelLatencies, 0.95);
		const scrollMaxMs = wheelLatencies.length > 0 ? wheelLatencies[wheelLatencies.length - 1] : 0;

		// B3: Hover latency (20 pointer moves sweeping across distinct .hover-card targets)
		const hoverLatencies = [];
		for (let i = 0; i < 20; i++) {
			const col = i % 4;
			const row = Math.floor(i / 4) % 4;
			const x = 160 + col * 280;
			const y = 140 + row * 130;
			const ts = performance.now();
			await ch.send("Input.dispatchMouseEvent", {
				type: "mouseMoved",
				x,
				y
			});
			await ch.evalAsync(`new Promise(r => requestAnimationFrame(() => r(true)))`, 5000);
			hoverLatencies.push(round1(performance.now() - ts));
			await sleep(16);
		}
		hoverLatencies.sort((a, b) => a - b);
		const hoverP50Ms = percentile(hoverLatencies, 0.5);
		const hoverP95Ms = percentile(hoverLatencies, 0.95);
		const hoverMaxMs = hoverLatencies.length > 0 ? hoverLatencies[hoverLatencies.length - 1] : 0;
		const jankFrames =
			wheelLatencies.filter(ms => ms > 32).length +
			hoverLatencies.filter(ms => ms > 32).length;

		const scrollY = Math.round(Number(await ch.evalJs(`window.scrollY`)));
		const peakRssMb = ch.peakRssMb;

		return {
			elements: elementCount,
			animationFps,
			scrollWheelP50Ms,
			scrollWheelP95Ms,
			scrollMaxMs,
			hoverP50Ms,
			hoverP95Ms,
			hoverMaxMs,
			jankFrames,
			scrollY,
			peakRssMb,
			processCount: ch.processCount
		};
	} finally {
		await ch.close();
	}
}

async function runChromeFixtureC(baseUrl, chromeBin) {
	log("Running Chrome Fixture C (Hot DOM Bridges microbench via CDP)...");
	const url = `${baseUrl}/dom-bridges`;
	const ch = await spawnChrome(chromeBin, "dom-bridges", 800, 600, 1.0);
	try {
		const load = await ch.navigate(url);
		if (load.errors > 0) throw new Error(`Chrome Fixture C had ${load.errors} JS errors: ${load.jsErrors.join("; ")}`);

		const raw = await ch.evalJs(`window.__runDomBench()`, 60000);
		const data = JSON.parse(raw);
		return {
			styleTransform: data.styleTransform,
			classList: data.classList,
			getBoundingClientRect: data.getBoundingClientRect,
			textContent: data.textContent
		};
	} finally {
		await ch.close();
	}
}

async function runChromeFixtureD(baseUrl, chromeBin) {
	log("Running Chrome Fixture D (Cross-Site Multi-Nav RSS: 3 distinct pages with images & scroll containers)...");
	const urls = [`${baseUrl}/site-a`, `${baseUrl}/site-b`, `${baseUrl}/site-c`];
	const ch = await spawnChrome(chromeBin, "cross-site", 1240, 736, 2.0);
	try {
		const rssPerNavMb = [];
		for (const u of urls) {
			const r = await ch.navigate(u);
			if (r.errors > 0) throw new Error(`Chrome Fixture D nav ${u} had ${r.errors} JS errors: ${r.jsErrors.join("; ")}`);
			await sleep(120);
			for (let i = 0; i < 6; i++) {
				await ch.send("Input.dispatchMouseEvent", { type: "mouseWheel", x: 700, y: 360, deltaX: 0, deltaY: 60 });
				await sleep(16);
			}
			await sleep(40);
			rssPerNavMb.push(ch.sampleRssMb());
		}
		await sleep(600);
		const settledRssMb = ch.sampleRssMb();
		const peakRssMb = ch.peakRssMb;
		return {
			navigations: urls.length,
			rssPerNavMb,
			settledRssMb,
			peakRssMb,
			growthMb: round1(settledRssMb - rssPerNavMb[0]),
			processCount: ch.processCount
		};
	} finally {
		await ch.close();
	}
}

// ---- Terminal Table Formatter ----

function formatNum(n) {
	return n.toLocaleString("en-US");
}

function formatRatio(helderVal, chromeVal, mode) {
	if (!Number.isFinite(helderVal) || !Number.isFinite(chromeVal) || helderVal <= 0 || chromeVal <= 0) {
		return "n/a";
	}
	if (mode === "lower-time") {
		const r = chromeVal / helderVal;
		if (Math.abs(r - 1) < 0.03) return "~1.00x";
		return r >= 1 ? `${r.toFixed(2)}x faster` : `${(1 / r).toFixed(2)}x slower`;
	}
	if (mode === "lower-mem") {
		const r = chromeVal / helderVal;
		if (Math.abs(r - 1) < 0.03) return "~1.00x";
		return r >= 1 ? `${r.toFixed(2)}x less` : `${(1 / r).toFixed(2)}x more`;
	}
	// higher is better (fps, ops/s)
	const r = helderVal / chromeVal;
	if (Math.abs(r - 1) < 0.03) return "~1.00x";
	return r >= 1 ? `${r.toFixed(2)}x faster` : `${(1 / r).toFixed(2)}x slower`;
}

function printTable(result, title = "Helder Browser Benchmark Suite") {
	const { heavy, interaction, domBridges, crossSiteRss } = result.fixtures;
	const rows = [
		["Fixture A — Heavy Page Load", `${formatNum(heavy.elements)} elements`, ""],
		["  Cold load", `${heavy.coldLoadMs} ms`, "first nav on fresh process"],
		["  Warm load (median of 3)", `${heavy.warmLoadMs} ms`, `[${heavy.warmLoadsMs.join(", ")}] ms`],
		["  Peak RSS", `${heavy.peakRssMb} MB`, `cold=${heavy.rssColdMb} MB`],
		["  RSS after 3 navigations", `${heavy.rssAfter3NavsMb} MB`, `delta=${round1(heavy.rssAfter3NavsMb - heavy.rssColdMb)} MB`],
		["", "", ""],
		["Fixture B — Compositor & Interaction", `${formatNum(interaction.elements)} elements`, ""],
		["  Animation FPS (transform+opacity)", `${interaction.animationFps} fps`, "continuous CSS transitions"],
		["  Scroll wheel latency (p50 / p95 / max)", `${interaction.scrollWheelP50Ms} / ${interaction.scrollWheelP95Ms} / ${interaction.scrollMaxMs} ms`, `scrollY=${interaction.scrollY}px`],
		["  Hover latency (p50 / p95 / max)", `${interaction.hoverP50Ms} / ${interaction.hoverP95Ms} / ${interaction.hoverMaxMs} ms`, `jank(>32ms)=${interaction.jankFrames}`],
		["  Peak RSS", `${interaction.peakRssMb} MB`, ""],
		["", "", ""],
		["Fixture C — Hot DOM Bridges", "ops/sec", "ns/op"],
		["  el.style.transform = ...", `${formatNum(domBridges.styleTransform.opsPerSec)} ops/s`, `${formatNum(domBridges.styleTransform.nsPerOp)} ns/op`],
		["  el.classList.contains/toggle", `${formatNum(domBridges.classList.opsPerSec)} ops/s`, `${formatNum(domBridges.classList.nsPerOp)} ns/op`],
		["  el.getBoundingClientRect()", `${formatNum(domBridges.getBoundingClientRect.opsPerSec)} ops/s`, `${formatNum(domBridges.getBoundingClientRect.nsPerOp)} ns/op`],
		["  el.textContent = ...", `${formatNum(domBridges.textContent.opsPerSec)} ops/s`, `${formatNum(domBridges.textContent.nsPerOp)} ns/op`],
	];
	if (crossSiteRss) {
		rows.push(
			["", "", ""],
			["Fixture D — Cross-Site Multi-Nav RSS", `${crossSiteRss.navigations} distinct sites`, "images + scroll containers"],
			["  Peak RSS", `${crossSiteRss.peakRssMb} MB`, `per-nav=[${crossSiteRss.rssPerNavMb.join(", ")}] MB`],
			["  Settled RSS (post-nav idle)", `${crossSiteRss.settledRssMb} MB`, `growth=${crossSiteRss.growthMb} MB`]
		);
	}

	const w0 = Math.max(38, ...rows.map(r => r[0].length));
	const w1 = Math.max(22, ...rows.map(r => r[1].length));
	const w2 = Math.max(26, ...rows.map(r => r[2].length));
	const sep = `${"-".repeat(w0 + 2)}+${"-".repeat(w1 + 2)}+${"-".repeat(w2 + 2)}`;

	console.log("");
	console.log(`${title}  (commit=${result.commit}, ${result.platform}, node ${result.node})`);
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

function printComparisonTable(result) {
	const h = result.helder.fixtures;
	const c = result.chrome.fixtures;
	const rows = [
		["Fixture A — Heavy Page Load", `${formatNum(h.heavy.elements)} els`, `${formatNum(c.heavy.elements)} els`, ""],
		["  Cold load", `${h.heavy.coldLoadMs} ms`, `${c.heavy.coldLoadMs} ms`, formatRatio(h.heavy.coldLoadMs, c.heavy.coldLoadMs, "lower-time")],
		["  Warm load (median of 3)", `${h.heavy.warmLoadMs} ms`, `${c.heavy.warmLoadMs} ms`, formatRatio(h.heavy.warmLoadMs, c.heavy.warmLoadMs, "lower-time")],
		["  Peak RSS", `${h.heavy.peakRssMb} MB`, `${c.heavy.peakRssMb} MB`, formatRatio(h.heavy.peakRssMb, c.heavy.peakRssMb, "lower-mem")],
		["  RSS after 3 navigations", `${h.heavy.rssAfter3NavsMb} MB`, `${c.heavy.rssAfter3NavsMb} MB`, formatRatio(h.heavy.rssAfter3NavsMb, c.heavy.rssAfter3NavsMb, "lower-mem")],
		["", "", "", ""],
		["Fixture B — Compositor & Interaction", `${formatNum(h.interaction.elements)} els`, `${formatNum(c.interaction.elements)} els`, ""],
		["  Animation FPS (transform+opacity)", `${h.interaction.animationFps} fps`, `${c.interaction.animationFps} fps`, formatRatio(h.interaction.animationFps, c.interaction.animationFps, "higher")],
		["  Scroll wheel latency (p50)", `${h.interaction.scrollWheelP50Ms} ms`, `${c.interaction.scrollWheelP50Ms} ms`, formatRatio(h.interaction.scrollWheelP50Ms, c.interaction.scrollWheelP50Ms, "lower-time")],
		["  Scroll wheel latency (p95 / max)", `${h.interaction.scrollWheelP95Ms} / ${h.interaction.scrollMaxMs} ms`, `${c.interaction.scrollWheelP95Ms} / ${c.interaction.scrollMaxMs} ms`, formatRatio(h.interaction.scrollWheelP95Ms, c.interaction.scrollWheelP95Ms, "lower-time")],
		["  Hover latency (p50)", `${h.interaction.hoverP50Ms} ms`, `${c.interaction.hoverP50Ms} ms`, formatRatio(h.interaction.hoverP50Ms, c.interaction.hoverP50Ms, "lower-time")],
		["  Hover latency (p95 / max)", `${h.interaction.hoverP95Ms} / ${h.interaction.hoverMaxMs} ms`, `${c.interaction.hoverP95Ms} / ${c.interaction.hoverMaxMs} ms`, formatRatio(h.interaction.hoverP95Ms, c.interaction.hoverP95Ms, "lower-time")],
		["  Jank frames (>32ms)", `${h.interaction.jankFrames}`, `${c.interaction.jankFrames}`, ""],
		["  Peak RSS", `${h.interaction.peakRssMb} MB`, `${c.interaction.peakRssMb} MB`, formatRatio(h.interaction.peakRssMb, c.interaction.peakRssMb, "lower-mem")],
		["", "", "", ""],
		["Fixture C — Hot DOM Bridges", "ops/sec", "ops/sec", ""],
		["  el.style.transform = ...", `${formatNum(h.domBridges.styleTransform.opsPerSec)} ops/s`, `${formatNum(c.domBridges.styleTransform.opsPerSec)} ops/s`, formatRatio(h.domBridges.styleTransform.opsPerSec, c.domBridges.styleTransform.opsPerSec, "higher")],
		["  el.classList.contains/toggle", `${formatNum(h.domBridges.classList.opsPerSec)} ops/s`, `${formatNum(c.domBridges.classList.opsPerSec)} ops/s`, formatRatio(h.domBridges.classList.opsPerSec, c.domBridges.classList.opsPerSec, "higher")],
		["  el.getBoundingClientRect()", `${formatNum(h.domBridges.getBoundingClientRect.opsPerSec)} ops/s`, `${formatNum(c.domBridges.getBoundingClientRect.opsPerSec)} ops/s`, formatRatio(h.domBridges.getBoundingClientRect.opsPerSec, c.domBridges.getBoundingClientRect.opsPerSec, "higher")],
		["  el.textContent = ...", `${formatNum(h.domBridges.textContent.opsPerSec)} ops/s`, `${formatNum(c.domBridges.textContent.opsPerSec)} ops/s`, formatRatio(h.domBridges.textContent.opsPerSec, c.domBridges.textContent.opsPerSec, "higher")],
	];
	if (h.crossSiteRss && c.crossSiteRss) {
		rows.push(
			["", "", "", ""],
			["Fixture D — Cross-Site Multi-Nav RSS", `${h.crossSiteRss.navigations} sites`, `${c.crossSiteRss.navigations} sites`, ""],
			["  Peak RSS", `${h.crossSiteRss.peakRssMb} MB`, `${c.crossSiteRss.peakRssMb} MB`, formatRatio(h.crossSiteRss.peakRssMb, c.crossSiteRss.peakRssMb, "lower-mem")],
			["  Settled RSS (post-nav idle)", `${h.crossSiteRss.settledRssMb} MB`, `${c.crossSiteRss.settledRssMb} MB`, formatRatio(h.crossSiteRss.settledRssMb, c.crossSiteRss.settledRssMb, "lower-mem")]
		);
	}

	const w0 = Math.max(38, ...rows.map(r => r[0].length));
	const w1 = Math.max(18, ...rows.map(r => r[1].length));
	const w2 = Math.max(18, ...rows.map(r => r[2].length));
	const w3 = Math.max(16, ...rows.map(r => r[3].length));
	const sep = `${"-".repeat(w0 + 2)}+${"-".repeat(w1 + 2)}+${"-".repeat(w2 + 2)}+${"-".repeat(w3 + 2)}`;

	console.log("");
	console.log(`Helder vs Chrome Benchmark  (commit=${result.commit}, ${result.platform}, ${result.chrome.version})`);
	console.log(sep);
	console.log(` ${"Metric".padEnd(w0)} | ${"Helder".padEnd(w1)} | ${"Chrome".padEnd(w2)} | ${"Helder vs Chrome".padEnd(w3)}`);
	console.log(sep);
	for (const [c0, c1, c2, c3] of rows) {
		if (c0 === "" && c1 === "" && c2 === "" && c3 === "") {
			console.log(sep);
			continue;
		}
		console.log(` ${c0.padEnd(w0)} | ${c1.padEnd(w1)} | ${c2.padEnd(w2)} | ${c3.padEnd(w3)}`);
	}
	console.log(sep);
	console.log(`RSS note: Helder = content process; Chrome = full process tree (browser + GPU + renderer + utility, ~${c.heavy.processCount} procs).`);
}

// ---- Main ----

try {
	const chromeBin = (VS_CHROME || CHROME_ONLY) ? findChromeBinary() : null;
	if (!CHROME_ONLY) ensureProbeBuilt();
	const baseUrl = await startServer();

	if (VS_CHROME && !CHROME_ONLY) {
		const hHeavy = await runFixtureA(baseUrl);
		const hInteraction = await runFixtureB(baseUrl);
		const hDomBridges = await runFixtureC(baseUrl);
		const hCrossSiteRss = await runFixtureD(baseUrl);

		const cHeavy = await runChromeFixtureA(baseUrl, chromeBin);
		const cInteraction = await runChromeFixtureB(baseUrl, chromeBin);
		const cDomBridges = await runChromeFixtureC(baseUrl, chromeBin);
		const cCrossSiteRss = await runChromeFixtureD(baseUrl, chromeBin);

		const chromeVersion = cHeavy.chromeVersion || "Chrome";
		delete cHeavy.chromeVersion;

		const result = {
			timestamp: new Date().toISOString(),
			commit: gitShortSha(),
			platform: `${process.platform}-${process.arch}`,
			node: process.version,
			helder: {
				rssScope: "content-process",
				fixtures: {
					heavy: hHeavy,
					interaction: hInteraction,
					domBridges: hDomBridges,
					crossSiteRss: hCrossSiteRss
				}
			},
			chrome: {
				binary: chromeBin,
				version: chromeVersion,
				rssScope: "process-tree (browser + gpu + renderer + utility)",
				fixtures: {
					heavy: cHeavy,
					interaction: cInteraction,
					domBridges: cDomBridges,
					crossSiteRss: cCrossSiteRss
				}
			}
		};

		if (JSON_OUT) {
			console.log(JSON.stringify(result, null, 2));
		} else {
			printComparisonTable(result);
		}
	} else if (CHROME_ONLY) {
		const cHeavy = await runChromeFixtureA(baseUrl, chromeBin);
		const cInteraction = await runChromeFixtureB(baseUrl, chromeBin);
		const cDomBridges = await runChromeFixtureC(baseUrl, chromeBin);
		const cCrossSiteRss = await runChromeFixtureD(baseUrl, chromeBin);

		const chromeVersion = cHeavy.chromeVersion || "Chrome";
		delete cHeavy.chromeVersion;

		const result = {
			timestamp: new Date().toISOString(),
			commit: gitShortSha(),
			platform: `${process.platform}-${process.arch}`,
			node: process.version,
			chrome: {
				binary: chromeBin,
				version: chromeVersion,
				rssScope: "process-tree (browser + gpu + renderer + utility)",
				fixtures: {
					heavy: cHeavy,
					interaction: cInteraction,
					domBridges: cDomBridges,
					crossSiteRss: cCrossSiteRss
				}
			}
		};

		if (JSON_OUT) {
			console.log(JSON.stringify(result, null, 2));
		} else {
			printTable({
				...result,
				fixtures: result.chrome.fixtures
			}, `Chrome Benchmark Suite (${chromeVersion})`);
			console.log(`RSS note: Chrome = full process tree (browser + GPU + renderer + utility, ~${cHeavy.processCount} procs).`);
		}
	} else {
		const heavy = await runFixtureA(baseUrl);
		const interaction = await runFixtureB(baseUrl);
		const domBridges = await runFixtureC(baseUrl);
		const crossSiteRss = await runFixtureD(baseUrl);

		const result = {
			timestamp: new Date().toISOString(),
			commit: gitShortSha(),
			platform: `${process.platform}-${process.arch}`,
			node: process.version,
			fixtures: {
				heavy,
				interaction,
				domBridges,
				crossSiteRss
			}
		};

		if (JSON_OUT) {
			console.log(JSON.stringify(result, null, 2));
		} else {
			printTable(result);
		}
	}
} catch (err) {
	console.error(`BENCH ERROR: ${err?.stack || err}`);
	process.exitCode = 1;
} finally {
	cleanup();
}
