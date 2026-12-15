'use strict';
// A number read by get_field2 (`this.pos += 3`, its object kept) where the read never ran before the function
// compiled: read as its tag says, not from the reference slot (which still held `charCodeAt`, read there before)
function P() { this.pos = 2000; this.input = 'abc...'; this.last = 0; }
var pp = P.prototype;
pp.step = function (k) {
  var c = this.input.charCodeAt(this.pos % 6);
  if (k === 7777) {
    this.pos += 3;
    this.last = c;
    return this.pos;
  }
  ++this.pos;
  this.last = c;
  return this.pos;
};
function main() {
  var p = new P(), t = 0;
  for (var i = 0; i < 9000; i++) t += p.step(i);
  return [p, t];
}
var r = main();
console.log(r[0].pos, r[0].last, r[1]);
