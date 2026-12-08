// The JavaScript side of helder.app.os in the browser: the imports of the module
// "hxmc_os" (helder/platform/web/Dom.hx) for Window, App and Event on a canvas
// (helder.platform.web.CanvasWindow). Loaded by browser.mjs (its `canvas` option: the
// canvas of the first window, an element or its id).
//
// A canvas's drawing buffer follows its displayed size in device pixels,
// seen by a ResizeObserver and applied before the next frame (a Resize
// event); a canvas the program makes fills the page (the page is the
// program's: a window's own size is a desktop's); a canvas the page gives and
// does not size is given the window's size in CSS pixels, or for a window of
// 0 x 0 fills its box. Events are
// queued as they come and polled at the start of the next frame, as the
// native loops poll theirs: keys (as X11 KeySyms, Event.key) once the canvas
// has the focus (a click gives it), the mouse over the canvas in buffer
// pixels from the top left, touches and pens as Pointer Events (their
// coalesced events as samples), a change of devicePixelRatio (ScaleChange,
// checked before each frame). Frames pause while no window's canvas is in
// view (as requestAnimationFrame pauses in a hidden tab). host.os.redraw()
// asks every window for a frame (a Redraw event): the page wants its pixels
// (host.gfx.readPixels) while the program has nothing new to draw. The
// clipboard: writes go to navigator.clipboard; a read takes the text of the
// paste event the key press that asked for it brought (no permission
// needed), else navigator.clipboard.readText, and comes back as an event.
// Text input (Window.startTextInput): keys go to a transparent textarea of
// the page placed at the caret, focused instead of the canvas, so that
// input methods work: their compositions come as TextEditing events, their
// commits (and text inserted without keys: an emoji picker, dictation) as
// TextInput.
// Swapped out (hxmc dev, host.dispose(): browser.mjs), the instance ends its
// frames, its listeners and observers and its audio, and keeps its windows'
// canvases (host.os.canvases: the next instance's option canvas, and
// host.keep), their pixels as they are: a canvas run's option canvas gives a
// new instance keeps its size and contents when they are the window's.
// host.os.stop() ends the frames and lets go of the canvases; a frame that
// throws ends them too, and goes to run's option onError when given (as an
// exit with an error code in a frame does).
//
// Audio (helder.app.os.audio.WebAudioOutput): an AudioContext at the rate asked
// for, and an AudioWorklet node (PROCESSOR, loaded from a blob) that plays
// chunks of interleaved samples posted to it, telling the page each time it
// has played one. The module's memory is not shared with the worklet, so
// the page calls the module's fill for a new chunk then (and at start: as
// many as `ahead`), copies it and posts it: the module stays at most
// `ahead` frames ahead of the output. Browsers start an AudioContext only
// after a user gesture: one made before is resumed on the page's next click
// or key. A hidden page (visibilitychange) suspends its contexts until it
// shows again. The option audioContext, a function (sampleRate, channels) =>
// context, gives another context: an OfflineAudioContext (tests), whose
// whole length start fills at once; its promise hxmcReady resolves once the
// node is connected and has those chunks (then startRendering).
//
// The program in a worker (thread.mjs, worker.mjs): there host.page, and
// the calls in PAGE are forwarded to this module's page half (export
// page: the same, given the page's host, host.program), which owns the
// canvas's element and its listeners, posts the events, the buffer's size
// and what the program reads at once (state) as they change, and a marker
// after each of the page's frames; a touch's question (scrolls_at) is
// asked at the press, each way.

// EventKind (helder/core/input/Event.hx)
const RESIZE = 2, KEY_DOWN = 3, KEY_UP = 4, MOUSE_MOVE = 5, MOUSE_DOWN = 6, MOUSE_UP = 7, TEXT_INPUT = 8, REDRAW = 9, TEXT_EDITING = 10, SCROLL = 11,
	SCALE_CHANGE = 12, POINTER_DOWN = 15, POINTER_MOVE = 16, POINTER_UP = 17, POINTER_CANCEL = 18;
// (not EventKinds: CanvasWindow hands the text to Clipboard.read's
// callback; a pointer's sample batched before its next event)
const CLIPBOARD = 100, POINTER_SAMPLE = 101;
// (PointerType, Pointer.hx's)
const POINTER_TYPES = { mouse: 0, touch: 1, pen: 2 };

// KeyboardEvent.key to an X11 KeySym: Latin-1 characters are their
// (unshifted) code, the others from this table
const KEYS = {
	Escape: 0xff1b, Enter: 0xff0d, Tab: 0xff09, Backspace: 0xff08, Delete: 0xffff, Insert: 0xff63, Home: 0xff50, End: 0xff57,
	PageUp: 0xff55, PageDown: 0xff56, ArrowLeft: 0xff51, ArrowUp: 0xff52, ArrowRight: 0xff53, ArrowDown: 0xff54,
	Shift: 0xffe1, Control: 0xffe3, Alt: 0xffe9, Meta: 0xffe7, CapsLock: 0xffe5, ContextMenu: 0xff67,
};
for (let i = 1; i <= 12; i++) KEYS['F' + i] = 0xffbd + i;

function keysym(e) {
	if (KEYS[e.key]) return KEYS[e.key];
	if (e.key.length === 1) {
		const c = e.key.toLowerCase().charCodeAt(0);
		if (c < 256) return c;
	}
	return 0;
}

// the worklet's side: a queue of chunks (Float32Arrays, interleaved), played
// in order into its output; 'clear' empties it, 'ping' is answered (once
// the chunks posted before it are queued)
const PROCESSOR = `
class HxmcOutput extends AudioWorkletProcessor {
	constructor(o) {
		super();
		this.channels = o.processorOptions.channels;
		this.queue = [];
		this.at = 0;
		this.port.onmessage = (e) => {
			if (e.data === 'clear') {
				this.queue = [];
				this.at = 0;
			} else if (e.data === 'ping') this.port.postMessage('ping');
			else this.queue.push(e.data);
		};
	}
	process(inputs, outputs) {
		const out = outputs[0], n = out[0].length, ch = this.channels;
		let i = 0;
		while (i < n && this.queue.length > 0) {
			const c = this.queue[0], frames = c.length / ch, k = Math.min(n - i, frames - this.at);
			for (let x = 0; x < out.length; x++) {
				const o = out[x];
				for (let j = 0; j < k; j++) o[i + j] = c[(this.at + j) * ch + x];
			}
			i += k;
			this.at += k;
			if (this.at === frames) {
				this.queue.shift();
				this.at = 0;
				this.port.postMessage(frames);
			}
		}
		return true;
	}
}
registerProcessor('hxmc-output', HxmcOutput);
`;
let processorUrl = null;

