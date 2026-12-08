// The perf lane's frozen pages (tests/pages/<name>): each page fetched once
// with its stylesheets (and their @imports), images and fonts, their links
// rewritten to local files (files/<hash>.<ext>), scripts, iframes, event
// handlers, srcset and <source> dropped, so helder and Chromium load the
// same bytes offline. page.json beside each: its URL, the date it was
// saved, each local file's source. A file that could not be fetched keeps
// its URL: neither engine loads it.
//
// The HTML Standard is too large to commit (15 MB): kept in bin/pages, saved
// there the first time it is missing (the date it was saved its page.json's).
//
//   node tests/pages/save.mjs              the pages not saved yet
//   node tests/pages/save.mjs <name> ...   those, saved again
import crypto from 'node:crypto'
import fs from 'node:fs'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

const root = path.dirname(fileURLToPath(import.meta.url))
// (where a page is saved: tests/pages, or bin/pages for one too large to commit, saved where it is missing)
export const folder = p => p.cache ? path.join(root, '../../bin/pages', p.name) : path.join(root, p.name)
const agent = 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) helder-perf-corpus'

// (name, URL, licence; rows is made here, not fetched)
export const PAGES = [
  { name: 'html-spec', url: 'https://html.spec.whatwg.org/', licence: 'CC BY 4.0 (WHATWG)', cache: true },
  { name: 'kitesurfing', url: 'https://en.wikipedia.org/wiki/Kitesurfing', licence: 'CC BY-SA 4.0 (Wikipedia); images: their own, see each file on Wikimedia Commons' },
  { name: 'united-states', url: 'https://en.wikipedia.org/wiki/United_States', licence: 'CC BY-SA 4.0 (Wikipedia); images: their own, see each file on Wikimedia Commons' },
  { name: 'ar-main', url: 'https://ar.wikipedia.org/wiki/%D8%A7%D9%84%D8%B5%D9%81%D8%AD%D8%A9_%D8%A7%D9%84%D8%B1%D8%A6%D9%8A%D8%B3%D9%8A%D8%A9', licence: 'CC BY-SA 4.0 (Wikipedia); images: their own, see each file on Wikimedia Commons' },
  { name: 'zen-221', url: 'https://www.csszengarden.com/221/', licence: 'CC BY-NC-SA 3.0 (CSS Zen Garden: HTML by Dave Shea, design 221 by its author)' },
  { name: 'zen-214', url: 'https://www.csszengarden.com/214/', licence: 'CC BY-NC-SA 3.0 (CSS Zen Garden: HTML by Dave Shea, design 214 by its author); its fonts Google Fonts\' (SIL OFL)' },
  { name: 'hacker-news', url: 'https://news.ycombinator.com/', licence: 'Y Combinator\'s; the posts\' titles their authors\'' },
  { name: 'mdn-grid', url: 'https://developer.mozilla.org/en-US/docs/Web/CSS/Reference/Properties/grid-template-columns', licence: 'CC BY-SA 2.5 (MDN contributors); code samples CC0' },
  { name: 'codeurs', url: 'https://codeurs.be/', licence: 'Codeurs\'' },
  { name: 'rows', url: null, licence: 'MIT (made by this script)' }
]

// (two at a time, a refusal or a dropped connection tried again later: Wikimedia's servers answer 429 to more)
let running = 0
const waiting = []

async function get(url) {
  while (running >= 2) await new Promise(r => waiting.push(r))
  running++
  try {
    for (let i = 0; ; i++) {
      try {
        const res = await fetch(url, { headers: { 'user-agent': agent, accept: '*/*' }, redirect: 'follow' })
        if (res.status === 429 || res.status >= 500) throw new Error(`${res.status}`)
        if (!res.ok) return { error: `${res.status}` }
        return { bytes: Buffer.from(await res.arrayBuffer()), type: res.headers.get('content-type') ?? '', url: res.url }
      } catch (e) {
        if (i === 4) return { error: e.message }
        await new Promise(r => setTimeout(r, 2000 * 2 ** i))
      }
    }
  } finally {
    running--
    waiting.shift()?.()
  }
}

const EXT = { 'text/css': 'css', 'image/png': 'png', 'image/jpeg': 'jpg', 'image/gif': 'gif', 'image/webp': 'webp', 'image/svg+xml': 'svg', 'image/avif': 'avif', 'image/x-icon': 'ico', 'font/woff2': 'woff2', 'font/woff': 'woff', 'font/ttf': 'ttf', 'font/otf': 'otf', 'application/font-woff2': 'woff2', 'application/font-woff': 'woff', 'application/x-font-woff': 'woff' }

