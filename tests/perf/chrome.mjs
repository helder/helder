// tests/perf/script.json played in Chromium (Playwright, its new headless
// mode), on the same frozen page served from 127.0.0.1, nothing else loaded:
// a window of the same size and device scale, a step a frame (the next
// requestAnimationFrame). Per phase: the frames' intervals (rAF), the main
// thread's task, style and layout time a frame (CDP Performance), V8's
// collections from a trace; the JS heap after a collection and the
// renderer's and all of Chromium's RSS. The same shape as PerfWindow's.
import fs from 'node:fs'
import http from 'node:http'
import path from 'node:path'
import { execFileSync } from 'node:child_process'
import { playwright } from '../playwright.mjs'

const TYPES = { html: 'text/html; charset=utf-8', css: 'text/css', svg: 'image/svg+xml', png: 'image/png', jpg: 'image/jpeg', gif: 'image/gif', webp: 'image/webp', woff2: 'font/woff2', woff: 'font/woff', ttf: 'font/ttf', otf: 'font/otf' }

function serve(dir) {
  const server = http.createServer((req, res) => {
    const f = path.join(dir, decodeURIComponent(new URL(req.url, 'http://x').pathname))
    if (!f.startsWith(dir) || !fs.existsSync(f) || fs.statSync(f).isDirectory()) {
      res.writeHead(404)
      return res.end()
    }
    res.writeHead(200, { 'content-type': TYPES[path.extname(f).slice(1)] ?? 'application/octet-stream' })
    res.end(fs.readFileSync(f))
  })
  return new Promise(done => server.listen(0, '127.0.0.1', () => done(server)))
}

// (every process of the browser's tree: pid, its parent, RSS in MB, command)
function processes(root) {
  const all = execFileSync('ps', ['-A', '-o', 'pid=,ppid=,rss=,command='], { encoding: 'utf8' }).split('\n').filter(l => l.trim()).map(l => {
    const [pid, ppid, rss, ...cmd] = l.trim().split(/\s+/)
    return { pid: +pid, ppid: +ppid, mb: Math.round(+rss / 1024), cmd: cmd.join(' ') }
  })
  const tree = new Set([root])
  for (let grew = true; grew;) {
    grew = false
    for (const p of all) if (!tree.has(p.pid) && tree.has(p.ppid)) tree.add(p.pid), grew = true
  }
  return all.filter(p => tree.has(p.pid))
}

// (the browser's processes from CDP: the browser's own, the renderers, the GPU's)
async function memory(browser) {
  const cdp = await browser.newBrowserCDPSession()
  const info = (await cdp.send('SystemInfo.getProcessInfo')).processInfo
  await cdp.detach()
  const root = info.find(p => p.type === 'browser')?.id
  const ps = root ? processes(root) : [], mb = id => ps.find(p => p.pid === id)?.mb ?? 0
  const renderers = info.filter(p => p.type === 'renderer').map(p => mb(p.id)).sort((a, b) => b - a)
  const gpu = info.filter(p => p.type === 'GPU').map(p => mb(p.id))[0] ?? 0
  // (rssMB: the page's renderer and the GPU's process, what helder's one process does; totalMB: every process)
  return { rssMB: (renderers[0] ?? 0) + gpu, rendererMB: renderers[0] ?? null, gpuMB: gpu, totalMB: ps.reduce((a, p) => a + p.mb, 0) }
}

const median = a => [...a].sort((x, y) => x - y)[a.length >> 1]
const at = (a, q) => {
  const s = [...a].sort((x, y) => x - y)
  return s[Math.min(s.length - 1, Math.floor(q * s.length))]
}
const r1 = v => Math.round(v * 10) / 10
const r2 = v => Math.round(v * 100) / 100

