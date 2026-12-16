// A tiny relational query engine over arrays of records: a fluent query
// builder with where/join/groupBy/aggregate/orderBy/limit, run on generated
// tables of employees, departments and sales.
var SCALE = 6000; // number of sales rows per round

var seed = 42;
function rand() { seed = (Math.imul(seed, 48271) + 11) >>> 0; return seed / 4294967296; }
function pick(arr) { return arr[Math.floor(rand() * arr.length)]; }

var FIRST = ["Ana", "Ben", "Chen", "Dana", "Eli", "Fatima", "Gus", "Hana", "Ivan", "Jo", "Kai", "Lena"];
var LAST = ["Smith", "Okafor", "Lee", "Garcia", "Novak", "Tanaka", "Silva", "Kowalski"];
var CITIES = ["Lisbon", "Osaka", "Lagos", "Denver", "Tallinn", "Recife"];
var PRODUCTS = ["widget", "gadget", "doohickey", "gizmo", "thingamajig", "sprocket"];

function makeTables(nSales) {
  var depts = [];
  var names = ["Sales", "Support", "R&D", "Ops", "Legal", "Design", "Finance"];
  for (var d = 0; d < names.length; d++) depts.push({ id: d + 1, name: names[d], city: pick(CITIES), budget: 100000 + Math.floor(rand() * 900000) });
  var emps = [];
  for (var e = 0; e < 300; e++) {
    emps.push({
      id: 1000 + e,
      name: pick(FIRST) + " " + pick(LAST),
      dept: 1 + Math.floor(rand() * depts.length),
      salary: 30000 + Math.floor(rand() * 120000),
      manager: e < 10 ? null : 1000 + Math.floor(rand() * 10)
    });
  }
  var sales = [];
  for (var s = 0; s < nSales; s++) {
    sales.push({ id: s, emp: 1000 + Math.floor(rand() * emps.length), product: pick(PRODUCTS), qty: 1 + Math.floor(rand() * 20), price: Math.round(rand() * 10000) / 100, quarter: 1 + (s % 4) });
  }
  return { depts: depts, emps: emps, sales: sales };
}

// --- Aggregates: polymorphic objects with init/step/result ---
function Count() { this.n = 0; }
Count.prototype.step = function (v) { this.n++; };
Count.prototype.result = function () { return this.n; };
function Sum(f) { this.f = f; this.s = 0; }
Sum.prototype.step = function (row) { this.s += this.f(row); };
Sum.prototype.result = function () { return Math.round(this.s * 100) / 100; };
function Avg(f) { this.f = f; this.s = 0; this.n = 0; }
Avg.prototype.step = function (row) { this.s += this.f(row); this.n++; };
Avg.prototype.result = function () { return this.n ? Math.round(this.s / this.n * 100) / 100 : null; };
function Max(f) { this.f = f; this.m = -Infinity; }
Max.prototype.step = function (row) { var v = this.f(row); if (v > this.m) this.m = v; };
Max.prototype.result = function () { return this.m; };
function Distinct(f) { this.f = f; this.seen = {}; this.n = 0; }
Distinct.prototype.step = function (row) { var k = String(this.f(row)); if (!this.seen[k]) { this.seen[k] = 1; this.n++; } };
Distinct.prototype.result = function () { return this.n; };

var AGG = {
  count: function () { return new Count(); },
  sum: function (f) { return new Sum(f); },
  avg: function (f) { return new Avg(f); },
  max: function (f) { return new Max(f); },
  distinct: function (f) { return new Distinct(f); }
};

function field(name) { return function (row) { return row[name]; }; }

