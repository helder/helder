// Built-ins and constructs called from direct calls that have no Frame, while collections move what their contexts
// hold: this, the function, its closure and constants.
"use strict";
function make(tag) {
  var seen = 0;
  function Item(w, n) { this.w = w; this.n = n; this.tag = tag; this.k1 = n + 1; this.k2 = w; this.k3 = n * 2; }
  function Lexer(s) { this.s = s; this.pos = 0; }
  Lexer.prototype.word = function () {
    var st = this.pos;
    while (this.pos < this.s.length && this.s.charCodeAt(this.pos) !== 32) this.pos++;
    var w = this.s.slice(st, this.pos);
    this.pos++;
    return w;
  };
  Lexer.prototype.item = function (k) {
    var w = this.word();
    var u = w.toUpperCase();
    seen++;
    return new Item(u + ":" + tag, k + w.length);
  };
  Lexer.prototype.deeper = function (k) { var it = this.item(k); return it.w.length + it.n + (it.tag === tag ? 1 : 1000) + it.k3 - 2 * it.n + (it.k2 === it.w ? 0 : 1e6); };
  return function (s, n) {
    var t = 0;
    for (var r = 0; r < n; r++) {
      var lx = new Lexer(s);
      while (lx.pos < s.length) t += lx.deeper(r & 7);
    }
    return t + ":" + seen;
  };
}
var words = [];
for (var i = 0; i < 300; i++) words.push("w" + i + "x".repeat(i % 13));
var text = words.join(" ");
var f = make("tg"), out;
for (var k = 0; k < 40; k++) out = f(text, 20);
console.log(out);