// (early: the wheel and the trackpad as soon as the first frame with content is drawn, the page still loading,
// those alone, as PerfWindow's PERF_EARLY)
export async function chrome(dir, script, scale, early = false) {
  const server = await serve(dir)
  const url = `http://127.0.0.1:${server.address().port}/index.html`
  const { chromium } = playwright()
  const browser = await chromium.launch({ channel: 'chromium' })
  try {
    const context = await browser.newContext({ viewport: { width: script.width, height: script.height }, deviceScaleFactor: scale })
    const tab = await context.newPage()
    await tab.route('**/*', r => r.request().url().startsWith('http://127.0.0.1:') ? r.continue() : r.abort())
    const cdp = await context.newCDPSession(tab)
    await cdp.send('Performance.enable')
    const out = { page: path.basename(dir), scale, phases: {} }
    await tab.goto(url, { waitUntil: early ? 'commit' : 'load' })
    const t = early ? await tab.evaluate(() => new Promise(done => {
      const go = () => requestAnimationFrame(() => done({ frame: performance.now(), fcp: performance.getEntriesByName('first-contentful-paint')[0]?.startTime ?? null, height: document.documentElement.scrollHeight }))
      if (performance.getEntriesByName('first-contentful-paint').length) go()
      else new PerformanceObserver((_, o) => (o.disconnect(), go())).observe({ type: 'paint', buffered: true })
    })) : await tab.evaluate(() => new Promise(done => requestAnimationFrame(() => requestAnimationFrame(() => {
      const paint = performance.getEntriesByName('first-contentful-paint')[0]
      done({ frame: performance.now(), fcp: paint ? paint.startTime : null, height: document.documentElement.scrollHeight })
    }))))
    out.load = r1(t.fcp ?? t.frame)
    out.loadWhole = r1(t.frame)
    out.height = t.height
    const heap = async () => {
      await cdp.send('HeapProfiler.collectGarbage')
      return Math.round((await cdp.send('Runtime.getHeapUsage')).usedSize / 104857.6) / 10
    }
    out.afterLoad = early ? await memory(browser) : { liveMB: await heap(), ...(await memory(browser)) }
    let peak = out.afterLoad.rssMB

    // (a frame's timestamps and scroll offsets kept by the page itself)
    await tab.evaluate(() => {
      window.__perf = { t: [], y: [] }
      const tick = now => {
        window.__perf.t.push(now)
        window.__perf.y.push(scrollY)
        requestAnimationFrame(tick)
      }
      requestAnimationFrame(tick)
    })
    const frame = () => tab.evaluate(() => new Promise(done => requestAnimationFrame(() => done())))
    const metrics = async () => Object.fromEntries((await cdp.send('Performance.getMetrics')).metrics.map(m => [m.name, m.value]))
    const doc = () => tab.evaluate(() => ({ y: scrollY, h: innerHeight, d: Math.max(innerHeight, document.documentElement.scrollHeight) }))

    // (V8's collections: a trace over the whole run, split by the phases' times)
    const gc = [], marks = {}
    cdp.on('Tracing.dataCollected', e => {
      for (const ev of e.value) {
        if (ev.name.startsWith('perf:')) marks[ev.name] = ev.ts / 1000
        else if ((ev.name === 'MinorGC' || ev.name === 'MajorGC') && ev.ph === 'X') gc.push({ ts: ev.ts / 1000, dur: ev.dur / 1000, major: ev.name === 'MajorGC' })
      }
    })
    await cdp.send('Tracing.start', { categories: 'devtools.timeline,blink.user_timing,v8', transferMode: 'ReportEvents' })
    const mark = name => tab.evaluate(n => performance.mark(n), name)

    async function phase(name, steps, setup, down) {
      if (setup && !(await setup())) return
      await mark(`perf:${name}:from`)
      const m0 = await metrics(), f0 = await tab.evaluate(() => window.__perf.t.length)
      for (let i = 0; i < steps.length; i++) {
        await steps[i](i)
        await frame()
      }
      const m1 = await metrics()
      await mark(`perf:${name}:to`)
      const { t, y } = await tab.evaluate(n => ({ t: window.__perf.t.slice(n), y: window.__perf.y.slice(n) }), f0)
      const gaps = t.slice(1).map((v, i) => v - t[i])
      const n = steps.length, per = k => r2((m1[k] - m0[k]) * 1000 / n)
      const mem = await memory(browser)
      peak = Math.max(peak, mem.rssMB)
      out.phases[name] = {
        frames: n, p50: r1(median(gaps)), p95: r1(at(gaps, 0.95)), max: r1(Math.max(...gaps)),
        dropped: gaps.filter(g => g > 25).length,
        cpu: per('TaskDuration'), style: per('RecalcStyleDuration'), layout: per('LayoutDuration'),
        back: down ? y.slice(1).filter((v, i) => v < y[i] - 0.5).length : 0,
        rssMB: mem.rssMB, rendererMB: mem.rendererMB
      }
    }

    const cx = script.width / 2, cy = script.height / 2
    const top = async () => {
      await tab.evaluate(() => scrollTo(0, 0))
      await tab.mouse.move(cx, cy)
      return true
    }
    const wheel = dy => tab.mouse.wheel(0, dy)
    const precise = dy => cdp.send('Input.dispatchMouseEvent', { type: 'mouseWheel', x: cx, y: cy, deltaX: 0, deltaY: dy })

    const wh = script.wheel
    const suffix = early ? '-early' : ''
    await phase('wheel' + suffix, [...Array.from({ length: wh.notches * wh.every }, (_, i) => i % wh.every === 0 ? () => wheel(wh.delta) : () => {}), ...Array.from({ length: wh.settle }, () => () => {})], top, true)

    const tp = script.trackpad
    await phase('trackpad' + suffix, [
      () => {}, ...Array.from({ length: tp.frames }, () => () => precise(tp.delta)), () => {},
      () => precise(tp.delta * tp.decay), ...Array.from({ length: tp.momentum }, (_, i) => () => precise(tp.delta * tp.decay ** (i + 2))), () => {},
      ...Array.from({ length: tp.settle }, () => () => {})
    ], null, true)

    if (!early) {
    // (no scrollbar in headless Chromium: the thumb's moves as the scrolls they make, as helder's thumb maps them)
    const th = script.thumb
    let geo
    const thumbLen = g => Math.max(20, g.h * g.h / g.d)
    const steps = [async () => (geo = await doc())]
    for (let i = 0; i < th.frames; i++) steps.push(() => {
      const len = thumbLen(geo), by = geo.h * th.drag / th.frames * (geo.d - geo.h) / (geo.h - len)
      return tab.evaluate(y => scrollTo(0, y), geo.y += by)
    })
    steps.push(() => {})
    for (const j of th.jumps) {
      steps.push(() => {
        const len = thumbLen(geo)
        return tab.evaluate(y => scrollTo(0, y), Math.max(0, Math.min(1, (geo.h * j - len / 2) / (geo.h - len))) * (geo.d - geo.h))
      })
      steps.push(() => {})
      for (let i = 0; i < th.between; i++) steps.push(() => {})
    }
    await phase('thumb', steps, top, false)

    const hv = script.hover
    await phase('hover', Array.from({ length: hv.frames }, (_, i) => {
      const col = i % hv.cols, row = Math.floor(i / hv.cols) % hv.rows
      const px = (col + 0.5) * script.width / hv.cols, py = (row + 0.5) * script.height / hv.rows
      return () => tab.mouse.move(row % 2 === 0 ? px : script.width - px, py)
    }), () => tab.evaluate(y => (scrollTo(0, y), true), script.height * hv.at), false)

    const rs = script.resize
    await phase('resize', Array.from({ length: rs.frames }, (_, i) => {
      const half = rs.frames >> 1, f = i <= half ? i / half : (rs.frames - 1 - i) / (rs.frames - 1 - half)
      return () => tab.setViewportSize({ width: Math.round(rs.from + (rs.to - rs.from) * f), height: script.height })
    }), () => tab.evaluate(y => (scrollTo(0, y), true), script.height * rs.at), false)

    // (the first text field in view at the page's top, as helder's hit test finds it)
    let field
    const text = script.type.text
    await phase('type', [
      () => tab.mouse.click(field.x, field.y), () => {},
      ...[...text].map(c => () => tab.keyboard.press(c === ' ' ? 'Space' : c))
    ], async () => {
      await tab.evaluate(() => scrollTo(0, 0))
      field = await tab.evaluate(() => {
        for (const e of document.querySelectorAll('input, textarea')) {
          if (e.tagName === 'INPUT' && !['text', 'search', ''].includes(e.getAttribute('type') ?? '')) continue
          const r = e.getBoundingClientRect()
          if (r.width > 4 && r.height > 4 && r.top >= 0 && r.bottom <= innerHeight) return { x: r.left + 6, y: r.top + r.height / 2 }
        }
        return null
      })
      return field != null
    }, false)
    }

    const done = new Promise(r => cdp.once('Tracing.tracingComplete', r))
    await cdp.send('Tracing.end')
    await done
    for (const [name, p] of Object.entries(out.phases)) {
      const from = marks[`perf:${name}:from`], to = marks[`perf:${name}:to`]
      const inside = gc.filter(g => g.ts >= from && g.ts <= to)
      p.collections = inside.length
      p.major = inside.filter(g => g.major).length
      p.paused = r1(inside.reduce((a, g) => a + g.dur, 0))
      p.longestPause = r1(Math.max(0, ...inside.map(g => g.dur)))
    }
    out.rssPeakMB = peak
    out.afterInteraction = early ? await memory(browser) : { liveMB: await heap(), ...(await memory(browser)) }
    return out
  } finally {
    await browser.close()
    server.close()
  }
}
