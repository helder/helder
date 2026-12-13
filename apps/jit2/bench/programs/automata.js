// Cellular automata: 2D life-like rules (parsed from "B3/S23" strings) on a
// toroidal grid with cycle detection via board fingerprints, plus 1D
// elementary automata. Reports populations and fingerprints.
var SCALE = 64; // board side

var seed = 7;
function rand() { seed = (Math.imul(seed, 1103515245) + 12345) & 0x7fffffff; return seed; }

function parseRule(text) {
  // "B36/S23" -> { born: [..9 bools], survive: [..9 bools] }
  var born = [], survive = [];
  for (var i = 0; i < 9; i++) { born.push(false); survive.push(false); }
  var parts = text.split("/");
  for (var p = 0; p < parts.length; p++) {
    var part = parts[p];
    var target = part.charAt(0) === "B" ? born : part.charAt(0) === "S" ? survive : null;
    if (target === null) throw new Error("bad rule part " + part);
    for (var j = 1; j < part.length; j++) {
      var d = part.charCodeAt(j) - 48;
      if (d < 0 || d > 8) throw new Error("bad digit in " + part);
      target[d] = true;
    }
  }
  return { name: text, born: born, survive: survive };
}

function Board(w, h) {
  this.w = w; this.h = h;
  this.cells = [];
  for (var y = 0; y < h; y++) {
    var row = [];
    for (var x = 0; x < w; x++) row.push(0);
    this.cells.push(row);
  }
}
Board.prototype.randomize = function (density) {
  for (var y = 0; y < this.h; y++)
    for (var x = 0; x < this.w; x++)
      this.cells[y][x] = (rand() % 100) < density ? 1 : 0;
  return this;
};
Board.prototype.neighbors = function (x, y) {
  var w = this.w, h = this.h, n = 0;
  for (var dy = -1; dy <= 1; dy++) {
    var row = this.cells[(y + dy + h) % h];
    for (var dx = -1; dx <= 1; dx++) {
      if (dx === 0 && dy === 0) continue;
      n += row[(x + dx + w) % w];
    }
  }
  return n;
};
Board.prototype.step = function (rule, into) {
  var pop = 0;
  for (var y = 0; y < this.h; y++) {
    var src = this.cells[y], dst = into.cells[y];
    for (var x = 0; x < this.w; x++) {
      var n = this.neighbors(x, y);
      var alive = src[x] === 1 ? rule.survive[n] : rule.born[n];
      dst[x] = alive ? 1 : 0;
      if (alive) pop++;
    }
  }
  return pop;
};
Board.prototype.fingerprint = function () {
  // Pack rows into hex strings and hash them.
  var parts = [];
  for (var y = 0; y < this.h; y++) {
    var row = this.cells[y], s = "";
    for (var x = 0; x < this.w; x += 4) {
      var nib = row[x] | (row[x + 1] << 1) | (row[x + 2] << 2) | (row[x + 3] << 3);
      s += nib.toString(16);
    }
    parts.push(s);
  }
  var str = parts.join("|"), h = 2166136261;
  for (var i = 0; i < str.length; i++) h = Math.imul(h ^ str.charCodeAt(i), 16777619);
  return (h >>> 0).toString(36);
};

function runLife(ruleText, gens, density) {
  var rule = parseRule(ruleText);
  var a = new Board(SCALE, SCALE).randomize(density), b = new Board(SCALE, SCALE);
  var seen = {}, pop = 0, cycleAt = -1, period = 0;
  for (var g = 0; g < gens; g++) {
    pop = a.step(rule, b);
    var t = a; a = b; b = t;
    if (cycleAt < 0 && g % 4 === 0) {
      var fp = a.fingerprint();
      if (seen[fp] !== undefined) { cycleAt = g; period = g - seen[fp]; }
      else seen[fp] = g;
    }
  }
  return { rule: rule.name, pop: pop, cycleAt: cycleAt, period: period, fp: a.fingerprint() };
}

function elementary(ruleNum, width, steps) {
  var table = [];
  for (var i = 0; i < 8; i++) table.push((ruleNum >> i) & 1);
  var cells = [];
  for (var j = 0; j < width; j++) cells.push(0);
  cells[width >> 1] = 1;
  var total = 0, lastRow = "";
  for (var s = 0; s < steps; s++) {
    var next = new Array(width);
    for (var k = 0; k < width; k++) {
      var l = cells[(k - 1 + width) % width], c = cells[k], r = cells[(k + 1) % width];
      next[k] = table[(l << 2) | (c << 1) | r];
      total += next[k];
    }
    cells = next;
    if (s === steps - 1) lastRow = cells.map(function (v) { return v ? "#" : "."; }).join("");
  }
  return { rule: ruleNum, total: total, tail: lastRow.substring(0, 16) };
}

function main() {
  var rules = ["B3/S23", "B36/S23", "B2/S", "B3678/S34678", "B35678/S5678"];
  var out = [];
  for (var i = 0; i < rules.length; i++) {
    var r = runLife(rules[i], 60, 30 + i * 5);
    out.push(r.rule + ":" + r.pop + (r.cycleAt >= 0 ? "~" + r.period : "") + ":" + r.fp);
  }
  var bad = 0;
  ["B9/S1", "X3/S2", "B3S23"].forEach(function (txt) {
    try { parseRule(txt); } catch (e) { bad++; }
  });
  var e1 = [30, 90, 110, 184].map(function (n) { return elementary(n, SCALE * 4, SCALE * 4); });
  var esum = e1.reduce(function (acc, e) { return acc + e.rule + "=" + e.total + " "; }, "");
  return out.join(" ") + " bad=" + bad + " " + esum + e1[0].tail;
}

console.log(main());
