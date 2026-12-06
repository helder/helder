import { spawn } from "node:child_process";
import fs from "node:fs";
import { createRequire } from "node:module";
import path from "node:path";
import { fileURLToPath } from "node:url";

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const require = createRequire(import.meta.url);

const EMPTY_BUFFER = Buffer.alloc(0);
const BIN_NAME = process.platform === "win32" ? "helder-headless.exe" : "helder-headless";

// ---- Binary Discovery ----

/**
 * Resolve the native `helder-headless` binary path.
 * Order:
 *  1. Explicit `binaryPath` or `process.env.HELDER_HEADLESS_BIN`
 *  2. Optional platform package `@helder.build/headless-<platform>-<arch>`
 *  3. Local dev binary `apps/headless/bin/helder-headless`
 */
export function resolveBinary(binaryPath) {
	const explicit = binaryPath || process.env.HELDER_HEADLESS_BIN;
	if (explicit) {
		const resolved = path.resolve(explicit);
		if (fs.existsSync(resolved)) return resolved;
		throw new Error(
			`@helder.build/headless: binary not found at "${resolved}"` +
			(binaryPath ? " (from binaryPath option)" : " (from HELDER_HEADLESS_BIN)")
		);
	}

	const pkgName = `@helder.build/headless-${process.platform}-${process.arch}`;
	try {
		const pkgJsonPath = require.resolve(`${pkgName}/package.json`);
		const pkgDir = path.dirname(pkgJsonPath);
		const pkgCandidates = [
			path.join(pkgDir, "bin", BIN_NAME),
			path.join(pkgDir, BIN_NAME),
		];
		for (const candidate of pkgCandidates) {
			if (fs.existsSync(candidate)) return candidate;
		}
		const pkgEntry = require.resolve(pkgName);
		if (pkgEntry && fs.existsSync(pkgEntry) && !pkgEntry.endsWith(".js") && !pkgEntry.endsWith(".mjs") && !pkgEntry.endsWith(".cjs")) {
			return pkgEntry;
		}
	} catch {
		// Platform package not installed; fall through to local dev binary.
	}

	const localDev = path.join(__dirname, "bin", BIN_NAME);
	if (fs.existsSync(localDev)) return localDev;

	throw new Error(
		`@helder.build/headless: could not locate native binary "${BIN_NAME}". ` +
		`Checked HELDER_HEADLESS_BIN, optional package "${pkgName}", and local binary "${localDev}".`
	);
}

// ---- Framed Binary Stream Reader ----

/**
 * Incremental stdout framing parser for the persistent worker wire protocol:
 *   - 1 UTF-8 JSON header line terminated by `\n`
 *   - If `header.bytes > 0`, followed by EXACTLY `header.bytes` raw bytes.
 *
 * Handles arbitrary chunk boundaries (1-byte chunks, split JSON lines,
 * split binary payloads, and multiple coalesced messages per chunk).
 */
export class FramedReader {
	constructor(onMessage, onError) {
		this._onMessage = onMessage;
		this._onError = onError;
		this._chunks = [];
		this._totalLen = 0;
		this._state = "header";
		this._header = null;
		this._needed = 0;
	}

	push(chunk) {
		if (!chunk || chunk.length === 0) return;
		const buf = Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk);
		this._chunks.push(buf);
		this._totalLen += buf.length;

