function assert(cond, msg) {
  if (!cond) throw new Error("FAIL: " + msg);
}
function assertThrows(fn, msg) {
  var threw = false;
  try { fn(); } catch (e) { threw = true; }
  if (!threw) throw new Error("FAIL (expected throw): " + msg);
}

// 1. Custom [Symbol.iterator] + return() on break vs exhaustion
var closed = 0;
function range(lo, hi) {
  return {
    [Symbol.iterator]() {
      var cur = lo;
      return {
        next() {
          if (cur < hi) return { value: cur++, done: false };
          return { value: undefined, done: true };
        },
        return() {
          closed++;
          return { done: true };
        }
      };
    }
  };
}

var sum = 0;
for (var x of range(1, 6)) sum += x;
assert(sum === 15 && closed === 0, "full custom for..of does not call return()");

var sum2 = 0;
for (var x of range(1, 100)) {
  sum2 += x;
  if (x === 4) break;
}
assert(sum2 === 10 && closed === 1, "break calls iterator return(): closed=" + closed);

// 2. Spread & Array.from on custom iterable
var spreadRange = [...range(10, 14)];
assert(spreadRange.join(",") === "10,11,12,13", "spread custom iterable");
var fromRange = Array.from(range(1, 5), function(v, i) { return v * 10 + i; });
assert(fromRange.join(",") === "10,21,32,43", "Array.from with mapFn");
var fromLike = Array.from({ length: 3, 0: "a", 1: "b", 2: "c" });
assert(fromLike.join("") === "abc", "Array.from array-like");

// 3. String code point iteration (surrogate pair)
var chars = [];
for (var ch of "a\uD83D\uDE00b") chars.push(ch);
assert(chars.length === 3 && chars[0] === "a" && chars[1] === "\uD83D\uDE00" && chars[2] === "b", "string surrogate pair for..of");
var strIt = "xy"[Symbol.iterator]();
assert(strIt.next().value === "x" && strIt.next().value === "y" && strIt.next().done === true, "manual String[Symbol.iterator]");

// 4. Array & TypedArray iterators
var arr = [10, 20, 30];
assert([...arr.keys()].join(",") === "0,1,2", "arr.keys()");
assert([...arr.values()].join(",") === "10,20,30", "arr.values()");
var ents = [];
for (var e of arr.entries()) ents.push(e[0] + ":" + e[1]);
assert(ents.join(",") === "0:10,1:20,2:30", "arr.entries()");

var ta = new Int32Array([5, 6, 7]);
var taSum = 0;
for (var v of ta) taSum += v;
assert(taSum === 18, "TypedArray for..of");
assert([...ta].join(",") === "5,6,7", "TypedArray spread");

// 5. Full SameValueZero Map & Set + iterators + size + clear + forEach
var objK1 = { id: 1 }, objK2 = { id: 2 };
var m = new Map([[objK1, "first"], [1, "num"], ["1", "str"], [NaN, "nan"]]);
assert(m.size === 4, "Map init size");
assert(m.get(objK1) === "first" && m.get(objK2) === undefined, "Map object keys");
assert(m.get(1) === "num" && m.get("1") === "str", "Map distinguishes 1 vs '1'");
assert(m.get(NaN) === "nan" && m.has(NaN), "Map SameValueZero NaN");
m.set(objK2, "second");
assert(m.size === 5, "Map set increments size");
assert(m.delete(1) === true && m.size === 4 && !m.has(1), "Map delete");

var mVals = [];
for (var kv of m) mVals.push(kv[1]);
assert(mVals.join(",") === "first,str,nan,second", "Map for..of entries order");
assert([...m.values()].join(",") === "first,str,nan,second", "Map.values()");
var feVals = [];
m.forEach(function(v, k) { feVals.push(v); });
assert(feVals.join(",") === "first,str,nan,second", "Map.forEach()");
m.clear();
assert(m.size === 0 && !m.has(objK1), "Map.clear()");

var s = new Set([1, 2, 2, "1", objK1, NaN, NaN]);
assert(s.size === 5, "Set dedup & SameValueZero size");
assert(s.has(1) && s.has("1") && s.has(objK1) && s.has(NaN), "Set.has");
assert([...s].length === 5, "Set spread");
s.delete(2);
assert(s.size === 4 && !s.has(2), "Set.delete");
var sOut = [];
for (var v of s) sOut.push(typeof v);
assert(sOut.join(",") === "number,string,object,number", "Set for..of");
s.clear();
assert(s.size === 0, "Set.clear()");

// 6. Non-iterable throws TypeError
assertThrows(function() { for (var x of 123) {} }, "number not iterable");
assertThrows(function() { for (var x of {}) {} }, "plain object not iterable");

console.log("PASS iterators");
