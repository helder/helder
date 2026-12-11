'use strict';
// A compiled leaf called directly whose result is not the kind the next op takes (undefined where `return`
// took a number): its call made once, not again by the interpreter after a bail
function P() { this.pos = 0; this.input = 'abc'; this.cnt = 0; }
var pp = P.prototype;
pp.tick = function (c) { this.cnt = (this.cnt + c) % 1000; };
pp.step = function (k) {
  var c = this.input.charCodeAt(this.pos % 3) - 96;
  ++this.pos;
  return this.tick(c);
};
function main() {
  var p = new P(), u = 0;
  for (var i = 0; i < 9000; i++) if (p.step(i) === undefined) u++;
  return [p.pos, p.cnt, u];
}
console.log(main().join(' '));