		while (true) {
			if (this._state === "header") {
				const nlOffset = this._findByte(0x0a);
				if (nlOffset < 0) return;
				const lineBuf = this._consume(nlOffset + 1);
				let end = lineBuf.length - 1;
				if (end > 0 && lineBuf[end - 1] === 0x0d) end--;
				if (end === 0) continue; // skip empty keepalive lines
				let header;
				try {
					header = JSON.parse(lineBuf.subarray(0, end).toString("utf8"));
				} catch (err) {
					this._onError(new Error(`Invalid JSON header from worker: ${err.message}`));
					return;
				}
				const bytes = Number(header.bytes) || 0;
				if (bytes > 0) {
					this._state = "payload";
					this._header = header;
					this._needed = bytes;
				} else {
					this._onMessage(header, EMPTY_BUFFER);
				}
			} else {
				if (this._totalLen < this._needed) return;
				const payload = this._consume(this._needed);
				const header = this._header;
				this._header = null;
				this._needed = 0;
				this._state = "header";
				this._onMessage(header, payload);
			}
		}
	}

	_findByte(byte) {
		let offset = 0;
		for (let i = 0; i < this._chunks.length; i++) {
			const idx = this._chunks[i].indexOf(byte);
			if (idx >= 0) return offset + idx;
			offset += this._chunks[i].length;
		}
		return -1;
	}

	_consume(n) {
		if (n === 0) return EMPTY_BUFFER;
		this._totalLen -= n;

		const first = this._chunks[0];
		if (first.length === n) {
			this._chunks.shift();
			return first;
		}
		if (first.length > n) {
			const out = first.subarray(0, n);
			this._chunks[0] = first.subarray(n);
			return out;
		}

		const out = Buffer.allocUnsafe(n);
		let written = 0;
		while (written < n) {
			const c = this._chunks[0];
			const take = Math.min(c.length, n - written);
			c.copy(out, written, 0, take);
			written += take;
			if (take === c.length) {
				this._chunks.shift();
			} else {
				this._chunks[0] = c.subarray(take);
			}
		}
		return out;
	}
}

// ---- Input & Option Normalization ----

const URL_RE = /^(?:https?:\/\/|file:\/\/|data:|about:)/i;

function normalizeInput(input) {
	if (input instanceof URL) {
		return { url: input.href };
	}
	if (typeof input === "string") {
		const trimmed = input.trimStart();
		if (URL_RE.test(trimmed)) {
			return { url: trimmed.trim() };
		}
		return { html: input };
	}
	if (input && typeof input === "object") {
		if (typeof input.url === "string") return { url: input.url };
		if (input.url instanceof URL) return { url: input.url.href };
		if (typeof input.html === "string") return { html: input.html };
	}
	throw new TypeError("@helder.build/headless: input must be an HTML string, URL, or { html | url }");
}

function pickDefined(obj, keys) {
	const out = {};
	if (!obj) return out;
	for (const k of keys) {
		if (obj[k] !== undefined) out[k] = obj[k];
	}
	return out;
}

const PNG_KEYS = [
	"width", "height", "scale", "fullPage", "js", "waitMs", "waitFor",
	"css", "fonts", "dark", "background", "quality", "clip", "baseUrl"
];

const PDF_KEYS = [
	"format", "width", "height", "landscape", "margin", "scale", "js",
	"waitMs", "waitFor", "css", "fonts", "printBackground", "baseUrl",
	"headerTemplate", "footerTemplate"
];

const TREE_KEYS = [
	"width", "height", "scale", "js", "waitMs", "waitFor", "css", "baseUrl"
];

const FRAMES_KEYS = [
	"width", "height", "scale", "fps", "duration", "count", "startTime",
	"js", "css", "fonts", "dark", "background", "baseUrl"
];

const EVAL_KEYS = [
	"width", "height", "scale", "js", "waitMs", "waitFor", "css", "baseUrl"
];

// ---- Persistent Worker Process ----

class WorkerProcess {
	constructor(binaryPath, { unrefIdle = false, defaultTimeoutMs = 60000 } = {}) {
		this.binaryPath = binaryPath;
		this._unrefIdle = unrefIdle;
		this._defaultTimeoutMs = defaultTimeoutMs;
		this._nextId = 1;
		this._pending = new Map();
		this._stderrChunks = [];
		this._stderrLen = 0;
		this.exited = false;
		this.closing = false;

		this.proc = spawn(binaryPath, ["--worker"], {
			stdio: ["pipe", "pipe", "pipe"]
		});

		if (this._unrefIdle) {
			this._applyIdleUnref();
		}

		this._reader = new FramedReader(
			(header, payload) => this._handleMessage(header, payload),
			(err) => this._failAllAndKill(err)
		);

		this.proc.stdout.on("data", chunk => this._reader.push(chunk));

		this.proc.stderr.on("data", chunk => {
			const buf = Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk);
			this._stderrChunks.push(buf);
			this._stderrLen += buf.length;
			while (this._stderrLen > 8192 && this._stderrChunks.length > 1) {
				const dropped = this._stderrChunks.shift();
				this._stderrLen -= dropped.length;
			}
		});

