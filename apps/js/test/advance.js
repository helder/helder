// parse5's advance in a body: a read that runs at a chunk's end only, a boolean || into a local, a
// string's method read off the string
var CP = {EOF: -1, LF: 10, CR: 13}
class Pre {
  constructor(html) { this.html = html; this.pos = -1; this.isEol = false; this.line = 1; this.lastChunkWritten = true; this.handler = {onParseError: null}; this.bad = 0 }
  advance() {
    this.pos++
    if (this.isEol) { this.isEol = false; this.line++ }
    if (this.pos >= this.html.length) {
      this.endOfChunkHit = !this.lastChunkWritten
      return CP.EOF
    }
    const cp = this.html.charCodeAt(this.pos)
    if (cp === CP.LF) this.isEol = true
    const ok = this.handler.onParseError === null || cp > 31 && cp < 127 || cp === CP.LF || cp > 159 && cp < 64976
    if (!ok) this.bad++
    return cp
  }
}
let sum = 0, lines = 0, bad = 0
for (let k = 0; k < 40; k++) {
  const p = new Pre('ab\ncd\u0001e'.repeat(20 + k))
  if (k % 3 == 0) p.handler = {onParseError: () => {}}
  for (let cp; (cp = p.advance()) !== CP.EOF;) sum += cp
  lines += p.line
  bad += p.bad
  if (p.endOfChunkHit !== false) console.log('chunk', k)
}
console.log(sum, lines, bad)
