// What a page expects of a browser's window that helder.js has none of yet, in
// script: each only where it is missing, so that a built-in's takes its place.
// host: {open(url), cores, platform}.
(function (host) {
	"use strict";
	const window = globalThis;
	const put = (o, name, value) => {
		if (!(name in o)) Object.defineProperty(o, name, { value, writable: true, configurable: true, enumerable: false });
	};
	const getter = (o, name, get, set) => {
		if (!(name in o)) Object.defineProperty(o, name, { get, set, configurable: true, enumerable: true });
	};
	const proto = name => (typeof window[name] === "function" ? window[name].prototype : {});
	const denied = what => Promise.reject(new DOMException(what + " is not allowed.", "NotAllowedError"));

	// ---- window

	put(window, "alert", function alert(m) { console.log("alert: " + (m === undefined ? "" : m)); });
	put(window, "confirm", function confirm(m) { console.log("confirm: " + (m === undefined ? "" : m)); return false; });
	put(window, "prompt", function prompt(m) { console.log("prompt: " + (m === undefined ? "" : m)); return null; });
	put(window, "print", function print() {});
	put(window, "stop", function stop() {});
	put(window, "focus", function focus() {});
	put(window, "blur", function blur() {});
	put(window, "close", function close() {});
	put(window, "open", function open(url, target) {
		if (url !== undefined && url !== "" && url !== "about:blank") {
			const to = new URL(url, document.baseURI).href;
			if (target === "_self" || target === "_top" || target === "_parent") location.href = to;
			else host.open(to);
		}
		if (target === "_self" || target === "_top" || target === "_parent") return window;
		return { closed: false, opener: null, location: { href: "about:blank" }, close() { this.closed = true; }, focus() {}, blur() {}, postMessage() {} };
	});
	put(window, "reportError", function reportError(e) {
		const event = new ErrorEvent("error", { error: e, message: e && e.message !== undefined ? String(e.message) : String(e), cancelable: true });
		if (window.dispatchEvent(event)) console.error(e);
	});
	getter(window, "isSecureContext", () => /^(https:|file:|about:)/.test(location.protocol) || /^(localhost|127\.0\.0\.1|\[::1\])$/.test(location.hostname));
	put(window, "crossOriginIsolated", false);
	put(window, "originAgentCluster", false);
	put(window, "name", "");
	put(window, "status", "");
	put(window, "opener", null);
	put(window, "closed", false);
	put(window, "external", {});
	for (const bar of ["locationbar", "menubar", "personalbar", "scrollbars", "statusbar", "toolbar"]) put(window, bar, { visible: true });

	if (!("visualViewport" in window)) {
		class VisualViewport {
			get width() { return document.documentElement ? document.documentElement.clientWidth : innerWidth; }
			get height() { return innerHeight; }
			get scale() { return 1; }
			get offsetLeft() { return 0; }
			get offsetTop() { return 0; }
			get pageLeft() { return scrollX; }
			get pageTop() { return scrollY; }
			addEventListener(type, f, o) { if (type === "resize") window.addEventListener(type, f, o); }
			removeEventListener(type, f, o) { if (type === "resize") window.removeEventListener(type, f, o); }
			dispatchEvent() { return true; }
		}
		put(window, "VisualViewport", VisualViewport);
		put(window, "visualViewport", new VisualViewport());
	}

	if (!("scheduler" in window)) {
		class Scheduler {
			postTask(f, options) {
				const signal = options && options.signal, delay = (options && options.delay) || 0;
				return new Promise((ok, no) => {
					if (signal && signal.aborted) return no(signal.reason);
					const t = setTimeout(() => { try { ok(f()); } catch (e) { no(e); } }, delay);
					if (signal) signal.addEventListener("abort", () => { clearTimeout(t); no(signal.reason); }, { once: true });
				});
			}
			yield() { return new Promise(ok => setTimeout(ok, 0)); }
		}
		put(window, "Scheduler", Scheduler);
		put(window, "scheduler", new Scheduler());
	}

	if (!("PromiseRejectionEvent" in window)) put(window, "PromiseRejectionEvent", class PromiseRejectionEvent extends Event {
		#promise;
		#reason;
		constructor(type, init) {
			super(type, init);
			this.#promise = init.promise;
			this.#reason = init.reason;
		}
		get promise() { return this.#promise; }
		get reason() { return this.#reason; }
	});

	if (!("Notification" in window)) put(window, "Notification", class Notification extends EventTarget {
		static get permission() { return "denied"; }
		static requestPermission(f) {
			if (typeof f === "function") f("denied");
			return Promise.resolve("denied");
		}
		close() {}
	});

	if (!("FontFace" in window)) {
		const bytes = b => {
			const a = new Uint8Array(b.buffer || b, b.byteOffset || 0, b.byteLength);
			let s = "";
			for (let i = 0; i < a.length; i += 8192) s += String.fromCharCode.apply(null, a.subarray(i, i + 8192));
			return "url(data:font/woff2;base64," + btoa(s) + ")";
		};
		class FontFace {
			constructor(family, source, d = {}) {
				this.family = family;
				this.style = d.style || "normal";
				this.weight = d.weight || "normal";
				this.stretch = d.stretch || "normal";
				this.unicodeRange = d.unicodeRange || "U+0-10FFFF";
				this.display = d.display || "auto";
				this.status = "unloaded";
				this.source = typeof source === "string" ? source : bytes(source);
				this.loaded = Promise.resolve(this);
			}
			load() {
				this.status = "loaded";
				return this.loaded;
			}
		}
		put(window, "FontFace", FontFace);
		if (window.document && document.fonts) {
			const p = Object.getPrototypeOf(document.fonts), add = p.add;
			p.add = function (f) {
				if (!(f instanceof FontFace)) return add.call(this, f);
				const s = document.createElement("style"), name = JSON.stringify(String(f.family).replace(/^["']|["']$/g, ""));
				s.textContent = `@font-face { font-family: ${name}; src: ${f.source}; font-style: ${f.style}; font-weight: ${f.weight}; font-display: ${f.display}; unicode-range: ${f.unicodeRange} }`;
				(document.head || document.documentElement).appendChild(s);
				f.status = "loaded";
				return this;
			};
		}
	}

	// ---- pictures

	const canvas = proto("HTMLCanvasElement");
	if (canvas.toDataURL) put(canvas, "toBlob", function toBlob(f, type, quality) {
		const url = this.toDataURL(type, quality), raw = atob(url.slice(url.indexOf(",") + 1)), b = new Uint8Array(raw.length);
		for (let i = 0; i < raw.length; i++) b[i] = raw.charCodeAt(i);
		setTimeout(() => f(new Blob([b], { type: url.slice(5, url.indexOf(";")) })), 0);
	});
	put(window, "createImageBitmap", function createImageBitmap(source, x, y, w, h) {
		const draw = s => {
			const c = document.createElement("canvas"), sw = s.naturalWidth || s.videoWidth || s.width, sh = s.naturalHeight || s.videoHeight || s.height;
			const part = typeof x === "number";
			c.width = part ? w : sw;
			c.height = part ? h : sh;
			const g = c.getContext("2d");
			if (typeof ImageData === "function" && s instanceof ImageData) g.putImageData(s, part ? -x : 0, part ? -y : 0);
			else g.drawImage(s, part ? -x : 0, part ? -y : 0);
			c.close = () => {};
			return c;
		};
		if (!(source instanceof Blob)) return new Promise(ok => ok(draw(source)));
		return new Promise((ok, no) => {
			const i = new Image(), url = URL.createObjectURL(source);
			i.onload = () => { URL.revokeObjectURL(url); ok(draw(i)); };
			i.onerror = () => { URL.revokeObjectURL(url); no(new DOMException("The source image could not be decoded.", "InvalidStateError")); };
			i.src = url;
		});
	});
	put(window, "OffscreenCanvas", function OffscreenCanvas(width, height) {
		const c = document.createElement("canvas");
		c.width = width;
		c.height = height;
		c.convertToBlob = o => new Promise(ok => c.toBlob(ok, o && o.type, o && o.quality));
		c.transferToImageBitmap = () => {
			const b = document.createElement("canvas");
			b.width = c.width;
			b.height = c.height;
			b.getContext("2d").drawImage(c, 0, 0);
			b.close = () => {};
			return b;
		};
		return c;
	});

	// ---- documents and elements

	const doc = proto("Document"), el = proto("Element");
	getter(doc, "fullscreenEnabled", () => false);
	getter(doc, "fullscreenElement", () => null);
	getter(doc, "pointerLockElement", () => null);
	getter(doc, "pictureInPictureElement", () => null);
	getter(doc, "pictureInPictureEnabled", () => false);
	getter(doc, "prerendering", () => false);
	getter(doc, "wasDiscarded", () => false);
	put(doc, "exitFullscreen", function exitFullscreen() { return Promise.reject(new TypeError("Document not active")); });
	put(doc, "exitPointerLock", function exitPointerLock() {});
	put(doc, "hasStorageAccess", function hasStorageAccess() { return Promise.resolve(true); });
	put(doc, "requestStorageAccess", function requestStorageAccess() { return Promise.resolve(); });
	put(el, "requestFullscreen", function requestFullscreen() { return Promise.reject(new TypeError("fullscreen error")); });
	put(el, "requestPointerLock", function requestPointerLock() { return denied("Pointer lock"); });

	// (a pointer's events told its element until it lets go or is released: taken on their way down the document and sent
	// to it instead)
	if (!("setPointerCapture" in el)) {
		const held = new Map(), ours = new WeakSet();
		const send = (target, type, e) => {
			const p = new PointerEvent(type, { bubbles: true, cancelable: e.cancelable, composed: true, view: window, detail: e.detail, pointerId: e.pointerId,
				pointerType: e.pointerType, isPrimary: e.isPrimary, pressure: e.pressure, width: e.width, height: e.height, clientX: e.clientX, clientY: e.clientY,
				screenX: e.screenX, screenY: e.screenY, movementX: e.movementX, movementY: e.movementY, button: e.button, buttons: e.buttons,
				ctrlKey: e.ctrlKey, shiftKey: e.shiftKey, altKey: e.altKey, metaKey: e.metaKey });
			ours.add(p);
			return target.dispatchEvent(p);
		};
		const take = e => {
			const c = held.get(e.pointerId);
			if (!c || ours.has(e)) return;
			if (!c.target.contains(e.target)) {
				e.stopImmediatePropagation();
				if (!send(c.target, e.type, e)) e.preventDefault();
			}
			if (e.type !== "pointermove") queueMicrotask(() => drop(e.pointerId, e));
		};
		const drop = (id, e) => {
			const c = held.get(id);
			if (!c) return;
			held.delete(id);
			for (const t of ["pointermove", "pointerup", "pointercancel"]) c.document.removeEventListener(t, take, true);
			if (e) send(c.target, "lostpointercapture", e);
		};
		put(el, "setPointerCapture", function setPointerCapture(id) {
			if (held.has(id)) drop(id, null);
			held.set(id, { target: this, document: this.ownerDocument });
			for (const t of ["pointermove", "pointerup", "pointercancel"]) this.ownerDocument.addEventListener(t, take, true);
		});
		put(el, "releasePointerCapture", function releasePointerCapture(id) {
			const c = held.get(id);
			if (c && c.target === this) drop(id, null);
		});
		put(el, "hasPointerCapture", function hasPointerCapture(id) { return held.has(id) && held.get(id).target === this; });
	}

	// ---- reflected attributes

	const text = (o, names) => { for (const [k, a] of names) getter(o, k, function () { return this.getAttribute(a || k.toLowerCase()) || ""; }, function (v) { this.setAttribute(a || k.toLowerCase(), v); }); };
	const list = s => s.split(" ").map(k => k.split(":"));
	text(proto("HTMLLinkElement"), list("hreflang imageSrcset imageSizes charset rev target"));
	for (const k of ["HTMLLinkElement", "HTMLScriptElement", "HTMLImageElement"]) getter(proto(k), "fetchPriority", function () { return this.getAttribute("fetchpriority") || "auto"; }, function (v) { this.setAttribute("fetchpriority", v); });
	text(proto("HTMLAnchorElement"), list("charset coords name rev shape"));
	getter(proto("HTMLAnchorElement"), "text", function () { return this.textContent; }, function (v) { this.textContent = v; });
	getter(proto("HTMLTitleElement"), "text", function () { return this.textContent; }, function (v) { this.textContent = v; });
	text(proto("HTMLImageElement"), list("lowsrc longDesc border"));
	getter(proto("HTMLImageElement"), "currentSrc", function () { return this.src; });
	text(proto("HTMLIFrameElement"), list("scrolling frameBorder longDesc marginHeight marginWidth"));
	text(proto("HTMLBodyElement"), list("text link vLink aLink bgColor background"));
	text(proto("HTMLTableElement"), list("border frame rules summary width bgColor cellPadding cellSpacing align"));
	text(proto("HTMLTableRowElement"), list("bgColor vAlign align"));
	text(proto("HTMLTableCellElement"), list("axis height width vAlign bgColor align"));
	text(proto("HTMLBaseElement"), list("target"));
	text(proto("HTMLBRElement"), list("clear"));
	text(proto("HTMLHRElement"), list("color size width align"));
	text(proto("HTMLDivElement"), list("align"));
	text(proto("HTMLLIElement"), list("type"));
	text(proto("HTMLUListElement"), list("type"));
	text(proto("HTMLEmbedElement"), list("name"));
	text(proto("HTMLAreaElement"), list("referrerPolicy"));
	getter(proto("HTMLMapElement"), "areas", function () { return this.getElementsByTagName("area"); });

	// ---- tables

	// (live lists, as a collection each time asked: its length, indices, item)
	const collection = (root, pick) => {
		const c = pick();
		c.item = i => c[i] || null;
		c.namedItem = n => c.find(e => e.id === n || e.getAttribute("name") === n) || null;
		return c;
	};
	const kids = (e, ...tags) => Array.from(e.children).filter(c => tags.includes(c.localName));
	const table = proto("HTMLTableElement"), section = proto("HTMLTableSectionElement"), row = proto("HTMLTableRowElement"), cell = proto("HTMLTableCellElement");
	const sized = (index, n) => {
		if (index < -1 || index > n) throw new DOMException("The index provided (" + index + ") is outside the range [-1, " + n + "].", "IndexSizeError");
	};
	const part = (name, tag, before) => getter(table, name, function () { return kids(this, tag)[0] || null; }, function (v) {
		const old = this[name];
		if (old) old.remove();
		if (v) this.insertBefore(v, before(this));
	});
	part("caption", "caption", t => t.firstChild);
	part("tHead", "thead", t => Array.from(t.children).find(c => c.localName !== "caption" && c.localName !== "colgroup") || null);
	part("tFoot", "tfoot", () => null);
	getter(table, "tBodies", function () { return collection(this, () => kids(this, "tbody")); });
	getter(table, "rows", function () {
		return collection(this, () => [...kids(this, "thead").flatMap(s => kids(s, "tr")),
			...Array.from(this.children).flatMap(c => (c.localName === "tr" ? [c] : c.localName === "tbody" ? kids(c, "tr") : [])), ...kids(this, "tfoot").flatMap(s => kids(s, "tr"))]);
	});
	for (const [name, tag, prop] of [["THead", "thead", "tHead"], ["TFoot", "tfoot", "tFoot"], ["Caption", "caption", "caption"]]) {
		put(table, "create" + name, function () { return this[prop] || (this[prop] = this.ownerDocument.createElement(tag)); });
		put(table, "delete" + name, function () { if (this[prop]) this[prop].remove(); });
	}
	put(table, "createTBody", function createTBody() {
		const b = this.ownerDocument.createElement("tbody"), all = kids(this, "tbody"), last = all[all.length - 1];
		return this.insertBefore(b, last ? last.nextSibling : null);
	});
	put(table, "insertRow", function insertRow(index = -1) {
		const rows = this.rows, tr = this.ownerDocument.createElement("tr");
		sized(index, rows.length);
		if (rows.length === 0) {
			const all = kids(this, "tbody");
			return (all[all.length - 1] || this.createTBody()).appendChild(tr);
		}
		if (index === -1 || index === rows.length) return rows[rows.length - 1].parentNode.appendChild(tr);
		return rows[index].parentNode.insertBefore(tr, rows[index]);
	});
	const deletes = (o, name, of) => put(o, name, function (index) {
		const all = this[of];
		sized(index, all.length - 1);
		const e = all[index === -1 ? all.length - 1 : index];
		if (e) e.remove();
	});
	deletes(table, "deleteRow", "rows");
	getter(section, "rows", function () { return collection(this, () => kids(this, "tr")); });
	put(section, "insertRow", function insertRow(index = -1) {
		const rows = this.rows;
		sized(index, rows.length);
		return this.insertBefore(this.ownerDocument.createElement("tr"), index === -1 ? null : rows[index] || null);
	});
	deletes(section, "deleteRow", "rows");
	getter(row, "cells", function () { return collection(this, () => kids(this, "td", "th")); });
	getter(row, "rowIndex", function () {
		const t = this.closest("table");
		return t ? t.rows.indexOf(this) : -1;
	});
	getter(row, "sectionRowIndex", function () { return this.parentNode && this.parentNode.rows ? this.parentNode.rows.indexOf(this) : -1; });
	put(row, "insertCell", function insertCell(index = -1) {
		const cells = this.cells;
		sized(index, cells.length);
		return this.insertBefore(this.ownerDocument.createElement("td"), index === -1 ? null : cells[index] || null);
	});
	deletes(row, "deleteCell", "cells");
	getter(cell, "cellIndex", function () { return this.parentNode && this.parentNode.localName === "tr" ? kids(this.parentNode, "td", "th").indexOf(this) : -1; });

	// ---- SVG's geometry, from its attributes

	const num = (e, k) => parseFloat(e.getAttribute(k)) || 0;
	// (a path's data as lines: its points, each subpath's first marked)
	const flat = d => {
		const out = [], t = d.match(/[a-z]|[-+]?(?:\d+\.?\d*|\.\d+)(?:e[-+]?\d+)?/gi) || [];
		let i = 0, c = "", x = 0, y = 0, sx = 0, sy = 0, px = 0, py = 0, last = "";
		const n = () => parseFloat(t[i++]) || 0, to = (a, b, move) => { out.push([x = a, y = b, !!move]); };
		const curve = (x1, y1, x2, y2, x3, y3) => {
			const x0 = x, y0 = y;
			for (let k = 1; k <= 24; k++) {
				const u = k / 24, v = 1 - u;
				to(v * v * v * x0 + 3 * v * v * u * x1 + 3 * v * u * u * x2 + u * u * u * x3, v * v * v * y0 + 3 * v * v * u * y1 + 3 * v * u * u * y2 + u * u * u * y3);
			}
		};
		const arc = (rx, ry, turn, large, sweep, x2, y2) => {
			const x1 = x, y1 = y, f = turn * Math.PI / 180, cf = Math.cos(f), sf = Math.sin(f);
			rx = Math.abs(rx);
			ry = Math.abs(ry);
			if (!rx || !ry || (x1 === x2 && y1 === y2)) return to(x2, y2);
			const dx = (x1 - x2) / 2, dy = (y1 - y2) / 2, a = cf * dx + sf * dy, b = cf * dy - sf * dx, l = a * a / (rx * rx) + b * b / (ry * ry);
			if (l > 1) { rx *= Math.sqrt(l); ry *= Math.sqrt(l); }
			const k = (large === sweep ? -1 : 1) * Math.sqrt(Math.max(0, (rx * rx * ry * ry - rx * rx * b * b - ry * ry * a * a) / (rx * rx * b * b + ry * ry * a * a)));
			const ca = k * rx * b / ry, cb = -k * ry * a / rx, cx = cf * ca - sf * cb + (x1 + x2) / 2, cy = sf * ca + cf * cb + (y1 + y2) / 2;
			const from = Math.atan2((b - cb) / ry, (a - ca) / rx);
			let by = Math.atan2((-b - cb) / ry, (-a - ca) / rx) - from;
			if (sweep && by < 0) by += 2 * Math.PI;
			if (!sweep && by > 0) by -= 2 * Math.PI;
			for (let s = 1; s <= 32; s++) {
				const q = from + by * s / 32, ex = rx * Math.cos(q), ey = ry * Math.sin(q);
				to(cf * ex - sf * ey + cx, sf * ex + cf * ey + cy);
			}
		};
		while (i < t.length) {
			if (/[a-z]/i.test(t[i])) c = t[i++]; else if (!c) break;
			const r = c >= "a", ox = r ? x : 0, oy = r ? y : 0, C = c.toUpperCase(), was = last;
			last = C;
			if (C === "M") { to(ox + n(), oy + n(), true); sx = x; sy = y; c = r ? "l" : "L"; }
			else if (C === "L") to(ox + n(), oy + n());
			else if (C === "H") to(ox + n(), y);
			else if (C === "V") to(x, oy + n());
			else if (C === "C" || C === "S") {
				const x1 = C === "C" ? ox + n() : was === "C" || was === "S" ? 2 * x - px : x, y1 = C === "C" ? oy + n() : was === "C" || was === "S" ? 2 * y - py : y;
				px = ox + n(); py = oy + n();
				const x2 = px, y2 = py;
				curve(x1, y1, x2, y2, ox + n(), oy + n());
			} else if (C === "Q" || C === "T") {
				if (C === "Q") { px = ox + n(); py = oy + n(); } else if (was === "Q" || was === "T") { px = 2 * x - px; py = 2 * y - py; } else { px = x; py = y; }
				const ex = ox + n(), ey = oy + n();
				curve(x + (px - x) * 2 / 3, y + (py - y) * 2 / 3, ex + (px - ex) * 2 / 3, ey + (py - ey) * 2 / 3, ex, ey);
			} else if (C === "A") arc(n(), n(), n(), !!n(), !!n(), ox + n(), oy + n());
			else if (C === "Z") { to(sx, sy); c = ""; }
			else break;
		}
		return out;
	};
	const shape = e => {
		const x = num(e, "x"), y = num(e, "y"), w = num(e, "width"), h = num(e, "height"), cx = num(e, "cx"), cy = num(e, "cy"), rx = num(e, "rx") || num(e, "r"), ry = num(e, "ry") || num(e, "r");
		switch (e.localName) {
			case "path": return flat(e.getAttribute("d") || "");
			case "line": return [[num(e, "x1"), num(e, "y1"), true], [num(e, "x2"), num(e, "y2"), false]];
			case "polyline": case "polygon": return flat("M" + (e.getAttribute("points") || "") + (e.localName === "polygon" ? "Z" : ""));
			case "rect": case "image": case "foreignObject": return [[x, y, true], [x + w, y], [x + w, y + h], [x, y + h], [x, y]];
			case "circle": case "ellipse": return flat(`M${cx + rx} ${cy}A${rx} ${ry} 0 0 1 ${cx - rx} ${cy}A${rx} ${ry} 0 0 1 ${cx + rx} ${cy}`);
		}
		return [];
	};
	const svg = proto("SVGElement");
	put(svg, "getTotalLength", function getTotalLength() {
		const p = shape(this);
		let l = 0;
		for (let i = 1; i < p.length; i++) if (!p[i][2]) l += Math.hypot(p[i][0] - p[i - 1][0], p[i][1] - p[i - 1][1]);
		return l;
	});
	put(svg, "getPointAtLength", function getPointAtLength(at) {
		const p = shape(this);
		for (let i = 1; i < p.length; i++) if (!p[i][2]) {
			const l = Math.hypot(p[i][0] - p[i - 1][0], p[i][1] - p[i - 1][1]);
			if (at <= l && l > 0) return new DOMPoint(p[i - 1][0] + (p[i][0] - p[i - 1][0]) * at / l, p[i - 1][1] + (p[i][1] - p[i - 1][1]) * at / l);
			at -= l;
		}
		const e = p[p.length - 1] || [0, 0];
		return new DOMPoint(e[0], e[1]);
	});
	put(svg, "getBBox", function getBBox() {
		let x0 = Infinity, y0 = Infinity, x1 = -Infinity, y1 = -Infinity;
		const add = (x, y) => { x0 = Math.min(x0, x); y0 = Math.min(y0, y); x1 = Math.max(x1, x); y1 = Math.max(y1, y); };
		const walk = e => {
			if (e.localName === "defs" || e.localName === "clipPath" || e.localName === "mask" || e.localName === "symbol") return;
			if (e.localName === "text") {
				const s = parseFloat(getComputedStyle(e).fontSize) || 16, w = e.textContent.trim().length * s * 0.55;
				const a = getComputedStyle(e).textAnchor, x = num(e, "x") - (a === "middle" ? w / 2 : a === "end" ? w : 0);
				add(x, num(e, "y") - s * 0.9);
				add(x + w, num(e, "y") + s * 0.25);
			}
			for (const p of shape(e)) add(p[0], p[1]);
			for (const c of e.children) walk(c);
		};
		walk(this);
		return x0 > x1 ? new DOMRect(0, 0, 0, 0) : new DOMRect(x0, y0, x1 - x0, y1 - y0);
	});
	getter(svg, "ownerSVGElement", function () { return this.parentElement && this.parentElement.closest("svg"); });
	getter(svg, "viewportElement", function () { return this.parentElement && this.parentElement.closest("svg"); });
	const screenMatrix = function () {
		const root = this.localName === "svg" ? this : this.closest("svg"), r = root.getBoundingClientRect(), v = (root.getAttribute("viewBox") || "").split(/[\s,]+/).map(Number);
		if (v.length !== 4 || !v[2] || !v[3]) return new DOMMatrix([1, 0, 0, 1, r.left, r.top]);
		const k = Math.min(r.width / v[2], r.height / v[3]);
		return new DOMMatrix([k, 0, 0, k, r.left + (r.width - v[2] * k) / 2 - v[0] * k, r.top + (r.height - v[3] * k) / 2 - v[1] * k]);
	};
	put(svg, "getScreenCTM", screenMatrix);
	put(svg, "getCTM", function getCTM() {
		const m = screenMatrix.call(this), r = (this.localName === "svg" ? this : this.closest("svg")).getBoundingClientRect();
		return new DOMMatrix([m.a, 0, 0, m.d, m.e - r.left, m.f - r.top]);
	});
	const root = proto("SVGSVGElement");
	put(root, "createSVGPoint", function createSVGPoint() { return new DOMPoint(0, 0); });
	put(root, "createSVGMatrix", function createSVGMatrix() { return new DOMMatrix(); });
	put(root, "createSVGRect", function createSVGRect() { return new DOMRect(0, 0, 0, 0); });
	put(root, "getElementById", function getElementById(id) { return this.querySelector("#" + CSS.escape(id)); });
	for (const f of ["pauseAnimations", "unpauseAnimations", "forceRedraw"]) put(root, f, function () {});
	const length = (o, names) => {
		for (const k of names) getter(o, k, function () {
			const e = this, v = { get value() { const a = e.getAttribute(k) || ""; return a.endsWith("%") || a === "" && (k === "width" || k === "height") ? e.getBoundingClientRect()[k] || 0 : parseFloat(a) || 0; },
				set value(x) { e.setAttribute(k, x); }, get valueInSpecifiedUnits() { return parseFloat(e.getAttribute(k)) || 0; }, get valueAsString() { return e.getAttribute(k) || "0"; }, unitType: 1 };
			return { baseVal: v, animVal: v };
		});
	};
	for (const [name, names] of [["SVGSVGElement", "x y width height"], ["SVGRectElement", "x y width height rx ry"], ["SVGCircleElement", "cx cy r"], ["SVGEllipseElement", "cx cy rx ry"],
		["SVGLineElement", "x1 y1 x2 y2"], ["SVGImageElement", "x y width height"], ["SVGUseElement", "x y width height"], ["SVGForeignObjectElement", "x y width height"]])
		if (proto(name) !== svg) length(proto(name), names.split(" "));
	getter(root, "viewBox", function () {
		const v = (this.getAttribute("viewBox") || "").split(/[\s,]+/).map(Number), r = new DOMRect(v[0] || 0, v[1] || 0, v[2] || 0, v[3] || 0);
		return { baseVal: r, animVal: r };
	});

	// ---- media

	const media = proto("HTMLMediaElement"), video = proto("HTMLVideoElement");
	getter(media, "textTracks", () => Object.assign(new EventTarget(), { length: 0, getTrackById: () => null, [Symbol.iterator]: function* () {} }));
	getter(media, "preservesPitch", () => true, () => {});
	getter(media, "srcObject", () => null, () => {});
	getter(media, "disableRemotePlayback", function () { return this.hasAttribute("disableremoteplayback"); }, function (v) { this.toggleAttribute("disableremoteplayback", !!v); });
	getter(media, "controlsList", () => ({ add() {}, remove() {}, contains: () => false, supports: () => false }));
	put(media, "addTextTrack", function addTextTrack(kind, label = "", language = "") { return { kind, label, language, mode: "hidden", cues: [], activeCues: [], addCue() {}, removeCue() {}, addEventListener() {}, removeEventListener() {} }; });
	getter(video, "disablePictureInPicture", function () { return this.hasAttribute("disablepictureinpicture"); }, function (v) { this.toggleAttribute("disablepictureinpicture", !!v); });
	put(video, "requestPictureInPicture", function requestPictureInPicture() { return denied("Picture in picture"); });
	put(video, "getVideoPlaybackQuality", function getVideoPlaybackQuality() { return { creationTime: performance.now(), totalVideoFrames: 0, droppedVideoFrames: 0, corruptedVideoFrames: 0 }; });
	put(video, "requestVideoFrameCallback", function requestVideoFrameCallback(f) {
		return requestAnimationFrame(t => f(t, { presentationTime: t, expectedDisplayTime: t, width: this.videoWidth, height: this.videoHeight, mediaTime: this.currentTime, presentedFrames: 1 }));
	});
	put(video, "cancelVideoFrameCallback", function cancelVideoFrameCallback(id) { cancelAnimationFrame(id); });

	for (const [o, names] of [[doc, "onvisibilitychange onfullscreenchange onfullscreenerror onreadystatechange"], [el, "onfullscreenchange onfullscreenerror"]]) for (const name of names.split(" ")) {
		const handlers = new WeakMap();
		getter(o, name, function () { return handlers.get(this) || null; }, function (f) {
			const old = handlers.get(this);
			if (old) this.removeEventListener(name.slice(2), old);
			handlers.delete(this);
			if (typeof f !== "function") return;
			handlers.set(this, f);
			this.addEventListener(name.slice(2), f);
		});
	}
	put(el, "scrollIntoViewIfNeeded", function scrollIntoViewIfNeeded(center = true) { this.scrollIntoView({ block: center ? "center" : "nearest" }); });
	getter(el, "part", function () {
		const e = this, all = () => (e.getAttribute("part") || "").split(/\s+/).filter(Boolean), set = l => e.setAttribute("part", l.join(" "));
		return { add: (...p) => set([...new Set([...all(), ...p])]), remove: (...p) => set(all().filter(x => !p.includes(x))), contains: p => all().includes(p),
			toggle: (p, on = !all().includes(p)) => (set(on ? [...new Set([...all(), p])] : all().filter(x => x !== p)), on), get length() { return all().length; }, get value() { return all().join(" "); }, toString: () => all().join(" ") };
	}, function (v) { this.setAttribute("part", v); });
	for (const [k, v] of [["baseNode", "anchorNode"], ["baseOffset", "anchorOffset"], ["extentNode", "focusNode"], ["extentOffset", "focusOffset"]]) getter(proto("Selection"), k, function () { return this[v]; });
	put(window, "ImageBitmap", class ImageBitmap {});
	put(window, "Touch", class Touch { constructor(o) { Object.assign(this, o); } });

	// ---- navigator

	const nav = Object.getPrototypeOf(navigator);
	if (!navigator.platform) Object.defineProperty(nav, "platform", { get: () => host.platform, configurable: true, enumerable: true });
	const none = kind => Object.assign(Object.create(null), { length: 0, item: () => null, namedItem: () => null, refresh() {}, [Symbol.iterator]: function* () {}, [Symbol.toStringTag]: kind });
	const facts = {
		appCodeName: "Mozilla", appName: "Netscape", appVersion: navigator.userAgent.replace(/^Mozilla\//, ""), product: "Gecko", productSub: "20030107",
		vendor: navigator.userAgent.includes(" Chrome/") ? "Google Inc." : "", vendorSub: "", cookieEnabled: true, hardwareConcurrency: host.cores, maxTouchPoints: 0, doNotTrack: null, pdfViewerEnabled: false,
		plugins: none("PluginArray"), mimeTypes: none("MimeTypeArray"), userActivation: { hasBeenActive: true, isActive: true },
		permissions: { query: d => Promise.resolve(Object.assign(new EventTarget(), { name: d && d.name, state: "denied", onchange: null })) },
		storage: {
			estimate: () => Promise.resolve({ quota: 1 << 30, usage: 0 }), persisted: () => Promise.resolve(false), persist: () => Promise.resolve(false),
			getDirectory: () => denied("Storage access")
		},
		mediaDevices: Object.assign(new EventTarget(), { enumerateDevices: () => Promise.resolve([]), getUserMedia: () => denied("Capture"), getSupportedConstraints: () => ({}) }),
		mediaSession: { metadata: null, playbackState: "none", setActionHandler() {}, setPositionState() {} }
	};
	for (const k in facts) getter(nav, k, () => facts[k]);
	put(nav, "javaEnabled", function javaEnabled() { return false; });
	if (!("locks" in nav)) {
		const tails = new Map();
		facts.locks = {
			request(name, options, f) {
				if (typeof options === "function") [f, options] = [options, {}];
				const before = tails.get(name);
				if (options.ifAvailable && before) return Promise.resolve(f(null));
				const run = (before || Promise.resolve()).then(() => f({ name, mode: options.mode || "exclusive" }));
				const tail = run.catch(() => {}).then(() => { if (tails.get(name) === tail) tails.delete(name); });
				tails.set(name, tail);
				return run;
			},
			query: () => Promise.resolve({ held: [...tails.keys()].map(name => ({ name, mode: "exclusive" })), pending: [] })
		};
		getter(nav, "locks", () => facts.locks);
	}
})