		this.proc.on("error", err => {
			this.exited = true;
			this._failAll(new Error(`Worker process error: ${err.message}`));
		});

		this.proc.on("exit", (code, signal) => {
			this.exited = true;
			if (this._pending.size > 0) {
				const stderr = this.stderrTail();
				const detail = signal ? `signal ${signal}` : `exit code ${code}`;
				const msg = `Worker exited unexpectedly (${detail})` + (stderr ? `\n${stderr}` : "");
				this._failAll(new Error(msg));
			}
		});

		this.proc.stdin.on("error", () => {
			// Handled via exit/pending failure.
		});
	}

	get pid() {
		return this.proc.pid;
	}

	get activeCount() {
		return this._pending.size;
	}

	get alive() {
		return !this.exited && !this.closing;
	}

	stderrTail() {
		if (this._stderrChunks.length === 0) return "";
		return Buffer.concat(this._stderrChunks).toString("utf8").trim();
	}

	_applyIdleUnref() {
		if (!this._unrefIdle || this.exited) return;
		if (this._pending.size === 0) {
			this.proc.unref?.();
			this.proc.stdout?.unref?.();
			this.proc.stderr?.unref?.();
			this.proc.stdin?.unref?.();
		} else {
			this.proc.ref?.();
			this.proc.stdout?.ref?.();
			this.proc.stderr?.ref?.();
			this.proc.stdin?.ref?.();
		}
	}

	_handleMessage(header, payload) {
		const id = header.id;
		const entry = this._pending.get(id);
		if (!entry) return;

		if (entry.stream) {
			if (header.ok === false) {
				this._pending.delete(id);
				if (entry.timer) clearTimeout(entry.timer);
				this._applyIdleUnref();
				entry.onError(new Error(header.error || "Worker streaming error"));
				return;
			}
			if (header.done) {
				this._pending.delete(id);
				if (entry.timer) clearTimeout(entry.timer);
				this._applyIdleUnref();
				entry.onDone(header);
				return;
			}
			entry.onChunk(header, payload);
			return;
		}

		this._pending.delete(id);
		if (entry.timer) clearTimeout(entry.timer);
		this._applyIdleUnref();

		if (header.ok === false) {
			entry.reject(new Error(header.error || `Worker error for op "${entry.op}"`));
		} else {
			entry.resolve({ header, payload });
		}
	}

	_failAll(err) {
		for (const [, entry] of this._pending) {
			if (entry.timer) clearTimeout(entry.timer);
			if (entry.stream) {
				entry.onError(err);
			} else {
				entry.reject(err);
			}
		}
		this._pending.clear();
		this._applyIdleUnref();
	}

	_failAllAndKill(err) {
		this._failAll(err);
		try { this.proc.kill("SIGKILL"); } catch {}
	}

	request(op, params = {}, timeoutMs = this._defaultTimeoutMs) {
		if (!this.alive) {
			return Promise.reject(new Error(`Worker is not running (op "${op}")`));
		}
		const id = this._nextId++;
		const msg = { id, op, ...params };

		return new Promise((resolve, reject) => {
			let timer = null;
			if (timeoutMs > 0) {
				timer = setTimeout(() => {
					this._pending.delete(id);
					this._applyIdleUnref();
					reject(new Error(`Worker request "${op}" timed out after ${timeoutMs}ms`));
				}, timeoutMs);
				timer.unref?.();
			}
			this._pending.set(id, { op, stream: false, resolve, reject, timer });
			this._applyIdleUnref();
			this.proc.stdin.write(JSON.stringify(msg) + "\n");
		});
	}

	stream(op, params = {}, timeoutMs = this._defaultTimeoutMs) {
		if (!this.alive) {
			throw new Error(`Worker is not running (op "${op}")`);
		}
		const id = this._nextId++;
		const msg = { id, op, ...params };

		const queue = [];
		let waiting = null;
		let done = false;
		let streamErr = null;

		const wake = () => {
			if (waiting) {
				const fn = waiting;
				waiting = null;
				fn();
			}
		};

		let timer = null;
		const entry = {
			op,
			stream: true,
			timer: null,
			onChunk: (header, payload) => {
				queue.push({ header, payload });
				wake();
			},
			onDone: () => {
				done = true;
				wake();
			},
			onError: (err) => {
				streamErr = err;
				done = true;
				wake();
			}
		};

		if (timeoutMs > 0) {
			timer = setTimeout(() => {
				this._pending.delete(id);
				this._applyIdleUnref();
				streamErr = new Error(`Worker stream "${op}" timed out after ${timeoutMs}ms`);
				done = true;
				wake();
			}, timeoutMs);
			timer.unref?.();
			entry.timer = timer;
		}

		this._pending.set(id, entry);
		this._applyIdleUnref();
		this.proc.stdin.write(JSON.stringify(msg) + "\n");

		const self = this;
		return (async function* () {
			try {
				while (true) {
					while (queue.length > 0) {
						yield queue.shift();
					}
					if (streamErr) throw streamErr;
					if (done) return;
					await new Promise(resolve => { waiting = resolve; });
				}
			} finally {
				if (!done) {
					// Caller broke out early; clean up pending entry.
					self._pending.delete(id);
					if (entry.timer) clearTimeout(entry.timer);
					self._applyIdleUnref();
				}
			}
		})();
	}

	async close() {
		if (this.exited) return;
		this.closing = true;
		try {
			await Promise.race([
				this.request("close", {}, 1000).catch(() => {}),
				new Promise(r => setTimeout(r, 1000))
			]);
		} catch {}

		if (!this.exited) {
			try { this.proc.stdin.end(); } catch {}
			try { this.proc.kill("SIGTERM"); } catch {}
			await new Promise(resolve => {
				if (this.exited) return resolve();
				const killTimer = setTimeout(() => {
					try { this.proc.kill("SIGKILL"); } catch {}
					resolve();
				}, 1500);
				killTimer.unref?.();
				this.proc.once("exit", () => {
					clearTimeout(killTimer);
					resolve();
				});
			});
		}
	}
}

