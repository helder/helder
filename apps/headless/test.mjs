#!/usr/bin/env node
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import crypto from "node:crypto";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

import {
	closeDefaultRenderer,
	FramedReader,
	frames,
	ImageResponse,
	launchCdp,
	pdf,
	png,
	render,
	Renderer,
	resolveBinary,
	tree,
	vnodeToHtml
} from "./index.mjs";

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);

const TMP = fs.mkdtempSync(path.join(os.tmpdir(), "helder-headless-test-"));
const MOCK_BIN = path.join(TMP, "mock-helder-headless.mjs");

// Mock binary speaking the exact persistent worker + CDP wire protocol.
const MOCK_WORKER_SRC = `#!/usr/bin/env node
import readline from "node:readline";

const PNG_SIG = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);
const args = process.argv.slice(2);

if (args[0] === "cdp") {
	let port = 9222;
	const idx = args.indexOf("--port");
	if (idx >= 0 && args[idx + 1] !== undefined) {
		const p = Number(args[idx + 1]);
		port = p === 0 ? 19222 + (process.pid % 1000) : p;
	}
	process.stdout.write(JSON.stringify({
		t: "ready",
		port,
		wsUrl: \`ws://127.0.0.1:\${port}/devtools/browser/mock\`,
		pageWsUrl: \`ws://127.0.0.1:\${port}/devtools/page/mock-1\`
	}) + "\\n");
	setInterval(() => {}, 60000);
} else if (args[0] === "--worker") {
	const startedAt = Date.now();
	let renders = 0;

	async function writeChunked(buf, tiny) {
		if (!tiny) {
			process.stdout.write(buf);
			return;
		}
		// Deliberately slice across awkward chunk boundaries (1, 3, 7 bytes).
		const sizes = [1, 3, 2, 7, 1, 5];
		let off = 0;
		let si = 0;
		while (off < buf.length) {
			const n = Math.min(sizes[si++ % sizes.length], buf.length - off);
			process.stdout.write(buf.subarray(off, off + n));
			off += n;
			await new Promise(r => setImmediate(r));
		}
	}

	const rl = readline.createInterface({ input: process.stdin, crlfDelay: Infinity });
	let chain = Promise.resolve();

	rl.on("line", line => {
		chain = chain.then(async () => {
			if (!line.trim()) return;
			const req = JSON.parse(line);
			const src = String(req.html || req.url || "");
			const tiny = src.includes("<!--CHUNKED-->");

			if (src.includes("<!--CRASH-->")) {
				process.stderr.write("Simulated worker crash\\n");
				process.exit(42);
			}

			const errMatch = src.match(/<!--ERROR:([^>]+)-->/);
			if (errMatch) {
				const hdr = JSON.stringify({ id: req.id, ok: false, bytes: 0, error: errMatch[1] }) + "\\n";
				await writeChunked(Buffer.from(hdr, "utf8"), tiny);
				return;
			}

			if (src.includes("<!--SLOW-->")) {
				await new Promise(r => setTimeout(r, 35));
			}

			if (req.op === "png") {
				renders++;
				const w = (req.width || 1200) * (req.scale || 1);
				const h = (req.height || 630) * (req.scale || 1);
				// Embed a newline and binary bytes inside payload to test binary framing!
				const meta = Buffer.from(\`\\nPID=\${process.pid};ID=\${req.id};SRC=\${src.slice(0, 64)}\\n\`, "utf8");
				const payload = Buffer.concat([PNG_SIG, Buffer.from([0x00, 0xff, 0x0a, 0x0d, 0x7b, 0x7d]), meta]);
				const hdr = JSON.stringify({
					id: req.id, ok: true, bytes: payload.length, width: w, height: h, ms: 1.2, jsErrors: 0
				}) + "\\n";
				await writeChunked(Buffer.concat([Buffer.from(hdr, "utf8"), payload]), tiny);
			} else if (req.op === "pdf") {
				renders++;
				const payload = Buffer.from(\`%PDF-1.4\\n%mock format=\${req.format || "A4"} landscape=\${Boolean(req.landscape)}\\n%%EOF\\n\`, "utf8");
				const hdr = JSON.stringify({
					id: req.id, ok: true, bytes: payload.length, pages: src.includes("<!--20PAGES-->") ? 20 : 1, ms: 2.1, jsErrors: 0
				}) + "\\n";
				await writeChunked(Buffer.concat([Buffer.from(hdr, "utf8"), payload]), tiny);
			} else if (req.op === "tree") {
				renders++;
				const hdr = JSON.stringify({
					id: req.id,
					ok: true,
					bytes: 0,
					data: {
						title: "Mock Title",
						url: req.url || "about:blank",
						viewport: [req.width || 1280, req.height || 800],
						scrollHeight: 1600,
						nodes: [
							{ role: "heading", tag: "h1", name: "Hello Helder", bounds: [0, 0, 200, 32] }
						]
					},
					ms: 0.8,
					jsErrors: 0
				}) + "\\n";
				await writeChunked(Buffer.from(hdr, "utf8"), tiny);
			} else if (req.op === "frames") {
				renders++;
				const count = req.count || Math.max(1, Math.round((req.fps || 60) * (req.duration || 0.1)));
				const fps = req.fps || 60;
				const w = req.width || 640;
				const h = req.height || 360;
				for (let i = 0; i < count; i++) {
					const t = i / fps;
					const payload = Buffer.concat([PNG_SIG, Buffer.from(\`frame=\${i};t=\${t.toFixed(4)}\`, "utf8")]);
					const hdr = JSON.stringify({
						id: req.id, ok: true, frame: i, count, t, bytes: payload.length, width: w, height: h
					}) + "\\n";
					await writeChunked(Buffer.concat([Buffer.from(hdr, "utf8"), payload]), tiny);
				}
				const doneHdr = JSON.stringify({
					id: req.id, ok: true, done: true, bytes: 0, frames: count, ms: 5.5, jsErrors: 0
				}) + "\\n";
				await writeChunked(Buffer.from(doneHdr, "utf8"), tiny);
			} else if (req.op === "eval") {
				renders++;
				const hdr = JSON.stringify({
					id: req.id, ok: true, bytes: 0, data: { expr: req.expression, ok: true }, ms: 0.5, jsErrors: 0
				}) + "\\n";
				await writeChunked(Buffer.from(hdr, "utf8"), tiny);
			} else if (req.op === "stats") {
				const hdr = JSON.stringify({
					id: req.id,
					ok: true,
					bytes: 0,
					data: { renders, heapMb: 12.5, uptimeMs: Date.now() - startedAt }
				}) + "\\n";
				await writeChunked(Buffer.from(hdr, "utf8"), tiny);
			} else if (req.op === "close") {
				const hdr = JSON.stringify({ id: req.id, ok: true, bytes: 0 }) + "\\n";
				process.stdout.write(hdr, () => process.exit(0));
			} else {
				const hdr = JSON.stringify({ id: req.id, ok: false, bytes: 0, error: \`Unknown op: \${req.op}\` }) + "\\n";
				await writeChunked(Buffer.from(hdr, "utf8"), tiny);
			}
		});
	});
} else {
	process.stderr.write("Unexpected args: " + args.join(" ") + "\\n");
	process.exit(1);
}
`;