function ext(url, type) {
  const t = EXT[type.split(';')[0].trim()]
  if (t) return t
  const m = /\.([a-z0-9]{2,5})$/i.exec(new URL(url).pathname)
  return m ? m[1].toLowerCase() : 'bin'
}

class Saver {
  constructor(dir) {
    this.dir = dir
    this.files = {}
    this.got = new Map()
    this.failed = []
  }

  // (a URL's local name, relative to the page's folder; null: not fetched)
  file(url, kind) {
    if (!/^https?:/.test(url)) return Promise.resolve(null)
    url = url.split('#')[0]
    if (!this.got.has(url)) this.got.set(url, this.#fetch(url, kind))
    return this.got.get(url)
  }

  async #fetch(url, kind) {
    try {
      let { bytes, type, error } = await get(url)
      if (error) throw new Error(error)
      if (bytes.length > 8 << 20) throw new Error(`${bytes.length} bytes`)
      const name = `files/${crypto.createHash('sha1').update(url).digest('hex').slice(0, 12)}.${kind === 'css' ? 'css' : ext(url, type)}`
      if (kind === 'css') bytes = Buffer.from(await this.css(bytes.toString('utf8'), url, ''))
      fs.mkdirSync(path.join(this.dir, 'files'), { recursive: true })
      fs.writeFileSync(path.join(this.dir, name), bytes)
      this.files[name] = url
      return name
    } catch (e) {
      this.failed.push(`${url}: ${e.message}`)
      return null
    }
  }