// ---- Layer 2: Renderer Pool ----

export class Renderer {
	constructor(opts = {}) {
		this._concurrency = Math.max(1, Math.floor(opts.concurrency ?? 1));
		this._binaryPathOption = opts.binaryPath;
		this._resolvedBinary = null;
		this._unrefIdle = Boolean(opts.unrefIdle);
		this._timeoutMs = opts.timeoutMs ?? 60000;
		this._workers = [];
		this._rrIndex = 0;
		this._closed = false;
	}

	get concurrency() {
		return this._concurrency;
	}

	get binaryPath() {
		if (!this._resolvedBinary) {
			this._resolvedBinary = resolveBinary(this._binaryPathOption);
		}
		return this._resolvedBinary;
	}

	get workerPids() {
		return this._workers.filter(w => w.alive && w.pid).map(w => w.pid);
	}

	_pickWorker() {
		if (this._closed) {
			throw new Error("@helder.build/headless: Renderer is closed");
		}
		const bin = this.binaryPath;

		// Replace any dead worker slots lazily or prune them.
		for (let i = this._workers.length - 1; i >= 0; i--) {
			if (!this._workers[i].alive) {
				this._workers.splice(i, 1);
			}
		}

		// Spawn a new worker if we haven't reached concurrency and all live workers are busy (or none exist).
		if (this._workers.length === 0) {
			const w = new WorkerProcess(bin, {
				unrefIdle: this._unrefIdle,
				defaultTimeoutMs: this._timeoutMs
			});
			this._workers.push(w);
			return w;
		}

		// Find least-busy live worker with round-robin tie-breaking.
		let best = null;
		let bestLoad = Infinity;
		const len = this._workers.length;
		for (let i = 0; i < len; i++) {
			const idx = (this._rrIndex + i) % len;
			const w = this._workers[idx];
			if (w.activeCount < bestLoad) {
				best = w;
				bestLoad = w.activeCount;
			}
		}

		if (bestLoad > 0 && this._workers.length < this._concurrency) {
			const w = new WorkerProcess(bin, {
				unrefIdle: this._unrefIdle,
				defaultTimeoutMs: this._timeoutMs
			});
			this._workers.push(w);
			this._rrIndex = (this._workers.length) % this._concurrency;
			return w;
		}

		this._rrIndex = (this._rrIndex + 1) % this._workers.length;
		return best;
	}

