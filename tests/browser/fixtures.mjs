// Deterministic offline fixtures & PNG helpers for tests/browser/run.mjs
// Covers:
//   - Chrome smoke fixtures (/home, /second)
//   - Interaction & pacing stress fixture (/stress)
//   - 5 Phase 2 Golden-Site Regression Gate layouts:
//       1. /golden/marketing — Marketing / Landing Page (@keyframes, @container + cqw, clip-path, SVG, sticky header)
//       2. /golden/spa       — Interactive SPA (JS hydration, :has(), rapid DocumentFragment/transform/classList)
//       3. /golden/docs      — Docs / Wikipedia-style Dense Page (300+ els, sticky TOC, data table, code blocks)
//       4. /golden/media     — Media & Card Grid (mask-image, <video poster> 300x150 & aspect-ratio, CSS Grid cards)
//       5. /golden/forms     — Form-Heavy App (<form>, inputs, select, checkboxes, radios, labels, submit handler)

import zlib from "node:zlib";

// ---- Deterministic PNG generator & decoder (zero external deps) ----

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

export function makePng(width, height, pixelFn) {
	const stride = width * 4 + 1;
	const raw = Buffer.alloc(stride * height);
	for (let y = 0; y < height; y++) {
		const rowOff = y * stride;
		raw[rowOff] = 0; // filter: None
		for (let x = 0; x < width; x++) {
			const off = rowOff + 1 + x * 4;
			const [r, g, b, a = 255] = pixelFn(x, y, width, height);
			raw[off] = r & 255;
			raw[off + 1] = g & 255;
			raw[off + 2] = b & 255;
			raw[off + 3] = a & 255;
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

function paethPredictor(a, b, c) {
	const p = a + b - c;
	const pa = Math.abs(p - a);
	const pb = Math.abs(p - b);
	const pc = Math.abs(p - c);
	if (pa <= pb && pa <= pc) return a;
	if (pb <= pc) return b;
	return c;
}

export function decodePngRgba(buf) {
	if (buf.length < 24 || buf[0] !== 137 || buf[1] !== 80 || buf[2] !== 78 || buf[3] !== 71) {
		throw new Error("Invalid PNG header");
	}
	let pos = 8;
	let width = 0;
	let height = 0;
	let bitDepth = 0;
	let colorType = 0;
	const idatParts = [];
	while (pos + 8 <= buf.length) {
		const len = buf.readUInt32BE(pos);
		const type = buf.subarray(pos + 4, pos + 8).toString("ascii");
		const data = buf.subarray(pos + 8, pos + 8 + len);
		pos += 12 + len;
		if (type === "IHDR") {
			width = data.readUInt32BE(0);
			height = data.readUInt32BE(4);
			bitDepth = data[8];
			colorType = data[9];
		} else if (type === "IDAT") {
			idatParts.push(data);
		} else if (type === "IEND") {
			break;
		}
	}
	if (bitDepth !== 8 || (colorType !== 2 && colorType !== 6)) {
		throw new Error(`Unsupported PNG format (bitDepth=${bitDepth}, colorType=${colorType})`);
	}
	const bpp = colorType === 6 ? 4 : 3;
	const raw = zlib.inflateSync(Buffer.concat(idatParts));
	const stride = width * bpp;
	const recon = new Uint8Array(height * stride);
	for (let y = 0; y < height; y++) {
		const filter = raw[y * (stride + 1)];
		const srcRow = y * (stride + 1) + 1;
		const dstRow = y * stride;
		const prevRow = (y - 1) * stride;
		for (let i = 0; i < stride; i++) {
			const x = raw[srcRow + i];
			const a = i >= bpp ? recon[dstRow + i - bpp] : 0;
			const b = y > 0 ? recon[prevRow + i] : 0;
			const c = (y > 0 && i >= bpp) ? recon[prevRow + i - bpp] : 0;
			let v = x;
			if (filter === 1) v = (x + a) & 255;
			else if (filter === 2) v = (x + b) & 255;
			else if (filter === 3) v = (x + ((a + b) >> 1)) & 255;
			else if (filter === 4) v = (x + paethPredictor(a, b, c)) & 255;
			recon[dstRow + i] = v;
		}
	}
	const rgba = new Uint8Array(width * height * 4);
	if (bpp === 4) {
		rgba.set(recon);
	} else {
		for (let i = 0, j = 0; i < recon.length; i += 3, j += 4) {
			rgba[j] = recon[i];
			rgba[j + 1] = recon[i + 1];
			rgba[j + 2] = recon[i + 2];
			rgba[j + 3] = 255;
		}
	}
	return { width, height, rgba };
}

export function sampleCssPixel(img, cssX, cssY, scale = 2.0) {
	const px = Math.max(0, Math.min(img.width - 1, Math.round(cssX * scale)));
	const py = Math.max(0, Math.min(img.height - 1, Math.round(cssY * scale)));
	const idx = (py * img.width + px) * 4;
	return [img.rgba[idx], img.rgba[idx + 1], img.rgba[idx + 2], img.rgba[idx + 3]];
}

export function rgbClose(actual, expected, tol = 18) {
	return (
		Math.abs(actual[0] - expected[0]) <= tol &&
		Math.abs(actual[1] - expected[1]) <= tol &&
		Math.abs(actual[2] - expected[2]) <= tol
	);
}

// ---- Existing Chrome Smoke & Stress Fixtures ----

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

// ---- Golden Site 1: Marketing / Landing Page ----

function buildMarketingHtml() {
	const features = [];
	for (let i = 0; i < 12; i++) {
		features.push(
			`<div class="feature-band"><h3>Capability ${i + 1}</h3>` +
			`<p>Deterministic offline marketing section ${i + 1} validating sticky positioning and scroll stability.</p></div>`
		);
	}
	return `<!doctype html>
<html>
<head>
  <meta charset="utf-8">
  <title>Golden 1 — Marketing</title>
  <style>
    * { box-sizing: border-box; }
    body { margin: 0; font-family: system-ui, sans-serif; background: #f8fafc; color: #0f172a; }
    #sticky-hdr {
      position: sticky; top: 0; z-index: 20; height: 56px;
      display: flex; align-items: center; justify-content: space-between;
      padding: 0 28px; background: #102a43; color: #ffffff;
    }
    .nav-links { display: flex; gap: 20px; align-items: center; font-size: 14px; }
    .nav-links a { color: #d9e2ec; text-decoration: none; }
    @keyframes heroFadeIn {
      from { opacity: 0; transform: translateY(10px); }
      to { opacity: 1; transform: translateY(0); }
    }
    #hero-box {
      padding: 44px 32px; background: #e0f2fe; border-bottom: 1px solid #bae6fd;
      animation: heroFadeIn 160ms linear forwards;
    }
    .hero-inner { max-width: 1080px; margin: 0 auto; }
    .hero-icons { display: flex; gap: 16px; margin-top: 16px; }
    #clipped-cta {
      margin-top: 20px; width: 420px; height: 64px;
      background: #0969da; color: #ffffff;
      display: flex; align-items: center; padding: 0 24px; font-weight: 700;
      clip-path: polygon(0 0, 100% 0, 92% 100%, 0 100%);
    }
    #cq-shell {
      container-type: inline-size; container-name: showcase;
      max-width: 1080px; margin: 28px auto; padding: 0 24px;
    }
    #cq-badge {
      width: 20cqw; height: 28px; background: #0ea5e9; color: #ffffff;
      border-radius: 6px; margin-bottom: 16px; padding: 4px 10px; font-size: 13px;
    }
    .pricing-grid { display: grid; grid-template-columns: 1fr; gap: 18px; }
    @container showcase (min-width: 720px) {
      .pricing-grid { grid-template-columns: repeat(3, 1fr); }
    }
    .tier-card {
      background: #ffffff; border: 1px solid #cbd5e1; border-radius: 10px; padding: 20px;
    }
    .features { max-width: 1080px; margin: 24px auto; padding: 0 24px; }
    .feature-band {
      background: #ffffff; border: 1px solid #e2e8f0; border-radius: 8px;
      padding: 20px; margin-bottom: 14px; min-height: 110px;
    }
    #site-footer {
      background: #102a43; color: #cbd5e1; padding: 28px 32px; text-align: center; font-size: 13px;
    }
  </style>
</head>
<body>
  <header id="sticky-hdr">
    <div style="font-weight:700">Helder Cloud</div>
    <nav class="nav-links">
      <a href="#features">Features</a>
      <a href="#pricing">Pricing</a>
      <a href="#docs">Docs</a>
    </nav>
  </header>
  <section id="hero-box">
    <div class="hero-inner">
      <h1>Build faster with one engine</h1>
      <p>Deterministic layout, compositor-accelerated animations, and native SVG rendering.</p>
      <div class="hero-icons">
        <svg id="svg-icon-0" width="24" height="24" viewBox="0 0 24 24"><circle cx="12" cy="12" r="10" fill="#0969da"/></svg>
        <svg id="svg-icon-1" width="24" height="24" viewBox="0 0 24 24"><rect x="3" y="3" width="18" height="18" rx="4" fill="#1a7f37"/></svg>
        <svg id="svg-icon-2" width="24" height="24" viewBox="0 0 24 24"><polygon points="12,2 22,20 2,20" fill="#8250df"/></svg>
      </div>
      <div id="clipped-cta">Start Shipping Now</div>
    </div>
  </section>
  <section id="cq-shell">
    <div id="cq-badge">20cqw responsive pill</div>
    <div class="pricing-grid">
      <article class="tier-card" id="tier-0"><h3>Starter</h3><p>Core engine and CLI.</p></article>
      <article class="tier-card" id="tier-1"><h3>Team</h3><p>Parallel CI &amp; snapshots.</p></article>
      <article class="tier-card" id="tier-2"><h3>Enterprise</h3><p>Dedicated support.</p></article>
    </div>
  </section>
  <section class="features" id="features">${features.join("")}</section>
  <footer id="site-footer">Helder Marketing Golden Fixture</footer>
  <script>
    window.__heroAnim = { ended: false, name: "" };
    document.getElementById("hero-box").addEventListener("animationend", function(ev) {
      window.__heroAnim.ended = true;
      window.__heroAnim.name = ev.animationName || "";
    });
  </script>
</body>
</html>`;
}

// ---- Golden Site 2: Interactive SPA ----

function buildSpaHtml() {
	return `<!doctype html>
<html>
<head>
  <meta charset="utf-8">
  <title>Golden 2 — Interactive SPA</title>
  <style>
    * { box-sizing: border-box; }
    body { margin: 0; font-family: system-ui, sans-serif; background: #f6f8fa; color: #1f2328; }
    #spa-bar {
      position: sticky; top: 0; z-index: 10; height: 52px;
      background: #24292f; color: #ffffff; padding: 0 24px;
      display: flex; align-items: center; justify-content: space-between;
    }
    #spa-main { max-width: 1040px; margin: 20px auto; padding: 0 20px; }
    .panel {
      background: #ffffff; border: 2px solid #d0d7de; border-radius: 10px; padding: 16px; margin-bottom: 16px;
    }
    .panel:has(.alert.visible) { border-color: #cf222e; }
    .alert { display: none; color: #cf222e; font-weight: 600; font-size: 13px; }
    .alert.visible { display: block; }
    #spa-list { display: flex; flex-direction: column; gap: 10px; }
    .row {
      background: #ffffff; border: 1px solid #d0d7de; border-left: 4px solid #d0d7de;
      border-radius: 8px; padding: 12px 16px;
      display: flex; align-items: center; justify-content: space-between;
    }
    .row:has(.status.active) { border-left-color: #1a7f37; background: #dafbe1; }
    .row.highlighted { box-shadow: 0 1px 3px rgba(0,0,0,0.08); }
    .status { font-size: 12px; font-weight: 600; padding: 2px 8px; border-radius: 999px; background: #eaeef2; }
    .status.active { background: #1a7f37; color: #ffffff; }
    #mover {
      width: 24px; height: 24px; background: #0969da; border-radius: 6px;
      will-change: transform;
    }
  </style>
</head>
<body>
  <header id="spa-bar">
    <strong>Helder SPA</strong>
    <div style="display:flex;align-items:center;gap:12px">
      <span id="spa-count">0 items</span>
      <div id="mover"></div>
    </div>
  </header>
  <main id="spa-main">
    <section class="panel" id="alert-panel">
      <div class="alert" id="spa-alert">Live update active</div>
      <p style="margin:0;font-size:13px">Client-hydrated feed exercising :has(), DocumentFragment, el.style.transform, and classList.</p>
    </section>
    <section id="spa-list"></section>
  </main>
  <script>
    window.__spa = { hydrated: false, inserted: 0, mutations: 0 };
    const list = document.getElementById("spa-list");
    const countEl = document.getElementById("spa-count");
    const mover = document.getElementById("mover");

    function appendBatch(start, count) {
      const frag = document.createDocumentFragment();
      for (let i = 0; i < count; i++) {
        const idx = start + i;
        const row = document.createElement("article");
        row.className = "row";
        row.id = "row-" + idx;
        const title = document.createElement("span");
        title.className = "row-title";
        title.textContent = "Work item #" + idx + " — incremental state sync";
        const badge = document.createElement("span");
        badge.className = (idx % 3 === 0) ? "status active" : "status";
        badge.textContent = (idx % 3 === 0) ? "active" : "queued";
        row.appendChild(title);
        row.appendChild(badge);
        frag.appendChild(row);
      }
      list.appendChild(frag);
      window.__spa.inserted += count;
      countEl.textContent = window.__spa.inserted + " items";
    }

    appendBatch(0, 120);
    document.getElementById("spa-alert").classList.add("visible");
    window.__spa.hydrated = true;

    window.__spaMutateBurst = function() {
      appendBatch(window.__spa.inserted, 20);
      for (let i = 0; i < 30; i++) {
        const row = document.getElementById("row-" + i);
        if (row) {
          row.classList.toggle("highlighted");
          const t = row.querySelector(".row-title");
          if (t) t.textContent = "Work item #" + i + " — updated #" + window.__spa.mutations;
        }
        mover.style.transform = "translateX(" + ((i * 3) % 40) + "px)";
        window.__spa.mutations++;
      }
      return window.__spa.inserted;
    };
  </script>
</body>
</html>`;
}

// ---- Golden Site 3: Docs / Wikipedia-style Dense Page ----

function buildDocsHtml() {
	const toc = [];
	const sections = [];
	for (let i = 0; i < 20; i++) {
		toc.push(`<li><a href="#sec-${i}">${i + 1}. Subsystem ${i + 1}</a></li>`);
		sections.push(
			`<section class="doc-sec" id="sec-${i}">` +
			`<h2>${i + 1}. Engine Subsystem ${i + 1}</h2>` +
			`<p>Detailed architectural documentation paragraph A for subsystem ${i + 1}. Covers deterministic layout passes, block/inline formatting contexts, and paint-order stability across viewports.</p>` +
			`<p>Detailed architectural documentation paragraph B for subsystem ${i + 1}. Includes <code>inline_symbol_${i}</code> references, cross-links, and structured invariants.</p>` +
			`<pre class="code-block" id="code-${i}"><code>function stage_${i}(node, ctx) {\n  return ctx.measure(node) + ${i * 4};\n}</code></pre>` +
			`<ul><li>Invariant ${i}.1: bounded allocation</li><li>Invariant ${i}.2: zero layout drift</li><li>Invariant ${i}.3: deterministic order</li></ul>` +
			`</section>`
		);
	}
	const tableRows = [];
	for (let r = 0; r < 12; r++) {
		tableRows.push(
			`<tr id="trow-${r}">` +
			`<td class="col-0">Pass ${r + 1}</td>` +
			`<td class="col-1">O(n)</td>` +
			`<td class="col-2">${(r + 1) * 12} KB</td>` +
			`<td class="col-3">Verified</td>` +
			`</tr>`
		);
	}
	return `<!doctype html>
<html>
<head>
  <meta charset="utf-8">
  <title>Golden 3 — Dense Docs</title>
  <style>
    * { box-sizing: border-box; }
    body { margin: 0; font-family: system-ui, sans-serif; background: #ffffff; color: #1f2328; line-height: 1.55; }
    .doc-shell {
      max-width: 1180px; margin: 0 auto; padding: 20px 24px;
      display: grid; grid-template-columns: 240px 1fr; gap: 28px; align-items: start;
    }
    #doc-toc {
      position: sticky; top: 16px;
      background: #f6f8fa; border: 1px solid #d0d7de; border-radius: 8px; padding: 14px 16px;
    }
    #doc-toc h3 { margin: 0 0 10px; font-size: 13px; text-transform: uppercase; color: #57606a; }
    #doc-toc ul { list-style: none; margin: 0; padding: 0; font-size: 13px; }
    #doc-toc li { padding: 4px 0; }
    #doc-toc a { color: #0969da; text-decoration: none; }
    #doc-content { min-width: 0; }
    #doc-content h1 { margin: 0 0 12px; font-size: 26px; border-bottom: 1px solid #d0d7de; padding-bottom: 8px; }
    #metrics-table { width: 100%; border-collapse: collapse; margin: 16px 0 24px; font-size: 13px; }
    #metrics-table th, #metrics-table td { border: 1px solid #d0d7de; padding: 8px 10px; text-align: left; }
    #metrics-table th { background: #f6f8fa; font-weight: 600; }
    .doc-sec { margin-bottom: 24px; }
    .doc-sec h2 { margin: 0 0 8px; font-size: 18px; }
    .code-block {
      background: #f6f8fa; border: 1px solid #d0d7de; border-radius: 6px;
      padding: 12px 14px; font-family: monospace; font-size: 12px; overflow-x: auto;
    }
  </style>
</head>
<body>
  <div class="doc-shell">
    <aside id="doc-toc">
      <h3>Contents</h3>
      <ul>${toc.join("")}</ul>
    </aside>
    <article id="doc-content">
      <h1>Helder Engine Architecture Reference</h1>
      <p>Comprehensive offline reference page with 300+ elements, sticky navigation sidebar, structured data table, and code listings.</p>
      <table id="metrics-table">
        <thead>
          <tr><th>Stage</th><th>Complexity</th><th>Budget</th><th>Status</th></tr>
        </thead>
        <tbody>${tableRows.join("")}</tbody>
      </table>
      ${sections.join("")}
    </article>
  </div>
</body>
</html>`;
}

// ---- Golden Site 4: Media & Card Grid ----

function buildMediaHtml() {
	const cards = [];
	for (let i = 0; i < 24; i++) {
		cards.push(
			`<article class="mcard" id="mcard-${i}">` +
			`<div class="mcard-img-wrap">` +
			`<img src="/golden/assets/card-${i % 4}.png" width="256" height="160" alt="Card ${i}">` +
			`<div class="mask-fade"></div>` +
			`</div>` +
			`<div class="mcard-body"><h3>Media Asset #${i + 1}</h3><p>Card grid item with gradient mask overlay.</p></div>` +
			`</article>`
		);
	}
	return `<!doctype html>
<html>
<head>
  <meta charset="utf-8">
  <title>Golden 4 — Media &amp; Card Grid</title>
  <style>
    * { box-sizing: border-box; }
    body { margin: 0; font-family: system-ui, sans-serif; background: #0f172a; color: #f8fafc; }
    .media-wrap { max-width: 1120px; margin: 0 auto; padding: 24px; }
    .video-row { display: flex; gap: 24px; align-items: flex-start; margin-bottom: 24px; }
    #video-fallback { display: block; background: #1e293b; }
    #video-sized {
      display: block; width: 320px; aspect-ratio: 16 / 9; object-fit: cover;
      border-radius: 10px; background: #1e293b;
    }
    .mask-banner {
      height: 72px; margin-bottom: 24px; border-radius: 10px;
      background: linear-gradient(90deg, #0969da, #8250df);
      -webkit-mask-image: linear-gradient(to bottom, rgba(0,0,0,1) 45%, rgba(0,0,0,0.15) 100%);
      mask-image: linear-gradient(to bottom, rgba(0,0,0,1) 45%, rgba(0,0,0,0.15) 100%);
      padding: 18px 24px; font-weight: 700;
    }
    #media-grid { display: grid; grid-template-columns: repeat(3, 1fr); gap: 18px; }
    .mcard {
      background: #1e293b; border: 1px solid #334155; border-radius: 10px; overflow: hidden;
    }
    .mcard-img-wrap { position: relative; height: 150px; overflow: hidden; }
    .mcard-img-wrap img { display: block; width: 100%; height: 100%; object-fit: cover; }
    .mask-fade {
      position: absolute; inset: 0;
      background: #0f172a;
      -webkit-mask-image: linear-gradient(to top, rgba(0,0,0,0.85), rgba(0,0,0,0));
      mask-image: linear-gradient(to top, rgba(0,0,0,0.85), rgba(0,0,0,0));
    }
    .mcard-body { padding: 12px 14px; }
    .mcard-body h3 { margin: 0 0 4px; font-size: 14px; }
    .mcard-body p { margin: 0; font-size: 12px; color: #94a3b8; }
  </style>
</head>
<body>
  <main class="media-wrap">
    <section class="video-row">
      <video id="video-fallback"></video>
      <video id="video-sized" poster="/golden/assets/poster.png"></video>
    </section>
    <div class="mask-banner" id="mask-banner">Masked Gradient Showcase</div>
    <section id="media-grid">${cards.join("")}</section>
  </main>
</body>
</html>`;
}

// ---- Golden Site 5: Form-Heavy App ----

function buildFormsHtml() {
	return `<!doctype html>
<html>
<head>
  <meta charset="utf-8">
  <title>Golden 5 — Form-Heavy App</title>
  <style>
    * { box-sizing: border-box; }
    body { margin: 0; font-family: system-ui, sans-serif; background: #f6f8fa; color: #1f2328; }
    .form-shell { max-width: 720px; margin: 28px auto; padding: 24px 28px; background: #ffffff; border: 1px solid #d0d7de; border-radius: 12px; }
    h1 { margin: 0 0 18px; font-size: 22px; }
    .field { margin-bottom: 16px; display: flex; flex-direction: column; gap: 6px; }
    label { font-size: 13px; font-weight: 600; color: #1f2328; }
    input[type="text"], input[type="email"], select, textarea {
      width: 100%; padding: 8px 10px; font-size: 14px;
      border: 1px solid #d0d7de; border-radius: 6px; background: #ffffff; color: #1f2328;
    }
    textarea { min-height: 80px; }
    .inline-group { display: flex; gap: 20px; align-items: center; margin-bottom: 16px; }
    .inline-opt { display: inline-flex; align-items: center; gap: 6px; font-weight: 400; }
    #f-submit {
      display: inline-block; padding: 10px 22px; font-size: 14px; font-weight: 600;
      background: #0969da; color: #ffffff; border: none; border-radius: 6px; cursor: pointer;
    }
    #form-result {
      margin-top: 18px; padding: 12px; border-radius: 6px;
      background: #f6f8fa; border: 1px solid #d0d7de; font-family: monospace; font-size: 12px;
    }
  </style>
</head>
<body>
  <main class="form-shell">
    <h1>Workspace Settings</h1>
    <form id="app-form">
      <div class="field">
        <label for="f-name">Full Name</label>
        <input id="f-name" name="name" type="text" value="Ada Lovelace">
      </div>
      <div class="field">
        <label for="f-email">Email Address</label>
        <input id="f-email" name="email" type="email" value="ada@example.org">
      </div>
      <div class="field">
        <label for="f-role">Role</label>
        <select id="f-role" name="role">
          <option value="engineer" selected>Engineer</option>
          <option value="designer">Designer</option>
          <option value="pm">Product Manager</option>
        </select>
      </div>
      <div class="field">
        <label for="f-notes">Notes</label>
        <textarea id="f-notes" name="notes">Initial profile notes</textarea>
      </div>
      <div class="inline-group">
        <label class="inline-opt"><input id="f-agree" type="checkbox" checked> Accept terms</label>
        <label class="inline-opt"><input id="f-news" type="checkbox"> Release digest</label>
      </div>
      <div class="inline-group">
        <label class="inline-opt"><input id="f-plan-free" type="radio" name="plan" value="free" checked> Free</label>
        <label class="inline-opt"><input id="f-plan-pro" type="radio" name="plan" value="pro"> Pro</label>
      </div>
      <button id="f-submit" type="submit">Save Profile</button>
    </form>
    <pre id="form-result">pending</pre>
  </main>
  <script>
    window.__formSubmits = 0;
    const form = document.getElementById("app-form");
    const out = document.getElementById("form-result");
    form.addEventListener("submit", function(ev) {
      ev.preventDefault();
      window.__formSubmits++;
      const plan = document.getElementById("f-plan-pro").checked ? "pro" : "free";
      out.textContent = JSON.stringify({
        submits: window.__formSubmits,
        name: document.getElementById("f-name").value,
        email: document.getElementById("f-email").value,
        role: document.getElementById("f-role").value,
        notes: document.getElementById("f-notes").value,
        agree: document.getElementById("f-agree").checked,
        news: document.getElementById("f-news").checked,
        plan: plan
      });
    });
  </script>
</body>
</html>`;
}

// ---- Fixture Registry ----

export function createFixtureRoutes() {
	const htmlRoutes = new Map([
		["/", HOME_HTML],
		["/home", HOME_HTML],
		["/second", SECOND_HTML],
		["/stress", STRESS_HTML],
		["/golden/marketing", buildMarketingHtml()],
		["/golden/spa", buildSpaHtml()],
		["/golden/docs", buildDocsHtml()],
		["/golden/media", buildMediaHtml()],
		["/golden/forms", buildFormsHtml()],
		["/golden/frameset", `<html><head><title>Frameset Gate</title></head>
<frameset rows="70,*">
  <frameset cols="100,*">
    <frame name="corner" src="/golden/fs/corner.html" marginwidth="0" marginheight="0" scrolling="no">
    <frame name="top" src="/golden/fs/top.html" marginwidth="0" marginheight="0" scrolling="no">
  </frameset>
  <frame name="main" src="/golden/fs/a.html" marginwidth="0" marginheight="0">
  <noframes><p id="nf">No frames</p></noframes>
</frameset></html>`],
		["/golden/fs/corner.html", `<html><body style="background:#1e3a8a;color:#fff">Corner</body></html>`],
		["/golden/fs/top.html", `<html><body style="background:#111827"><a href="b.html" target="main" style="display:block;width:240px;height:70px;color:#fff">Load B</a></body></html>`],
		["/golden/fs/a.html", `<html><body style="background:#15803d;color:#fff">Frame A</body></html>`],
		["/golden/fs/b.html", `<html><body style="background:#b91c1c;color:#fff">Frame B</body></html>`],
		["/images", `<!doctype html><title>Images</title>
<link rel="icon" href="/dark.png" media="(prefers-color-scheme: dark)">
<link rel="icon" href="/light.png" media="(prefers-color-scheme: light)">
<body style="margin:0"><img src="/red.svg" width="100" height="40" style="display:block">`]
	]);

	// Known solid/patterned PNGs for deterministic pixel assertions
	// Poster PNG is solid vibrant orange-red RGB(220, 72, 40) so pixel check is unambiguous.
	const pngRoutes = new Map([
		["/golden/assets/poster.png", makePng(320, 180, () => [220, 72, 40, 255])],
		["/golden/assets/card-0.png", makePng(256, 160, (x, y) => [30 + (x & 31), 110 + (y & 31), 210, 255])],
		["/golden/assets/card-1.png", makePng(256, 160, (x, y) => [40 + (x & 31), 170 + (y & 31), 95, 255])],
		["/golden/assets/card-2.png", makePng(256, 160, (x, y) => [150 + (x & 31), 75 + (y & 31), 205, 255])],
		["/golden/assets/card-3.png", makePng(256, 160, (x, y) => [210, 140 + (x & 31), 45 + (y & 31), 255])]
	]);

	const svgRoutes = new Map([
		["/red.svg", `<svg xmlns="http://www.w3.org/2000/svg" width="100" height="40"><rect width="100" height="40" fill="#ff0000"/></svg>`]
	]);

	return { htmlRoutes, pngRoutes, svgRoutes };
}
