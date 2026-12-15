function assert(cond, msg) {
  if (!cond) throw new Error("FAIL: " + msg);
}
function assertThrows(fn, msg) {
  var threw = false;
  try { fn(); } catch (e) { threw = true; }
  if (!threw) throw new Error("FAIL (expected throw): " + msg);
}

var k1 = { id: 1 }, k2 = [1, 2], k3 = function() {};
var wm = new WeakMap([[k1, { data: "one" }]]);
assert(wm.has(k1) && wm.get(k1).data === "one", "WeakMap init");
assert(!wm.has(k2) && wm.get(k2) === undefined, "WeakMap missing");
wm.set(k2, "arr").set(k3, "fn");
assert(wm.get(k2) === "arr" && wm.get(k3) === "fn", "WeakMap array/fn keys");
assert(wm.delete(k2) === true && !wm.has(k2), "WeakMap delete");
assertThrows(function() { wm.set(42, "no"); }, "WeakMap primitive key throws");
assert(!wm.has("str") && wm.get(null) === undefined, "WeakMap get/has primitive returns false/undef");

var ws = new WeakSet([k1, k2]);
assert(ws.has(k1) && ws.has(k2) && !ws.has(k3), "WeakSet init");
ws.add(k3);
assert(ws.has(k3), "WeakSet add");
assert(ws.delete(k1) === true && !ws.has(k1), "WeakSet delete");
assertThrows(function() { ws.add("bad"); }, "WeakSet primitive throws");

// Ephemeron + GC stress: live key keeps its value alive across GC; dead keys get swept
var liveKey = { live: true };
wm.set(liveKey, { payload: "survived-" + 42 });
for (var i = 0; i < 10000; i++) {
  var dead = { n: i };
  wm.set(dead, { big: i * 2 });
  ws.add(dead);
}
assert(wm.get(liveKey).payload === "survived-42", "WeakMap ephemeron value survived GC");
assert(wm.get(k1).data === "one" && ws.has(k2) && ws.has(k3), "WeakMap/WeakSet live entries intact");

console.log("PASS weakmap");