function Query(rows) { this.rows = rows; this.ops = []; }
Query.from = function (rows) { return new Query(rows); };
Query.prototype.where = function (pred) { this.ops.push({ kind: "where", pred: pred }); return this; };
Query.prototype.select = function (fn) { this.ops.push({ kind: "select", fn: fn }); return this; };
Query.prototype.join = function (other, leftKey, rightKey, as) {
  this.ops.push({ kind: "join", other: other, lk: leftKey, rk: rightKey, as: as });
  return this;
};
Query.prototype.groupBy = function (keyFn, aggs) { this.ops.push({ kind: "group", key: keyFn, aggs: aggs }); return this; };
Query.prototype.orderBy = function (key, desc) { this.ops.push({ kind: "order", key: key, desc: !!desc }); return this; };
Query.prototype.limit = function (n) { this.ops.push({ kind: "limit", n: n }); return this; };
Query.prototype.run = function () {
  var rows = this.rows;
  for (var i = 0; i < this.ops.length; i++) {
    var op = this.ops[i];
    switch (op.kind) {
      case "where": rows = rows.filter(op.pred); break;
      case "select": rows = rows.map(op.fn); break;
      case "join": rows = hashJoin(rows, op.other, op.lk, op.rk, op.as); break;
      case "group": rows = group(rows, op.key, op.aggs); break;
      case "order": rows = order(rows, op.key, op.desc); break;
      case "limit": rows = rows.slice(0, op.n); break;
      default: throw new Error("unknown op " + op.kind);
    }
  }
  return rows;
};

function hashJoin(left, right, lk, rk, as) {
  var index = {};
  for (var i = 0; i < right.length; i++) {
    var k = right[i][rk];
    (index[k] || (index[k] = [])).push(right[i]);
  }
  var out = [];
  for (var j = 0; j < left.length; j++) {
    var matches = index[left[j][lk]];
    if (!matches) continue;
    for (var m = 0; m < matches.length; m++) {
      var row = {};
      for (var p in left[j]) row[p] = left[j][p];
      row[as] = matches[m];
      out.push(row);
    }
  }
  return out;
}

function group(rows, keyFn, aggSpecs) {
  var groups = {}, order = [];
  for (var i = 0; i < rows.length; i++) {
    var key = keyFn(rows[i]);
    var g = groups[key];
    if (!g) {
      g = { key: key, aggs: {} };
      for (var name in aggSpecs) g.aggs[name] = AGG[aggSpecs[name][0]](aggSpecs[name][1]);
      groups[key] = g;
      order.push(key);
    }
    for (var a in g.aggs) g.aggs[a].step(rows[i]);
  }
  return order.map(function (k) {
    var res = { key: k };
    for (var a in groups[k].aggs) res[a] = groups[k].aggs[a].result();
    return res;
  });
}

function order(rows, key, desc) {
  var copy = rows.slice();
  copy.sort(function (a, b) {
    var x = a[key], y = b[key];
    var c = x < y ? -1 : x > y ? 1 : 0;
    return desc ? -c : c;
  });
  return copy;
}

function rowsHash(rows) {
  var h = 0;
  for (var i = 0; i < rows.length; i++) {
    var r = rows[i];
    for (var k in r) {
      var v = r[k];
      var s = typeof v === "object" && v !== null ? "obj" : String(v);
      for (var c = 0; c < s.length; c++) h = (Math.imul(h, 31) + s.charCodeAt(c)) | 0;
    }
  }
  return h >>> 0;
}

function main() {
  var hash = 0, lines = [];
  for (var round = 0; round < 4; round++) {
    var t = makeTables(SCALE);
    var byProduct = Query.from(t.sales)
      .where(function (s) { return s.qty > 2; })
      .groupBy(field("product"), { n: ["count"], revenue: ["sum", function (s) { return s.qty * s.price; }], avgQty: ["avg", field("qty")] })
      .orderBy("revenue", true)
      .run();
    var byDept = Query.from(t.sales)
      .join(t.emps, "emp", "id", "e")
      .select(function (r) { return { dept: r.e.dept, amount: r.qty * r.price, emp: r.emp, q: r.quarter }; })
      .join(t.depts, "dept", "id", "d")
      .groupBy(function (r) { return r.d.name + "/Q" + r.q; }, { total: ["sum", field("amount")], sellers: ["distinct", field("emp")], best: ["max", field("amount")] })
      .orderBy("key")
      .run();
    var topEarners = Query.from(t.emps)
      .where(function (e) { return e.manager !== null; })
      .join(t.depts, "dept", "id", "d")
      .select(function (r) { return { name: r.name, city: r.d.city, salary: r.salary }; })
      .orderBy("salary", true)
      .limit(10)
      .run();
    hash = (hash ^ rowsHash(byProduct) ^ rowsHash(byDept) ^ rowsHash(topEarners)) >>> 0;
    if (round === 3) lines.push(byProduct[0].key + "=" + byProduct[0].revenue, byDept.length + " groups", topEarners[0].name + "@" + topEarners[0].city);
  }
  return lines.join(" ") + " hash=" + hash;
}

console.log(main());
