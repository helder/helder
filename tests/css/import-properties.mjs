// css-properties-values-api's @property and registerProperty() cases as
// fixtures/properties.json, read statically (wpt-js.mjs) from the WPT
// checkout import-wpt.mjs makes; run from the repository's root:
//   node tests/css/import-properties.mjs [wpt checkout]   (default bin/wpt)
// at-property.html: test_descriptor (an @property's descriptor as CSSOM
// reads it, null: ignored, or the rule dropped for initial-value),
// test_applied and test_not_applied (the property's computed value on an
// element, '' when the rule isn't); register-property-syntax-parsing.html:
// assert_valid and assert_invalid (a syntax and an initial value registered
// or not, as @property's rule is or isn't).
import fs from 'node:fs'
import path from 'node:path'
import {calls} from './wpt-js.mjs'

const root = path.resolve(process.argv[2] ?? 'bin/wpt')
const dir = 'css/css-properties-values-api'
const cases = [], unread = []
const read = (file, names, row) => {
  const text = fs.readFileSync(path.join(root, dir, file), 'utf8')
  const srcs = [...text.matchAll(/<script\b([^>]*)>([\s\S]*?)<\/script>/gi)].filter(m => !/\bsrc\s*=/.test(m[1])).map(m => m[2])
  for (const src of srcs) for (const c of calls(src, new Set(names))) {
    if (c.errors) unread.push(`${file}: ${c.name}(${c.errors.map(e => e.why).join('; ')})`)
    else cases.push({file, ...row(c.name, c.args)})
  }
}
read('at-property.html', ['test_descriptor', 'test_applied', 'test_not_applied'], (name, a) => name === 'test_descriptor'
  // (expected left out: the specified value)
  ? {kind: 'descriptor', descriptor: a[0], specified: a[1], expected: a.length > 2 && a[2] !== undefined ? a[2] : a[1], others: a[3] ?? {}}
  : {kind: 'applied', syntax: a[0], initial: a[1], inherits: a[2], expected: name === 'test_applied' ? a[3] : ''})
// (registerProperty()'s members as JavaScript makes them strings: null, undefined, an array's join)
read('register-property-syntax-parsing.html', ['assert_valid', 'assert_invalid'], (name, a) => ({kind: 'register', valid: name === 'assert_valid', syntax: String(a[0]), initial: String(a[1])}))
fs.writeFileSync('tests/css/fixtures/properties.json', JSON.stringify({
  source: `web-platform-tests ${dir} (at-property.html, register-property-syntax-parsing.html)`,
  license: 'BSD-3-Clause (tests/css/WPT-LICENSE.md)', unread,
  cases
}, null, 1) + '\n')
console.log(`properties.json: ${cases.length} cases, ${unread.length} calls unread`)
