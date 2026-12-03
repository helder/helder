import fs from 'node:fs'
import path from 'node:path'
import crypto from 'node:crypto'
import {spawnSync} from 'node:child_process'

// Real bundles helder.js.eval must parse and link (not run): webpack 5,
// rspack, Turbopack, Vite (Rollup) and esbuild output from live sites,
// listed in corpus.json by their content-hashed URLs, never vendored. Each
// is fetched once into bin/eval/corpus, with the modules its imports reach;
// Corpus.hx compiles each root and links a module's graph.
//
//   node tests/eval/corpus.mjs

const list = JSON.parse(fs.readFileSync('tests/eval/corpus.json', 'utf8'))
const dir = path.resolve('bin/eval/corpus'), cacheFile = path.join(dir, 'cache.json')
fs.mkdirSync(dir, {recursive: true})
const cache = fs.existsSync(cacheFile) ? JSON.parse(fs.readFileSync(cacheFile, 'utf8')) : {}

async function fetchTo(url) {
  if (cache[url] && fs.existsSync(cache[url])) return
  const r = await fetch(url, {headers: {'user-agent': 'helder-corpus'}})
  if (!r.ok) throw new Error(`${url}: ${r.status}`)
  const file = path.join(dir, crypto.createHash('sha256').update(url).digest('hex').slice(0, 16) + '.js')
  fs.writeFileSync(file, Buffer.from(await r.arrayBuffer()))
  cache[url] = file
  fs.writeFileSync(cacheFile, JSON.stringify(cache, null, 1))
}

for (const root of list.roots) await fetchTo(root.url)

const os = {darwin: 'macos', win32: 'windows'}[process.platform] ?? 'linux'
const target = `${os}-${process.arch === 'arm64' ? 'arm64' : 'x86_64'}`
const exe = path.join(dir, 'corpus')
const built = spawnSync(process.execPath, ['node_modules/@hxmc/cli/hxmc/bootstrap/haxe.mjs', '-D', 'hxmc.markup-braces', '-cp', '.', '-cp', 'tests/eval',
  '-main', 'Corpus', '-dce', 'full', '-D', 'helder.release', '-D', `hxmc.target=${target}`, '-D', `helder.os=${os}`,
  ...(os === 'linux' ? ['-D', 'hxmc.libc=glibc'] : []), '--custom-target', `hxmc=${exe}`], {encoding: 'utf8'})
if (built.status !== 0) {
  process.stderr.write(built.stdout + built.stderr)
  process.exit(1)
}

let lines
for (let round = 0; ; round++) {
  const input = path.join(dir, 'input.json')
  fs.writeFileSync(input, JSON.stringify({...list, cache}))
  const r = spawnSync(exe, [input], {encoding: 'utf8'})
  lines = r.stdout.trim().split('\n')
  const need = lines.filter(l => l.startsWith('need ')).map(l => l.slice(5))
  if (!need.length || round > 20) break
  for (const url of need) await fetchTo(url)
}
let failed = 0
for (const [i, root] of list.roots.entries()) {
  const line = lines.find(l => l.endsWith(' ' + root.url)) ?? 'fail no verdict'
  const ok = line.startsWith('ok ')
  if (!ok) failed++
  console.log(`${ok ? 'PASS' : 'FAIL'} ${root.tool}: ${root.url}${ok ? '' : '\n  ' + line.slice(0, line.length - root.url.length - 1)}`)
}
console.log(`corpus: ${list.roots.length - failed} of ${list.roots.length} bundles parse and link`)
process.exit(failed ? 1 : 0)
