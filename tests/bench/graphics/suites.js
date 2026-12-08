// MotionMark's idea, offline: each suite draws n things a frame, and its
// score is the most it draws at 60 fps. The page runs alike in any browser;
// graphics.mjs starts it (run()) and reads window.result.
'use strict'
const W = 1200, H = 800, stage = document.getElementById('stage')

// the same numbers each run
function random(seed) {
	let s = seed
	return () => (s = (s * 1664525 + 1013904223) >>> 0) / 4294967296
}

function pool(make) {
	const all = []
	return n => {
		while (all.length < n) all.push(make(all.length))
		return all
	}
}

// (elements past n taken out of the stage, put back when asked for again)
function elements(parent, make) {
	let shown = 0
	const items = pool(make)
	return n => {
		const all = items(n)
		for (; shown < n; shown++) parent.append(all[shown].el)
		for (; shown > n; shown--) all[shown - 1].el.remove()
		return all
	}
}

function canvas() {
	const c = document.createElement('canvas')
	c.width = W
	c.height = H
	stage.append(c)
	return c.getContext('2d')
}

const LEAF = 'data:image/svg+xml,' + encodeURIComponent(`<svg xmlns="http://www.w3.org/2000/svg" width="96" height="96" viewBox="0 0 96 96">
	<path d="M8 88C8 36 36 8 88 8 88 60 60 88 8 88Z" fill="#22a06b"/><path d="M8 88 70 26" stroke="#0b5d3b" stroke-width="4" fill="none"/></svg>`)

const suites = {
	// images falling, turning and fading: a transform and an opacity each
	leaves: {
		at: 400,
		setup() {
			const r = random(1)
			return elements(stage, () => {
				const el = new Image()
				el.className = 'leaf'
				el.src = LEAF
				return {el, x: r() * W, y: r() * H, v: 40 + r() * 80, a: r() * 360, spin: r() * 180 - 90}
			})
		},
		frame(items, n, t) {
			const all = items(n)
			for (let i = 0; i < n; i++) {
				const l = all[i], y = (l.y + l.v * t) % (H + 48) - 48
				l.el.style.transform = `translate(${l.x + Math.sin(t + i) * 20}px, ${y}px) rotate(${l.a + l.spin * t}deg)`
				l.el.style.opacity = 0.4 + 0.6 * Math.abs(Math.sin(t + i))
			}
		}
	},
	// rounded cards with a shadow, text and a gradient, each moved and one in eight restyled
	cards: {
		at: 200,
		setup() {
			const r = random(2)
			return elements(stage, i => {
				const el = document.createElement('div')
				el.className = 'card'
				el.innerHTML = `Card ${i}<i></i>`
				return {el, x: r() * (W - 92), y: r() * (H - 64)}
			})
		},
		frame(items, n, t, k) {
			const all = items(n)
			for (let i = 0; i < n; i++) {
				const c = all[i]
				c.el.style.transform = `translate(${c.x + Math.cos(t * 2 + i) * 30}px, ${c.y + Math.sin(t * 2 + i) * 30}px)`
				if ((i + k) % 8 === 0) c.el.style.backgroundColor = `hsl(${(i * 7 + k) % 360}, 80%, 90%)`
			}
		}
	},
	// one stroke of many lines and curves in changing colours and widths
	paths: {
		at: 1000,
		setup() {
			const g = canvas(), r = random(3)
			const points = pool(() => ({kind: Math.floor(r() * 3), x: r() * W, y: r() * H, cx: r() * W, cy: r() * H, dx: r() * W, dy: r() * H, hue: Math.floor(r() * 12) * 30, w: 1 + r() * 4, end: r() > 0.5}))
			return {g, points}
		},
		frame({g, points}, n, t) {
			const all = points(n)
			g.clearRect(0, 0, W, H)
			g.beginPath()
			g.moveTo(W / 2, H / 2)
			for (let i = 0; i < n; i++) {
				const p = all[i], x = p.x + Math.sin(t + i) * 10
				if (p.kind === 0) g.lineTo(x, p.y)
				else if (p.kind === 1) g.quadraticCurveTo(p.cx, p.cy, x, p.y)
				else g.bezierCurveTo(p.cx, p.cy, p.dx, p.dy, x, p.y)
				if (p.end || i === n - 1) {
					g.strokeStyle = `hsl(${p.hue}, 70%, 50%)`
					g.lineWidth = p.w
					g.stroke()
					g.beginPath()
					g.moveTo(x, p.y)
				}
			}
		}
	},
	// rings and pie slices turning
	arcs: {
		at: 1000,
		setup() {
			const g = canvas(), r = random(4)
			return {g, arcs: pool(i => ({x: r() * W, y: r() * H, r: 8 + r() * 40, from: r() * 6.28, sweep: 0.5 + r() * 5, v: r() * 4 - 2, w: 1 + r() * 6, fill: i % 4 === 0, color: `hsl(${Math.floor(r() * 360)}, 75%, 55%)`}))}
		},
		frame({g, arcs}, n, t) {
			const all = arcs(n)
			g.clearRect(0, 0, W, H)
			for (let i = 0; i < n; i++) {
				const a = all[i], from = a.from + a.v * t
				g.beginPath()
				if (a.fill) {
					g.fillStyle = a.color
					g.moveTo(a.x, a.y)
					g.arc(a.x, a.y, a.r, from, from + a.sweep)
					g.fill()
				} else {
					g.strokeStyle = a.color
					g.lineWidth = a.w
					g.arc(a.x, a.y, a.r, from, from + a.sweep)
					g.stroke()
				}
			}
		}
	},
	// card suits of an inline SVG: paths and clipped rects in gradients, a transform each
	suits: {
		at: 200,
		setup() {
			const ns = 'http://www.w3.org/2000/svg', r = random(5), svg = document.createElementNS(ns, 'svg')
			const shapes = ['M20 36C4 24 0 16 4 9 8 2 17 4 20 11 23 4 32 2 36 9 40 16 36 24 20 36Z', 'M20 2 36 20 20 38 4 20Z',
				'M20 2C34 16 40 20 36 27 33 33 25 32 22 27L25 38H15L18 27C15 32 7 33 4 27 0 20 6 16 20 2Z']
			svg.setAttribute('viewBox', `0 0 ${W} ${H}`)
			svg.innerHTML = '<defs>' + [0, 1, 2, 3].map(k => `<linearGradient id="g${k}" x2="1" y2="1"><stop stop-color="hsl(${k * 90}, 80%, 60%)"/><stop offset="1" stop-color="hsl(${k * 90 + 60}, 80%, 35%)"/></linearGradient>`).join('')
				+ shapes.map((d, k) => `<clipPath id="c${k}"><path d="${d}"/></clipPath>`).join('') + '</defs>'
			stage.append(svg)
			return elements(svg, i => {
				const clipped = i % 2 === 1, el = document.createElementNS(ns, clipped ? 'rect' : 'path')
				if (clipped) {
					el.setAttribute('width', 40)
					el.setAttribute('height', 40)
					el.setAttribute('clip-path', `url(#c${i % 3})`)
				} else el.setAttribute('d', shapes[i % 3])
				el.setAttribute('fill', `url(#g${i % 4})`)
				return {el, x: r() * W, y: r() * H, a: r() * 360, v: r() * 120 - 60}
			})
		},
		frame(items, n, t) {
			const all = items(n)
			for (let i = 0; i < n; i++) {
				const s = all[i]
				s.el.setAttribute('transform', `translate(${s.x.toFixed(1)} ${s.y.toFixed(1)}) rotate(${(s.a + s.v * t).toFixed(1)} 20 20)`)
			}
		}
	}
}

