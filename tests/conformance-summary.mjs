import fs from 'node:fs'

// Formats WPT / test262 / HTML / CSS / ARIA conformance outputs as GitHub Actions
// step summaries ($GITHUB_STEP_SUMMARY, or stdout when unset).
//
//   node tests/conformance-summary.mjs <kind> [log-file]
//
// Kinds:
//   test262          bin/test262/report.md
//   test262-interp   bin/test262/report-interp.md
//   dom-api          bin/dom-api/report.md
//   aria             stdout log from `bun run test aria`
//   css-reftests     stdout log from `bun run test css-reftests`
//   headless         stdout log from `bun run test ... headless` (extracts css + dom suites)

const [kind, file] = process.argv.slice(2)
if (!kind) {
  console.error('usage: node tests/conformance-summary.mjs <test262|test262-interp|dom-api|aria|css-reftests|headless> [log-file]')
  process.exit(2)
}

const pct = (pass, total) => total > 0 ? `${(100 * pass / total).toFixed(1)}%` : '-'

function emit(md) {
  if (!md || !md.trim()) return
  const out = md.trimEnd() + '\n\n'
  if (process.env.GITHUB_STEP_SUMMARY) fs.appendFileSync(process.env.GITHUB_STEP_SUMMARY, out)
  else process.stdout.write(out)
}

function read(path) {
  return path && fs.existsSync(path) ? fs.readFileSync(path, 'utf8') : ''
}

