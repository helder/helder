// Dijkstra and A* on a generated weighted grid, using a binary min-heap.
// Compares the two searches and reconstructs paths.
var SCALE = 120; // grid side length

function Rng(seed) { this.s = seed >>> 0; }
Rng.prototype.next = function () {
  this.s = (Math.imul(this.s, 1664525) + 1013904223) >>> 0;
  return this.s;
};
Rng.prototype.int = function (n) { return this.next() % n; };

function BinaryHeap() { this.keys = []; this.vals = []; }
BinaryHeap.prototype.size = function () { return this.keys.length; };
BinaryHeap.prototype.push = function (key, val) {
  var keys = this.keys, vals = this.vals;
  keys.push(key); vals.push(val);
  var i = keys.length - 1;
  while (i > 0) {
    var p = (i - 1) >> 1;
    if (keys[p] <= key) break;
    keys[i] = keys[p]; vals[i] = vals[p];
    i = p;
  }
  keys[i] = key; vals[i] = val;
};
BinaryHeap.prototype.pop = function () {
  var keys = this.keys, vals = this.vals;
  var top = vals[0];
  var lastK = keys.pop(), lastV = vals.pop();
  var n = keys.length;
  if (n > 0) {
    var i = 0;
    for (;;) {
      var l = 2 * i + 1, r = l + 1, m = i;
      var mk = lastK;
      if (l < n && keys[l] < mk) { m = l; mk = keys[l]; }
      if (r < n && keys[r] < mk) { m = r; mk = keys[r]; }
      if (m === i) break;
      keys[i] = keys[m]; vals[i] = vals[m];
      i = m;
    }
    keys[i] = lastK; vals[i] = lastV;
  }
  return top;
};

function Grid(w, h, rng) {
  this.w = w; this.h = h;
  this.cost = [];
  for (var y = 0; y < h; y++) {
    var row = [];
    for (var x = 0; x < w; x++) {
      var r = rng.int(100);
      row.push(r < 18 ? 0 : 1 + (r % 9)); // 0 = wall
    }
    this.cost.push(row);
  }
  // carve a few corridors so most of the grid is connected
  for (var k = 0; k < h; k += 7) for (var xx = 0; xx < w; xx++) this.cost[k][xx] = 1;
  for (var c = 0; c < w; c += 11) for (var yy = 0; yy < h; yy++) this.cost[yy][c] = 2;
}
Grid.prototype.passable = function (x, y) {
  return x >= 0 && y >= 0 && x < this.w && y < this.h && this.cost[y][x] > 0;
};

var DIRS = [[1, 0], [-1, 0], [0, 1], [0, -1]];

function search(grid, sx, sy, tx, ty, heuristic) {
  var w = grid.w, n = w * grid.h;
  var dist = new Array(n), prev = new Array(n), closed = new Array(n);
  for (var i = 0; i < n; i++) { dist[i] = Infinity; prev[i] = -1; closed[i] = false; }
  var heap = new BinaryHeap();
  var start = sy * w + sx, goal = ty * w + tx;
  dist[start] = 0;
  heap.push(heuristic(sx, sy, tx, ty), start);
  var expanded = 0;
  while (heap.size() > 0) {
    var cur = heap.pop();
    if (closed[cur]) continue;
    closed[cur] = true;
    expanded++;
    if (cur === goal) break;
    var cx = cur % w, cy = (cur / w) | 0;
    for (var d = 0; d < DIRS.length; d++) {
      var nx = cx + DIRS[d][0], ny = cy + DIRS[d][1];
      if (!grid.passable(nx, ny)) continue;
      var ni = ny * w + nx;
      var nd = dist[cur] + grid.cost[ny][nx];
      if (nd < dist[ni]) {
        dist[ni] = nd;
        prev[ni] = cur;
        heap.push(nd + heuristic(nx, ny, tx, ty), ni);
      }
    }
  }
  var path = [];
  if (dist[goal] !== Infinity) {
    for (var at = goal; at !== -1; at = prev[at]) path.push(at);
    path.reverse();
  }
  return { cost: dist[goal], expanded: expanded, path: path };
}

function makeHeuristic(kind, weight) {
  switch (kind) {
    case "zero": return function () { return 0; };
    case "manhattan":
      return function (x, y, tx, ty) { return weight * (Math.abs(x - tx) + Math.abs(y - ty)); };
    case "euclid":
      return function (x, y, tx, ty) { var dx = x - tx, dy = y - ty; return weight * Math.sqrt(dx * dx + dy * dy); };
    default:
      throw new Error("unknown heuristic " + kind);
  }
}

function pathToString(path, w) {
  // Encode moves as letters, then run-length compress.
  var moves = [];
  for (var i = 1; i < path.length; i++) {
    var d = path[i] - path[i - 1];
    moves.push(d === 1 ? "E" : d === -1 ? "W" : d === w ? "S" : "N");
  }
  var out = "", i2 = 0;
  while (i2 < moves.length) {
    var j = i2;
    while (j < moves.length && moves[j] === moves[i2]) j++;
    out += (j - i2) + moves[i2];
    i2 = j;
  }
  return out;
}

function main() {
  var rng = new Rng(2024);
  var grid = new Grid(SCALE, SCALE, rng);
  var heuristics = [
    { name: "dijkstra", h: makeHeuristic("zero") },
    { name: "astar-l1", h: makeHeuristic("manhattan", 1) },
    { name: "astar-l2", h: makeHeuristic("euclid", 1) }
  ];
  var totals = {}, mismatches = 0, unreachable = 0, rleLen = 0;
  for (var q = 0; q < 12; q++) {
    var sx = rng.int(SCALE), sy = 0, tx = rng.int(SCALE), ty = SCALE - 1;
    grid.cost[sy][sx] = 1; grid.cost[ty][tx] = 1;
    var base = null;
    for (var k = 0; k < heuristics.length; k++) {
      var H = heuristics[k];
      var r = search(grid, sx, sy, tx, ty, H.h);
      totals[H.name] = (totals[H.name] || 0) + r.expanded;
      if (base === null) {
        base = r;
        if (r.cost === Infinity) unreachable++;
        else rleLen += pathToString(r.path, SCALE).length;
      } else if (r.cost !== base.cost) {
        mismatches++;
      }
    }
  }
  var summary = [];
  for (var name in totals) summary.push(name + "=" + totals[name]);
  return summary.join(" ") + " mismatches=" + mismatches + " unreachable=" + unreachable + " rle=" + rleLen;
}

console.log(main());
