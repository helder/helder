#!/usr/bin/env node
// Offline automated quality gate for apps/browser:
//   1. Full-chrome headless smoke & input test (viewport/footer rects, new tab, omnibox typing, JS toggle)
//      and a sign-in: a form's POST with the headers, cookies and fields a site checks, its redirect followed
//      and the sandbox: what a content process cannot reach, and what its pages have all the same
//   2. Content-process interaction, scroll, rAF pacing, timer-starvation, WAAPI, cqw, & RSS stress test
//   3. Phase 2 Golden-Site Regression Gate (5 representative offline layouts in a single content-process session:
//      Marketing, Interactive SPA, Dense Docs, Media & Card Grid, Form-Heavy App + cross-site RSS ceiling)
//
// Usage: node tests/browser/run.mjs [--skip-build]

import { spawn, spawnSync } from "node:child_process";
import crypto from "node:crypto";
import fs from "node:fs";
import http from "node:http";
import net from "node:net";
import os from "node:os";
import path from "node:path";
import { asked, checkSandbox, reports, serveSandbox, serveSocket } from "./sandbox.mjs";
import { createFixtureRoutes, decodePngRgba, rgbClose, sampleCssPixel } from "./fixtures.mjs";

const ROOT = path.resolve(import.meta.dirname, "../..");
const CLI = path.join(ROOT, "helder/tools/cli/run.mjs");
const SKIP_BUILD = process.argv.includes("--skip-build");
const PROBE_BIN = path.join(ROOT, process.platform === "win32" ? "bin/browser-probe.exe" : "bin/browser-probe");

const TMP = fs.mkdtempSync(path.join(os.tmpdir(), "helder-browser-gate-"));
const sleep = ms => new Promise(r => setTimeout(r, ms));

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

function readRssMb(pid) {
	if (process.platform === "win32") {
		const tl = spawnSync("tasklist", ["/FI", `PID eq ${pid}`, "/FO", "CSV", "/NH"], { encoding: "utf8" });
		const line = (tl.stdout || "").trim().split(/\r?\n/)[0] || "";
		const cols = line.split('","');
		if (cols.length >= 5) {
			const kb = parseInt(cols[4].replace(/[^0-9]/g, ""), 10) || 0;
			return Math.round(kb / 1024);
		}
		return 0;
	}
	const ps = spawnSync("ps", ["-o", "rss=", "-p", String(pid)], { encoding: "utf8" });
	return Math.round((parseInt((ps.stdout || "0").trim(), 10) || 0) / 1024);
}

// ---- Local deterministic HTTP fixture server ----

function startServer() {
	const { htmlRoutes, pngRoutes, svgRoutes } = createFixtureRoutes();
	return new Promise(resolve => {
		server = http.createServer((req, res) => {
			const urlPath = (req.url || "/").split("?")[0];
			if (urlPath.startsWith("/signin/")) return signIn(req, res, urlPath.slice(8));
			if (urlPath.startsWith("/sandbox/")) return serveSandbox(req, res, urlPath.slice(9));
			if (htmlRoutes.has(urlPath)) {
				res.writeHead(200, { "Content-Type": "text/html; charset=utf-8" });
				res.end(htmlRoutes.get(urlPath));
			} else if (pngRoutes.has(urlPath)) {
				res.writeHead(200, { "Content-Type": "image/png" });
				res.end(pngRoutes.get(urlPath));
			} else if (svgRoutes.has(urlPath)) {
				// (late: the page is laid out before it is there)
				setTimeout(() => {
					res.writeHead(200, { "Content-Type": "image/svg+xml" });
					res.end(svgRoutes.get(urlPath));
				}, 150);
			} else {
				res.writeHead(404, { "Content-Type": "text/plain" });
				res.end("Not found");
			}
		});
		server.on("upgrade", serveSocket);
		server.listen(0, "127.0.0.1", () => {
			const addr = server.address();
			resolve(`http://127.0.0.1:${addr.port}`);
		});
	});
}

// ---- A sign-in as GitHub has it: a POST without its session's cookie, its token or its own origin is refused ----

const signIns = [];

function signIn(req, res, page) {
	const { port } = server.address(), token = "a+b/c==", sid = "s%2B1--x%3D%3D";
	const html = (status, title, body = "", headers = {}) => {
		res.writeHead(status, { "Content-Type": "text/html; charset=utf-8", "Cache-Control": "max-age=0, private", ...headers });
		res.end(`<!doctype html><title>${title}</title><body style="margin:0">${body}`);
	};
	const signedIn = (req.headers.cookie ?? "").includes("__Host-user=ben");
	let body = "";
	req.on("data", d => { body += d; });
	req.on("end", () => {
		signIns.push({ page, method: req.method, headers: req.headers, body });
		// (a page sent with an error is a page: shown, its form used)
		if (page === "login") html(403, "Sign in", `<form action="/signin/session" accept-charset="UTF-8" method="post">
			<input type="hidden" name="authenticity_token" value="${token}"><input type="hidden" name="add_account">
			<input name="login" value="ben" style="position:absolute;left:20px;top:20px;width:200px;height:30px">
			<input type="password" name="password" style="position:absolute;left:20px;top:70px;width:200px;height:30px">
			<input type="text" name="required_field_1b68" hidden><input type="submit" name="commit" value="Sign in" style="position:absolute;left:20px;top:120px;width:200px;height:40px"></form>`, {
			"Set-Cookie": [
				`_sess=${sid}; path=/; HttpOnly; secure; SameSite=Lax`,
				"_octo=GH1.1; expires=Wed, 08 Dec 2100 13:10:22 GMT; path=/; secure; SameSite=Lax",
				"logged_in=no; expires=Wed, 08 Dec 2100 13:10:22 GMT; path=/; HttpOnly; secure; SameSite=Lax"
			]
		});
		else if (page === "session") {
			const ok = req.method === "POST" && req.headers.cookie === `_sess=${sid}; _octo=GH1.1; logged_in=no` && new URLSearchParams(body).get("authenticity_token") === token
				&& req.headers.origin === `http://127.0.0.1:${port}`;
			if (!ok) return html(422, "What? Your browser did something unexpected.");
			res.writeHead(302, {
				Location: "/signin/home#top",
				"Set-Cookie": ["__Host-user=ben; path=/; HttpOnly; secure; SameSite=Strict", "_octo=; path=/; expires=Thu, 01 Jan 1970 00:00:00 GMT"]
			});
			res.end();
		// (then on to another site by a script's POST, as single sign-ons go)
		} else if (page === "home") html(200, signedIn ? "Signed in" : "Signed out", `<form action="http://localhost:${port}/signin/other" method="post"><input name="from"></form>
			<script>document.forms[0].from.value = location.pathname + location.hash; setTimeout(() => document.forms[0].submit(), 300)</script>`);
		else html(200, "Other site's answer");
	});
}

// ---- Minimal WebSocket client for built-in DevTools CDP ----

