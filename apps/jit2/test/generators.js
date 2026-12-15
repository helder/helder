function assert(cond, msg) {
  if (!cond) throw new Error("FAIL: " + msg);
}

// 1. Basic generator + send values + return value
function* counter(start) {
  var a = yield start;
  var b = yield start + a;
  return a + b;
}
var g = counter(10);
var r1 = g.next();
assert(r1.value === 10 && r1.done === false, "gen step 1");
var r2 = g.next(5);
assert(r2.value === 15 && r2.done === false, "gen step 2");
var r3 = g.next(20);
assert(r3.value === 25 && r3.done === true, "gen step 3 return");
var r4 = g.next();
assert(r4.value === undefined && r4.done === true, "gen exhausted");

// 2. for..of and spread over generator
function* fib(n) {
  var a = 0, b = 1;
  for (var i = 0; i < n; i++) {
    yield a;
    var t = a + b; a = b; b = t;
  }
}
assert([...fib(7)].join(",") === "0,1,1,2,3,5,8", "spread generator");
var sum = 0;
for (var v of fib(6)) sum += v;
assert(sum === 12, "for..of generator");

// 3. Generator return() & finally + throw() & catch
var log = [];
function* withFinally() {
  try {
    yield 1;
    yield 2;
  } catch (e) {
    log.push("caught:" + e);
    yield 99;
  } finally {
    log.push("finally");
  }
}
var gf = withFinally();
assert(gf.next().value === 1, "gf step 1");
var gr = gf.return(42);
assert(gr.value === 42 && gr.done === true && log.join(",") === "finally", "gen.return runs finally");

log = [];
var gt = withFinally();
assert(gt.next().value === 1, "gt step 1");
var gtr = gt.throw("err");
assert(gtr.value === 99 && gtr.done === false, "gen.throw caught and yields");
assert(gt.next().done === true && log.join(",") === "caught:err,finally", "gen.throw finishes with finally");

// 4. yield* delegation (to array AND to another generator)
function* inner() {
  yield "a";
  yield "b";
  return "innerRet";
}
function* outer() {
  yield 0;
  var res = yield* inner();
  yield res;
  yield* [10, 20];
  return "done";
}
var out = [];
var go = outer();
while (true) {
  var st = go.next();
  if (st.done) { out.push("RET:" + st.value); break; }
  out.push(st.value);
}
assert(out.join(",") === "0,a,b,innerRet,10,20,RET:done", "yield* delegation: " + out.join(","));

console.log("PASS generators");