// (a display's 60 Hz with a little slack: a dropped frame in ten fails)
const BUDGET = 1000 / 60 * 1.08
const MAX = 1 << 17

// the times between frames frames drawing n, after a few to settle
function measure(suite, state, n, frames, settle = 6) {
	return new Promise(done => {
		const times = []
		let last = 0, k = 0
		function tick() {
			const now = performance.now()
			if (k > settle) times.push(now - last)
			last = now
			if (times.length === frames) return done(times)
			suite.frame(state, n, now / 1000, k++)
			requestAnimationFrame(tick)
		}
		requestAnimationFrame(tick)
	})
}

const mean = a => a.reduce((s, x) => s + x, 0) / a.length

async function score(suite, state) {
	const holds = async n => {
		for (let i = 0; i < 2; i++) if (mean(await measure(suite, state, n, 24)) <= BUDGET) return true
		return false
	}
	let low = 0, high = 16
	while (high <= MAX && await holds(high)) {
		low = high
		high *= 2
	}
	if (high > MAX) return low
	for (let i = 0; i < 4; i++) {
		const mid = Math.round((low + high) / 2)
		if (mid === low || mid === high) break
		if (await holds(mid)) low = mid
		else high = mid
	}
	return low
}

async function run(names, frames) {
	const out = {}
	for (const name of names) {
		const suite = suites[name]
		stage.textContent = ''
		const state = suite.setup()
		const times = (await measure(suite, state, suite.at, frames, 20)).sort((a, b) => a - b)
		out[name] = {at: suite.at, fps: 1000 / mean(times), p50: times[times.length >> 1], p95: times[Math.floor(times.length * 0.95)], score: await score(suite, state)}
	}
	window.result = out
}