function cdpCall(port, targetId, method, params = {}, timeoutMs = 8000) {
	return new Promise((resolve, reject) => {
		const sock = net.createConnection({ host: "127.0.0.1", port });
		const key = crypto.randomBytes(16).toString("base64");
		let buf = Buffer.alloc(0);
		let upgraded = false;
		let fragChunks = [];

		sock.setTimeout(timeoutMs, () => {
			sock.destroy();
			reject(new Error(`CDP timeout (${method})`));
		});
		sock.on("error", reject);
		sock.on("close", () => reject(new Error(`CDP closed (${method})`)));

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
				sendFrame({ id: 1, method, params });
			}
			while (buf.length >= 2) {
				const fin = (buf[0] & 0x80) !== 0;
				const opcode = buf[0] & 0x0f;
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
				if (opcode === 0x8) {
					sock.end();
					return;
				}
				if (opcode === 0x9 || opcode === 0xa) continue;
				fragChunks.push(payload);
				if (!fin) continue;
				const text = Buffer.concat(fragChunks).toString("utf8");
				fragChunks = [];
				let msg;
				try { msg = JSON.parse(text); } catch { continue; }
				if (msg.id === 1) {
					sock.end();
					if (msg.error) {
						reject(new Error(`CDP error (${method}): ${JSON.stringify(msg.error)}`));
					} else {
						resolve(msg.result);
					}
					return;
				}
			}
		});
	});
}

async function cdpEval(port, targetId, expression) {
	const res = await cdpCall(port, targetId, "Runtime.evaluate", { expression, returnByValue: true });
	if (res?.exceptionDetails) {
		throw new Error(`CDP eval exception: ${JSON.stringify(res.exceptionDetails)}`);
	}
	return res?.result?.value;
}

async function cdpScreenshot(port, targetId) {
	const res = await cdpCall(port, targetId, "Page.captureScreenshot", {}, 10000);
	assert(res && typeof res.data === "string" && res.data.length > 0, "Page.captureScreenshot returned empty data");
	return decodePngRgba(Buffer.from(res.data, "base64"));
}

// ---- Reusable Content Process Harness (bin/browser-probe) ----

function ensureProbeBuilt() {
	if (!SKIP_BUILD || !fs.existsSync(PROBE_BIN)) {
		console.log("    Building bin/browser-probe...");
		const b = spawnSync("node", [CLI, "build", "apps/browser", "-o", PROBE_BIN], {
			cwd: ROOT, encoding: "utf8", timeout: 240000
		});
		if (b.status !== 0) fail(`Build failed:\n${b.stdout}\n${b.stderr}`);
	}
}

function spawnContentProbe(initialUrl, label) {
	const frameDir = path.join(TMP, `frames-${label}`);
	fs.mkdirSync(frameDir, { recursive: true });

	const proc = spawn(PROBE_BIN, [
		"--helder-web-content", "--no-net-proxy", "--remote-debugging-port=0",
		`--frame-dir=${frameDir}`,
		`--site=${initialUrl}`
	], { stdio: ["pipe", "pipe", "pipe"] });
	children.push(proc);

	let stdoutBuf = "";
	let stderrBuf = "";
	const frames = [];
	const frameNavs = [];
	let loadDoneCount = 0;
	let loadErrors = 0;
	let icon = "";
	let devtoolsPort = 0;
	let devtoolsTarget = "";

	proc.stderr.on("data", chunk => { stderrBuf += chunk.toString("utf8"); });
	proc.stdin.on("error", () => {});
	proc.on("exit", (code, sig) => {
		if (code !== 0 && code !== null && !proc.__expectedExit) {
			console.error(`    [probe ${label}] exited unexpectedly code=${code} sig=${sig}${stderrBuf ? "\n" + stderrBuf.trim() : ""}`);
		}
	});

	function send(obj) {
		if (proc.stdin.writable && !proc.killed && proc.exitCode === null) {
			proc.stdin.write(JSON.stringify(obj) + "\n");
		}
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
			} else if (msg.t === "frame_nav") {
				frameNavs.push(msg);
			} else if (msg.t === "state" && msg.loading === false) {
				loadDoneCount++;
				loadErrors = msg.errs ?? 0;
				icon = msg.icon ?? "";
			}
		}
	});

	async function navigate(url, timeoutMs = 8000) {
		const prevDone = loadDoneCount;
		const prevFrames = frames.length;
		const t0 = performance.now();
		send({ t: "nav", pid: 1, url });
		while ((loadDoneCount <= prevDone || frames.length <= prevFrames) && performance.now() - t0 < timeoutMs) {
			await sleep(10);
		}
		const loadMs = Math.round(performance.now() - t0);
		assert(loadDoneCount > prevDone, `Navigation to ${url} did not finish within ${timeoutMs}ms`);
		return { loadMs, errors: loadErrors, icon };
	}

	async function waitDevtools(timeoutMs = 5000) {
		const t0 = performance.now();
		while ((devtoolsPort === 0 || devtoolsTarget === "") && performance.now() - t0 < timeoutMs) {
			await sleep(10);
		}
		assert(devtoolsPort > 0 && devtoolsTarget !== "", "DevTools endpoint not reported");
	}

	async function evalJson(expr) {
		await waitDevtools();
		const raw = await cdpEval(devtoolsPort, devtoolsTarget, `JSON.stringify(${expr})`);
		return JSON.parse(raw);
	}

	async function screenshot() {
		await waitDevtools();
		return cdpScreenshot(devtoolsPort, devtoolsTarget);
	}

	async function wheelBurst(steps = 10, dy = 45) {
		// Send trackpad gesture-begin (phase=1, dy=0), then measure phase=2 scroll frames, then phase=3 end
		send({ t: "wheel", pid: 1, x: 600, y: 360, dx: 0, dy: 0, eased: false, m: 0, phase: 1, momentum: 0 });
		await sleep(8);
		const latencies = [];
		for (let i = 0; i < steps; i++) {
			const countBefore = frames.length;
			const ts = performance.now();
			send({ t: "wheel", pid: 1, x: 600, y: 360, dx: 0, dy, eased: false, m: 0, phase: 2, momentum: 0 });
			while (frames.length === countBefore && performance.now() - ts < 150) await sleep(4);
			latencies.push(performance.now() - ts);
			await sleep(16);
		}
		send({ t: "wheel", pid: 1, x: 600, y: 360, dx: 0, dy: 0, eased: false, m: 0, phase: 3, momentum: 0 });
		latencies.sort((a, b) => a - b);
		return Math.round(latencies[Math.floor(latencies.length * 0.95)]);
	}

	return {
		proc,
		frames,
		frameNavs,
		send,
		navigate,
		evalJson,
		screenshot,
		wheelBurst,
		rssMb: () => readRssMb(proc.pid),
		close: () => { proc.__expectedExit = true; try { proc.kill("SIGTERM"); } catch {} }
	};
}