fs.writeFileSync(MOCK_BIN, MOCK_WORKER_SRC, { mode: 0o755 });

let passed = 0;
let failed = 0;

async function test(name, fn) {
	try {
		await fn();
		passed++;
		console.log(`  PASS  ${name}`);
	} catch (err) {
		failed++;
		console.error(`  FAIL  ${name}`);
		console.error(`        ${err.stack || err.message}`);
	}
}

async function runMockSuite() {
	console.log("Running @helder.build/headless SDK tests (mock worker)...");

	await test("FramedReader handles 1-byte chunks, split JSON, binary newlines, and coalesced frames", async () => {
		const msgs = [];
		const errors = [];
		const reader = new FramedReader(
			(header, payload) => msgs.push({ header, payload }),
			(err) => errors.push(err)
		);

		const p1 = Buffer.from([0x89, 0x50, 0x0a, 0x0d, 0x00, 0xff, 0x7b, 0x0a]);
		const p2 = Buffer.from("hello\nworld\r\n", "utf8");
		const m1 = Buffer.concat([Buffer.from(JSON.stringify({ id: 1, ok: true, bytes: p1.length }) + "\n"), p1]);
		const m2 = Buffer.from(JSON.stringify({ id: 2, ok: true, bytes: 0, data: { x: 42 } }) + "\n");
		const m3 = Buffer.concat([Buffer.from(JSON.stringify({ id: 3, ok: true, bytes: p2.length }) + "\n"), p2]);
		const stream = Buffer.concat([m1, m2, m3]);

		// Push 1 byte at a time
		for (let i = 0; i < stream.length; i++) {
			reader.push(stream.subarray(i, i + 1));
		}

		assert.equal(errors.length, 0);
		assert.equal(msgs.length, 3);
		assert.equal(msgs[0].header.id, 1);
		assert.deepEqual(msgs[0].payload, p1);
		assert.equal(msgs[1].header.id, 2);
		assert.equal(msgs[1].header.data.x, 42);
		assert.equal(msgs[1].payload.length, 0);
		assert.equal(msgs[2].header.id, 3);
		assert.deepEqual(msgs[2].payload, p2);

		// Also push all 3 coalesced in a single buffer
		msgs.length = 0;
		reader.push(stream);
		assert.equal(msgs.length, 3);
		assert.deepEqual(msgs[0].payload, p1);
		assert.deepEqual(msgs[2].payload, p2);
	});

	await test("Renderer basic ops: png, pdf, tree, eval, stats, render, close", async () => {
		const r = new Renderer({ binaryPath: MOCK_BIN, concurrency: 1 });
		try {
			const pngBuf = await r.png("<h1>Hello</h1>", { width: 800, height: 400, scale: 2 });
			assert.ok(Buffer.isBuffer(pngBuf));
			assert.equal(pngBuf[0], 0x89);
			assert.equal(pngBuf[1], 0x50);
			assert.ok(pngBuf.toString("utf8").includes("<h1>Hello</h1>"));

			const pdfBuf = await r.pdf("<h1>Invoice</h1>", { format: "Letter", landscape: true });
			assert.ok(pdfBuf.toString("utf8").startsWith("%PDF-1.4"));
			assert.ok(pdfBuf.toString("utf8").includes("format=Letter"));
			assert.ok(pdfBuf.toString("utf8").includes("landscape=true"));

			const t = await r.tree("https://example.com/page", { width: 1024, height: 768 });
			assert.equal(t.title, "Mock Title");
			assert.equal(t.url, "https://example.com/page");
			assert.deepEqual(t.viewport, [1024, 768]);
			assert.equal(t.nodes.length, 1);

			const ev = await r.eval("<div></div>", "document.title");
			assert.deepEqual(ev, { expr: "document.title", ok: true });

			const viaRender = await r.render(new URL("https://helder.build/"), { format: "tree" });
			assert.equal(viaRender.url, "https://helder.build/");

			const st = await r.stats();
			assert.equal(st.renders, 5);
			assert.equal(st.workers.length, 1);
			assert.ok(st.heapMb > 0);
		} finally {
			await r.close();
		}
	});

	await test("Renderer handles chunked binary framing over real stdio pipe", async () => {
		const r = new Renderer({ binaryPath: MOCK_BIN, concurrency: 1 });
		try {
			const results = await Promise.all([
				r.png("<!--CHUNKED--><div>one</div>"),
				r.png("<!--CHUNKED--><div>two</div>"),
				r.pdf("<!--CHUNKED--><div>three</div>"),
				r.tree("<!--CHUNKED--><div>four</div>")
			]);
			assert.ok(results[0].toString("utf8").includes("<div>one</div>"));
			assert.ok(results[1].toString("utf8").includes("<div>two</div>"));
			assert.ok(results[2].toString("utf8").startsWith("%PDF-1.4"));
			assert.equal(results[3].title, "Mock Title");
		} finally {
			await r.close();
		}
	});

	await test("Renderer concurrent pool distributes work across multiple workers", async () => {
		const r = new Renderer({ binaryPath: MOCK_BIN, concurrency: 4 });
		try {
			const tasks = [];
			for (let i = 0; i < 16; i++) {
				tasks.push(r.png(`<!--SLOW--><div>card-${i}</div>`, { width: 600, height: 300 }));
			}
			const bufs = await Promise.all(tasks);
			assert.equal(bufs.length, 16);

			const pids = new Set();
			for (let i = 0; i < 16; i++) {
				const text = bufs[i].toString("utf8");
				assert.ok(text.includes(`<div>card-${i}</div>`), `card-${i} mismatch`);
				const m = text.match(/PID=(\d+)/);
				assert.ok(m);
				pids.add(m[1]);
			}
			assert.ok(pids.size >= 2, `Expected multiple worker PIDs, got ${pids.size}`);
			assert.equal(r.workerPids.length, 4);

			const st = await r.stats();
			assert.equal(st.renders, 16);
			assert.equal(st.workers.length, 4);
		} finally {
			await r.close();
		}
	});

	await test("Renderer frames() async generator streams frames and supports early break", async () => {
		const r = new Renderer({ binaryPath: MOCK_BIN, concurrency: 1 });
		try {
			const collected = [];
			for await (const f of r.frames("<!--CHUNKED--><div class='anim'></div>", { width: 640, height: 360, fps: 60, count: 6 })) {
				collected.push(f);
			}
			assert.equal(collected.length, 6);
			assert.equal(collected[0].frame, 0);
			assert.equal(collected[5].frame, 5);
			assert.equal(collected[5].count, 6);
			assert.equal(collected[5].width, 640);
			assert.equal(collected[5].height, 360);
			assert.ok(collected[5].png.toString("utf8").includes("frame=5"));

			// Early break should not wedge the worker
			let seen = 0;
			for await (const f of r.frames("<div>anim2</div>", { count: 10 })) {
				seen++;
				if (f.frame === 2) break;
			}
			assert.equal(seen, 3);

			// Subsequent request on same worker still succeeds
			const after = await r.png("<div>after-break</div>");
			assert.ok(after.toString("utf8").includes("after-break"));
		} finally {
			await r.close();
		}
	});

	await test("Renderer error propagation & automatic worker crash recovery", async () => {
		const r = new Renderer({ binaryPath: MOCK_BIN, concurrency: 1 });
		try {
			// Logical error keeps worker alive
			await assert.rejects(
				() => r.png("<!--ERROR:bad selector-->"),
				/bad selector/
			);
			const pidBeforeCrash = r.workerPids[0];
			assert.ok(pidBeforeCrash > 0);

			// Worker crash rejects in-flight request
			await assert.rejects(
				() => r.png("<!--CRASH-->"),
				/Worker exited unexpectedly.*42/
			);

			// Next request automatically spawns a fresh worker and succeeds
			const recovered = await r.png("<div>recovered</div>");
			assert.ok(recovered.toString("utf8").includes("recovered"));
			const pidAfterCrash = r.workerPids[0];
			assert.ok(pidAfterCrash > 0 && pidAfterCrash !== pidBeforeCrash);
		} finally {
			await r.close();
		}
	});

	await test("vnodeToHtml and ImageResponse (HTML + VNode, headers, status)", async () => {
		const Badge = ({ label }) => ({
			type: "span",
			props: { className: "badge", style: { fontSize: 14, fontWeight: 700, padding: 8 }, children: label }
		});
		const vnode = {
			type: "div",
			props: {
				style: { display: "flex", width: 1200, height: 630, backgroundColor: "#0f172a", "--accent": "#38bdf8" },
				children: [
					{ type: Badge, props: { label: "Helder <OG>" } },
					{ type: Symbol.for("react.fragment"), props: { children: [" & ", { type: "br" }, "Fast"] } }
				]
			}
		};

		const html = vnodeToHtml(vnode);
		assert.ok(html.includes('style="display:flex;width:1200px;height:630px;background-color:#0f172a;--accent:#38bdf8"'));
		assert.ok(html.includes('class="badge"'));
		assert.ok(html.includes("font-size:14px;font-weight:700;padding:8px"));
		assert.ok(html.includes("Helder &lt;OG&gt;"));
		assert.ok(html.includes(" &amp; <br>Fast"));

		const r = new Renderer({ binaryPath: MOCK_BIN });
		try {
			const res = new ImageResponse(vnode, {
				width: 1200,
				height: 630,
				scale: 2,
				status: 201,
				headers: { "x-custom": "ok" },
				renderer: r
			});
			assert.ok(res instanceof Response);
			assert.equal(res.status, 201);
			assert.equal(res.headers.get("content-type"), "image/png");
			assert.equal(res.headers.get("x-custom"), "ok");
			const bytes = Buffer.from(await res.arrayBuffer());
			assert.equal(bytes[0], 0x89);
			assert.equal(bytes[1], 0x50);
			assert.ok(bytes.toString("utf8").includes("<!doctype html>"));

			const htmlRes = new ImageResponse("<h1>Raw HTML</h1>", { renderer: r });
			const htmlBytes = Buffer.from(await htmlRes.arrayBuffer());
			assert.equal(htmlBytes[0], 0x89);
		} finally {
			await r.close();
		}
	});

	await test("Layer 1 top-level zero-config helpers via HELDER_HEADLESS_BIN", async () => {
		const prev = process.env.HELDER_HEADLESS_BIN;
		process.env.HELDER_HEADLESS_BIN = MOCK_BIN;
		try {
			assert.equal(resolveBinary(), MOCK_BIN);
			const p = await png("<div>top-level</div>");
			assert.equal(p[0], 0x89);
			const d = await pdf("<div>top-pdf</div>");
			assert.ok(d.toString("utf8").startsWith("%PDF-1.4"));
			const t = await tree("<div>top-tree</div>");
			assert.equal(t.title, "Mock Title");
			const viaRender = await render("<div>top-render</div>", { format: "png" });
			assert.equal(viaRender[0], 0x89);
			let count = 0;
			for await (const _f of frames("<div>top-frames</div>", { count: 3 })) {
				count++;
			}
			assert.equal(count, 3);
		} finally {
			await closeDefaultRenderer();
			if (prev === undefined) delete process.env.HELDER_HEADLESS_BIN;
			else process.env.HELDER_HEADLESS_BIN = prev;
		}
	});

	await test("launchCdp spawns CDP server, parses ready JSON, and closes cleanly", async () => {
		const cdp = await launchCdp({ port: 0, binaryPath: MOCK_BIN });
		try {
			assert.ok(cdp.port > 0);
			assert.ok(cdp.wsUrl.startsWith(`ws://127.0.0.1:${cdp.port}/`));
			assert.ok(cdp.pageWsUrl.startsWith(`ws://127.0.0.1:${cdp.port}/`));
			assert.ok(cdp.pid > 0);
		} finally {
			await cdp.close();
		}
	});

	await test("CLI bin.mjs smoke tests (png, pdf, tree, --help)", async () => {
		const binMjs = path.join(__dirname, "bin.mjs");
		const help = spawnSync(process.execPath, [binMjs, "--help"], { encoding: "utf8" });
		assert.equal(help.status, 0);
		assert.ok(help.stdout.includes("Usage: helder-headless"));

		const outPng = path.join(TMP, "cli-out.png");
		const pngRun = spawnSync(process.execPath, [
			binMjs, "png", "<h1>CLI PNG</h1>", "-o", outPng, "--width", "800", "--height", "400", "--bin", MOCK_BIN
		], { encoding: "utf8" });
		assert.equal(pngRun.status, 0, pngRun.stderr);
		const pngData = fs.readFileSync(outPng);
		assert.equal(pngData[0], 0x89);
		assert.equal(pngData[1], 0x50);

		const outPdf = path.join(TMP, "cli-out.pdf");
		const pdfRun = spawnSync(process.execPath, [
			binMjs, "pdf", "<h1>CLI PDF</h1>", "-o", outPdf, "--format", "A4", "--landscape", "--bin", MOCK_BIN
		], { encoding: "utf8" });
		assert.equal(pdfRun.status, 0, pdfRun.stderr);
		assert.ok(fs.readFileSync(outPdf, "utf8").startsWith("%PDF-1.4"));

		const treeRun = spawnSync(process.execPath, [
			binMjs, "tree", "<h1>CLI Tree</h1>", "--bin", MOCK_BIN
		], { encoding: "utf8" });
		assert.equal(treeRun.status, 0, treeRun.stderr);
		const parsed = JSON.parse(treeRun.stdout);
		assert.equal(parsed.title, "Mock Title");
	});
}

