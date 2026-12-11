// A switch's value kept on the stack across its cases' joins, a bail at a case's === (a number there must reach the
// interpreter as one: it takes a number in a reference slot for no number)
const T = {CHARACTER: 0, NULL_CHARACTER: 1, WHITESPACE_CHARACTER: 2};
class P {
  constructor() { this.cur = null; this.n = [0, 0, 0]; this.handler = {on: (t) => { this.n[0] += t.v; }, onNull: (t) => { this.n[1]++; }, onWs: (t) => { this.n[2] += 2; }}; }
  flush(x) {}
  emit(nextLocation) {
    this.flush("");
    if (this.cur) {
      if (nextLocation && this.cur.location) {
        this.cur.location.endLine = nextLocation.startLine;
      }
      switch (this.cur.type) {
        case T.CHARACTER: { this.handler.on(this.cur); break; }
        case T.NULL_CHARACTER: { this.handler.onNull(this.cur); break; }
        case T.WHITESPACE_CHARACTER: { this.handler.onWs(this.cur); break; }
      }
      this.cur = null;
    }
  }
}
const p = new P();
for (let i = 0; i < 20000; i++) {
  p.cur = i % 7 ? {type: i % 3, v: i & 15, location: i & 1 ? {endLine: 0} : null} : null;
  p.emit(i % 11 == 0 ? {startLine: i} : null);
}
console.log(p.n.join(" "));
