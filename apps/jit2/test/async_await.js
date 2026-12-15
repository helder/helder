function assert(cond, msg) {
  if (!cond) throw new Error("FAIL: " + msg);
}

var log = [];

// 1. Basic async/await + microtask interleaving + return value
async function doubleAsync(x) {
  log.push("start:" + x);
  var a = await Promise.resolve(x);
  var b = await (a * 2); // await non-promise
  log.push("end:" + b);
  return b + 1;
}

// 2. try/catch/finally across await
async function tryAwait() {
  var res = "";
  try {
    await Promise.reject("fail1");
    res += "BAD";
  } catch (e) {
    res += "caught:" + e;
  } finally {
    res += "+fin";
  }
  return res;
}

// 3. Uncaught throw inside async rejects returned Promise
async function throwAsync() {
  await Promise.resolve(1);
  throw "asyncBoom";
}

// 4. Async loop + Promise.all
async function sumAsync(arr) {
  var s = 0;
  for (var i = 0; i < arr.length; i++) {
    s += await Promise.resolve(arr[i]);
  }
  return s;
}

// 5. Async class method + arrow function
class Fetcher {
  constructor(base) { this.base = base; }
  async get(n) {
    var v = await Promise.resolve(n);
    return this.base + v;
  }
}
var arrowAsync = async (x) => (await Promise.resolve(x)) * 3;

// 6. setTimeout / clearTimeout / setImmediate
var timerLog = [];
var cancelled = setTimeout(function() { timerLog.push("BAD"); }, 5);
clearTimeout(cancelled);
setTimeout(function(a, b) { timerLog.push("to:" + a + b); }, 5, "x", "y");
setImmediate(function() { timerLog.push("imm"); });

var f = new Fetcher(100);
var pAll = Promise.all([
  doubleAsync(5),
  tryAwait(),
  throwAsync().catch(function(e) { return "rej:" + e; }),
  sumAsync([1, 2, 3, 4]),
  f.get(23),
  arrowAsync(7)
]);

pAll.then(function(res) {
  assert(res[0] === 11, "doubleAsync: " + res[0]);
  assert(res[1] === "caught:fail1+fin", "tryAwait: " + res[1]);
  assert(res[2] === "rej:asyncBoom", "throwAsync: " + res[2]);
  assert(res[3] === 10, "sumAsync: " + res[3]);
  assert(res[4] === 123, "async class method: " + res[4]);
  assert(res[5] === 21, "async arrow: " + res[5]);
  assert(log[0] === "start:5" && log[1] === "end:10", "async order");
  setTimeout(function() {
    assert(timerLog.indexOf("BAD") < 0, "clearTimeout worked");
    assert(timerLog.indexOf("imm") >= 0 && timerLog.indexOf("to:xy") >= 0, "timers fired: " + timerLog.join(","));
    console.log("PASS async_await");
  }, 15);
});