// The whole browser, headless: opened on url, the script's input given, its accessibility tree at a time
// (built: the program an earlier call built, run as helder run does)
async function runChrome(name, url, at, script, built = false, flags = [], heard = () => {}) {
	const scriptPath = path.join(TMP, `${name}-script.json`);
	const treePath = path.join(TMP, `${name}-tree.json`);
	const snapPath = path.join(TMP, `${name}-snap.png`);
	fs.writeFileSync(scriptPath, JSON.stringify(script));
	const res = await new Promise((resolve, reject) => {
		const exe = path.join(ROOT, `apps/browser/bin/headless/browser${process.platform === "win32" ? ".exe" : ""}`);
		const options = { cwd: ROOT, stdio: ["ignore", "pipe", "pipe"] };
		const headless = { script: scriptPath, trees: [{ path: treePath, at }], snaps: [{ path: snapPath, at }] };
		const p = built ? spawn(exe, [...flags, url], {
			...options,
			env: { ...process.env, HELDER_HEADLESS: JSON.stringify(headless), LIBGL_ALWAYS_SOFTWARE: "1", HXMC_GFX_SOFTWARE: "1" }
		}) : spawn("node", [
			CLI, "run", "apps/browser", "--headless",
			"--script", scriptPath,
			"--tree", treePath,
			"--snap", snapPath,
			"--at", String(at),
			"--", url
		], options);
		children.push(p);
		let stdout = "";
		let stderr = "";
		p.stdout.on("data", d => {
			stdout += d.toString();
			heard(stdout);
		});
		p.stderr.on("data", d => { stderr += d.toString(); });
		const timer = setTimeout(() => {
			try { p.kill("SIGTERM"); } catch {}
			reject(new Error(`The headless browser (${name}) was not done in 240s`));
		}, 240000); // (its build too, on a busy machine)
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
	return { nodes: tree.nodes || [] };
}

// ---- Test 1: Full-chrome headless smoke & input test ----

async function runChromeSmoke(baseUrl) {
	console.log("1/3 Running full-chrome headless smoke & input test...");
	const newTabX = process.platform === "darwin" ? 278 : 196;
	const { nodes } = await runChrome("chrome", `${baseUrl}/home`, 2.1, [
		{ t: 0.6, type: "tap", x: newTabX, y: 19 }, // New tab (+)
		{ t: 0.8, type: "tap", x: 300, y: 63 }, // Focus #url-input
		{ t: 0.9, type: "type", text: `${baseUrl}/second` },
		{ t: 1.1, type: "key", name: "Enter" },
		{ t: 1.5, type: "tap", x: 138, y: 63 }, // Open Site Data popover
		{ t: 1.7, type: "tap", x: 246, y: 188 } // Toggle JavaScript On -> JavaScript Off
	]);

	// Viewport canvas must have finite, non-zero edge-to-edge bounds (y=87, height=753)
	const vp = nodes.find(n => n.role === "group" && n.rect[2] >= 1000 && n.rect[3] >= 650);
	assert(vp != null, "Viewport canvas node missing from accessibility tree");
	assert(vp.rect[1] >= 82 && vp.rect[1] <= 90, `Unexpected viewport y=${vp.rect[1]}`);
	assert(vp.rect[3] >= 750, `Viewport not edge-to-edge! height=${vp.rect[3]}`);

	// Windows: the window's buttons as the system's title bars have them (46px wide, the row's height, flush right)
	if (process.platform === "win32") {
		const at = ["Minimize", "Maximize", "Close"].map(l => nodes.find(n => n.role === "button" && (n.label === l || l === "Maximize" && n.label === "Restore") && n.rect[1] === 0)?.rect);
		assert(JSON.stringify(at) === JSON.stringify([[1102, 0, 46, 40], [1148, 0, 46, 40], [1194, 0, 46, 40]]), `Window buttons are not Windows' own: ${JSON.stringify(at)}`);
	}

	// Site Data popover JS toggle must have flipped to JavaScript Off
	const jsBtn = nodes.find(n => (n.role === "switch" || n.role === "button") && (n.label === "JavaScript Off" || n.label === "JavaScript On"));
	assert(jsBtn != null, "Site popover JS toggle button missing");
	assert(jsBtn.label === "JavaScript Off", `Expected JS toggle to become 'JavaScript Off', got '${jsBtn.label}'`);

	// Both tabs should be present and second tab should have navigated to Second Page
	const tabLabels = nodes.filter(n => n.role === "tab").map(n => n.label || "");
	const texts = nodes.filter(n => n.role === "text").map(n => n.text || "");
	const allLabels = [...tabLabels, ...texts];
	assert(allLabels.some(s => s.includes("Gate Home")), `Missing first tab title 'Gate Home' in ${JSON.stringify(allLabels)}`);
	assert(allLabels.some(s => s.includes("Second Page")), `Missing second tab title 'Second Page' in ${JSON.stringify(allLabels)}`);

	console.log(`    PASS chrome smoke (viewport=${vp.rect.join(",")}, tabs=[Gate Home, Second Page], popover=${jsBtn.label})`);
}

async function runSignIn(baseUrl) {
	const { nodes } = await runChrome("signin", `${baseUrl}/signin/login`, 4.5, [
		{ t: 1.5, type: "tap", x: 100, y: 87 + 85 },
		{ t: 1.7, type: "type", text: "p&q" },
		{ t: 2.0, type: "tap", x: 100, y: 87 + 140 }
	], true);
	const at = page => signIns.find(r => r.page === page);
	const seen = `${JSON.stringify(signIns.map(r => [r.method, r.page, r.headers, r.body]), null, 1)}`;
	const post = at("session");
	assert(post != null, `The sign-in form was not sent: ${seen}`);
	assert(post.body === "authenticity_token=a%2Bb%2Fc%3D%3D&add_account=&login=ben&password=p%26q&required_field_1b68=&commit=Sign+in", `Sign-in fields: ${post.body}`);
	const want = (r, headers) => {
		for (const [k, v] of Object.entries(headers)) assert(r.headers[k] === v, `${r.method} ${r.page}: ${k} is ${r.headers[k]}, not ${v}: ${seen}`);
	};
	const navigation = { "sec-fetch-mode": "navigate", "sec-fetch-dest": "document", "sec-fetch-user": "?1" };
	want(at("login"), { ...navigation, "sec-fetch-site": "none", origin: undefined, referer: undefined });
	want(post, { ...navigation, origin: baseUrl, referer: `${baseUrl}/signin/login`, "sec-fetch-site": "same-origin", "content-type": "application/x-www-form-urlencoded" });
	const home = at("home");
	assert(home?.method === "GET", `The sign-in was refused: ${seen}`);
	want(home, { ...navigation, origin: undefined, "content-type": undefined, cookie: "_sess=s%2B1--x%3D%3D; logged_in=no; __Host-user=ben", "sec-fetch-site": "same-origin" });
	const other = at("other");
	assert(other?.method === "POST" && other.body === "from=%2Fsignin%2Fhome%23top", `The page a redirect led to is not at its URL: ${seen}`);
	want(other, { origin: baseUrl, referer: `${baseUrl}/`, "sec-fetch-site": "cross-site", cookie: undefined });
	assert(nodes.some(n => n.role === "tab" && (n.label || "").includes("Other site's answer")), "Another site's answer to a POST is not shown");
	console.log("    PASS sign-in (cookies, token, Origin, Referer, Sec-Fetch-*, redirect, another site's POST)");
}

// ---- The sandbox ----

function same(what, got, want) {
	assert(JSON.stringify(got) === JSON.stringify(want), `${what}: ${JSON.stringify(got)}, not ${JSON.stringify(want)}`);
}

async function runSandbox(baseUrl) {
	const { confinement, through, intact, open } = await checkSandbox(PROBE_BIN);
	assert(confinement !== "", "Content processes are not confined");
	const got = Object.keys(through).filter(k => through[k]), files = confinement.includes("landlock") || process.platform !== "linux";
	// (Windows' token stops no socket; a Linux without Landlock, no file)
	if (process.platform !== "win32" && files) {
		same("What a confined process reaches", got, ["writeFrame"]);
		assert(intact, "A confined process changed the user's files");
	}
	// (outbound: this machine may have no network)
	assert(Object.keys(open).every(k => open[k] || k === "outbound"), `The sandbox check tries what does not work without one: ${JSON.stringify(open)}`);

	await runChrome("sandbox", `${baseUrl}/sandbox/first`, 4, [], true);
	const stored = [[3, 3], [2, 2], [1, 1]], cookies = "hidden=1; late=1; script=1; seen=1";
	const { first, again, there } = reports;
	assert(first && again && there, `The sandboxed pages did not get through: ${JSON.stringify({ reports, asked })}`);
	same("The first page", { ...first, after: first.after.split("; ").sort().join("; ") }, {
		cookie: "seen=1; script=1",
		stored,
		fetch: "GET  hidden=1; script=1; seen=1",
		xhr: `POST x ${cookies}`,
		after: "late=1; script=1; seen=1",
		closed: "error: TypeError",
		open: "GET  ",
		events: "event",
		socket: "socket"
	});
	same("The next page", { ...again, cookie: again.cookie.split("; ").sort().join("; ") }, { kept: "yes", gone: null, stored, cookie: "late=1; script=1; seen=1" });
	same("Another site's page, by a redirect", there, { at: `localhost:${server.address().port}`, kept: null, cookie: "" });
	same("Asked for once after the redirect", asked.filter(r => r.page === "there").map(r => r.cookie), [""]);

	// DevTools, once asked for: at an address with a secret in it
	let title = null;
	await runChrome("devtools", `${baseUrl}/home`, 2, [], true, ["--devtools"], out => {
		const at = /devtools: ws:\/\/127\.0\.0\.1:(\d+)\/devtools\/page\/([0-9a-f]{32})\s/.exec(out);
		if (at && !title) title = Promise.allSettled([cdpEval(at[1], at[2], "document.title"), cdpEval(at[1], "0".repeat(32), "1")]);
	});
	assert(title, "DevTools did not open");
	const [mine, guessed] = await title;
	same("DevTools' page", mine.value ?? String(mine.reason), "Gate Home");
	assert(guessed.status === "rejected", "DevTools answers at an address it did not give");
	console.log(`    PASS sandbox (${confinement}; reaches=[${got}], localStorage, IndexedDB, cookies, fetch, XHR, EventSource, WebSocket, redirect to another site, DevTools)`);
}

// ---- Test 2: Scroll, hover, rAF pacing, WAAPI, cqw, & RSS stress gate ----

async function runStressGate(baseUrl) {
	console.log("2/3 Running interaction & pacing stress gate...");
	const stressUrl = `${baseUrl}/stress`;
	const probe = spawnContentProbe(stressUrl, "stress");

	probe.send({ t: "create", pid: 1, w: 1240, h: 736, s: 2.0, js: true, dark: false, vis: true });
	const nav = await probe.navigate(stressUrl, 8000);
	assert(nav.errors === 0, `Stress fixture had ${nav.errors} JS errors`);

	// The clipboard's text comes with the key that pastes it, and typed text with its own message (field, contenteditable)
	const edited = await probe.evalJson(`(() => {
		const d = document.createElement("div");
		d.id = "gate-edit";
		d.innerHTML = "<input><div contenteditable></div>";
		document.body.prepend(d);
		d.firstChild.focus();
		return 1;
	})()`);
	assert(edited === 1, "No fields to type in");
	await sleep(200);
	const type = async () => {
		probe.send({ t: "text", pid: 1, text: "1" });
		probe.send({ t: "kdown", pid: 1, key: "v", code: "KeyV", m: 2, clip: "pasted" });
		await sleep(150);
	};
	await type();
	await probe.evalJson(`(document.querySelector("#gate-edit [contenteditable]").focus(), 1)`);
	await type();
	const typed = await probe.evalJson(`(() => {
		const d = document.querySelector("#gate-edit"), v = [d.firstChild.value, d.lastChild.textContent];
		d.remove();
		return v;
	})()`);
	assert(JSON.stringify(typed) === '["1pasted","1pasted"]', `Typed and pasted text: ${JSON.stringify(typed)}`);

	// 2a. Measure 1s steady-state rAF frame pacing (must not freeze AND must not flood >75 FPS)
	await sleep(200);
	const fBefore = probe.frames.length;
	await sleep(1000);
	const steadyFps = probe.frames.length - fBefore;
	assert(steadyFps >= 20 && steadyFps <= 75, `Bad rAF frame pacing: ${steadyFps} frames/s (expected 20..75)`);

	// 2b. Mouse wheel (phase=0, eased=true) over overflow-x:auto; overflow-y:hidden wrapper
	const syBeforeMouse = probe.frames.length > 0 ? probe.frames[probe.frames.length - 1].sy : 0;
	for (let i = 0; i < 4; i++) {
		probe.send({ t: "wheel", pid: 1, x: 500, y: 300, dx: 0, dy: 120, eased: true, m: 0, phase: 0, momentum: 0 });
		await sleep(40);
	}
	await sleep(350);
	const syAfterMouse = probe.frames.length > 0 ? probe.frames[probe.frames.length - 1].sy : 0;
	assert(syAfterMouse > syBeforeMouse + 150, `Mouse wheel (phase=0, eased=true) did not scroll! sy ${syBeforeMouse} -> ${syAfterMouse}`);

	// 2c. Trackpad wheel burst + latency check
	const p95Wheel = await probe.wheelBurst(12, 40);
	assert(p95Wheel < 90, `Trackpad wheel p95 frame latency too high: ${p95Wheel}ms`);

	// 2d. Hover sweep responsiveness
	const hoverLatencies = [];
	for (let i = 0; i < 10; i++) {
		const countBefore = probe.frames.length;
		const ts = performance.now();
		probe.send({ t: "pmove", pid: 1, x: 250 + i * 60, y: 200 });
		while (probe.frames.length === countBefore && performance.now() - ts < 150) await sleep(4);
		hoverLatencies.push(performance.now() - ts);
		await sleep(16);
	}
	hoverLatencies.sort((a, b) => a - b);
	const p95Hover = Math.round(hoverLatencies[Math.floor(hoverLatencies.length * 0.95)]);
	assert(p95Hover < 90, `Hover p95 frame latency too high: ${p95Hover}ms`);

	// 2e. Verify live DOM state via DevTools CDP (scrollY, scroll events, rAF timeOrigin, WAAPI, cqw)
	const dom = await probe.evalJson(`({
		scrollY: window.scrollY,
		scrollEvents: window.__gate.scrollEvents,
		rafCount: window.__gate.rafCount,
		rafMaxTs: window.__gate.rafMaxTs,
		heroOpacity: getComputedStyle(document.getElementById("waapi-hero")).opacity,
		cqwWidth: Math.round(document.getElementById("cqw-box").getBoundingClientRect().width),
		cardWidth: Math.round(document.getElementById("card-0").getBoundingClientRect().width)
	})`);
	assert(dom.scrollY > 400, `window.scrollY not synced with Page.scrollY: ${dom.scrollY}`);
	assert(dom.scrollEvents > 0, `No DOM scroll events dispatched (${dom.scrollEvents})`);
	assert(dom.rafCount >= 15, `rAF stalled: only ${dom.rafCount} ticks`);
	assert(dom.rafMaxTs > 0 && dom.rafMaxTs < 1e9, `rAF timestamp not rebased to timeOrigin: ${dom.rafMaxTs}`);
	assert(dom.heroOpacity === "1", `WAAPI fill:forwards hero still invisible: opacity=${dom.heroOpacity}`);
	assert(dom.cqwWidth > 200 && dom.cqwWidth <= dom.cardWidth, `cqw box (${dom.cqwWidth}px) overflowed card (${dom.cardWidth}px)`);

	// 2f. Memory ceiling check
	const rssMb = probe.rssMb();
	assert(rssMb < 450, `Content process RSS exceeded 450 MB ceiling: ${rssMb} MB`);

	probe.close();
	console.log(
		`    PASS stress gate (load=${nav.loadMs}ms, rAF=${steadyFps}fps, wheelP95=${p95Wheel}ms, ` +
		`hoverP95=${p95Hover}ms, scrollY=${Math.round(dom.scrollY)}, scrollEv=${dom.scrollEvents}, ` +
		`cqw=${dom.cqwWidth}/${dom.cardWidth}px, heroOp=${dom.heroOpacity}, RSS=${rssMb}MB)`
	);
}

// ---- Test 3: Phase 2 Golden-Site Regression Gate (5 offline layouts, 1 shared session) ----

async function runGoldenSiteGate(baseUrl) {
	console.log("3/3 Running Phase 2 golden-site regression gate (5 layouts + cross-site RSS)...");
	const firstUrl = `${baseUrl}/golden/marketing`;
	const probe = spawnContentProbe(firstUrl, "golden");
	probe.send({ t: "create", pid: 1, w: 1240, h: 736, s: 2.0, js: true, dark: false, vis: true });

	const rssTrail = [];
	let peakRssMb = 0;
	function recordRss(tag) {
		const mb = probe.rssMb();
		if (mb > peakRssMb) peakRssMb = mb;
		rssTrail.push(`${tag}=${mb}MB`);
		return mb;
	}

	try {
		// ---- An SVG file in an <img>, the page's own icon ----
		{
			const nav = await probe.navigate(`${baseUrl}/images`);
			assert(nav.icon.endsWith("/light.png"), `[Images] icon of the light scheme expected, got "${nav.icon}"`);
			await sleep(400);
			const px = sampleCssPixel(await probe.screenshot(), 50, 20, 2.0);
			assert(rgbClose(px, [255, 0, 0], 16), `[Images] SVG image not drawn: got rgba(${px.join(",")})`);
		}

		// ---- Site 1: Marketing / Landing Page ----
		{
			const nav = await probe.navigate(`${baseUrl}/golden/marketing`);
			assert(nav.errors === 0, `[Site 1 Marketing] JS errors: ${nav.errors}`);
			// Wait for 45ms @keyframes animationend before sampling computed style / pixels
			const animDeadline = performance.now() + 1500;
			let animEnded = false;
			while (performance.now() < animDeadline) {
				const st = await probe.evalJson(`({ ended: !!(window.__heroAnim && window.__heroAnim.ended) })`);
				if (st.ended) { animEnded = true; break; }
				await sleep(30);
			}
			assert(animEnded, `[Site 1 Marketing] @keyframes heroFadeIn did not fire animationend within 1.5s`);
			await sleep(40);

			const m1 = await probe.evalJson(`(() => {
				const r = id => {
					const b = document.getElementById(id).getBoundingClientRect();
					return { x: Math.round(b.left), y: Math.round(b.top), w: Math.round(b.width), h: Math.round(b.height), right: Math.round(b.right), bottom: Math.round(b.bottom) };
				};
				return {
					heroOpacity: getComputedStyle(document.getElementById("hero-box")).opacity,
					heroAnim: window.__heroAnim,
					hero: r("hero-box"),
					hdr: r("sticky-hdr"),
					cta: r("clipped-cta"),
					cqShell: r("cq-shell"),
					cqBadge: r("cq-badge"),
					t0: r("tier-0"), t1: r("tier-1"), t2: r("tier-2"),
					svg0: r("svg-icon-0"), svg1: r("svg-icon-1"), svg2: r("svg-icon-2"),
					footer: r("site-footer")
				};
			})()`);

			assert(m1.heroOpacity === "1", `[Site 1 Marketing] @keyframes hero opacity expected "1", got "${m1.heroOpacity}"`);
			assert(m1.heroAnim && m1.heroAnim.ended === true && m1.heroAnim.name === "heroFadeIn",
				`[Site 1 Marketing] @keyframes animationend did not fire: ${JSON.stringify(m1.heroAnim)}`);
			assert(Math.abs(m1.t0.y - m1.t1.y) <= 2 && Math.abs(m1.t1.y - m1.t2.y) <= 2,
				`[Site 1 Marketing] @container 3-col grid did not align horizontally: y=[${m1.t0.y},${m1.t1.y},${m1.t2.y}]`);
			assert(m1.t1.x > m1.t0.right && m1.t2.x > m1.t1.right,
				`[Site 1 Marketing] @container columns overlapped: t0=${m1.t0.x}..${m1.t0.right}, t1=${m1.t1.x}..${m1.t1.right}, t2=${m1.t2.x}`);
			assert(m1.cqBadge.w >= 180 && m1.cqBadge.w <= 240,
				`[Site 1 Marketing] 20cqw badge width out of range: ${m1.cqBadge.w}px (shell=${m1.cqShell.w}px)`);
			assert(m1.cta.w >= 400 && m1.cta.h >= 60, `[Site 1 Marketing] clip-path CTA collapsed: ${m1.cta.w}x${m1.cta.h}`);
			for (const [idx, s] of [m1.svg0, m1.svg1, m1.svg2].entries()) {
				assert(s.w === 24 && s.h === 24, `[Site 1 Marketing] inline SVG #${idx} expected 24x24, got ${s.w}x${s.h}`);
			}
			assert(m1.footer.y > m1.t0.bottom + 400, `[Site 1 Marketing] footer misplaced at y=${m1.footer.y}`);

			assert(m1.hdr.y === 0 && m1.hdr.h === 56, `[Site 1 Marketing] sticky header initial rect expected y=0 h=56, got y=${m1.hdr.y} h=${m1.hdr.h}`);
			// Pixel check: hero painted opaque #e0f2fe = rgb(224, 242, 254) before scroll
			const shotPre = await probe.screenshot();
			const heroPx = sampleCssPixel(shotPre, m1.hero.x + 12, m1.hero.y + 12, 2.0);
			assert(rgbClose(heroPx, [224, 242, 254], 16), `[Site 1 Marketing] hero pixel mismatch (fade-in not opaque): got rgba(${heroPx.join(",")})`);

			// Scroll and assert sticky header remains visually pinned at y=0..56
			const wheelP95 = await probe.wheelBurst(10, 48);
			assert(wheelP95 < 90, `[Site 1 Marketing] scroll p95 too high: ${wheelP95}ms`);
			const scrollY = await probe.evalJson(`Math.round(window.scrollY)`);
			assert(scrollY > 250, `[Site 1 Marketing] expected scrollY > 250, got ${scrollY}`);

			// Pixel check after 480px scroll: sticky header painted #102a43 = rgb(16, 42, 67) at y=0..56, content below is not
			const shot = await probe.screenshot();
			const hdrTopPx = sampleCssPixel(shot, 620, 6, 2.0);
			const hdrMidPx = sampleCssPixel(shot, 620, 28, 2.0);
			const belowHdrPx = sampleCssPixel(shot, 620, 70, 2.0);
			assert(rgbClose(hdrTopPx, [16, 42, 67], 16) && rgbClose(hdrMidPx, [16, 42, 67], 16),
				`[Site 1 Marketing] sticky header not pinned at y=0 after scroll=${scrollY}: top=${hdrTopPx.join(",")}, mid=${hdrMidPx.join(",")}`);
			assert(!rgbClose(belowHdrPx, [16, 42, 67], 16),
				`[Site 1 Marketing] unexpected header color below sticky bar at y=70: ${belowHdrPx.join(",")}`);

			const rss = recordRss("marketing");
			console.log(`    PASS site 1/5 marketing (load=${nav.loadMs}ms, heroOp=${m1.heroOpacity}, cols=3, cqw=${m1.cqBadge.w}px, scrollY=${scrollY}, stickyPinned=ok, wheelP95=${wheelP95}ms, RSS=${rss}MB)`);
		}

		// ---- Site 2: Interactive SPA ----
		{
			const nav = await probe.navigate(`${baseUrl}/golden/spa`);
			assert(nav.errors === 0, `[Site 2 SPA] JS errors: ${nav.errors}`);

			const s2 = await probe.evalJson(`(() => {
				const activeBg = getComputedStyle(document.getElementById("row-0")).backgroundColor;
				const inactiveBg = getComputedStyle(document.getElementById("row-1")).backgroundColor;
				const alertBorder = getComputedStyle(document.getElementById("alert-panel")).borderTopColor;
				const r0 = document.getElementById("row-0").getBoundingClientRect();
				const burstCount = window.__spaMutateBurst();
				const moverTx = getComputedStyle(document.getElementById("mover")).transform;
				const row0Highlighted = document.getElementById("row-0").classList.contains("highlighted");
				return {
					hydrated: window.__spa.hydrated,
					inserted: burstCount,
					mutations: window.__spa.mutations,
					activeBg, inactiveBg, alertBorder,
					row0X: Math.round(r0.left + 12), row0Y: Math.round(r0.top + 10),
					moverTx, row0Highlighted
				};
			})()`);

			assert(s2.hydrated === true, `[Site 2 SPA] hydration failed`);
			assert(s2.inserted === 140, `[Site 2 SPA] expected 140 items after burst, got ${s2.inserted}`);
			assert(s2.mutations === 30, `[Site 2 SPA] expected 30 DOM mutations, got ${s2.mutations}`);
			assert(s2.activeBg !== s2.inactiveBg, `[Site 2 SPA] :has(.status.active) rule did not style row-0 differently (${s2.activeBg} vs ${s2.inactiveBg})`);
			assert(s2.row0Highlighted === true, `[Site 2 SPA] classList.toggle('highlighted') failed`);
			assert(s2.moverTx && s2.moverTx !== "none", `[Site 2 SPA] el.style.transform not applied (${s2.moverTx})`);

			// Pixel check: active :has() row background painted #dafbe1 = rgb(218, 251, 225)
			const shot = await probe.screenshot();
			const rowPx = sampleCssPixel(shot, s2.row0X + 200, s2.row0Y, 2.0);
			assert(rgbClose(rowPx, [218, 251, 225], 20), `[Site 2 SPA] :has() active row pixel mismatch: got rgba(${rowPx.join(",")})`);

			// Scroll p95 check (guards against :has() full-document restyle regressions)
			const wheelP95 = await probe.wheelBurst(12, 48);
			assert(wheelP95 < 90, `[Site 2 SPA] scroll p95 regression under :has(): ${wheelP95}ms`);
			const sy = await probe.evalJson(`Math.round(window.scrollY)`);
			assert(sy > 250, `[Site 2 SPA] expected scrollY > 250, got ${sy}`);

			const rss = recordRss("spa");
			console.log(`    PASS site 2/5 spa (load=${nav.loadMs}ms, items=${s2.inserted}, hasBg=${s2.activeBg}, wheelP95=${wheelP95}ms, scrollY=${sy}, RSS=${rss}MB)`);
		}

		// ---- Site 3: Docs / Wikipedia-style Dense Page ----
		{
			const nav = await probe.navigate(`${baseUrl}/golden/docs`);
			assert(nav.errors === 0, `[Site 3 Docs] JS errors: ${nav.errors}`);

			const d3 = await probe.evalJson(`(() => {
				const r = el => {
					const b = el.getBoundingClientRect();
					return { x: Math.round(b.left), y: Math.round(b.top), w: Math.round(b.width), h: Math.round(b.height), right: Math.round(b.right), bottom: Math.round(b.bottom) };
				};
				const rows = [];
				for (let i = 0; i < 4; i++) {
					const tr = document.getElementById("trow-" + i);
					rows.push(Array.from(tr.children).map(td => r(td)));
				}
				return {
					elCount: document.querySelectorAll("*").length,
					toc: r(document.getElementById("doc-toc")),
					content: r(document.getElementById("doc-content")),
					code0: r(document.getElementById("code-0")),
					rows
				};
			})()`);

			assert(d3.elCount >= 300, `[Site 3 Docs] expected >= 300 elements, got ${d3.elCount}`);
			assert(d3.toc.w >= 220 && d3.content.w >= 600, `[Site 3 Docs] sidebar/content collapsed: toc=${d3.toc.w}, content=${d3.content.w}`);
			assert(d3.toc.right <= d3.content.x + 1, `[Site 3 Docs] sidebar overlapped content: toc.right=${d3.toc.right}, content.x=${d3.content.x}`);
			assert(d3.code0.w >= 400 && d3.code0.h >= 30, `[Site 3 Docs] code block collapsed: ${d3.code0.w}x${d3.code0.h}`);

			// Table cell alignment: columns align vertically, cells in each row align horizontally, rows stack monotonically
			for (let rIdx = 0; rIdx < d3.rows.length; rIdx++) {
				const row = d3.rows[rIdx];
				assert(row.length === 4, `[Site 3 Docs] table row ${rIdx} expected 4 cells`);
				for (let c = 1; c < row.length; c++) {
					assert(Math.abs(row[c].y - row[0].y) <= 1, `[Site 3 Docs] table row ${rIdx} cell ${c} misaligned y=${row[c].y} vs ${row[0].y}`);
					assert(row[c].x >= row[c - 1].right - 1, `[Site 3 Docs] table row ${rIdx} cells ${c - 1}/${c} overlapped`);
				}
				if (rIdx > 0) {
					const prev = d3.rows[rIdx - 1];
					assert(row[0].y >= prev[0].bottom - 1, `[Site 3 Docs] table row ${rIdx} overlapped row ${rIdx - 1}`);
					for (let c = 0; c < 4; c++) {
						assert(Math.abs(row[c].x - prev[c].x) <= 1 && Math.abs(row[c].w - prev[c].w) <= 1,
							`[Site 3 Docs] table col ${c} drift between rows ${rIdx - 1} and ${rIdx}`);
					}
				}
			}

			// Fast scroll & sticky TOC pixel verification
			const wheelP95 = await probe.wheelBurst(12, 52);
			assert(wheelP95 < 90, `[Site 3 Docs] scroll p95 too high: ${wheelP95}ms`);
			const scrollY = await probe.evalJson(`Math.round(window.scrollY)`);
			assert(scrollY > 300, `[Site 3 Docs] expected scrollY > 300, got ${scrollY}`);

			// Pixel check after scroll: sticky TOC card remains painted at top:16px with #f6f8fa = rgb(246, 248, 250)
			const shot = await probe.screenshot();
			const tocPx = sampleCssPixel(shot, d3.toc.x + 8, 24, 2.0);
			assert(rgbClose(tocPx, [246, 248, 250], 10), `[Site 3 Docs] sticky TOC background pixel mismatch after scroll=${scrollY}: got rgba(${tocPx.join(",")})`);

			const rss = recordRss("docs");
			assert(rss < 450, `[Site 3 Docs] RSS exceeded 450 MB: ${rss} MB`);
			console.log(`    PASS site 3/5 docs (load=${nav.loadMs}ms, els=${d3.elCount}, table=aligned, scrollY=${scrollY}, stickyToc=ok, wheelP95=${wheelP95}ms, RSS=${rss}MB)`);
		}

		// ---- Site 4: Media & Card Grid ----
		{
			const nav = await probe.navigate(`${baseUrl}/golden/media`);
			assert(nav.errors === 0, `[Site 4 Media] JS errors: ${nav.errors}`);
			await sleep(120); // allow local poster/card PNGs to finish decoding & painting

			const m4 = await probe.evalJson(`(() => {
				const r = id => {
					const b = document.getElementById(id).getBoundingClientRect();
					return { x: Math.round(b.left), y: Math.round(b.top), w: Math.round(b.width), h: Math.round(b.height), right: Math.round(b.right), bottom: Math.round(b.bottom) };
				};
				return {
					vFallback: r("video-fallback"),
					vSized: r("video-sized"),
					maskBanner: r("mask-banner"),
					c0: r("mcard-0"), c1: r("mcard-1"), c2: r("mcard-2"), c3: r("mcard-3")
				};
			})()`);

			// <video> replaced-element sizing: 300x150 default fallback & 320x180 aspect-ratio: 16/9 with poster
			assert(Math.abs(m4.vFallback.w - 300) <= 2 && Math.abs(m4.vFallback.h - 150) <= 2,
				`[Site 4 Media] <video> default fallback expected 300x150, got ${m4.vFallback.w}x${m4.vFallback.h}`);
			assert(Math.abs(m4.vSized.w - 320) <= 2 && Math.abs(m4.vSized.h - 180) <= 2,
				`[Site 4 Media] <video poster> aspect-ratio 16/9 expected 320x180, got ${m4.vSized.w}x${m4.vSized.h}`);
			assert(m4.maskBanner.w >= 800 && m4.maskBanner.h >= 70, `[Site 4 Media] mask-image banner collapsed: ${m4.maskBanner.w}x${m4.maskBanner.h}`);

			// 3-column CSS Grid card layout
			assert(Math.abs(m4.c0.y - m4.c1.y) <= 2 && Math.abs(m4.c1.y - m4.c2.y) <= 2,
				`[Site 4 Media] media grid row 0 misaligned: y=[${m4.c0.y},${m4.c1.y},${m4.c2.y}]`);
			assert(m4.c1.x > m4.c0.right && m4.c2.x > m4.c1.right, `[Site 4 Media] media grid columns overlapped`);
			assert(m4.c3.y > m4.c0.bottom, `[Site 4 Media] media grid row 1 did not wrap below row 0`);

			// Pixel check: <video poster> center matches solid poster RGB(220, 72, 40)
			const shot = await probe.screenshot();
			const posterPx = sampleCssPixel(shot, m4.vSized.x + m4.vSized.w / 2, m4.vSized.y + m4.vSized.h / 2, 2.0);
			assert(rgbClose(posterPx, [220, 72, 40], 18),
				`[Site 4 Media] <video poster> pixel mismatch: expected ~(220,72,40), got rgba(${posterPx.join(",")})`);

			// Scroll through masked cards and assert flat RSS (guards against mask/bitmap scroll leaks)
			const rssBeforeScroll = probe.rssMb();
			const wheelP95 = await probe.wheelBurst(14, 56);
			assert(wheelP95 < 90, `[Site 4 Media] scroll p95 too high: ${wheelP95}ms`);
			await sleep(100);
			const rssAfterScroll = recordRss("media");
			const scrollRssDelta = rssAfterScroll - rssBeforeScroll;
			assert(scrollRssDelta <= 60, `[Site 4 Media] RSS spiked during masked scroll: +${scrollRssDelta}MB (${rssBeforeScroll} -> ${rssAfterScroll}MB)`);

			console.log(
				`    PASS site 4/5 media (load=${nav.loadMs}ms, videoFallback=${m4.vFallback.w}x${m4.vFallback.h}, ` +
				`video16x9=${m4.vSized.w}x${m4.vSized.h}, wheelP95=${wheelP95}ms, scrollRssDelta=${scrollRssDelta >= 0 ? "+" : ""}${scrollRssDelta}MB, RSS=${rssAfterScroll}MB)`
			);
		}

		// ---- Site 5: Form-Heavy App ----
		{
			const nav = await probe.navigate(`${baseUrl}/golden/forms`);
			assert(nav.errors === 0, `[Site 5 Forms] JS errors: ${nav.errors}`);

			const f5 = await probe.evalJson(`(() => {
				const r = id => {
					const b = document.getElementById(id).getBoundingClientRect();
					return { x: Math.round(b.left), y: Math.round(b.top), w: Math.round(b.width), h: Math.round(b.height) };
				};
				const rects = {
					name: r("f-name"),
					email: r("f-email"),
					role: r("f-role"),
					notes: r("f-notes"),
					agree: r("f-agree"),
					news: r("f-news"),
					planFree: r("f-plan-free"),
					planPro: r("f-plan-pro"),
					submit: r("f-submit")
				};
				// Interactive JS updates + form submission
				document.getElementById("f-name").value = "Grace Hopper";
				document.getElementById("f-email").value = "grace@example.org";
				document.getElementById("f-role").value = "designer";
				document.getElementById("f-notes").value = "Updated via gate";
				document.getElementById("f-agree").checked = false;
				document.getElementById("f-news").checked = true;
				document.getElementById("f-plan-pro").checked = true;
				document.getElementById("app-form").dispatchEvent(new Event("submit", { cancelable: true }));
				return {
					rects,
					submits: window.__formSubmits,
					result: JSON.parse(document.getElementById("form-result").textContent)
				};
			})()`);

			for (const k of ["name", "email", "role", "notes"]) {
				assert(f5.rects[k].w >= 200 && f5.rects[k].h >= 24,
					`[Site 5 Forms] control #f-${k} collapsed: ${f5.rects[k].w}x${f5.rects[k].h}`);
			}
			for (const k of ["agree", "news", "planFree", "planPro"]) {
				assert(f5.rects[k].w >= 12 && f5.rects[k].h >= 12,
					`[Site 5 Forms] checkbox/radio ${k} collapsed: ${f5.rects[k].w}x${f5.rects[k].h}`);
			}
			assert(f5.rects.submit.w >= 80 && f5.rects.submit.h >= 28,
				`[Site 5 Forms] submit button collapsed: ${f5.rects.submit.w}x${f5.rects.submit.h}`);
			assert(f5.submits === 1, `[Site 5 Forms] submit handler did not run (submits=${f5.submits})`);
			assert(f5.result.name === "Grace Hopper" && f5.result.email === "grace@example.org",
				`[Site 5 Forms] text/email values mismatch: ${JSON.stringify(f5.result)}`);
			assert(f5.result.role === "designer" && f5.result.notes === "Updated via gate",
				`[Site 5 Forms] select/textarea values mismatch: ${JSON.stringify(f5.result)}`);
			assert(f5.result.agree === false && f5.result.news === true && f5.result.plan === "pro",
				`[Site 5 Forms] checkbox/radio values mismatch: ${JSON.stringify(f5.result)}`);

			// Pixel check: submit button accent background #0969da = rgb(9, 105, 218)
			const shot = await probe.screenshot();
			const btnPx = sampleCssPixel(shot, f5.rects.submit.x + 8, f5.rects.submit.y + 8, 2.0);
			assert(rgbClose(btnPx, [9, 105, 218], 18),
				`[Site 5 Forms] submit button pixel mismatch: expected ~(9,105,218), got rgba(${btnPx.join(",")})`);

			const rss = recordRss("forms");
			console.log(`    PASS site 5/5 forms (load=${nav.loadMs}ms, controls=9/9 ok, submits=${f5.submits}, RSS=${rss}MB)`);
		}

		// ---- Cross-site RSS ceiling & repeat-navigation stability check ----
		const formsRssMb = probe.rssMb();
		const revisit = await probe.navigate(`${baseUrl}/golden/marketing`);
		assert(revisit.errors === 0, `[Cross-site revisit] JS errors: ${revisit.errors}`);
		const settledRssMb = recordRss("revisit");
		const revisitDeltaMb = settledRssMb - formsRssMb;
		assert(peakRssMb < 450, `Cross-site peak RSS exceeded 450 MB: ${peakRssMb} MB (${rssTrail.join(", ")})`);
		assert(settledRssMb < 360, `Cross-site settled RSS exceeded 360 MB: ${settledRssMb} MB (${rssTrail.join(", ")})`);
		assert(revisitDeltaMb <= 30, `Cross-site revisit RSS leaked +${revisitDeltaMb} MB (${formsRssMb} -> ${settledRssMb} MB)`);
		console.log(`    PASS cross-site RSS ceiling (peak=${peakRssMb}MB, settled=${settledRssMb}MB, revisitDelta=${revisitDeltaMb >= 0 ? "+" : ""}${revisitDeltaMb}MB, trail=[${rssTrail.join(", ")}])`);

		// ---- Nested Frameset & Targeted Frame Navigation ----
		{
			probe.frameNavs.length = 0;
			const nav = await probe.navigate(`${baseUrl}/golden/frameset`);
			assert(nav.errors === 0, `[Frameset] JS errors: ${nav.errors}`);
			await sleep(150);

			const fsInfo = await probe.evalJson(`(() => {
				const r = el => {
					const b = el.getBoundingClientRect();
					return [Math.round(b.left), Math.round(b.top), Math.round(b.width), Math.round(b.height)];
				};
				const fs = document.querySelectorAll("frame");
				const nf = document.getElementById("nf");
				return {
					count: frames.length,
					corner: r(fs[0]),
					top: r(fs[1]),
					main: r(fs[2]),
					nf: nf ? r(nf) : [0, 0, 0, 0],
					mainUrl: frames.main ? frames.main.document.URL : ""
				};
			})()`);

			assert(fsInfo.count === 3, `[Frameset] expected 3 frames, got ${fsInfo.count}`);
			assert(JSON.stringify(fsInfo.corner) === "[0,0,100,70]", `[Frameset] corner rect mismatch: ${JSON.stringify(fsInfo.corner)}`);
			assert(JSON.stringify(fsInfo.top) === "[106,0,1134,70]", `[Frameset] top rect mismatch: ${JSON.stringify(fsInfo.top)}`);
			assert(JSON.stringify(fsInfo.main) === "[0,76,1240,660]", `[Frameset] main rect mismatch: ${JSON.stringify(fsInfo.main)}`);
			assert(fsInfo.nf[2] === 0 && fsInfo.nf[3] === 0, `[Frameset] <noframes> should not render: ${JSON.stringify(fsInfo.nf)}`);
			assert(fsInfo.mainUrl.endsWith("/golden/fs/a.html"), `[Frameset] initial main URL mismatch: ${fsInfo.mainUrl}`);

			const shotA = await probe.screenshot();
			const cornerPx = sampleCssPixel(shotA, 50, 35, 2.0);
			const borderPx = sampleCssPixel(shotA, 103, 35, 2.0);
			const mainAPx = sampleCssPixel(shotA, 200, 150, 2.0);
			assert(rgbClose(cornerPx, [30, 58, 138], 18), `[Frameset] corner pixel mismatch: rgba(${cornerPx.join(",")})`);
			assert(rgbClose(borderPx, [208, 208, 208], 18), `[Frameset] border pixel mismatch: rgba(${borderPx.join(",")})`);
			assert(rgbClose(mainAPx, [21, 128, 61], 18), `[Frameset] main A pixel mismatch: rgba(${mainAPx.join(",")})`);

			// Click <a href="b.html" target="main"> inside top frame
			probe.send({ t: "pdown", pid: 1, x: 140, y: 35, b: 1, m: 0 });
			probe.send({ t: "pup", pid: 1, x: 140, y: 35, b: 1 });
			const t0 = performance.now();
			while (probe.frameNavs.length === 0 && performance.now() - t0 < 5000) await sleep(20);
			assert(probe.frameNavs.length >= 1, `[Frameset] clicking target="main" link did not emit frame_nav`);
			const navEvt = probe.frameNavs[0];
			assert(navEvt.url.endsWith("/golden/fs/b.html") && navEvt.prev.endsWith("/golden/fs/a.html"),
				`[Frameset] unexpected frame_nav: ${JSON.stringify(navEvt)}`);

			let mainUrlB = "";
			const t1 = performance.now();
			while (performance.now() - t1 < 5000) {
				mainUrlB = await probe.evalJson(`frames.main.document.URL`);
				if (mainUrlB.endsWith("/golden/fs/b.html")) break;
				await sleep(25);
			}
			assert(mainUrlB.endsWith("/golden/fs/b.html"), `[Frameset] main frame did not load b.html: ${mainUrlB}`);
			const topPath = await probe.evalJson(`location.pathname`);
			assert(topPath === "/golden/frameset", `[Frameset] top location changed unexpectedly: ${topPath}`);
			await sleep(120);

			const shotB = await probe.screenshot();
			const mainBPx = sampleCssPixel(shotB, 200, 150, 2.0);
			assert(rgbClose(mainBPx, [185, 28, 28], 18), `[Frameset] main B pixel mismatch: rgba(${mainBPx.join(",")})`);

			// Traverse subframe history Back via frame_nav command
			probe.send({ t: "frame_nav", pid: 1, key: navEvt.key, url: navEvt.prev });
			let mainUrlBack = "";
			const t2 = performance.now();
			while (performance.now() - t2 < 5000) {
				mainUrlBack = await probe.evalJson(`frames.main.document.URL`);
				if (mainUrlBack.endsWith("/golden/fs/a.html")) break;
				await sleep(25);
			}
			assert(mainUrlBack.endsWith("/golden/fs/a.html"), `[Frameset] frame_nav Back did not restore a.html: ${mainUrlBack}`);

			const rss = recordRss("frameset");
			assert(rss < 360, `[Frameset] RSS exceeded 360 MB: ${rss} MB`);
			console.log(`    PASS frameset (load=${nav.loadMs}ms, rects=ok, target=main ok, back=ok, RSS=${rss}MB)`);
		}
	} finally {
		probe.close();
	}
}

const tStart = performance.now();
try {
	const baseUrl = await startServer();
	await runChromeSmoke(baseUrl);
	await runSignIn(baseUrl);
	ensureProbeBuilt();
	await runSandbox(baseUrl);
	await runStressGate(baseUrl);
	await runGoldenSiteGate(baseUrl);
	const totalSec = ((performance.now() - tStart) / 1000).toFixed(1);
	console.log(`ALL BROWSER QUALITY GATES PASSED (${totalSec}s)`);
} finally {
	cleanup();
}
