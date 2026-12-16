function assert(cond, msg) {
  if (!cond) throw new Error("FAIL: " + msg);
}

var log = [];

// 1. Basic Promise, microtask ordering, queueMicrotask
log.push("sync1");
queueMicrotask(function() { log.push("micro1"); });
var p1 = new Promise(function(resolve) {
  log.push("exec");
  resolve(10);
});
p1.then(function(v) {
  log.push("then1:" + v);
  return v * 2;
}).then(function(v) {
  log.push("then2:" + v);
});
log.push("sync2");

// 2. Rejection, catch, finally (value & rejection preservation + async finally)
var p2 = new Promise(function(res, rej) { throw "boom"; })
  .then(function() { log.push("BAD"); })
  .catch(function(e) { log.push("caught:" + e); return 42; })
  .finally(function() { log.push("fin1"); return Promise.resolve("ignored"); })
  .then(function(v) { log.push("afterFin:" + v); });

var p3 = Promise.reject("err2")
  .finally(function() { log.push("fin2"); })
  .catch(function(e) { log.push("caught2:" + e); });

// 3. Thenable unwrapping
var thenable = { then: function(res) { res(Promise.resolve(77)); } };
var p4 = Promise.resolve(thenable).then(function(v) { log.push("thenable:" + v); });

// 4. Promise.all, race, allSettled, any, withResolvers
var wr = Promise.withResolvers();
var pAll = Promise.all([Promise.resolve(1), 2, wr.promise]).then(function(arr) {
  log.push("all:" + arr.join(","));
});
wr.resolve(3);

var pRace = Promise.race([new Promise(function(){}), Promise.resolve("fast")]).then(function(v) {
  log.push("race:" + v);
});

var pSettled = Promise.allSettled([Promise.resolve("ok"), Promise.reject("no")]).then(function(arr) {
  log.push("settled:" + arr[0].status + "=" + arr[0].value + "," + arr[1].status + "=" + arr[1].reason);
});

var pAny = Promise.any([Promise.reject("e1"), Promise.resolve("win"), Promise.reject("e2")]).then(function(v) {
  log.push("any:" + v);
});

// Verify all results after microtasks settle
Promise.all([p1, p2, p3, p4, pAll, pRace, pSettled, pAny]).then(function() {
  assert(log[0] === "sync1" && log[1] === "exec" && log[2] === "sync2", "sync order: " + log.join("|"));
  assert(log.indexOf("micro1") >= 3, "micro1 ran async");
  assert(log.indexOf("then1:10") >= 0 && log.indexOf("then2:20") > log.indexOf("then1:10"), "then chain");
  assert(log.indexOf("caught:boom") >= 0 && log.indexOf("fin1") > log.indexOf("caught:boom") && log.indexOf("afterFin:42") > log.indexOf("fin1"), "catch+finally");
  assert(log.indexOf("fin2") >= 0 && log.indexOf("caught2:err2") > log.indexOf("fin2"), "finally preserves rejection");
  assert(log.indexOf("thenable:77") >= 0, "thenable unwrap");
  assert(log.indexOf("all:1,2,3") >= 0, "Promise.all + withResolvers");
  assert(log.indexOf("race:fast") >= 0, "Promise.race");
  assert(log.indexOf("settled:fulfilled=ok,rejected=no") >= 0, "Promise.allSettled");
  assert(log.indexOf("any:win") >= 0, "Promise.any");
  console.log("PASS promises");
});
