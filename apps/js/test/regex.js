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