	async render(input, opts = {}) {
		const format = opts.format ?? "png";
		if (format === "png") return this.png(input, opts);
		if (format === "pdf") return this.pdf(input, opts);
		if (format === "tree") return this.tree(input, opts);
		throw new Error(`@helder.build/headless: unsupported format "${format}" (expected "png", "pdf", or "tree")`);
	}

	async png(input, opts = {}) {
		const worker = this._pickWorker();
		const params = { ...normalizeInput(input), ...pickDefined(opts, PNG_KEYS) };
		const { payload } = await worker.request("png", params, opts.timeoutMs ?? this._timeoutMs);
		return payload;
	}

	async pdf(input, opts = {}) {
		const worker = this._pickWorker();
		const params = { ...normalizeInput(input), ...pickDefined(opts, PDF_KEYS) };
		const { payload } = await worker.request("pdf", params, opts.timeoutMs ?? this._timeoutMs);
		return payload;
	}

	async tree(input, opts = {}) {
		const worker = this._pickWorker();
		const params = { ...normalizeInput(input), ...pickDefined(opts, TREE_KEYS) };
		const { header } = await worker.request("tree", params, opts.timeoutMs ?? this._timeoutMs);
		return header.data;
	}

	async *frames(input, opts = {}) {
		const worker = this._pickWorker();
		const params = { ...normalizeInput(input), ...pickDefined(opts, FRAMES_KEYS) };
		const stream = worker.stream("frames", params, opts.timeoutMs ?? this._timeoutMs);
		for await (const { header, payload } of stream) {
			yield {
				frame: header.frame,
				count: header.count,
				t: header.t,
				width: header.width,
				height: header.height,
				png: payload
			};
		}
	}

	async eval(input, expressionOrOpts, maybeOpts) {
		let expression;
		let opts;
		if (typeof expressionOrOpts === "string") {
			expression = expressionOrOpts;
			opts = maybeOpts || {};
		} else if (expressionOrOpts && typeof expressionOrOpts === "object") {
			expression = expressionOrOpts.expression ?? expressionOrOpts.script;
			opts = expressionOrOpts;
		}
		if (typeof expression !== "string") {
			throw new TypeError("@helder.build/headless: eval() requires an expression string");
		}
		const worker = this._pickWorker();
		const params = { ...normalizeInput(input), expression, ...pickDefined(opts, EVAL_KEYS) };
		const { header } = await worker.request("eval", params, opts.timeoutMs ?? this._timeoutMs);
		return header.data;
	}