function summarizeTest262(reportPath, title) {
  const text = read(reportPath)
  if (!text) return `## ${title}\n\n_No report produced at \`${reportPath}\`._`
  const lines = text.split('\n')
  const heading = lines[0]?.replace(/^#\s*/, '') ?? title
  const tableStart = lines.findIndex(l => l.startsWith('| area |'))
  const tableEnd = lines.findIndex((l, i) => i > tableStart && !l.startsWith('|'))
  const table = tableStart >= 0 ? lines.slice(tableStart, tableEnd < 0 ? lines.length : tableEnd).join('\n') : ''
  const clusterStart = lines.findIndex(l => l.startsWith('## Failure clusters'))
  const clusters = clusterStart >= 0 ? lines.slice(clusterStart + 1).filter(l => l.startsWith('- ')).slice(0, 15) : []
  const out = [`## ${title} (${heading})`, '', table]
  if (clusters.length) out.push('', '<details><summary>Top failure clusters</summary>', '', ...clusters, '', '</details>')
  return out.join('\n')
}

function summarizeDomApi(reportPath) {
  const text = read(reportPath)
  if (!text) return `## WPT DOM API\n\n_No report produced at \`${reportPath}\`._`
  const lines = text.split('\n')
  const tableStart = lines.findIndex(l => l.startsWith('| suite |'))
  const tableEnd = lines.findIndex((l, i) => i > tableStart && !l.startsWith('|'))
  const rawRows = tableStart >= 0 ? lines.slice(tableStart + 2, tableEnd < 0 ? lines.length : tableEnd) : []
  const table = ['| suite | pass | total | rate | files |', '| --- | ---: | ---: | ---: | ---: |']
  for (const row of rawRows) {
    const m = /^\|\s*([^|]+?)\s*\|\s*(\d+)\s*\|\s*(\d+)\s*\|\s*(\d+)\s*\|$/.exec(row)
    if (!m) continue
    const [, suite, p, all, files] = m
    const name = suite === 'all' ? '**all**' : suite
    table.push(`| ${name} | ${p} | ${all} | ${pct(Number(p), Number(all))} | ${files} |`)
  }
  const notBuilt = /## Not built \((\d+)\)/.exec(text)?.[1] ?? '0'
  const failIdx = lines.findIndex(l => l.trim() === '## Failing')
  const failCount = failIdx >= 0 ? lines.slice(failIdx + 1).filter(l => l.startsWith('- ')).length : 0
  return [
    '## WPT DOM API (`dom-api`)',
    '',
    ...table,
    '',
    `Not built: **${notBuilt}** files · Failing subtests/harnesses: **${failCount}** (full details in \`wpt-dom-api-report\` artifact).`
  ].join('\n')
}

function summarizeAria(logPath) {
  const text = read(logPath)
  if (!text) return '## WPT ARIA (`aria`)\n\n_No log captured._'
  const rows = []
  for (const line of text.split('\n')) {
    const m = /^((?:accname|html-aam|wai-aria)\/(?:name|role))\s+(\d+) of (\d+)$/.exec(line.trim())
    if (m) rows.push([m[1], Number(m[2]), Number(m[3])])
  }
  const total = /^aria: (\d+) of (\d+) pass$/m.exec(text)
  const out = ['## WPT ARIA (`accname/`, `html-aam/`, `wai-aria/`)', '', '| suite | pass | total | rate |', '| --- | ---: | ---: | ---: |']
  for (const [suite, p, all] of rows) out.push(`| ${suite} | ${p} | ${all} | ${pct(p, all)} |`)
  if (total) out.push(`| **all** | **${total[1]}** | **${total[2]}** | **${pct(Number(total[1]), Number(total[2]))}** |`)
  return out.join('\n')
}

function summarizeCssReftests(logPath) {
  const text = read(logPath)
  if (!text) return '## WPT CSS Reftests & Box Conformance\n\n_No log captured._'
  const reftests = []
  let reftestAll = null
  const boxRows = []
  let boxAll = null
  for (const raw of text.split('\n')) {
    const line = raw.trim()
    let m = /^([a-zA-Z0-9_./-]+)\s+(\d+)\s+of\s+(\d+)\s+pass,\s+(\d+)\s+pending,\s+(\d+)\s+skipped$/.exec(line)
    if (m) {
      reftests.push({dir: m[1], pass: Number(m[2]), total: Number(m[3]), pending: Number(m[4]), skip: Number(m[5])})
      continue
    }
    m = /^all:\s+(\d+)\s+of\s+(\d+)\s+pass,\s+(\d+)\s+pending,\s+(\d+)\s+skipped\b/.exec(line)
    if (m) {
      reftestAll = {pass: Number(m[1]), total: Number(m[2]), pending: Number(m[3]), skip: Number(m[4])}
      continue
    }
    m = /^(flexbox|grid|block|leaf|taffy[^:]*):\s+(\d+)\s+of\s+(\d+)$/.exec(line)
    if (m) {
      boxRows.push({cat: m[1], pass: Number(m[2]), total: Number(m[3])})
      continue
    }
    m = /^all:\s+(\d+)\s+of\s+(\d+)\s+cases pass$/.exec(line)
    if (m) boxAll = {pass: Number(m[1]), total: Number(m[2])}
  }
  const out = ['## WPT CSS Reftests (`css-reftests`)', '']
  if (reftests.length || reftestAll) {
    out.push('| suite | pass | total | rate | pending | skipped |', '| --- | ---: | ---: | ---: | ---: | ---: |')
    for (const r of reftests) out.push(`| ${r.dir} | ${r.pass} | ${r.total} | ${pct(r.pass, r.total)} | ${r.pending} | ${r.skip} |`)
    if (reftestAll) out.push(`| **all** | **${reftestAll.pass}** | **${reftestAll.total}** | **${pct(reftestAll.pass, reftestAll.total)}** | **${reftestAll.pending}** | **${reftestAll.skip}** |`)
  }
  if (boxRows.length || boxAll) {
    out.push('', '### Taffy Box Conformance (`box-conformance`)', '', '| category | pass | total | rate |', '| --- | ---: | ---: | ---: |')
    for (const r of boxRows) out.push(`| ${r.cat} | ${r.pass} | ${r.total} | ${pct(r.pass, r.total)} |`)
    if (boxAll) out.push(`| **all** | **${boxAll.pass}** | **${boxAll.total}** | **${pct(boxAll.pass, boxAll.total)}** |`)
  }
  return out.join('\n')
}

function summarizeHeadless(logPath) {
  const text = read(logPath)
  if (!text) return ''
  const rows = []
  const add = (suite, pass, total, extra = '') => rows.push(`| ${suite} | ${pass} | ${total} | ${pct(pass, total)} | ${extra} |`)
  for (const raw of text.split('\n')) {
    const line = raw.trim()
    let m
    if ((m = /^css values: (\d+) required pass of (\d+) \((\d+) pending, (\d+) skipped\)/.exec(line)))
      add('WPT CSS Values', Number(m[1]), Number(m[2]), `${m[3]} pending, ${m[4]} skipped`)
    else if ((m = /^css properties: (\d+) of (\d+) cases pass, (\d+) pending/.exec(line)))
      add('WPT CSS Properties', Number(m[1]), Number(m[2]), `${m[3]} pending`)
    else if ((m = /^css media queries: (\d+) of (\d+) cases pass, (\d+) pending/.exec(line)))
      add('WPT CSS Media Queries', Number(m[1]), Number(m[2]), `${m[3]} pending`)
    else if ((m = /^CssSelectorsCheck: querySelectorAll in 4 contexts: (\d+) of (\d+) as expected, (\d+) pending/.exec(line)))
      add('WPT CSS Selectors', Number(m[1]), Number(m[2]), `${m[3]} pending`)
    else if ((m = /^css cascade: (\d+) of (\d+) cases pass, (\d+) pending, (\d+) skipped/.exec(line)))
      add('WPT CSS Cascade', Number(m[1]), Number(m[2]), `${m[3]} pending, ${m[4]} skipped`)
    else if ((m = /^css counters: (\d+) of (\d+) cases pass, (\d+) pending/.exec(line)))
      add('WPT CSS Counters', Number(m[1]), Number(m[2]), `${m[3]} pending`)
    else if ((m = /^css interpolation: (\d+) of (\d+) cases pass, (\d+) pending/.exec(line)))
      add('WPT CSS Interpolation', Number(m[1]), Number(m[2]), `${m[3]} pending`)
    else if ((m = /^css gcpm: (\d+) of (\d+) tests pass, (\d+) pending/.exec(line)))
      add('WPT CSS GCPM', Number(m[1]), Number(m[2]), `${m[3]} pending`)
    else if ((m = /^([a-z0-9_-]+): (\d+) of (\d+) pass, (\d+) pending, (\d+) skipped$/.exec(line)))
      add(`HTML/DOM (${m[1]})`, Number(m[2]), Number(m[3]), `${m[4]} pending, ${m[5]} skipped`)
    else if ((m = /^XmlCheck: (\d+) of (\d+) documents as expat reads them$/.exec(line)))
      add('XML (expat parity)', Number(m[1]), Number(m[2]))
    else if ((m = /^XmlCheck: (\d+) of (\d+) files parsed without an error$/.exec(line)))
      add('XML (well-formed corpus)', Number(m[1]), Number(m[2]))
  }
  if (!rows.length) return ''
  return ['## WPT CSS & HTML/XML Parser Conformance', '', '| suite | pass | total | rate | notes |', '| --- | ---: | ---: | ---: | --- |', ...rows].join('\n')
}

switch (kind) {
  case 'test262': emit(summarizeTest262(file || 'bin/test262/report.md', 'test262 (compiled)')); break
  case 'test262-interp': emit(summarizeTest262(file || 'bin/test262/report-interp.md', 'test262 (--interp)')); break
  case 'dom-api': emit(summarizeDomApi(file || 'bin/dom-api/report.md')); break
  case 'aria': emit(summarizeAria(file)); break
  case 'css-reftests': emit(summarizeCssReftests(file)); break
  case 'headless': emit(summarizeHeadless(file)); break
  default:
    console.error(`unknown kind: ${kind}`)
    process.exit(2)
}