  // (a sheet's url()s and @imports local; from: how it reaches files/, '' from a sheet in it, 'files/' from the page)
  async css(text, base, from) {
    const re = /@import\s+(?:url\(\s*)?(?:"([^"]*)"|'([^']*)'|([^"')\s;]+))\s*\)?|url\(\s*(?:"([^"]*)"|'([^']*)'|([^"')\s]+))\s*\)/g
    const subs = [...text.matchAll(re)].map(m => {
      const css = m[0][0] === '@', raw = (css ? m[1] ?? m[2] ?? m[3] : m[4] ?? m[5] ?? m[6]).trim()
      if (!raw || raw.startsWith('data:') || raw.startsWith('#')) return null
      try {
        return { m, css, p: this.file(new URL(raw.replaceAll('\\', ''), base).href, css ? 'css' : 'file') }
      } catch {
        return null
      }
    }).filter(x => x)
    const out = []
    let last = 0
    for (const s of subs) {
      const local = await s.p
      if (!local) continue
      const f = from + path.basename(local)
      out.push(text.slice(last, s.m.index), s.css ? `@import url("${f}")` : `url("${f}")`)
      last = s.m.index + s.m[0].length
    }
    out.push(text.slice(last))
    return out.join('')
  }
}

const unescape = s => s.replaceAll('&amp;', '&').replaceAll('&quot;', '"').replaceAll('&#39;', "'")

// (dropped whole: what no offline, script-less page has; a pass over the
// tags themselves, as a parser reads them: "<iframe>" in an attribute's text
// is not one)
const DROP = new Set(['script', 'noscript', 'iframe', 'object', 'embed', 'source'])
const VOID = new Set(['embed', 'source'])

// (where </name is from `from` on, any case: lowercasing the text would move its indices, as 'İ' becomes two)
function find(text, name, from) {
  const re = new RegExp(`</${name}`, 'gi')
  re.lastIndex = from
  return re.exec(text)?.index ?? -1
}

export function strip(text) {
  const tag = /<!--[\s\S]*?-->|<(\/?)([a-zA-Z][\w-]*)((?:[^>"']|"[^"]*"|'[^']*')*)>/g
  const out = []
  let last = 0, m
  while ((m = tag.exec(text))) {
    const name = m[2]?.toLowerCase()
    if (m[1] || !DROP.has(name) && !(name === 'template' && /shadowrootmode/i.test(m[3]))) {
      // (a script's or a style's text is not tags)
      if (!m[1] && (name === 'style' || name === 'textarea' || name === 'title')) {
        const close = find(text, name, tag.lastIndex)
        if (close >= 0) tag.lastIndex = close
      }
      continue
    }
    out.push(text.slice(last, m.index))
    if (VOID.has(name)) {
      last = tag.lastIndex
      continue
    }
    // (to its end tag; nested ones of the same name counted, a script's text skipped whole)
    let depth = 1, e
    if (name === 'script') {
      const close = find(text, 'script', tag.lastIndex)
      tag.lastIndex = close < 0 ? text.length : close
    }
    while (depth > 0 && (e = tag.exec(text)))
      if (e[2]?.toLowerCase() === name) depth += e[1] ? -1 : 1
    // (no end tag: dropped to the end; a failed exec would start the pass over)
    if (!e) return out.join('')
    last = tag.lastIndex
  }
  out.push(text.slice(last))
  return out.join('')
}

async function html(text, base, s) {
  text = strip(text)
  const b = /<base\b[^>]*\bhref=["']?([^"'\s>]+)/i.exec(text)
  if (b) base = new URL(unescape(b[1]), base).href
  const tasks = []
  const local = (raw, kind) => {
    try {
      return s.file(new URL(unescape(raw.trim()), base).href, kind)
    } catch {
      return Promise.resolve(null)
    }
  }
  const out = text.replace(/<(\/?)([a-zA-Z][\w-]*)((?:[^>"']|"[^"]*"|'[^']*')*)>/g, (tag, close, name, attrs) => {
    if (close) return tag
    const n = name.toLowerCase()
    if (n === 'base') return ''
    if (n === 'meta' && /http-equiv=["']?(refresh|content-security-policy)/i.test(attrs)) return ''
    if (n === 'link' && !/\brel=["']?[^"'>]*\bstylesheet\b/i.test(attrs)) return ''
    attrs = attrs.replace(/\s(?:on[a-z]+|srcset|sizes|integrity|crossorigin|nonce)=(?:"[^"]*"|'[^']*'|[^\s>]+)/gi, '')
    const id = tasks.length
    const subs = []
    attrs = attrs.replace(/(\s)(href|src|poster|style)=(?:"([^"]*)"|'([^']*)'|([^\s>]+))/gi, (all, sp, a, q1, q2, q3) => {
      const v = q1 ?? q2 ?? q3, key = a.toLowerCase()
      if (key === 'style') {
        const k = subs.length
        subs.push(s.css(unescape(v), base, 'files/').then(c => `${sp}style="${c.replaceAll('&', '&amp;').replaceAll('"', '&quot;')}"`))
        return `\u0000${id}:${k}\u0000`
      }
      const fetchable = (key === 'href' && n === 'link') || (key === 'src' && (n === 'img' || n === 'input')) || key === 'poster' || (key === 'href' && n === 'image')
      if (!fetchable) return all
      const k = subs.length
      subs.push(local(v, n === 'link' ? 'css' : 'file').then(f => f ? `${sp}${a}="${f}"` : all))
      return `\u0000${id}:${k}\u0000`
    })
    tasks.push(subs)
    return `<${name}${attrs}>`
  })
  const done = await Promise.all(tasks.map(t => Promise.all(t)))
  let page = out.replace(/\u0000(\d+):(\d+)\u0000/g, (_, i, k) => done[i][k])
  // (<style> elements' url()s and @imports)
  const styles = []
  page.replace(/(<style\b[^>]*>)([\s\S]*?)(<\/style\s*>)/gi, (_, a, body) => (styles.push(s.css(body, base, 'files/')), ''))
  const sheets = await Promise.all(styles)
  let i = 0
  page = page.replace(/(<style\b[^>]*>)([\s\S]*?)(<\/style\s*>)/gi, (_, a, body, c) => a + sheets[i++] + c)
  return page
}

// (an app-like page: 1,000 rows with :hover styles, a search field, a sidebar; no script)
function rows() {
  const names = ['Ada', 'Grace', 'Linus', 'Barbara', 'Ken', 'Margaret', 'Dennis', 'Frances', 'Edsger', 'Radia', 'Alan', 'Hedy']
  const states = ['open', 'review', 'done', 'blocked']
  const hue = i => (i * 47) % 360
  const row = i => {
    const n = names[i % names.length], s = states[(i * 7) % 4]
    return `<li class="row"><span class="avatar" style="background:hsl(${hue(i)} 60% 55%)">${n[0]}</span><span class="name">${n} ${String.fromCharCode(65 + (i * 13) % 26)}.</span><span class="title">Task ${i + 1}: ${['update the invoice', 'review the layout', 'fix the login', 'write the notes'][i % 4]}</span><span class="state ${s}">${s}</span><time>2026-${String(1 + i % 12).padStart(2, '0')}-${String(1 + i % 28).padStart(2, '0')}</time></li>`
  }
  return `<!doctype html>
<html lang="en"><head><meta charset="utf-8"><title>Tasks</title><style>
* { box-sizing: border-box }
body { margin: 0; font: 14px/1.4 system-ui, sans-serif; color: #1d1d1f; display: grid; grid-template-columns: 220px 1fr; min-height: 100vh }
nav { background: #f5f5f7; border-right: 1px solid #ddd; padding: 16px 8px; position: sticky; top: 0; height: 100vh }
nav a { display: block; padding: 6px 10px; border-radius: 6px; color: inherit; text-decoration: none }
nav a:hover { background: #e4e4ea }
nav a.on { background: #0a66d8; color: white }
main { min-width: 0 }
header { position: sticky; top: 0; background: rgba(255,255,255,.92); border-bottom: 1px solid #ddd; padding: 12px 16px; display: flex; gap: 12px; align-items: center; z-index: 1 }
header h1 { font-size: 18px; margin: 0; flex: none }
input { flex: 1; font: inherit; padding: 6px 10px; border: 1px solid #ccc; border-radius: 6px }
input:focus { outline: 2px solid #0a66d8; outline-offset: -1px; border-color: transparent }
ul { list-style: none; margin: 0; padding: 0 }
.row { display: flex; gap: 12px; align-items: center; padding: 8px 16px; border-bottom: 1px solid #eee }
.row:nth-child(even) { background: #fafafa }
.row:hover { background: #eaf2fd }
.row:hover .title { text-decoration: underline }
.avatar { width: 28px; height: 28px; border-radius: 50%; color: white; display: grid; place-items: center; font-weight: 600; flex: none }
.name { width: 120px; flex: none; font-weight: 500 }
.title { flex: 1; min-width: 0; white-space: nowrap; overflow: hidden; text-overflow: ellipsis }
.state { padding: 2px 8px; border-radius: 10px; font-size: 12px; flex: none }
.open { background: #e3f0ff; color: #0a4fa8 } .review { background: #fff3d6; color: #8a5a00 }
.done { background: #e2f6e6; color: #1d6b31 } .blocked { background: #fde4e4; color: #9b1c1c }
time { color: #777; font-variant-numeric: tabular-nums; flex: none }
</style></head><body>
<nav><a class="on" href="#">Inbox</a><a href="#">Today</a><a href="#">Upcoming</a><a href="#">Done</a><a href="#">Archive</a></nav>
<main><header><h1>Tasks</h1><input type="text" placeholder="Search tasks"></header>
<ul>${Array.from({ length: 1000 }, (_, i) => row(i)).join('\n')}</ul></main>
</body></html>
`
}

async function save(p) {
  const dir = folder(p)
  fs.rmSync(dir, { recursive: true, force: true })
  fs.mkdirSync(dir, { recursive: true })
  const saved = new Date().toISOString().slice(0, 10)
  if (!p.url) {
    fs.writeFileSync(path.join(dir, 'index.html'), rows())
    fs.writeFileSync(path.join(dir, 'page.json'), JSON.stringify({ url: null, saved, licence: p.licence, files: {} }, null, '\t') + '\n')
    return
  }
  const s = new Saver(dir)
  const page = await get(p.url)
  if (page.error) throw new Error(`${p.url}: ${page.error}`)
  const text = await html(page.bytes.toString('utf8'), page.url, s)
  fs.writeFileSync(path.join(dir, 'index.html'), text)
  const files = Object.fromEntries(Object.entries(s.files).sort())
  fs.writeFileSync(path.join(dir, 'page.json'), JSON.stringify({ url: page.url, saved, licence: p.licence, files, failed: s.failed }, null, '\t') + '\n')
  const size = [fs.statSync(path.join(dir, 'index.html')).size, ...Object.keys(files).map(f => fs.statSync(path.join(dir, f)).size)].reduce((a, b) => a + b, 0)
  console.log(`${p.name}: ${Object.keys(files).length} files, ${(size / 1048576).toFixed(1)} MB${s.failed.length ? `, ${s.failed.length} not fetched` : ''}`)
  for (const f of s.failed) console.log(`  ${f}`)
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const names = process.argv.slice(2)
  for (const n of names) if (!PAGES.some(p => p.name === n)) throw new Error(`no page ${n}`)
  for (const p of PAGES) if (names.includes(p.name) || (names.length === 0 && !fs.existsSync(path.join(folder(p), 'index.html')))) await save(p)
}
