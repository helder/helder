import fs from 'node:fs'
import path from 'node:path'

// The conformance report helder.io publishes (.github/workflows/conformance.yml):
//
//   node tests/conformance.mjs part <web|dom|test262> <out.json>   a run's counts
//   node tests/conformance.mjs join <dir of parts> <conformance>   latest.json, history.json

const [command, a, b] = process.argv.slice(2)
const read = file => JSON.parse(fs.readFileSync(file, 'utf8'))
const write = (file, value) =>
  fs.writeFileSync(file, JSON.stringify(value, null, 1) + '\n')

function rows(file) {
  return fs
    .readFileSync(file, 'utf8')
    .split('\n\n## ')[0]
    .split('\n')
    .filter(line => /^\| [a-zA-Z]/.test(line))
    .map(line => line.split('|').slice(1, -1).map(cell => cell.trim()))
    .filter(([name]) => !['suite', 'area', 'all'].includes(name))
}

const count = cell => Number(cell.replaceAll(',', '')) || 0

function wpt() {
  const report = 'bin/wpt-web-report/report.md'
  const results = Object.entries(read('bin/wpt-web-report/summary.json'))
  const passes = r =>
    r.pass > 0 && !r.harness && !(r.fail + r.timeout + r.notrun + r.precond)
  return {
    revision: /revision: `(\w+)`/.exec(fs.readFileSync(report, 'utf8'))[1],
    suites: rows(report).map(([name, pass, total, , files, refused, skipped]) => ({
      name,
      pass: count(pass),
      total: count(total),
      files: count(files) + count(refused),
      filesPass: results.filter(
        ([id, r]) => id.startsWith(name + '/') && passes(r)
      ).length,
      skipped: count(skipped)
    }))
  }
}

function test262() {
  const report = 'bin/test262/report-interp.md'
  return {
    revision: /test262 at (\w+)/.exec(fs.readFileSync(report, 'utf8'))[1],
    suites: rows(report).map(([name, pass, total, , , skipped]) => ({
      name,
      pass: count(pass),
      total: count(total),
      skipped: count(skipped)
    }))
  }
}

// WPT's test files by area (a folder, css's and html's one deeper), run here
// or not: without those for people to judge and its copy of test262
async function areas(revision) {
  const url = 'https://wpt.fyi/api/manifest?sha=' + revision
  const res = await fetch(url)
  if (!res.ok) throw new Error(`${url}: ${res.status}`)
  const {items} = await res.json()
  const left = ['manual', 'support', 'test262', 'visual']
  const files = new Set()
  const walk = (tree, dir) => {
    for (const [name, value] of Object.entries(tree))
      if (Array.isArray(value)) files.add(dir + name)
      else walk(value, dir + name + '/')
  }
  for (const type of Object.keys(items))
    if (!left.includes(type)) walk(items[type], '')
  const counts = {}
  for (const file of files) {
    const [top, next, ...rest] = file.split('/')
    const deeper = (top === 'css' || top === 'html') && rest.length > 0
    const name = deeper ? top + '/' + next : top
    counts[name] = (counts[name] ?? 0) + 1
  }
  return Object.entries(counts).map(([name, files]) => ({name, files}))
}

const byName = (x, y) => x.name.toLowerCase().localeCompare(y.name.toLowerCase())
const sum = (suites, key) => suites.reduce((n, s) => n + s[key], 0)

if (command === 'part') {
  const part = a === 'test262' ? test262() : wpt()
  if (!sum(part.suites, 'total')) throw new Error(`no results for ${a}`)
  write(b, part)
} else if (command === 'join') {
  const [web, dom, js] = ['web', 'dom', 'test262'].map(name =>
    read(path.join(a, name + '.json'))
  )
  // (both runs have html/dom and popovers, at one revision)
  const seen = new Set(web.suites.map(s => s.name))
  const suites = [...web.suites, ...dom.suites.filter(s => !seen.has(s.name))]
  suites.sort(byName)
  const all = (await areas(web.revision)).sort(byName)
  const run = {
    date: new Date().toISOString(),
    commit: process.env.GITHUB_SHA ?? '',
    wpt: {revision: web.revision, suites, areas: all},
    test262: js
  }
  const history = path.join(b, 'history.json')
  const total = ({suites}) => ({pass: sum(suites, 'pass'), total: sum(suites, 'total')})
  write(path.join(b, 'latest.json'), run)
  write(history, [
    ...(fs.existsSync(history) ? read(history) : []),
    {date: run.date, commit: run.commit, wpt: total(run.wpt), test262: total(js)}
  ])
} else throw new Error('usage: node tests/conformance.mjs part|join ...')