	async stats() {
		if (this._workers.length === 0) {
			this._pickWorker();
		}
		const live = this._workers.filter(w => w.alive);
		const results = await Promise.all(
			live.map(async w => {
				const { header } = await w.request("stats", {}, 5000);
				return { pid: w.pid, ...(header.data || {}) };
			})
		);
		let renders = 0;
		let heapMb = 0;
		let uptimeMs = 0;
		for (const s of results) {
			renders += s.renders || 0;
			heapMb += s.heapMb || 0;
			if ((s.uptimeMs || 0) > uptimeMs) uptimeMs = s.uptimeMs || 0;
		}
		return {
			renders,
			heapMb: Math.round(heapMb * 100) / 100,
			uptimeMs,
			workers: results
		};
	}

	async close() {
		if (this._closed) return;
		this._closed = true;
		const workers = this._workers.splice(0);
		await Promise.all(workers.map(w => w.close()));
	}

	async [Symbol.asyncDispose]() {
		await this.close();
	}
}

// ---- Layer 1: Shared Default Renderer & Top-Level Helpers ----

let defaultRenderer = null;
let defaultRendererBin = null;
let exitHookRegistered = false;

function getDefaultRenderer(binaryPath) {
	const desiredBin = binaryPath || process.env.HELDER_HEADLESS_BIN || null;
	if (defaultRenderer && !defaultRenderer._closed && defaultRendererBin === desiredBin) {
		return defaultRenderer;
	}
	if (defaultRenderer && !defaultRenderer._closed) {
		defaultRenderer.close().catch(() => {});
	}
	defaultRendererBin = desiredBin;
	defaultRenderer = new Renderer({
		concurrency: 1,
		binaryPath: desiredBin || undefined,
		unrefIdle: true
	});
	if (!exitHookRegistered) {
		exitHookRegistered = true;
		process.once("exit", () => {
			if (defaultRenderer) {
				for (const w of defaultRenderer._workers) {
					try { w.proc.kill("SIGTERM"); } catch {}
				}
			}
		});
	}
	return defaultRenderer;
}

export async function closeDefaultRenderer() {
	if (defaultRenderer) {
		const r = defaultRenderer;
		defaultRenderer = null;
		defaultRendererBin = null;
		await r.close();
	}
}

export function render(input, opts = {}) {
	return getDefaultRenderer(opts.binaryPath).render(input, opts);
}

export function png(input, opts = {}) {
	return getDefaultRenderer(opts.binaryPath).png(input, opts);
}

export function pdf(input, opts = {}) {
	return getDefaultRenderer(opts.binaryPath).pdf(input, opts);
}

export function tree(input, opts = {}) {
	return getDefaultRenderer(opts.binaryPath).tree(input, opts);
}

export function frames(input, opts = {}) {
	return getDefaultRenderer(opts.binaryPath).frames(input, opts);
}

// ---- VNode -> HTML Serializer & ImageResponse ----

const VOID_ELEMENTS = new Set([
	"area", "base", "br", "col", "embed", "hr", "img", "input",
	"link", "meta", "param", "source", "track", "wbr"
]);

const UNITLESS_CSS = new Set([
	"animationIterationCount", "aspectRatio", "borderImageOutset", "borderImageSlice",
	"borderImageWidth", "boxFlex", "boxFlexGroup", "boxOrdinalGroup", "columnCount",
	"columns", "flex", "flexGrow", "flexPositive", "flexShrink", "flexNegative",
	"flexOrder", "gridArea", "gridRow", "gridRowEnd", "gridRowSpan", "gridRowStart",
	"gridColumn", "gridColumnEnd", "gridColumnSpan", "gridColumnStart", "fontWeight",
	"lineClamp", "lineHeight", "opacity", "order", "orphans", "scale", "tabSize",
	"widows", "zIndex", "zoom", "fillOpacity", "floodOpacity", "stopOpacity",
	"strokeDasharray", "strokeDashoffset", "strokeMiterlimit", "strokeOpacity",
	"strokeWidth"
]);

const REACT_FRAGMENT = Symbol.for("react.fragment");