export default function os(host) {
	// (the program in a worker: host.page, its channel to the page; this
	// module's page half there: host.program, its channel to the worker)
	const { page, program } = host;
	// the canvases' device pixels per CSS pixel: the screen's, at most
	// run's option maxPixelRatio (a phone's 3: fewer pixels to fill each
	// frame, at 2 text stays sharp)
	const pixelRatio = () => (page ? page.state.ratio : Math.min(devicePixelRatio, host.options.maxPixelRatio ?? Infinity));
	// (a canvas's drawing buffer: its own, or what the page half knows of a worker's)
	const buf = (c) => c.hxmcBuf ?? c;
	const queue = [];
	const windows = new Set();
	// helder.app.os.Permissions' states (0 granted, 1 denied, 2 prompt, 3
	// unsupported: camera, microphone, photos, location, notifications),
	// queried now and kept as they change; Share's files for the next share
	const permissions = {
		state: [2, 2, 3, 2, 3],
		of: (s) => (s === 'granted' ? 0 : s === 'denied' ? 1 : 2),
		set(i, s) {
			permissions.state[i] = s;
			program?.post({ type: 'state', state: { permissions: permissions.state } });
		},
	};
	if (globalThis.Notification) permissions.state[4] = permissions.of(Notification.permission);
	if (!page) for (const [i, name] of [[0, 'camera'], [1, 'microphone'], [3, 'geolocation']])
		globalThis.navigator?.permissions?.query({ name }).then((s) => {
			permissions.set(i, permissions.of(s.state));
			s.onchange = () => permissions.set(i, permissions.of(s.state));
		}, () => permissions.set(i, 3));
	const shared = [];
	// helder.app.os.Photos' files read, until taken (and take's photo)
	const photos = [];
	const pick = (max, capture, done, id) => {
		if (typeof document == 'undefined') return host.call(done, id, 0);
		const input = document.createElement('input');
		input.type = 'file';
		input.accept = 'image/*';
		input.multiple = max > 1;
		if (capture) input.setAttribute('capture', capture);
		input.style.display = 'none';
		let answered = false;
		const answer = async (files) => {
			if (answered) return;
			answered = true;
			input.remove();
			photos.length = 0;
			for (const f of files.slice(0, max)) photos.push(new Uint8Array(await f.arrayBuffer()));
			program?.post({ type: 'state', state: { photos } });
			host.call(done, id, photos.length);
		};
		input.addEventListener('change', () => answer([...input.files]));
		input.addEventListener('cancel', () => answer([]));
		document.body.append(input);
		input.click();
	};
	// helder.platform.web.WebFolders': a folder is a node, {name, dir: true,
	// entries()} (an async iterator of nodes), a file {name, dir: false,
	// file()} (a promise of its File): a FileSystemHandle's, an entry's
	// (webkitGetAsEntry: a drop where there are no handles), a dropped
	// File's, or the dropped files themselves as a folder of their own
	const node = (h) => {
		if (h instanceof Blob) return { name: h.name, dir: false, file: async () => h };
		if (h.kind === 'directory') return { name: h.name, dir: true, entries: async function* () { for await (const c of h.values()) yield node(c); } };
		if (h.kind === 'file') return { name: h.name, dir: false, file: () => h.getFile() };
		if (h.isDirectory)
			return { name: h.name, dir: true, entries: async function* () {
				const r = h.createReader();
				for (;;) {
					const part = await new Promise((ok, no) => r.readEntries(ok, no));
					if (part.length === 0) return;
					for (const c of part) yield node(c);
				}
			} };
		return { name: h.name, dir: false, file: () => new Promise((ok, no) => h.file(ok, no)) };
	};
	let blobs = 0;
	// helder.app.os.Location's last fix (latitude, longitude, accuracy, altitude,
	// heading, speed, time: NaN where unknown) and the watches' ids
	const located = new Float64Array(7), watches = new Map();
	const fix = (p) => {
		const c = p.coords;
		located.set([c.latitude, c.longitude, c.accuracy, c.altitude ?? NaN, c.heading ?? NaN, c.speed ?? NaN, p.timestamp]);
		program?.post({ type: 'state', state: { located: [...located] } });
	};
	// helder.app.os.Notifications': each key's timer, then its Notification
	const notices = new Map();
	let first = true, ratio = pixelRatio();
	// the last paste event's text, and when
	let pasted = null;
	let stopped = false;
	// (hxmc dev: swapped out, the canvases kept for the next instance)
	host.onDispose?.(() => {
		host.os.canvases = [...windows].map((h) => host.handles.get(h));
		for (const c of host.os.canvases) host.keep(c);
		host.os.stop();
		for (const a of [...outputs]) hxmc_os.audio_close(a.handle);
		if (resumes) {
			for (const t of ['pointerdown', 'keydown']) document.removeEventListener(t, resume, { capture: true });
			document.removeEventListener('visibilitychange', visibility);
		}
		cancelAnimationFrame(frameId);
	});
	host.os = {
		canvases: [],
		redraw: () => { for (const h of windows) push([h, REDRAW, 0, 0, 0, 0, 0]); },
		// no more frames or events: the windows let go of their canvases (a
		// page frees a program it no longer shows: loader.js, data-stop)
		stop() {
			stopped = true;
			for (const h of windows) {
				const c = host.handles.get(h);
				c.hxmcOff?.abort();
				c.hxmcSeen?.disconnect();
				c.hxmcInput?.remove();
			}
			windows.clear();
			queue.length = 0;
		},
	};

	// (run's option timing: when each input came, frames' times)
	const timing = host.options.timing;
	let input = 0;
	// an event for the program (a composition's or the clipboard's text a string: a handle here)
	function push(ev) {
		if (timing && ev[1] !== REDRAW && !ev[12]) ev[12] = performance.timeOrigin + performance.now();
		if (program) return program.post({ type: 'event', ev });
		if (typeof ev[2] === 'string') ev[2] = host.handles.add(ev[2]);
		// (moves between two frames, compositions: the last one)
		const last = queue[queue.length - 1];
		// (a pointer's moves between two frames: one, the others its samples)
		if (ev[1] === POINTER_MOVE && last && last[1] === POINTER_MOVE && last[0] === ev[0] && last[2] === ev[2]) last[1] = POINTER_SAMPLE;
		// (scrolls between two frames: added up, at the last position)
		if (ev[1] === SCROLL && last && last[1] === SCROLL && last[0] === ev[0] && last[6] === ev[6]) {
			queue[queue.length - 1] = [ev[0], SCROLL, last[2] + ev[2], ev[3], ev[4], last[5] + ev[5], ev[6]];
			return;
		}
		if ((ev[1] === MOUSE_MOVE || ev[1] === TEXT_EDITING) && last && last[1] === ev[1] && last[0] === ev[0]) {
			if (last[1] === TEXT_EDITING && last[2]) host.handles.remove(last[2]);
			queue[queue.length - 1] = ev;
		} else queue.push(ev);
	}

	// (only once its ResizeObserver saw a change, or the pixel ratio changed: no layout read a frame)
	function sync(h) {
		const c = host.handles.get(h);
		if (!c.hxmcResized) return false;
		c.hxmcResized = false;
		const w = Math.round(c.clientWidth * pixelRatio()), hh = Math.round(c.clientHeight * pixelRatio()), b = buf(c);
		if (w > 0 && hh > 0 && (w !== b.width || hh !== b.height)) {
			b.width = w;
			b.height = hh;
			program?.post({ type: 'size', h, w, hh });
			return true;
		}
		return false;
	}

	// a pinch's step from scale a to b as a wheel's deltaY (CSS pixels), as Chrome makes it
	function pinch(a, b) {
		return a > 0 && b > 0 ? -100 * Math.log(b / a) : 0;
	}

	function listen(c, h) {
		// (from the canvas's rectangle: an event may come from a layer over it)
		const pos = (e) => {
			const r = c.getBoundingClientRect();
			return [Math.round((e.clientX - r.left - c.clientLeft) * buf(c).width / Math.max(1, c.clientWidth)), Math.round((e.clientY - r.top - c.clientTop) * buf(c).height / Math.max(1, c.clientHeight))];
		};
		const off = new AbortController();
		// the pointer's listeners, also on a layer of the page's own scroll
		// views over the canvas (helder.app.ui's: c.hxmcForward(layer)), whose
		// events are the canvas's but where they are the browser's: a
		// scrollbar's (its scroller the target), a scroll (a wheel without
		// Control, a touch's pan the program does not take)
		const FORWARD = new Set(['mousemove', 'mousedown', 'mouseup', 'pointerdown', 'pointermove', 'pointerup', 'pointercancel', 'wheel', 'touchmove', 'contextmenu']);
		const forwarded = [];
		const on = (type, f, o = {}) => {
			c.addEventListener(type, f, { ...o, signal: off.signal });
			if (FORWARD.has(type)) forwarded.push([type, f, o]);
		};
		// (over a scroll view; not a clear element taking a popup's input there for the canvas: hxmcBlock, ui's)
		const over = (e) => e.currentTarget !== c && !e.target.hxmcBlock;
		const bar = (e) => over(e) && e.target.hxmcScroller === true;
		// (a pointer no longer active, a synthetic event's: NotFoundError, and the press goes on uncaptured)
		const capture = (e) => {
			try {
				c.setPointerCapture?.(e.pointerId);
			} catch {}
		};
		// (Event.mods: Shift 1, Control 2, Alt 4, Meta 8)
		const mods = (e) => (e.shiftKey ? 1 : 0) | (e.ctrlKey ? 2 : 0) | (e.altKey ? 4 : 0) | (e.metaKey ? 8 : 0);
		// the text input's element (text_input)
		const ta = document.createElement('textarea');
		for (const [k, v] of [['autocomplete', 'off'], ['autocapitalize', 'off'], ['spellcheck', 'false'], ['tabindex', '-1']]) ta.setAttribute(k, v);
		ta.style.cssText = 'position:fixed;left:0;top:0;width:1px;height:1px;opacity:0;pointer-events:none;resize:none;border:0;padding:0;margin:0;outline:none;overflow:hidden;white-space:pre;';
		document.body.appendChild(ta);
		c.hxmcInput = ta;
		const onInput = (type, f) => ta.addEventListener(type, f, { signal: off.signal });
		const keydown = (e) => {
			// (an input method's keys: its composition's)
			if (e.isComposing || e.keyCode === 229) return;
			push([h, KEY_DOWN, keysym(e), 0, 0, 0, mods(e)]);
			// then its character (one code point: not a named key), as the native windows type them
			const cp = e.key.codePointAt(0);
			if (!e.ctrlKey && !e.metaKey && e.key.length === String.fromCodePoint(cp).length && cp >= 0x20) {
				push([h, TEXT_INPUT, cp, 0, 0, 0, mods(e)]);
				// (not typed into the textarea too)
				if (e.currentTarget === ta) e.preventDefault();
			}
			// (Tab stays in the canvas: the program moves its own focus)
			if (e.key === 'Tab' || e.key === 'Backspace') e.preventDefault();
		};
		const keyup = (e) => {
			if (!e.isComposing && e.keyCode !== 229) push([h, KEY_UP, keysym(e), 0, 0, 0, mods(e)]);
		};
		on('keydown', keydown);
		on('keyup', keyup);
		onInput('keydown', keydown);
		onInput('keyup', keyup);
		// the composition: the textarea's text from where it started to what
		// followed it then, the caret in it
		let composing = false, start = 0, tail = 0;
		const editing = (t, caret) => push([h, TEXT_EDITING, t || 0, Math.max(0, Math.min(t.length, caret)), 0, 0, 0]);
		onInput('compositionstart', () => {
			composing = true;
			start = ta.selectionStart;
			tail = ta.value.length - ta.selectionEnd;
		});
		// (before the textarea changes: its caret at the end, until the input event)
		onInput('compositionupdate', (e) => editing(e.data ?? '', (e.data ?? '').length));
		onInput('compositionend', (e) => {
			composing = false;
			editing('', 0);
			for (const ch of e.data ?? '') push([h, TEXT_INPUT, ch.codePointAt(0), 0, 0, 0, 0]);
			setTimeout(() => composing || (ta.value = ''));
		});
		onInput('input', (e) => {
			if (composing) {
				const t = ta.value.slice(start, ta.value.length - tail);
				return editing(t, ta.selectionEnd - start);
			}
			// (text inserted without its keys; not a composition's, which compositionend gave)
			if ((e.inputType === 'insertText' || e.inputType === 'insertReplacementText') && e.data)
				for (const ch of e.data) push([h, TEXT_INPUT, ch.codePointAt(0), 0, 0, 0, 0]);
			ta.value = '';
		});
		on('mousemove', (e) => bar(e) || push([h, MOUSE_MOVE, 0, ...pos(e), 0, mods(e)]));
		on('mousedown', (e) => {
			if (bar(e)) return;
			// (over a scroll view: no focus for the page's body, nor a selection)
			if (over(e)) e.preventDefault();
			// (typing: the focus stays the textarea's)
			if (c.hxmcTyping) {
				e.preventDefault();
				ta.focus({ preventScroll: true });
			} else c.focus();
			push([h, MOUSE_DOWN, 0, ...pos(e), e.button + 1, mods(e)]);
		});
		on('mouseup', (e) => bar(e) || push([h, MOUSE_UP, 0, ...pos(e), e.button + 1, mods(e)]));
		// (a mouse's press captured: a drag that leaves the canvas still
		// moves, and its release still comes, at positions outside it)
		on('pointerdown', (e) => e.pointerType === 'mouse' && !bar(e) && capture(e));
		// (the deltas in canvas pixels, in 1/256ths: in key and button; lines 40 pixels, pages the canvas)
		// (not passive: a pinch, which Chrome and Firefox send as a wheel
		// with Control, and Control with the wheel, are the program's, not
		// the page's zoom; other wheels still scroll a page around the canvas)
		let scale = 1, wheeled = false;
		on('wheel', (e) => {
			// (over a scroll view: its scroll, the browser's)
			if (over(e) && !e.ctrlKey) return;
			// (on the canvas over a scroll view's box, a popup's hole cut in it: the program's; the page would
			// scroll the view under it, Chromium choosing what a wheel scrolls without the clip-path)
			const l = c.hxmcScrolls;
			if (!over(e) && l) for (const v of l.children) {
				const r = v.getBoundingClientRect();
				if (e.clientX >= r.left && e.clientX < r.right && e.clientY >= r.top && e.clientY < r.bottom) {
					e.preventDefault();
					break;
				}
			}
			if (e.ctrlKey) {
				e.preventDefault();
				wheeled = true;
			}
			const k = (e.deltaMode === 1 ? 40 : e.deltaMode === 2 ? c.clientHeight : 1) * pixelRatio() * 256;
			// (a mouse wheel's notch, which a browser glides: in lines or pages, or
			// Chrome's and Safari's wheelDelta in whole steps of 120; a trackpad's
			// pixels are small and uneven. Bit 16 of the modifiers: Event.eased)
			const w = e.wheelDeltaY || e.wheelDeltaX || 0;
			const notch = !e.ctrlKey && (e.deltaMode !== 0 || (w !== 0 && w % 120 === 0 && Math.abs(e.deltaY || e.deltaX) >= 40));
			push([h, SCROLL, Math.round(e.deltaX * k), ...pos(e), Math.round(e.deltaY * k), mods(e) | (notch ? 1 << 16 : 0)]);
		}, { passive: false });
		// Safari's pinch: gesture events (scale since the gesture began), the
		// page's zoom unless prevented; made the wheel with Control that
		// Chrome makes of one (-100 ln of the ratio between two of them, in
		// CSS pixels), so programs have one path (none if the pinch came as
		// wheels too, as a later Safari might send it)
		on('gesturestart', (e) => {
			e.preventDefault();
			scale = 1;
			wheeled = false;
		});
		on('gesturechange', (e) => {
			e.preventDefault();
			if (wheeled) return;
			const dy = pinch(scale, e.scale);
			if (!dy) return;
			scale = e.scale;
			const r = c.getBoundingClientRect(), x = Math.round((e.clientX - r.left) * buf(c).width / Math.max(1, c.clientWidth)), y = Math.round((e.clientY - r.top) * buf(c).height / Math.max(1, c.clientHeight));
			push([h, SCROLL, 0, x, y, Math.round(dy * pixelRatio() * 256), mods(e) | 2]);
		});
		on('gestureend', (e) => e.preventDefault());
		// touches and pens: their pointer events (pointerId, PointerType,
		// sub-pixel positions in 1/256ths, button, mods, the type and the
		// buttons, pressure in 1/65536ths, the time in 1/16 ms, tilt), each
		// captured by the canvas, without the browser's mouse events
		const point = (e, kind, button) => {
			const r = c.getBoundingClientRect(), kx = buf(c).width / Math.max(1, c.clientWidth), ky = buf(c).height / Math.max(1, c.clientHeight);
			const x = Math.round((e.clientX - r.left - c.clientLeft) * kx * 256), y = Math.round((e.clientY - r.top - c.clientTop) * ky * 256);
			push([h, kind, e.pointerId, x, y, button, mods(e), (POINTER_TYPES[e.pointerType] ?? 1) | (e.buttons << 4) | (e.isPrimary ? 4096 : 0),
				Math.round((e.pressure ?? 0) * 65536), Math.round(e.timeStamp * 16) | 0, Math.round(e.tiltX ?? 0), Math.round(e.tiltY ?? 0)]);
		};
		const pointer = (e) => e.pointerType === 'touch' || e.pointerType === 'pen';
		on('pointerdown', (e) => {
			if (!pointer(e) || bar(e)) return;
			e.preventDefault();
			// (over a scroll view: uncaptured, the browser may pan it)
			if (!over(e)) capture(e);
			point(e, POINTER_DOWN, e.button + 1);
		});
		on('pointermove', (e) => {
			if (!pointer(e)) return;
			const all = e.getCoalescedEvents?.() ?? [];
			for (let i = 0; i < all.length - 1; i++) point(all[i], POINTER_SAMPLE, 0);
			point(e, POINTER_MOVE, 0);
		});
		on('pointerup', (e) => pointer(e) && point(e, POINTER_UP, e.button + 1));
		on('pointercancel', (e) => pointer(e) && point(e, POINTER_CANCEL, 0));
		// the first one's gesture, for the page: a tap focuses the canvas
		// (the textarea while typing), and the option touchAction (the
		// canvas's CSS touch-action, by default 'none') lets the browser pan
		// the page along its axes: with 'pan-y', a drag that starts vertical
		// asks the program first (scrolls_at: the query of Window.scrollsAt,
		// once a gesture, at its first move) whether something under where
		// it started scrolls that way. Yes: the drag is the program's, the
		// browser held off it (its touchmoves cancelled, the listener not
		// passive); no, or no answer: the browser pans the page (it cancels
		// the pointer when it takes it over: a PointerCancel), as at a
		// scroller's end (the page scrolls on, as a browser chains scrolls).
		// The program has the pointers' events alone: no mouse events or
		// scrolls are made of a touch
		const action = host.options.touchAction ?? 'none';
		c.style.touchAction = action;
		const words = action.split(/\s+/), pans = (...w) => words.some((a) => a === 'auto' || a === 'manipulation' || w.includes(a));
		const panX = pans('pan-x', 'pan-left', 'pan-right'), panY = pans('pan-y', 'pan-up', 'pan-down');
		let touch = null;
		// (whether the gesture is the program's: decided at its first move
		// away from where it started; then its touchmoves cancelled)
		const decide = (t, x, y) => {
			if (t.taken === undefined) {
				const dx = t.x - x, dy = t.y - y, vertical = Math.abs(dy) > Math.abs(dx);
				// (over a scroll view: it pans, unless the program takes the drag)
				const a = t.over || (vertical ? panY : panX);
				// (asked along the gesture's axis: a vertical one does not move a carousel)
				// (the program in a worker: its answers asked for at the press, each way; none yet, no)
				t.taken = !a || (query !== 0 && (program ? t.ways?.[vertical ? (dy > 0 ? 0 : 1) : dx > 0 ? 2 : 3] === 1
					: host.call(query, h, t.x, t.y, vertical ? 0 : Math.round(dx), vertical ? Math.round(dy) : 0) === 1));
			}
			return t.taken;
		};
		on('touchmove', (e) => {
			const t = touch;
			if (!t || !e.cancelable) return;
			if (t.taken === undefined) {
				const p = e.changedTouches[0], r = c.getBoundingClientRect();
				const x = Math.round((p.clientX - r.left - c.clientLeft) * buf(c).width / Math.max(1, c.clientWidth));
				const y = Math.round((p.clientY - r.top - c.clientTop) * buf(c).height / Math.max(1, c.clientHeight));
				// (within a few pixels: no direction yet, nor a pan of the browser's)
				if (Math.hypot(x - t.x, y - t.y) < 4 * pixelRatio()) return;
				decide(t, x, y);
			}
			if (t.taken) e.preventDefault();
		}, { passive: false });
		on('pointerdown', (e) => {
			if (!pointer(e) || touch) return;
			const [x, y] = pos(e);
			const t = (touch = { id: e.pointerId, x, y, drag: false, taken: undefined, over: over(e), ways: null });
			const k = 8 * pixelRatio();
			if (program && query !== 0) Promise.all([[0, k], [0, -k], [k, 0], [-k, 0]].map(([dx, dy]) => host.call(query, h, x, y, dx, dy))).then((w) => (t.ways = w));
		});
		on('pointermove', (e) => {
			if (!touch || e.pointerId !== touch.id || touch.drag) return;
			const [x, y] = pos(e);
			if (Math.hypot(x - touch.x, y - touch.y) <= 8 * pixelRatio()) return;
			// (the browser's gesture: neither a drag nor a tap)
			if (!decide(touch, x, y)) {
				touch = null;
				return;
			}
			touch.drag = true;
		});
		const lift = (e) => {
			if (!touch || e.pointerId !== touch.id) return;
			const t = touch;
			touch = null;
			// (a tap: the canvas focused; cancelled: the browser took the pointer over, to pan the page)
			if (t.drag || e.type === 'pointercancel') return;
			if (c.hxmcTyping) ta.focus({ preventScroll: true });
			else c.focus();
		};
		on('pointerup', lift);
		on('pointercancel', lift);
		on('contextmenu', (e) => e.preventDefault());
		c.hxmcForward = (l) => {
			for (const [type, f, o] of forwarded) l.addEventListener(type, f, { ...o, signal: off.signal });
		};
		if (c.hxmcScrolls) c.hxmcForward(c.hxmcScrolls);
		const paste = (e) => {
			pasted = { text: e.clipboardData ? e.clipboardData.getData('text/plain') : '', at: performance.now() };
			e.preventDefault();
		};
		on('paste', paste);
		onInput('paste', paste);
		return off;
	}

	// (an output's chunks, up to `ahead` frames queued in the worklet)
	function pump(a, h) {
		while (a.running && a.queued < a.ahead) {
			host.call(a.fill, h, a.frames);
			// (the callback closed it, or the program ended)
			if (!a.running || host.exitCode !== null) break;
			const chunk = new Float32Array(host.memory().buffer, a.buffer, a.frames * a.channels).slice();
			if (a.node) a.node.port.postMessage(chunk, [chunk.buffer]);
			else a.pending.push(chunk);
			a.queued += a.frames;
		}
	}
	const resume = () => {
		if (document.hidden) return;
		for (const a of outputs) if (a.running && a.ctx.state === 'suspended') a.ctx.resume();
	};
	// (the page hidden: a tab in the background, a phone's browser left, its
	// screen off; its outputs' contexts suspended, resumed when it shows again)
	const visibility = () => {
		if (!document.hidden) return resume();
		for (const a of outputs) if (!a.offline && a.ctx.state === 'running') a.ctx.suspend();
	};
	const outputs = new Set();
	let resumes = false;
	// Window.scrollsAt's query (a callback; 0: none)
	let query = 0;
	// the next frame's requestAnimationFrame
	let frameId = 0;
	// (a resize's frame now, start's, so that the frame laying out the new
	// size shows it, not the old one stretched: on the page's thread one
	// outside the animation frames; in a worker the one waiting, if any)
	let frameNow = null;
	let keyboardAt = 0;
	// App.backDepth's history entry (one of the page's own, state
	// {helderBack: 1}, while want: the app deep): pushed, or on its way out
	// (leaving: history.back() asked, its popstate not yet come)
	const back = {
		f: 0, want: false, pushed: false, leaving: false, watching: false,
		sync() {
			if (back.leaving || route.f) return;
			if (back.want && !back.pushed) {
				history.pushState({ helderBack: 1 }, '');
				back.pushed = true;
			} else if (!back.want && back.pushed) {
				back.pushed = false;
				back.leaving = true;
				history.back();
			}
		},
	};

	// helder.app.os.History's: the page's history an app's own (f its popped
	// callback), its entries' states {helderRoute: index}; while waiting
	// (history.go asked, its popstate not yet come) what is asked queues
	const route = {
		f: 0, index: 0, base: 0, waiting: false, watching: false, queue: [],
		run(op) {
			if (route.waiting) route.queue.push(op);
			else op();
		},
		at: (state) => (state && typeof state.helderRoute === 'number' ? state.helderRoute : 0),
	};

	// the soft keyboard's height (keyboard)
	const viewportKeyboard = () => {
		const vv = globalThis.visualViewport;
		return vv ? Math.max(0, Math.round(innerHeight - vv.height - vv.offsetTop)) : 0;
	};
	// (in a worker: the windows' canvases resized to the newest sizes the
	// page told, before a frame; only what changed, as setting either
	// reallocates the drawing buffer)
	function resizeNext() {
		for (const h of windows) {
			const c = host.handles.get(h), n = c.hxmcNext;
			if (!n) continue;
			c.hxmcNext = null;
			if (c.width === n[0] && c.height === n[1]) continue;
			if (c.width !== n[0]) c.width = n[0];
			if (c.height !== n[1]) c.height = n[1];
			push([h, RESIZE, 0, n[0], n[1], 0, 0]);
		}
	}
	// (whether the page's styles leave a canvas's displayed size its buffer's: told before its control went to a worker)
	function unsized(c) {
		if (c.hxmcUnsized !== undefined) return c.hxmcUnsized;
		const w0 = c.clientWidth;
		c.width += 1;
		return c.clientWidth !== w0;
	}
	// what the program reads at once of the page (in a worker: told as it changes)
	const MEDIA = ['(prefers-reduced-motion: reduce)', '(prefers-contrast: more)', '(prefers-contrast: less)', '(prefers-contrast: custom)',
		'(prefers-color-scheme: dark)', '(orientation: portrait)', '(orientation: landscape)'];
	const settings = () => MEDIA.reduce((bits, query, i) => bits | (globalThis.matchMedia?.(query).matches ? 1 << i : 0), 0);
	const dark = () => (globalThis.matchMedia?.('(prefers-color-scheme: dark)').matches ? 1 : 0);
	function store() {
		try {
			return Object.fromEntries(Object.keys(localStorage).map((k) => [k, localStorage.getItem(k)]));
		} catch {
			return null;
		}
	}
	const pageState = () => ({ ratio: pixelRatio(), keyboard: viewportKeyboard(), dark: dark(), settings: settings(), permissions: permissions.state,
		location: location.pathname + location.search, store: store(), shown: {}, gamepads: [] });

	// the page half, the program in a worker: the first window's canvas
	// (run's option canvas, else one made), its control given to the worker,
	// and what the program reads at once
	host.os.transfer = () => {
		let c = typeof host.options.canvas === 'string' ? document.getElementById(host.options.canvas) : host.options.canvas;
		if (!c) {
			c = document.createElement('canvas');
			c.style.cssText = 'display:block;position:fixed;inset:0;width:100%;height:100%';
			document.body.appendChild(c);
			c.hxmcPrepared = 'made';
		}
		c.hxmcUnsized = c.hxmcPrepared === 'made' ? false : unsized(c);
		c.hxmcBuf = { width: c.width, height: c.height };
		host.options.canvas = c;
		const state = pageState();
		state.view = { made: c.hxmcPrepared === 'made', width: c.clientWidth, height: c.clientHeight };
		return { canvas: c.transferControlToOffscreen(), state };
	};
	// (the page half: what the worker's program reads at once, told as it changes)
	let watching = false;
	function watch() {
		if (watching) return;
		watching = true;
		const tell = (state) => program.post({ type: 'state', state });
		// (the pixel ratio and the soft keyboard, checked each of the page's frames as the program would)
		const check = () => {
			if (stopped) return;
			requestAnimationFrame(check);
			program.post({ type: 'frame', at: performance.timeOrigin + performance.now() });
			if (pixelRatio() !== ratio) {
				tell({ ratio: (ratio = pixelRatio()) });
				for (const h of windows) {
					host.handles.get(h).hxmcResized = true;
					sync(h);
				}
			}
			const kb = viewportKeyboard();
			if (kb !== keyboardAt) tell({ keyboard: (keyboardAt = kb) });
		};
		requestAnimationFrame(check);
		for (const q of MEDIA) matchMedia(q).addEventListener('change', () => tell({ settings: settings(), dark: dark() }));
		addEventListener('storage', () => tell({ store: store() }));
		// (the gamepads' states, each frame while one is connected)
		let pads = 0;
		const poll = () => {
			const list = [...navigator.getGamepads()].map((pad) => (pad?.connected ? [...pad.buttons.slice(0, 17).map((b) => b.value || (b.pressed ? 1 : 0)), ...pad.axes.slice(0, 4)] : null));
			tell({ gamepads: list });
			if (pads > 0) requestAnimationFrame(poll);
		};
		addEventListener('gamepadconnected', () => pads++ || requestAnimationFrame(poll));
		addEventListener('gamepaddisconnected', () => pads--);
	}

	// the program's half in a worker: the page's calls forwarded (WORKER),
	// what it reads at once from what the page told, its events posted
	function worker() {
		const s = page.state;
		for (const [k, sig] of Object.entries(PAGE)) hxmc_os[k] = page.forward('hxmc_os', k, sig);
		page.on('event', (m) => push(m.ev));
		page.on('size', (m) => {
			const c = host.handles.get(m.h);
			if (!c) return;
			// (the newest kept, the canvas resized by the next frame: a resize
			// reallocates its drawing buffer, tens of ms under a software GL,
			// so that sizes come in while one is made, each made in turn. Drawn
			// by the frame waiting for the page's marker, at once: the page
			// shows the old frame stretched until a new one comes; never a frame
			// more, so that a burst of sizes draws the newest once)
			c.hxmcNext = [m.w, m.hh];
			frameNow?.();
		});
		page.on('state', (m) => {
			const t = m.state;
			if (t.shown) Object.assign(s.shown, t.shown);
			if (t.photos) photos.splice(0, photos.length, ...t.photos);
			if (t.located) located.set(t.located);
			if (t.permissions) permissions.state = t.permissions;
			for (const k of ['ratio', 'keyboard', 'dark', 'settings', 'store', 'gamepads', 'location']) if (k in t) s[k] = t[k];
			if ('ratio' in t) for (const h of windows) push([h, SCALE_CHANGE, 0, 0, 0, 0, 0]);
			if ('keyboard' in t) for (const h of windows) push([h, RESIZE, 0, host.handles.get(h).width, host.handles.get(h).height, 0, 0]);
		});
		permissions.state = s.permissions;
		const forward = (k) => page.forward('hxmc_os', k, PAGE[k] ?? '');
		const open = forward('window_open'), store = forward('store_set'), pushed = forward('history_push'), scrolls = forward('scrolls_at');
		Object.assign(hxmc_os, {
			// (one window: the canvas the page gave the worker)
			window_open(title, width, height) {
				const v = s.view, c = page.canvas;
				if (!c || windows.size > 0) return 0;
				const fill = v.made || (width === 0 && height === 0), r = pixelRatio();
				c.width = Math.max(1, Math.round((fill ? v.width : width) * r));
				c.height = Math.max(1, Math.round((fill ? v.height : height) * r));
				const h = host.handles.add(c);
				open(title, width, height, h);
				windows.add(h);
				return h;
			},
			window_close(h) {
				forward('window_close')(h);
				windows.delete(h);
			},
			canvas: () => 0,
			keyboard: () => s.keyboard,
			prefers_dark: () => s.dark,
			settings: () => s.settings,
			notify_schedule(...a) {
				if (permissions.state[4] !== 0) return 0;
				forward('notify_schedule')(...a);
				return 1;
			},
			gamepad_state(i, p) {
				const pad = s.gamepads[i];
				if (!pad) return 0;
				new Float32Array(host.memory().buffer, p, 21).set(pad);
				return 1;
			},
			store_available: () => (s.store ? 1 : 0),
			store_get(k) {
				const v = s.store?.[host.string(k)];
				return v == null ? 0 : host.handles.add(v);
			},
			store_set(k, v) {
				if (s.store) {
					if (v) s.store[host.string(k)] = host.string(v);
					else delete s.store[host.string(k)];
				}
				store(k, v);
			},
			// (where the page is: as the program last moved it)
			location: () => host.handles.add(s.location),
			history_push(p, push) {
				const u = new URL(host.string(p), 'http://x' + s.location);
				s.location = u.pathname + u.search;
				pushed(p, push);
			},
			scrolls_at(f) {
				query = f;
				scrolls(f);
			},
		});
	}
	// (the page moved in its history: the program in a worker told first)
	const told = () => program?.post({ type: 'state', state: { location: location.pathname + location.search } });
	const hxmc_os = {
		audio_open(rate, channels, frames, buffer, fill) {
			if (typeof AudioWorkletNode === 'undefined') return 0;
			const ctx = host.options.audioContext ? host.options.audioContext(rate, channels) : new AudioContext({ sampleRate: rate, latencyHint: 'interactive' });
			const offline = typeof OfflineAudioContext !== 'undefined' && ctx instanceof OfflineAudioContext;
			// (about 50 ms ahead, in chunks)
			const ahead = offline ? ctx.length : frames * Math.max(2, Math.ceil(ctx.sampleRate * 0.05 / frames));
			const a = { ctx, channels, frames, buffer, fill, ahead, offline, node: null, queued: 0, running: false, pending: [] };
			const h = host.handles.add(a);
			a.handle = h;
			processorUrl ??= URL.createObjectURL(new Blob([PROCESSOR], { type: 'text/javascript' }));
			// (ready once the worklet has the chunks posted so far)
			ctx.hxmcReady = ctx.audioWorklet.addModule(processorUrl).then(() => new Promise((ready) => {
				if (a.closed) return ready();
				a.node = new AudioWorkletNode(ctx, 'hxmc-output', { numberOfInputs: 0, outputChannelCount: [channels], processorOptions: { channels } });
				a.node.port.onmessage = (e) => {
					if (e.data === 'ping') return ready();
					a.queued = Math.max(0, a.queued - e.data);
					pump(a, h);
				};
				a.node.connect(ctx.destination);
				for (const c of a.pending) a.node.port.postMessage(c, [c.buffer]);
				a.pending = [];
				a.node.port.postMessage('ping');
			}));
			if (!offline && !resumes) {
				resumes = true;
				for (const t of ['pointerdown', 'keydown']) document.addEventListener(t, resume, { capture: true });
				document.addEventListener('visibilitychange', visibility);
			}
			outputs.add(a);
			return h;
		},
		audio_rate: (h) => host.handles.get(h).ctx.sampleRate,
		audio_latency(h) {
			const a = host.handles.get(h);
			return a.ahead / a.ctx.sampleRate + (a.ctx.baseLatency ?? 0) + (a.ctx.outputLatency ?? 0);
		},
		audio_start(h) {
			const a = host.handles.get(h);
			a.running = true;
			if (!a.offline) a.ctx.resume();
			pump(a, h);
		},
		audio_stop(h) {
			const a = host.handles.get(h);
			a.running = false;
			a.queued = 0;
			a.pending = [];
			if (a.node) a.node.port.postMessage('clear');
			if (!a.offline) a.ctx.suspend();
		},
		audio_close(h) {
			const a = host.handles.get(h);
			a.running = false;
			a.closed = true;
			if (a.node) a.node.disconnect();
			if (!a.offline) a.ctx.close();
			outputs.delete(a);
			host.handles.remove(h);
		},

		// (hw: the program's handle for it, the program in a worker)
		window_open(title, width, height, hw) {
			const given = first && host.options.canvas;
			first = false;
			let c = typeof given === 'string' ? document.getElementById(given) : given;
			// (made by transfer: already the page's, its control the worker's)
			const made = !c || c.hxmcPrepared === 'made';
			if (!c) {
				c = document.createElement('canvas');
				document.body.appendChild(c);
			}
			if (made) c.setAttribute('aria-label', host.string(title));
			// (a canvas the page does not size, whose displayed size is its
			// buffer's: it would grow with the buffer; one an earlier instance
			// sized, kept by hxmc dev: as it is, its pixels too, when its size
			// is the window's)
			const kept = !made && c.hxmcKeepStyled === true;
			// (a canvas made: the page filled, whatever size the window asked
			// for, as the page is the program's; 0 x 0 with a canvas given: its
			// box, unless the page sizes it)
			const fill = made || (width === 0 && height === 0);
			if (fill) {
				if (made) c.style.cssText = 'display:block;position:fixed;inset:0;width:100%;height:100%';
				else if (unsized(c)) c.style.cssText += ';display:block;width:100%;height:100%';
			} else if (!kept) {
				if (made || unsized(c)) {
					c.style.width = width + 'px';
					c.style.height = height + 'px';
					c.hxmcKeepStyled = true;
				}
			} else if (c.style.width !== width + 'px' || c.style.height !== height + 'px') {
				c.style.width = width + 'px';
				c.style.height = height + 'px';
			}
			const bw = Math.max(1, Math.round((fill ? c.clientWidth : width) * pixelRatio())), bh = Math.max(1, Math.round((fill ? c.clientHeight : height) * pixelRatio()));
			const b = buf(c);
			if (b.width !== bw) b.width = bw;
			if (b.height !== bh) b.height = bh;
			if (c.tabIndex < 0) c.tabIndex = 0;
			const h = hw ?? host.handles.add(c);
			if (hw) host.handles.set(hw, c);
			program?.post({ type: 'size', h, w: bw, hh: bh });
			// (its displayed size followed: the page's styles, a ResizeObserver
			// drawing a frame at once (its callbacks come after the animation
			// frames' and before the paint: a frame later the page would show the
			// old one stretched), or telling the worker)
			c.hxmcResized = true;
			c.hxmcSize = new ResizeObserver(() => {
				c.hxmcResized = true;
				if (program) sync(h);
				else if (frameNow && sync(h)) {
					push([h, RESIZE, 0, b.width, b.height, 0, 0]);
					frameNow();
				}
			});
			c.hxmcSize.observe(c);
			sync(h);
			c.hxmcOff = listen(c, h);
			// (in a worker: the page's resize told at once, its layout read then,
			// before the frame's animation frames: the worker draws while the page
			// lays out, rather than from the ResizeObserver's after it, a frame on)
			if (program) addEventListener('resize', () => {
				c.hxmcResized = true;
				sync(h);
			}, { signal: c.hxmcOff.signal });
			c.hxmcSeen = new IntersectionObserver(([e]) => {
				c.hxmcShown = e.isIntersecting;
				program?.post({ type: 'state', state: { shown: { [h]: e.isIntersecting } } });
			});
			c.hxmcSeen.observe(c);
			c.hxmcMade = made;
			windows.add(h);
			if (program) watch();
			return h;
		},
		window_close(h) {
			const c = host.handles.get(h);
			c.hxmcOff.abort();
			c.hxmcSeen.disconnect();
			c.hxmcSize.disconnect();
			c.hxmcInput.remove();
			if (c.hxmcMade) c.remove();
			windows.delete(h);
			host.handles.remove(h);
		},
		canvas(id) {
			const c = document.getElementById(host.string(id));
			return c instanceof HTMLCanvasElement ? host.handles.add(c) : 0;
		},
		width: (h) => host.handles.get(h).width,
		height: (h) => host.handles.get(h).height,
		// a frame drawn on the CPU (helder.gfx.Blit, -D helder.soft: no WebGL context) into the canvas's 2D context
		put_pixels(h, p, w, ht) {
			const c = host.handles.get(h);
			const x = c.hxmc2d || (c.hxmc2d = c.getContext('2d'));
			x.putImageData(new ImageData(new Uint8ClampedArray(host.memory().buffer, p, 4 * w * ht).slice(), w, ht), 0, 0);
		},
		scale: () => pixelRatio(),
		// the soft keyboard over the page (CSS pixels): the layout viewport's
		// height the visual viewport leaves below it (0 where the keyboard
		// resizes the page instead, and on the desktop)
		keyboard: () => keyboardAt,
		prefers_dark: () => (globalThis.matchMedia?.('(prefers-color-scheme: dark)').matches ? 1 : 0),
		settings: () => [
			'(prefers-reduced-motion: reduce)', '(prefers-contrast: more)', '(prefers-contrast: less)',
			'(prefers-contrast: custom)', '(prefers-color-scheme: dark)', '(orientation: portrait)', '(orientation: landscape)',
		].reduce((bits, query, i) => bits | (globalThis.matchMedia?.(query).matches ? 1 << i : 0), 0),
		locale_languages: () => host.handles.add((globalThis.navigator?.languages ?? []).join(':')),
		locale_number(value, locale, decimals, percent, currency) {
			const opts = currency ? { style: 'currency', currency: host.string(currency) } : percent ? { style: 'percent' } : {};
			if (decimals >= 0) opts.minimumFractionDigits = opts.maximumFractionDigits = decimals;
			try {
				return host.handles.add(new Intl.NumberFormat(host.string(locale), opts).format(value));
			} catch {
				return 0;
			}
		},
		locale_date(value, locale, date, time) {
			const styles = [undefined, 'short', 'medium', 'long', 'full'];
			try {
				return host.handles.add(new Intl.DateTimeFormat(host.string(locale), { dateStyle: styles[date], timeStyle: styles[time] }).format(value));
			} catch {
				return 0;
			}
		},
		locale_watch(changed) {
			const notify = () => host.call(changed);
			const foreground = () => { if (!document.hidden) notify(); };
			globalThis.addEventListener?.('languagechange', notify);
			globalThis.document?.addEventListener('visibilitychange', foreground);
			host.onDispose?.(() => {
				globalThis.removeEventListener?.('languagechange', notify);
				globalThis.document?.removeEventListener('visibilitychange', foreground);
			});
		},
		network: () => (globalThis.navigator?.onLine === false ? 0 : 1 + ['wifi', 'cellular', 'ethernet'].indexOf(globalThis.navigator?.connection?.type) + 1),
		permission_status: (p) => permissions.state[p],
		permission_request(p, done, id) {
			const answer = (s) => {
				permissions.set(p, s);
				host.call(done, id, s);
			};
			const media = [{ video: true }, { audio: true }][p];
			if (media && navigator.mediaDevices?.getUserMedia)
				navigator.mediaDevices.getUserMedia(media).then((stream) => {
					for (const t of stream.getTracks()) t.stop();
					answer(0);
				}, (e) => answer(e?.name === 'NotAllowedError' ? 1 : 3));
			else if (p === 4 && globalThis.Notification?.requestPermission)
				Notification.requestPermission().then((r) => answer(permissions.of(r)), () => answer(1));
			else host.call(done, id, permissions.state[p] < 2 ? permissions.state[p] : 3);
		},
		notify_schedule(key, title, body, ms, clicked) {
			if (!globalThis.Notification || Notification.permission !== 'granted') return 0;
			clearTimeout(notices.get(key)?.timer);
			const t = host.string(title), b = host.string(body);
			const timer = setTimeout(() => {
				const n = new Notification(t, b ? { body: b, tag: String(key) } : { tag: String(key) });
				n.onclick = () => {
					globalThis.focus?.();
					n.close();
					host.call(clicked, key);
				};
				notices.set(key, { shown: n });
			}, ms);
			notices.set(key, { timer });
			return 1;
		},
		notify_cancel(key) {
			const n = notices.get(key);
			clearTimeout(n?.timer);
			n?.shown?.close();
			notices.delete(key);
		},
		photos_pick: (max, done, id) => pick(max, null, done, id),
		camera_take: (front, done, id) => pick(1, front ? 'user' : 'environment', done, id),
		location_current(precise, done, id) {
			const geo = globalThis.navigator?.geolocation;
			if (!geo) return host.call(done, id, 0);
			geo.getCurrentPosition((p) => {
				fix(p);
				host.call(done, id, 1);
			}, () => host.call(done, id, 0), { enableHighAccuracy: precise === 1, timeout: 30000 });
		},
		location_watch(precise, moved, id) {
			const geo = globalThis.navigator?.geolocation;
			if (!geo) return;
			watches.set(id, geo.watchPosition((p) => {
				fix(p);
				host.call(moved, id, 1);
			}, () => {}, { enableHighAccuracy: precise === 1 }));
		},
		location_stop(id) {
			if (watches.has(id)) navigator.geolocation.clearWatch(watches.get(id));
			watches.delete(id);
		},
		location_value: (k) => located[k],
		// helder.app.os.DeviceInfo's lines: the browser, its vendor, the system, its version
		device_info() {
			const n = globalThis.navigator ?? {}, ua = n.userAgent ?? '', brands = n.userAgentData?.brands ?? [];
			const brand = brands.find((b) => !/not.?a.?brand|chromium/i.test(b.brand)) ?? brands[0];
			const named = /(Firefox|Edg|Chrome|Version)\/([\d.]+)/.exec(ua);
			const browser = brand ? `${brand.brand} ${brand.version}` : named ? `${{ Edg: 'Edge', Version: 'Safari' }[named[1]] ?? named[1]} ${named[2]}` : '';
			const os = n.userAgentData?.platform || (/Android/.test(ua) ? 'Android' : /iPhone|iPad|iPod/.test(ua) ? 'iOS' : /Mac/.test(ua) ? 'macOS' : /Windows/.test(ua) ? 'Windows' : /Linux|CrOS/.test(ua) ? 'Linux' : '');
			const v = /Android ([\d.]+)|OS ([\d_]+) like Mac|Mac OS X ([\d_.]+)|Windows NT ([\d.]+)/.exec(ua);
			const version = v ? (v[1] ?? v[2] ?? v[3] ?? v[4]).replace(/_/g, '.') : '';
			return host.handles.add([browser, n.vendor ?? '', os, version].join('\n'));
		},
		folders_available: () => (typeof globalThis.showDirectoryPicker == 'function' ? 1 : 0),
		// a folder picked (read only): done(id, its node's handle; 0 when cancelled or there is no picker)
		folders_pick(done, id) {
			if (typeof globalThis.showDirectoryPicker != 'function') return host.call(done, id, 0);
			showDirectoryPicker({ mode: 'read' }).then((h) => host.call(done, id, host.handles.add(node(h))), () => host.call(done, id, 0));
		},
		folders_name: (h) => host.handles.add(host.handles.get(h)?.name ?? ''),
		// a folder's entries, at most 500 a batch: done(id, a string handle
		// of their lines (folder or file, name, size, modified in ms, then a
		// folder's node handle or the name its File is kept under for
		// helder.web.media, host.blob), 1 when it is the last, else 0; -1: failed)
		folders_list(h, done, id) {
			const dir = host.handles.get(h);
			(async () => {
				let lines = [];
				for await (const c of dir.entries()) {
					if (c.dir) lines.push(['folder', c.name, 0, 0, host.handles.add(c)].join('\t'));
					else {
						const f = await c.file().catch(() => null);
						if (!f) continue;
						const key = 'helder.app.os.folders/' + ++blobs;
						host.blob?.(key, f);
						lines.push(['file', c.name, f.size, f.lastModified, key].join('\t'));
					}
					if (lines.length < 500) continue;
					host.call(done, id, host.handles.add(lines.join('\n')), 0);
					lines = [];
				}
				host.call(done, id, host.handles.add(lines.join('\n')), 1);
			})().catch(() => host.call(done, id, 0, -1));
		},
		// what is dropped on the page from now on: dropped(a folder's node
		// handle: the folder dropped, else a folder "Dropped" of what was);
		// the items taken while the drop event lasts, read after
		folders_drop(dropped) {
			if (typeof document == 'undefined') return;
			document.addEventListener('dragover', (e) => {
				if (!e.dataTransfer?.types.includes('Files')) return;
				e.preventDefault();
				e.dataTransfer.dropEffect = 'copy';
			});
			document.addEventListener('drop', (e) => {
				if (!e.dataTransfer?.types.includes('Files')) return;
				e.preventDefault();
				// (each item's handle, else its entry, else its File: a drop the page made has neither)
				const got = [...e.dataTransfer.items].filter((i) => i.kind === 'file')
					.map((i) => ({ handle: i.getAsFileSystemHandle?.(), entry: i.webkitGetAsEntry?.(), file: i.getAsFile() }));
				Promise.all(got.map((g) => Promise.resolve(g.handle).catch(() => null).then((h) => h ?? g.entry ?? g.file))).then((hs) => {
					const nodes = hs.filter((h) => h).map(node);
					if (nodes.length === 0) return;
					const one = nodes.length === 1 && nodes[0].dir ? nodes[0] : { name: 'Dropped', dir: true, entries: async function* () { yield* nodes; } };
					host.call(dropped, host.handles.add(one));
				});
			});
		},
		photos_length: (i) => photos[i]?.length ?? 0,
		photos_take(i, p, n) {
			if (photos[i]) new Uint8Array(host.memory().buffer, p, Math.min(n, photos[i].length)).set(photos[i].subarray(0, n));
		},
		photos_clear() {
			photos.length = 0;
		},
		share_file(name, p, n, type) {
			shared.push(new File([host.bytes(p, n).slice()], host.string(name), { type: host.string(type) }));
		},
		share(text, url, done, id) {
			const data = {}, t = host.string(text), u = host.string(url), files = shared.splice(0);
			if (t) data.text = t;
			if (u) data.url = u;
			if (files.length && navigator.canShare?.({ files })) data.files = files;
			if (!navigator.share) return host.call(done, id, 0);
			navigator.share(data).then(() => host.call(done, id, 1), () => host.call(done, id, 0));
		},
		apple: () => (/mac|iphone|ipad|ipod/i.test(navigator.userAgentData?.platform || navigator.platform || '') ? 1 : 0),
		vibrate(ms) {
			try {
				navigator.vibrate?.(ms);
			} catch {}
		},
		open_url(p) {
			globalThis.open?.(host.string(p), '_blank', 'noopener');
		},
		console_log(p) {
			console.log(host.string(p));
		},
		download(name, p, n, type) {
			if (typeof document == 'undefined') return;
			const url = URL.createObjectURL(new Blob([host.bytes(p, n).slice()], { type: host.string(type) }));
			const a = document.createElement('a');
			a.href = url;
			a.download = host.string(name);
			a.click();
			setTimeout(() => URL.revokeObjectURL(url), 10000);
		},
		clipboard_write(p) {
			const s = host.string(p);
			navigator.clipboard?.writeText(s).catch(() => {});
		},
		clipboard_read() {
			const deliver = (s) => push([0, CLIPBOARD, s == null ? 0 : String(s), 0, 0, 0, 0]);
			if (pasted && performance.now() - pasted.at < 1000) {
				const t = pasted.text;
				pasted = null;
				deliver(t);
			} else if (navigator.clipboard?.readText) navigator.clipboard.readText().then(deliver, () => deliver(null));
			else deliver(null);
		},
		// gamepad i (Gamepads.hx): its buttons' values then its axes into p
		gamepad_state(i, p) {
			const pad = navigator.getGamepads ? navigator.getGamepads()[i] : null;
			if (!pad || !pad.connected) return 0;
			const f = new Float32Array(host.memory().buffer, p, 21);
			for (let b = 0; b < 17; b++) f[b] = pad.buttons[b] ? pad.buttons[b].value || (pad.buttons[b].pressed ? 1 : 0) : 0;
			for (let a = 0; a < 4; a++) f[17 + a] = pad.axes[a] ?? 0;
			return 1;
		},
		// helder.web.storage.Storage's: localStorage (a private window's may throw: none then)
		store_available() {
			try {
				return typeof localStorage === 'object' && localStorage !== null ? 1 : 0;
			} catch {
				return 0;
			}
		},
		store_get(k) {
			try {
				const v = localStorage.getItem(host.string(k));
				return v === null ? 0 : host.handles.add(v);
			} catch {
				return 0;
			}
		},
		store_set(k, v) {
			try {
				if (v) localStorage.setItem(host.string(k), host.string(v));
				else localStorage.removeItem(host.string(k));
			} catch {}
		},
		// a string handle's UTF-8 length, then its bytes into p (the handle freed)
		text_length: (h) => new TextEncoder().encode(host.handles.get(h)).length,
		text_take(h, p) {
			const b = new TextEncoder().encode(host.handles.get(h));
			new Uint8Array(host.memory().buffer, p, b.length).set(b);
			host.handles.remove(h);
		},
		// text input on: the textarea at that area of the canvas (buffer
		// pixels), focused while the focus is the canvas's (or its fallback
		// content's: helder.app.ui's accessibility mirror); off: the canvas focused again
		text_input(h, on, x, y, w, ht) {
			const c = host.handles.get(h), ta = c.hxmcInput;
			c.hxmcTyping = !!on;
			const a = document.activeElement;
			if (on) {
				const r = c.getBoundingClientRect();
				const kx = c.clientWidth / Math.max(1, buf(c).width), ky = c.clientHeight / Math.max(1, buf(c).height);
				const s = ta.style;
				s.left = r.left + c.clientLeft + x * kx + 'px';
				s.top = r.top + c.clientTop + y * ky + 'px';
				s.width = Math.max(1, w * kx) + 'px';
				s.height = s.lineHeight = Math.max(1, ht * ky) + 'px';
				if (a === c || c.contains(a)) ta.focus({ preventScroll: true });
			} else if (a === ta) c.focus({ preventScroll: true });
		},
		set_title(p) {
			document.title = host.string(p);
		},
		set_size(h, w, ht, min) {
			const st = host.handles.get(h).style;
			if (min) {
				st.minWidth = w + 'px';
				st.minHeight = ht + 'px';
			} else {
				st.width = w + 'px';
				st.height = ht + 'px';
			}
		},
		set_cursor(h, c) {
			const el = host.handles.get(h), cursor = ['default', 'pointer', 'text', 'crosshair', 'move', 'not-allowed', 'ew-resize', 'ns-resize', 'grab', 'grabbing'][c] ?? 'default';
			el.style.cursor = cursor;
			// (the layer of scroll views over it: the same)
			if (el.hxmcScrolls) el.hxmcScrolls.style.cursor = cursor;
		},
		next_event(p) {
			const ev = queue.shift();
			if (!ev) return 0;
			const a = new Int32Array(host.memory().buffer, p, 12);
			a.fill(0);
			a.set(ev.slice(0, 12));
			if (ev[12]) input = ev[12];
			return 1;
		},
		scrolls_at(f) {
			query = f;
		},
		visibility(f) {
			const told = () => host.call(f, document.hidden ? 1 : 0);
			document.addEventListener('visibilitychange', told);
			if (document.hidden) told();
		},
		history_own(f) {
			route.f = f;
			route.index = route.base = route.at(history.state);
			route.queue = [];
			route.waiting = false;
			if (!f || route.watching) return;
			route.watching = true;
			addEventListener('popstate', (e) => {
				told();
				if (!route.f) return;
				if (route.waiting) {
					route.waiting = false;
					while (route.queue.length > 0 && !route.waiting) route.queue.shift()();
					return;
				}
				const i = route.at(e.state);
				// (forward: not the app's to redo)
				if (i > route.index) {
					route.run(() => {
						route.waiting = true;
						history.go(route.index - i);
					});
					return;
				}
				const steps = route.index - Math.max(i, route.base);
				route.index = Math.max(i, route.base);
				if (steps > 0) host.call(route.f, steps);
			});
		},
		history_push(p, push) {
			const url = host.string(p);
			route.run(() => {
				if (push) history.pushState({ helderRoute: ++route.index }, '', url);
				else history.replaceState({ ...(history.state || {}), helderRoute: route.index }, '', url);
			});
		},
		history_go(n) {
			route.run(() => {
				route.index += n;
				route.waiting = true;
				history.go(n);
			});
		},
		location: () => host.handles.add(location.pathname + location.search),
		back_depth(deep, f) {
			back.f = f;
			back.want = deep === 1;
			if (!back.watching) {
				back.watching = true;
				addEventListener('popstate', (e) => {
					told();
					// (our entry taken away: what was asked meanwhile)
					if (back.leaving) {
						back.leaving = false;
						back.sync();
						return;
					}
					// (forward onto our entry again)
					if (e.state && e.state.helderBack) {
						if (back.want && !back.pushed) back.pushed = true;
						else if (!back.want) {
							back.leaving = true;
							history.back();
						}
						return;
					}
					// (the page's own navigation: not ours)
					if (!back.pushed) return;
					back.pushed = false;
					// (the program in a worker: its answer comes later)
					const r = host.call(back.f), answer = (r) => (r === 1 ? back.sync() : history.back());
					if (r instanceof Promise) r.then(answer);
					else answer(r);
				});
			}
			back.sync();
		},
		start(frame) {
			// (in a worker: its animation frames, a timer's without; each frame
			// once the page's frame told its input (its marker came: Chromium and
			// Firefox give the page its input at the start of its frames), or 4
			// ms after: a busy page holds no frame back)
			const later = globalThis.requestAnimationFrame ?? ((f) => setTimeout(() => f(performance.now()), 16));
			let due = null, marked = -1e9, timer = 0;
			const go = () => {
				const f = due;
				due = null;
				clearTimeout(timer);
				f?.();
			};
			// (marked at the page's time of its frame: one that came late, the
			// worker busy, is not this frame's, whose resize may be on its way)
			if (page) page.on('frame', (m) => {
				marked = (m.at ?? performance.timeOrigin + performance.now()) - performance.timeOrigin;
				if (due) go();
			});
			const raf = !page ? requestAnimationFrame : (f) => later(() => {
				due = f;
				if (performance.now() - marked < 8) go();
				else timer = setTimeout(go, 4);
			});
			const shown = (h) => (page ? page.state.shown[h] : host.handles.get(h).hxmcShown);
			const hidden = () => windows.size > 0 && [...windows].every((h) => shown(h) === false);
			const tick = () => {
				frameId = 0;
				if (stopped) return;
				if (hidden()) return (frameId = raf(tick));
				if (step()) frameId = raf(tick);
			};
			// (false once the program asks for no more)
			const step = () => {
				if (page) resizeNext();
				// (in a worker the page tells these as they change)
				if (!page && pixelRatio() !== ratio) {
					ratio = pixelRatio();
					for (const h of windows) {
						host.handles.get(h).hxmcResized = true;
						push([h, SCALE_CHANGE, 0, 0, 0, 0, 0]);
					}
				}
				if (!page) for (const h of windows) if (sync(h)) push([h, RESIZE, 0, buf(host.handles.get(h)).width, buf(host.handles.get(h)).height, 0, 0]);
				const kb = page ? keyboardAt : viewportKeyboard();
				if (kb !== keyboardAt) {
					keyboardAt = kb;
					for (const h of windows) push([h, RESIZE, 0, buf(host.handles.get(h)).width, buf(host.handles.get(h)).height, 0, 0]);
				}
				// (a frame that throws: no more frames, and the page told when it
				// asked, run's option onError)
				let more;
				const t0 = timing && performance.now();
				try {
					more = host.call(frame);
					// (run's option timing: each frame's start, length and newest input, in the page's time)
					if (timing) timing.push([performance.timeOrigin + t0, performance.now() - t0, input]);
				} catch (e) {
					stopped = true;
					if (!host.options.onError) throw e;
					host.options.onError(e);
					return false;
				}
				if (host.exitCode && host.options.onError) host.options.onError(new Error('the program exited with code ' + host.exitCode));
				return more;
			};
			// (in a worker, one a step outside its animation frames was a frame
			// more each step: under a slow GL, CI's SwiftShader, a burst of
			// resizes stalled it for frames)
			frameNow = page ? () => due && go() : () => {
				if (stopped || hidden()) return;
				// (the animation frames go on: one asked for already, else from here)
				if (step() && !frameId) frameId = raf(tick);
			};
			frameId = raf(tick);
		},
	};
	if (page) worker();
	return { hxmc_os };
}

// the calls the page runs for a program in a worker, and their arguments
// (s a string, b bytes: a pointer, then their length; else a number)
const PAGE = {
	window_open: 's', window_close: '', locale_watch: '', permission_request: '', notify_schedule: 'nssn', notify_cancel: '', photos_pick: '',
	camera_take: '', location_current: '', location_watch: '', location_stop: '', share_file: 'sbns', share: 'ss', vibrate: '', open_url: 's',
	download: 'sbns', clipboard_write: 's', clipboard_read: '', store_set: 'ss', text_input: '', set_title: 's', set_size: '', set_cursor: '',
	scrolls_at: '', visibility: '', history_own: '', history_push: 's', history_go: '', back_depth: '',
};

// the page half of a program in a worker (os/thread.mjs): the same imports, given the page's host
export { os as page };
