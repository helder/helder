// \b before a pattern's first characters: candidates after a word character skipped, others kept
const doc = 'item_12 widget-34 width: 100px #10a3f2 5em a1 _9 x 7% 8\n99'
const out = []
for (let i = 0; i < 50; i++) out.push(doc.match(/\b\d+(?:px|em|%)?\b/g).join(), doc.replace(/\b\d/g, '#'), (doc.match(/\b[a-z]+\b/g) || []).length, (doc.match(/\b\d/gi) || []).length, (doc.match(/\B\d/g) || []).length, /\b\d+/y.test(doc), doc.split(/\b-\b/).length)
console.log(out.slice(0, 7).join(' | '), out.length)
console.log('é1 ü2 ß'.match(/\b\w+/gu), 'K1'.match(/\bk\d/giu), 'ſx 1'.match(/\b\w/giu))
// runs of a set: ASCII by the kernel, Latin-1 and other code units by the set, limits by the repeat
const words = 'alpha_beta-gamma déjà vu naïve ' + 'x'.repeat(40) + ' Ωmega 12345678901234567890 end'
const got = []
for (let i = 0; i < 50; i++) got.push(words.match(/[a-zA-Z_][a-zA-Z0-9_-]*/g).join(), words.match(/[a-zé-ï]+/g).join(), words.match(/\d{3,5}/g).join(), words.match(/[\w-]+/g).length, words.match(/x{10}/g).length, words.match(/[^ ]+/g).join('|'))
console.log(got.slice(0, 6).join(' / '), got.length)
// ^ and $ around a linear pattern: a match at 0 alone, one that ends where the subject does
const anchored = [[/^item-\d+$/, ['item-1', 'item-12x', 'xitem-1', 'item-', '']], [/^$/, ['', 'a']], [/\d+$/, ['ab12', '12a', '1']], [/^\d{1,3}$/, ['123', '1234', '']], [/^a/, ['ab', 'ba']], [/b$/, ['ab', 'ba']]]
for (const [re, ss] of anchored) console.log(String(re), ss.map(s => re.test(s) + ':' + JSON.stringify(s.match(re)) + ':' + s.search(re)).join(' '))
const sticky = /^a/y
sticky.lastIndex = 1
console.log('a1b22c'.split(/^\d/), 'x$y'.replace(/y$/, 'z'), /^ab/y.test('ab'), sticky.test('aa'))
const prefixes = []
for (const [s, n, k] of [['abc', 'ab'], ['abc', 'bc', 1], ['abc', '', 3], ['abc', 'c', 9], ['abc', 'abcd'], ['aéb', 'éb', 1], ['ab', 'b', -1]]) prefixes.push(s.startsWith(n, k), s.endsWith(n, k))
console.log(prefixes.join())
// \b and literal alternatives in the linear matcher: each way tried, in order
const lin = 'a1px 22em 3% 4pxa 5p 6pt -7px- #1a2b 88 x9 _10px 11ex 12pxx 13 p x'
for (const re of [/\b\d+(?:px|em|%)?\b/g, /\d+(?:p|px)?\b/g, /\b\d+(?:px|p)\b/g, /\d+(?:px|em)/g, /[a-z-]+\b/g,
  /[0-9a-z]+\b/g, /\b[a-z]\b/g, /-\d+(?:px)?-/g, /\d+\B/g, /^\d+(?:px)?$/, /x\b/g, /\b(?:pt|ex)\b/g, /\d(?:p|px)x/g])
  console.log(String(re), JSON.stringify(lin.match(re)), JSON.stringify(re.exec('12px')), re.test('5p'))
// a literal lead before the linear steps
for (const re of [/^item-\d+$/, /ab\d+/g, /^abc$/, /x-y[a-z]*\b/g, /^q(?:r|rs)t$/])
  console.log(String(re), JSON.stringify('item-12 ab3 abc ab x-yz x-y q qrst qrt'.match(re)), re.test('item-7'), re.test('abc'), re.test('qrst'))