function escapeHtml(str) {
	return String(str)
		.replace(/&/g, "&amp;")
		.replace(/</g, "&lt;")
		.replace(/>/g, "&gt;")
		.replace(/"/g, "&quot;");
}

function styleObjectToString(style) {
	if (typeof style === "string") return style;
	if (!style || typeof style !== "object") return "";
	const parts = [];
	for (const [key, val] of Object.entries(style)) {
		if (val === null || val === undefined || val === false) continue;
		const cssKey = key.startsWith("--")
			? key
			: key.replace(/[A-Z]/g, m => "-" + m.toLowerCase());
		let cssVal;
		if (typeof val === "number" && val !== 0 && !key.startsWith("--") && !UNITLESS_CSS.has(key)) {
			cssVal = `${val}px`;
		} else {
			cssVal = String(val);
		}
		parts.push(`${cssKey}:${cssVal}`);
	}
	return parts.join(";");
}

export function vnodeToHtml(node) {
	if (node === null || node === undefined || typeof node === "boolean") {
		return "";
	}
	if (typeof node === "string" || typeof node === "number") {
		return escapeHtml(node);
	}
	if (Array.isArray(node)) {
		return node.map(vnodeToHtml).join("");
	}
	if (typeof node === "object" && "type" in node) {
		const { type, props } = node;
		const p = props || {};
		if (type === REACT_FRAGMENT || type === null || type === undefined) {
			return vnodeToHtml(p.children);
		}
		if (typeof type === "function") {
			return vnodeToHtml(type(p));
		}
		const tag = String(type);
		let attrs = "";
		for (const [k, v] of Object.entries(p)) {
			if (k === "children" || k === "key" || k === "ref" || k === "dangerouslySetInnerHTML") continue;
			if (v === null || v === undefined || v === false) continue;
			const attrName = k === "className" ? "class" : k === "htmlFor" ? "for" : k;
			if (attrName === "style" && typeof v === "object") {
				const s = styleObjectToString(v);
				if (s) attrs += ` style="${escapeHtml(s)}"`;
				continue;
			}
			if (v === true) {
				attrs += ` ${attrName}`;
			} else {
				attrs += ` ${attrName}="${escapeHtml(v)}"`;
			}
		}
		if (VOID_ELEMENTS.has(tag.toLowerCase())) {
			return `<${tag}${attrs}>`;
		}
		let inner = "";
		if (p.dangerouslySetInnerHTML && typeof p.dangerouslySetInnerHTML.__html === "string") {
			inner = p.dangerouslySetInnerHTML.__html;
		} else if (p.children !== undefined) {
			inner = vnodeToHtml(p.children);
		}
		return `<${tag}${attrs}>${inner}</${tag}>`;
	}
	return escapeHtml(String(node));
}

function wrapImageDocument(element, opts) {
	const raw = typeof element === "string" ? element : vnodeToHtml(element);
	if (/<!doctype\s+html|<html[\s>]/i.test(raw)) {
		return raw;
	}
	const width = opts.width ?? 1200;
	const height = opts.height ?? 630;
	const extraCss = opts.css ? `<style>${opts.css}</style>` : "";
	return (
		`<!doctype html><html><head><meta charset="utf-8">` +
		`<style>*{box-sizing:border-box}html,body{margin:0;padding:0;width:${width}px;height:${height}px;overflow:hidden}</style>` +
		`${extraCss}</head><body>${raw}</body></html>`
	);
}

/**
 * Drop-in `@vercel/og` / `next/og` compatible `Response` subclass.
 * Accepts an HTML string or a React-like VNode `{ type, props }`.
 */
export class ImageResponse extends Response {
	constructor(element, opts = {}) {
		const width = opts.width ?? 1200;
		const height = opts.height ?? 630;
		const scale = opts.scale ?? 1;
		const status = opts.status ?? 200;
		const statusText = opts.statusText ?? "OK";

		const headers = new Headers(opts.headers);
		if (!headers.has("content-type")) {
			headers.set("content-type", "image/png");
		}
		if (!headers.has("cache-control")) {
			headers.set("cache-control", "public, immutable, no-transform, max-age=31536000");
		}

		const html = wrapImageDocument(element, { ...opts, width, height });
		const renderOpts = {
			width,
			height,
			scale,
			js: opts.js ?? false,
			fonts: opts.fonts,
			css: undefined, // already embedded in document when wrapped
			dark: opts.dark,
			background: opts.background,
			timeoutMs: opts.timeoutMs
		};
		if (/<!doctype\s+html|<html[\s>]/i.test(typeof element === "string" ? element : "") && opts.css) {
			renderOpts.css = opts.css;
		}

		const targetRenderer = opts.renderer || null;
		const binaryPath = opts.binaryPath;

		const stream = new ReadableStream({
			async start(controller) {
				try {
					const r = targetRenderer || getDefaultRenderer(binaryPath);
					const buf = await r.png(html, renderOpts);
					controller.enqueue(new Uint8Array(buf.buffer, buf.byteOffset, buf.byteLength));
					controller.close();
				} catch (err) {
					controller.error(err);
				}
			}
		});

		super(stream, { status, statusText, headers });
	}
}

// ---- Layer 3: CDP Server ----

/**
 * Launch a standalone Helder CDP server (`helder-headless cdp --port <port>`).
 * Returns `{ port, wsUrl, pageWsUrl, pid, close() }`.
 */
export function launchCdp(opts = {}) {
	const bin = resolveBinary(opts.binaryPath);
	const requestedPort = opts.port ?? 0;
	const timeoutMs = opts.timeoutMs ?? 15000;
	const extraArgs = Array.isArray(opts.args) ? opts.args : [];

	const proc = spawn(bin, ["cdp", "--port", String(requestedPort), ...extraArgs], {
		stdio: ["ignore", "pipe", "pipe"]
	});

	let stdoutBuf = "";
	let stderrBuf = "";
	let exited = false;

	proc.stderr.on("data", chunk => {
		stderrBuf += chunk.toString("utf8");
	});

	const close = async () => {
		if (exited) return;
		try { proc.kill("SIGTERM"); } catch {}
		await new Promise(resolve => {
			if (exited) return resolve();
			const timer = setTimeout(() => {
				try { proc.kill("SIGKILL"); } catch {}
				resolve();
			}, 1500);
			timer.unref?.();
			proc.once("exit", () => {
				clearTimeout(timer);
				resolve();
			});
		});
	};

	return new Promise((resolve, reject) => {
		let settled = false;
		const timer = setTimeout(() => {
			if (settled) return;
			settled = true;
			try { proc.kill("SIGKILL"); } catch {}
			reject(new Error(`Timed out waiting for CDP server ready message (${timeoutMs}ms)\n${stderrBuf}`));
		}, timeoutMs);
		timer.unref?.();

		proc.on("error", err => {
			exited = true;
			if (settled) return;
			settled = true;
			clearTimeout(timer);
			reject(err);
		});

		proc.on("exit", (code, signal) => {
			exited = true;
			if (settled) return;
			settled = true;
			clearTimeout(timer);
			const detail = signal ? `signal ${signal}` : `code ${code}`;
			reject(new Error(`CDP server exited before ready (${detail})\n${stderrBuf}`));
		});

		proc.stdout.on("data", chunk => {
			if (settled) return;
			stdoutBuf += chunk.toString("utf8");
			let nl;
			while ((nl = stdoutBuf.indexOf("\n")) >= 0) {
				const line = stdoutBuf.slice(0, nl).trim();
				stdoutBuf = stdoutBuf.slice(nl + 1);
				if (!line) continue;
				let msg;
				try {
					msg = JSON.parse(line);
				} catch {
					continue;
				}
				if (msg && msg.t === "ready") {
					settled = true;
					clearTimeout(timer);
					resolve({
						port: msg.port,
						wsUrl: msg.wsUrl,
						pageWsUrl: msg.pageWsUrl,
						pid: proc.pid,
						close
					});
					return;
				}
			}
		});
	});
}