async function runNativeSuiteIfPresent() {
	const nativeBin = path.join(__dirname, "bin", process.platform === "win32" ? "helder-headless.exe" : "helder-headless");
	if (!fs.existsSync(nativeBin)) {
		console.log(`\nSkipping native binary integration tests (${nativeBin} not built yet).`);
		return;
	}

	console.log(`\nRunning native binary integration tests (${nativeBin})...`);
	const r = new Renderer({ binaryPath: nativeBin, concurrency: 2 });
	try {
		await test("native: png produces valid PNG", async () => {
			const buf = await r.png(
				"<!doctype html><html><body style='margin:0;background:#1e293b;color:#fff;display:flex;align-items:center;justify-content:center;height:100vh;font-size:32px'>Helder Native</body></html>",
				{ width: 640, height: 360, scale: 1 }
			);
			assert.ok(buf.length > 100);
			assert.equal(buf[0], 0x89);
			assert.equal(buf[1], 0x50);
			assert.equal(buf[2], 0x4e);
			assert.equal(buf[3], 0x47);
		});

		await test("native: pdf produces valid PDF", async () => {
			const buf = await r.pdf("<!doctype html><html><body><h1>Invoice #1</h1><p>Total: $42.00</p></body></html>", { format: "A4" });
			assert.ok(buf.length > 100);
			assert.ok(buf.subarray(0, 5).toString("utf8") === "%PDF-");
		});

		await test("native: tree extracts nodes", async () => {
			const data = await r.tree("<!doctype html><html><head><title>Tree Test</title></head><body><h1>Heading</h1><button>Click</button></body></html>");
			assert.equal(data.title, "Tree Test");
			assert.ok(Array.isArray(data.nodes));
			assert.ok(data.nodes.length > 0);
		});

		await test("native: frames export is byte-for-byte deterministic", async () => {
			const animHtml = `<!doctype html><html><head><style>
				@keyframes move { from { transform: translateX(0px); } to { transform: translateX(200px); } }
				body { margin: 0; background: #0f172a; }
				.box { width: 80px; height: 80px; background: #38bdf8; animation: move 1s linear infinite; }
			</style></head><body><div class="box"></div></body></html>`;
			const hashRun = async () => {
				const h = crypto.createHash("sha256");
				let n = 0;
				for await (const f of r.frames(animHtml, { width: 320, height: 180, fps: 30, count: 6 })) {
					h.update(f.png);
					n++;
				}
				assert.equal(n, 6);
				return h.digest("hex");
			};
			const h1 = await hashRun();
			const h2 = await hashRun();
			assert.equal(h1, h2);
		});

		await test("native: launchCdp starts and closes cleanly", async () => {
			const cdp = await launchCdp({ port: 0, binaryPath: nativeBin });
			try {
				assert.ok(cdp.port > 0);
				assert.ok(cdp.wsUrl.includes(String(cdp.port)));
			} finally {
				await cdp.close();
			}
		});
	} finally {
		await r.close();
	}
}

try {
	await runMockSuite();
	await runNativeSuiteIfPresent();
} finally {
	fs.rmSync(TMP, { recursive: true, force: true });
}

console.log(`\nResults: ${passed} passed, ${failed} failed`);
if (failed > 0) process.exit(1);
