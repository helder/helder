// Bindings of the global object's accessor and read-only properties, and computed keys of object literals,
// in code hot enough for both JIT tiers.
var log = [];
var backing = 0;
Object.defineProperty(globalThis, 'acc', {
	get: function () { return backing * 2; },
	set: function (v) { backing = v + 1; },
	configurable: true
});
function readAcc(n) { var s = 0; for (var i = 0; i < n; i++) s += acc; return s; }
function writeAcc(n) { for (var i = 0; i < n; i++) acc = i; return backing; }
function typeofAcc() { return typeof acc; }
for (var k = 0; k < 40; k++) { readAcc(200); writeAcc(200); typeofAcc(); }
backing = 5;
log.push('read ' + readAcc(3000));
log.push('write ' + writeAcc(3000));
log.push('typeof ' + typeofAcc());

// a plain global, then made an accessor once the code is hot
globalThis.plain = 1; // (configurable: a property made by assignment, not a declaration)
function bump(n) { for (var i = 0; i < n; i++) plain = plain + 1; return plain; }
for (var k = 0; k < 40; k++) bump(500);
log.push('plain ' + bump(10));
var seen = [];
Object.defineProperty(globalThis, 'plain', { get: function () { return 100; }, set: function (v) { seen.push(v); }, configurable: true });
log.push('after accessor ' + bump(3) + ' ' + seen.join(','));

// read-only: sloppy ignores, strict throws
Object.defineProperty(globalThis, 'ro', { value: 7, writable: false, configurable: true });
function sloppySet(n) { for (var i = 0; i < n; i++) ro = i; return ro; }
function strictSet() { 'use strict'; try { ro = 1; return 'no throw'; } catch (e) { return e.name; } }
for (var k = 0; k < 40; k++) { sloppySet(200); strictSet(); }
log.push('ro ' + sloppySet(5) + ' ' + strictSet());
function setUndefined() { undefined = 3; NaN = 4; return [typeof undefined, isNaN(NaN)].join(); }
for (var k = 0; k < 40; k++) setUndefined();
log.push('builtins ' + setUndefined());

// a global made from a getter-only accessor: writes ignored in sloppy code, TypeError in strict
Object.defineProperty(globalThis, 'getOnly', { get: function () { return 'g'; }, configurable: true });
function writeGetOnly() { getOnly = 1; return getOnly; }
function writeGetOnlyStrict() { 'use strict'; try { getOnly = 1; return 'no throw'; } catch (e) { return e.name; } }
for (var k = 0; k < 40; k++) { writeGetOnly(); writeGetOnlyStrict(); }
log.push('getOnly ' + writeGetOnly() + ' ' + writeGetOnlyStrict());

// deleting an accessor global: reading it is a ReferenceError again
delete globalThis.acc;
function readGone() { try { return acc; } catch (e) { return e.name; } }
for (var k = 0; k < 40; k++) readGone();
log.push('gone ' + readGone() + ' ' + typeof acc);

// computed keys define, never [[Set]]
var fired = 0;
Object.defineProperty(Object.prototype, 'trap', { set: function (v) { fired++; }, configurable: true });
function lit(k, v) { return { [k]: v }; }
for (var k = 0; k < 400; k++) { lit('trap', k); lit('__proto__', k); }
var o1 = lit('trap', 1), o2 = lit('__proto__', 2);
log.push('define ' + fired + ' ' + Object.getOwnPropertyNames(o1) + ' ' + o1.trap + ' '
	+ Object.prototype.hasOwnProperty.call(o2, '__proto__') + ' ' + (Object.getPrototypeOf(o2) === Object.prototype));
delete Object.prototype.trap;

console.log(log.join('\n'));
