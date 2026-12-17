// Writes an object, array, function, primitive or proxy refuses: a TypeError in strict code, nothing in sloppy
// code (strict_writes_sloppy.js); Reflect.set false; frozen, sealed and non-extensible functions
"use strict";
function t(name, f) { try { f(); console.log(name, "no throw"); } catch (e) { console.log(name, e.constructor.name); } }
var fo = Object.freeze({x: 1}), fa = Object.freeze([1, 2]), ro = [1, 2, 3];
Object.defineProperty(ro, "length", {writable: false});
var getterOnly = {get g() { return 1; }};
var ne = Object.preventExtensions({a: 1});
t("frozen obj prop", () => { fo.x = 2; });
t("frozen obj add", () => { fo.y = 2; });
t("frozen obj [k]", () => { var k = "x"; fo[k] = 2; });
t("frozen arr elem", () => { fa[0] = 9; });
t("frozen arr add", () => { fa[5] = 9; });
t("frozen arr length", () => { fa.length = 0; });
t("ro length", () => { ro.length = 1; });
t("ro length add", () => { ro[3] = 4; });
t("getter only", () => { getterOnly.g = 2; });
t("non-extensible add", () => { ne.b = 1; });
t("non-extensible write", () => { ne.a = 2; });
t("string index", () => { "abc"[0] = "x"; });
t("string prop", () => { "abc".foo = 1; });
t("number prop", () => { (5).foo = 1; });
t("fn name", () => { (function f() {}).name = "g"; });
t("fn length", () => { (function f(a) {}).length = 3; });
t("frozen fn prop", () => { var f = function () {}; f.p = 1; Object.freeze(f); f.p = 2; });
t("class proto", () => { class C {} C.prototype = {}; });
t("inherited ro", () => { var p = Object.defineProperty({}, "z", {value: 1}); var o = Object.create(p); o.z = 2; });
t("proxy false", () => { var p = new Proxy({}, {set() { return false; }}); p.x = 1; });
t("ta length", () => { new Uint8Array(2).length = 5; });
t("ok write", () => { var o = {}; o.a = 1; o["b"] = 2; var a = []; a[0] = 1; a[a.length] = 2; a.push(3); });
console.log(Reflect.set(fo, "x", 3), Reflect.set({}, "x", 3), Reflect.set(getterOnly, "g", 1), fo.x, fa.join());
var setterThis; var so = {set s(v) { setterThis = this; (function () { var q = Object.freeze({}); q.n = 1; })(); }}; t("setter body sloppy", () => { so.s = 1; });
for (var i = 0; i < 3; i++) t("loop " + i, () => { fo.x = i; });
var ff = function named(a, b) {}; Object.freeze(ff);
console.log(Object.isFrozen(ff), Object.isSealed(ff), Object.isExtensible(ff), JSON.stringify(Object.getOwnPropertyDescriptor(ff, "prototype")), JSON.stringify(Object.getOwnPropertyDescriptor(ff, "name")), ff.name, ff.length);
t("frozen fn add", () => { ff.q = 1; }); t("frozen fn proto", () => { ff.prototype = {}; });
var fs = function () {}; Object.seal(fs); fs.prototype = 5; console.log(Object.isSealed(fs), fs.prototype);
var fp = Object.preventExtensions(function () {}); t("fn not extensible", () => { fp.z = 1; }); console.log(Object.isExtensible(fp), fp.z);
console.log(Object.isFrozen(Object.freeze(class K { static s = 1 })), Object.isFrozen(Object.freeze(() => 1)));
