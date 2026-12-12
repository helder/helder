// try, catch and finally; error objects and their constructors
try { null.x; } catch (e) { console.log(e instanceof TypeError, e instanceof Error, e.name, e.message); }
try { undefinedVar; } catch (e) { console.log(e instanceof ReferenceError, e.name); }
try { throw new RangeError("r"); } catch (e) { console.log(e.name, e.message, e instanceof Error); }
var e2 = Error("plain");
console.log(e2.message, e2.name, typeof e2);
function deep(n) { if (n === 0) throw new Error("bottom"); try { return deep(n - 1); } finally { if (n === 3) console.log("unwinding 3"); } }
try { deep(5); } catch (e) { console.log("caught", e.message); }
function f(x) { try { if (x) throw x; return "no"; } catch (e) { return "c" + e; } finally { console.log("f" + x); } }
console.log(f(0), f(2));
var count = 0;
for (var i = 0; i < 1000; i++) { try { if (i % 3 === 0) throw i; count += 1; } catch (e) { count += 2; } }
console.log(count);
