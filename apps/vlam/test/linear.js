// patterns matched greedily without backtracking, and those that need it

const subject = 'const item_1 = {w: 100px, c: "#a1b2c3", d: #zz12, x__-y9 aaab ab abab 1234567 caab-cab}'
const pats = [/[a-zA-Z_][a-zA-Z0-9_-]*/g, /#[0-9a-fA-F]{6}/g, /a*b/g, /a+ab/g, /[a-c]+b/g, /x_+-y\d/g, /\d{2,4}/g,
  /[^ ]+ /g, /c[ab]{1,2}b/g, /a*?b/g, /a{2}b/g, /[a-z]*[0-9]/g, /a*a/g, /b+ab/g, /item_\d/y, /[A-Z]x*/g]
for (const re of pats) {
  re.lastIndex = 0
  const out = []
  let m
  while ((m = re.exec(subject)) !== null) {
    out.push(m.index + ':' + m[0])
    if (m[0] === '') re.lastIndex++
    if (re.sticky) break
  }
  console.log(re.source, out.join(' '), subject.match(re)?.length ?? 0, subject.replace(re, '<$&>').length, subject.search(re))
}
