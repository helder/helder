var a = [5, 1, 4, 1, 3];
console.log(a.slice(1, 3).join(), a.slice(-2).join(), a.slice().join(), [1, , 3].slice().length);
console.log(a.concat([9, 8], 7, [[6]]).join("|"), [].concat([1, , 2]).length);
console.log(a.indexOf(1), a.indexOf(1, 2), a.indexOf(7), a.lastIndexOf(1), a.lastIndexOf(1, 2), a.lastIndexOf(1, -4));
console.log([NaN].includes(NaN), [NaN].indexOf(NaN), [1, , 3].includes(undefined), a.includes(4, -2));
var seen = [];
[1, , 3].forEach(function (v, i) { seen.push(i + ":" + v); });
console.log(seen.join(), [1, 2, 3].map(function (x) { return x * 2; }).join(), [1, , 3].map(function (x) { return x; }).length);
console.log([1, 2, 3, 4].filter(function (x) { return x & 1; }).join(), [1, 2].some(function (x) { return x > 1; }), [1, 2].every(function (x) { return x > 1; }));
console.log([1, 2, 3].find(function (x) { return x > 1; }), [1, 2, 3].findIndex(function (x) { return x > 5; }));
console.log([1, 2, 3].reduce(function (s, x) { return s + x; }), [1, 2, 3].reduce(function (s, x) { return s + x; }, 10), ["a", "b"].reduceRight(function (s, x) { return s + x; }));
try { [].reduce(function () {}); } catch (e) { console.log(e instanceof TypeError); }
try { [1].map(3); } catch (e) { console.log(e instanceof TypeError); }
console.log([1, 2, 3].reverse().join(), [1, , 3, 4].reverse().length);
var b = [1, 2, 3];
console.log(b.shift(), b.join(), b.unshift(7, 8), b.join());
var c = [1, 2, 3, 4, 5];
console.log(c.splice(1, 2).join(), c.join(), c.splice(1, 0, "x", "y").length, c.join(), c.splice(-1).join(), c.join(), c.splice(2).join(), c.join());
console.log([1, 2, 3, 4].fill(0, 1, 3).join());
console.log([3, 1, 10, 2].sort().join(), [3, 1, 10, 2].sort(function (x, y) { return x - y; }).join(), [undefined, 2, 1].sort().join());
var recs = [{k: 1, n: "a"}, {k: 0, n: "b"}, {k: 1, n: "c"}, {k: 0, n: "d"}];
console.log(recs.sort(function (x, y) { return x.k - y.k; }).map(function (r) { return r.n; }).join(""));
try { [2, 1].sort(function () { throw new Error("cmp"); }); } catch (e) { console.log(e.message); }
console.log(Array.isArray([]), Array.isArray({}), Math.imul(0x7fffffff, 3), Math.imul(-5, 12), Math.sign(-3), Math.sign(0), Math.sign(2.5));
console.log("a,b,,c".split(",").join("|"), "abc".split("").join("|"), "abc".split().length, "a,b,c".split(",", 2).join("|"), "".split(",").length, "".split("").length);
console.log("abcdef".substr(1, 3), "abcdef".substr(-2), "  x y \n".trim() + "|", "  x".trimStart(), "x  ".trimEnd() + "|");
console.log("abcabc".lastIndexOf("c"), "abcabc".lastIndexOf("c", 3), "abc".includes("bc"), "abc".startsWith("ab"), "abc".endsWith("bc"), "abc".startsWith("b", 1));
console.log("ab".repeat(3), "5".padStart(3, "0"), "5".padEnd(4, "ab"), "a".concat(1, "b", null));
