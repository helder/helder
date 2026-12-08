// What a confined content process can still reach: the program run with --helder-sandbox-check, which
// enters the sandbox as a tab's process does, then tries. Also alone: node tests/browser/sandbox.mjs <browser>
import { spawn } from "node:child_process";
import * as crypto from "node:crypto";
import * as fs from "node:fs";
import * as net from "node:net";
import * as os from "node:os";
import * as path from "node:path";

export async function checkSandbox(bin) {
	const home = fs.mkdtempSync(path.join(os.homedir(), ".helder-sandbox-"));
	const frames = fs.mkdtempSync(path.join(os.tmpdir(), "helder-sandbox-"));
	const secret = path.join(home, "secret");
	fs.writeFileSync(secret, "secret");
	const server = net.createServer(s => s.end());
	await new Promise(r => server.listen(0, "127.0.0.1", r));
	const run = flags => new Promise((resolve, reject) => {
		const p = spawn(bin, ["--helder-web-content", ...flags, `--frame-dir=${frames}`, `--helder-sandbox-check=${server.address().port}:${secret}`]);
		let out = "", err = "";
		p.stdout.on("data", d => out += d);
		p.stderr.on("data", d => err += d);
		p.on("exit", code => {
			try {
				resolve(JSON.parse(out));
			} catch {
				reject(new Error(`sandbox check: exit ${code}\n${out}${err}`));
			}
		});
	});
	try {
		const confined = await run([]);
		const intact = fs.existsSync(secret) && !fs.existsSync(path.join(home, "written"));
		// (the same without a sandbox: what is tried works)
		const open = await run(["--no-sandbox"]);
		return { ...confined, intact, open: open.through };
	} finally {
		server.close();
		fs.rmSync(home, { recursive: true, force: true });
		fs.rmSync(frames, { recursive: true, force: true });
	}
}

// ---- What a page of a confined process still has, all of it asked of the browser: its storage, its cookies, the
// network. Each page says what it found; `other` is the same server as another site ----

export const reports = {};
export const asked = [];

const script = (port, other) => `
	const say = (name, value) => fetch("/sandbox/report?" + name, { method: "POST", body: JSON.stringify(value) });
	const done = r => new Promise((ok, no) => { r.onsuccess = () => ok(r.result); r.onerror = () => no(r.error); });
	const within = p => Promise.race([p, new Promise(ok => setTimeout(ok, 3000, "late"))]).catch(e => "error: " + e.name);
	async function store(write) {
		const open = indexedDB.open("db", 1);
		open.onupgradeneeded = () => open.result.createObjectStore("s", { keyPath: "id" }).createIndex("by", "n");
		const db = await done(open), s = db.transaction("s", "readwrite").objectStore("s");
		if (write) for (const id of [1, 2, 3]) s.put({ id, n: -id, at: new Date(id) });
		const all = await done(s.index("by").getAll());
		db.close();
		return all.map(v => [v.id, v.at.getTime()]);
	}
	async function first() {
		localStorage.setItem("kept", "yes");
		localStorage.setItem("gone", "1");
		localStorage.removeItem("gone");
		document.cookie = "script=1; path=/";
		const xhr = new XMLHttpRequest();
		const text = url => fetch(url, { credentials: "include" }).then(r => r.text());
		await say("first", {
			cookie: document.cookie,
			stored: await within(store(true)),
			fetch: await within(text("/sandbox/echo")),
			xhr: await within(new Promise(ok => { xhr.onload = () => ok(xhr.responseText); xhr.open("POST", "/sandbox/echo"); xhr.send("x"); })),
			after: document.cookie,
			closed: await within(text("${other}/sandbox/echo")),
			open: await within(text("${other}/sandbox/echo?cors")),
			events: await within(new Promise(ok => { const e = new EventSource("/sandbox/events"); e.onmessage = m => { e.close(); ok(m.data); }; })),
			socket: await within(new Promise((ok, no) => { const w = new WebSocket("ws://127.0.0.1:${port}/sandbox/socket"); w.onmessage = m => { w.close(); ok(m.data); }; w.onerror = () => no(new Error("socket")); }))
		});
		location.href = "/sandbox/again";
	}
	async function again() {
		await say("again", { kept: localStorage.getItem("kept"), gone: localStorage.getItem("gone"), stored: await within(store(false)), cookie: document.cookie });
		location.href = "/sandbox/away";
	}
	async function there() {
		await say("there", { at: location.host, kept: localStorage.getItem("kept"), cookie: document.cookie });
		document.title = "There";
	}`;

export function serveSandbox(req, res, page) {
	const port = req.socket.localPort, other = `http://localhost:${port}`, cookie = req.headers.cookie ?? "";
	asked.push({ page, host: req.headers.host, cookie });
	let body = "";
	req.on("data", d => body += d);
	req.on("end", () => {
		const headers = { "Content-Type": "text/plain" };
		if (page === "report") reports[req.url.split("?")[1]] = JSON.parse(body);
		else if (page === "away") return res.writeHead(302, { Location: `${other}/sandbox/there` }).end();
		else if (page === "echo") {
			if (req.url.endsWith("?cors")) Object.assign(headers, { "Access-Control-Allow-Origin": req.headers.origin, "Access-Control-Allow-Credentials": "true" });
			return res.writeHead(200, { ...headers, "Set-Cookie": "late=1; path=/" }).end(`${req.method} ${body} ${cookie.split("; ").sort().join("; ")}`);
		} else if (page === "events") return res.writeHead(200, { "Content-Type": "text/event-stream" }).end("data: event\n\n");
		else return res.writeHead(200, { "Content-Type": "text/html", ...(page === "first" && { "Set-Cookie": ["hidden=1; path=/; HttpOnly", "seen=1; path=/"] }) })
			.end(`<!doctype html><title>${page}</title><script>${script(port, other)}\n${page}()</script>`);
		res.writeHead(200, headers).end();
	});
}

// (one message, unmasked as a server's is)
export function serveSocket(req, socket) {
	const key = crypto.createHash("sha1").update(`${req.headers["sec-websocket-key"]}258EAFA5-E914-47DA-95CA-C5AB0DC85B11`).digest("base64");
	socket.on("error", () => {});
	socket.write(`HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: ${key}\r\n\r\n`);
	socket.write(Buffer.from([0x81, 6, ...Buffer.from("socket")]));
	socket.on("data", () => socket.end());
}

if (process.argv[1] === import.meta.filename) console.log(JSON.stringify(await checkSandbox(path.resolve(process.argv[2])), null, 2));
