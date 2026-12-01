// css/mediaqueries' known and unknown features as fixtures/mediaqueries.json,
// read statically (wpt-js.mjs) from the WPT checkout import-wpt.mjs makes;
// run from the repository's root:
//   node tests/css/import-mediaqueries.mjs [wpt checkout]   (default bin/wpt)
// query_should_be_known and query_should_be_unknown (the preference
// features' tests), expression_should_be_known and
// expression_should_be_unknown (test_media_queries.html's, a feature in
// parentheses): a query is known when `q, not all and q` matches.
import fs from 'node:fs'
import path from 'node:path'
import {calls} from './wpt-js.mjs'

const root = path.resolve(process.argv[2] ?? 'bin/wpt')
const dir = 'css/mediaqueries'
const FILES = ['forced-colors.html', 'inverted-colors.html', 'prefers-contrast.html', 'prefers-reduced-motion.html', 'test_media_queries.html']
const NAMES = new Set(['query_should_be_known', 'query_should_be_unknown', 'expression_should_be_known', 'expression_should_be_unknown'])
const cases = [], unread = [], seen = new Set()
for (const file of FILES) {
  const text = fs.readFileSync(path.join(root, dir, file), 'utf8')
  // (test_media_queries.html's calls are in a run() its page calls when loaded: a block of the script's)
  const srcs = [...text.matchAll(/<script\b([^>]*)>([\s\S]*?)<\/script>/gi)].filter(m => !/\bsrc\s*=/.test(m[1]))
    .map(m => m[2].replace(/function run\(\)\s*\{/, '{'))
  for (const src of srcs) for (const c of calls(src, NAMES)) {
    if (c.errors) {
      unread.push(`${file}: ${c.name}(${c.errors.map(e => e.why).join('; ')})`)
      continue
    }
    const query = c.name.startsWith('expression') ? `(${c.args[0]})` : c.args[0]
    if (seen.has(query)) continue
    seen.add(query)
    cases.push({file, query, known: c.name.endsWith('_known')})
  }
}
fs.writeFileSync('tests/css/fixtures/mediaqueries.json', JSON.stringify({
  source: `web-platform-tests ${dir} (${FILES.join(', ')})`,
  license: 'BSD-3-Clause (tests/css/WPT-LICENSE.md)', unread,
  cases
}, null, 1) + '\n')
console.log(`mediaqueries.json: ${cases.length} cases, ${unread.length} calls unread`)
