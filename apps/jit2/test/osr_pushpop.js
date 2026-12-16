// arr.push / arr.pop in loops that enter Tier 2 from Tier 1 mid-call (OSR):
// the receiver changing kind, own and prototype push/pop replaced, while the loop runs.
function stack(n) {
  var st = [], s = 0;
  for (var i = 0; i < n; i++) {
    st.push(i);
    if (i % 3 == 2) s += st.pop() + st.pop();
  }
  return s + st.length;
}

function mixed(n) {
  var a = [], s = 0;
  var other = { items: 0, push: function (x) { this.items += x; return 7; }, pop: function () { return -1; } };
  for (var i = 0; i < n; i++) {
    var t = i == n - 500 ? other : a;
    if (i > n - 500) t = other;
    s += t.push(i & 7);
    if (i % 4 == 0) s += t.pop() | 0;
  }
  return s + ":" + a.length + ":" + other.items;
}

function ownProp(n) {
  var a = [1, 2, 3], s = 0;
  for (var i = 0; i < n; i++) {
    if (i == n - 100) a.push = function (x) { s += 1000; return 0; };
    a.push(i);
    if (a.length > 50) a.length = 3;
  }
  return s + ":" + a.length;
}

function protoSwap(n) {
  var a = [], s = 0, orig = Array.prototype.pop;
  for (var i = 0; i < n; i++) {
    if (i == n - 50) Array.prototype.pop = function () { return 99; };
    a.push(i);
    s += a.pop();
  }
  Array.prototype.pop = orig;
  return s + ":" + a.length;
}

function kinds(n) {
  var a = [], s = 0;
  for (var i = 0; i < n; i++) {
    a.push(i == n - 300 ? 0.5 : i == n - 200 ? "x" : i);
    if (a.length > 10) { var v = a.pop(); s += typeof v == "number" ? v : 1; }
  }
  return s + ":" + a.length + ":" + a.join(",").length;
}

function setProto(n) {
  var a = [], s = 0;
  for (var i = 0; i < n; i++) {
    if (i == n - 10) Object.setPrototypeOf(a, { push: function (x) { s -= x; return 0; } });
    a.push(i);
  }
  return s;
}

console.log(stack(10000), stack(3));
console.log(mixed(6000));
console.log(ownProp(6000));
console.log(protoSwap(6000));
console.log(kinds(6000));
console.log(setProto(6000));
