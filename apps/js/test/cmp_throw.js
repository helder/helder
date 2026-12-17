// < <= > >= == as values, hot in compiled code, with a valueOf that throws: nothing after the
// comparison runs
var side = 0;
function lt(a, b) { var r = a < b; side++; return r; }
function ge(a, b) { var r = a >= b; side++; return r; }
function ltd(a, b) { var r = a < b; side++; return r; }
function leq(a, b) { var r = a == b; side++; return r; }
var thrower = { valueOf: function () { throw new Error("vo"); } };
var caught = 0, acc = 0;
for (var k = 0; k < 3000; k++) {
  acc += lt(k, 5) + ge(k, "7") + ltd(k * 0.5, 3.25) + leq(k, "3");
  try { lt(thrower, 1); } catch (e) { caught++; }
  try { ge(1, thrower); } catch (e) { caught++; }
  try { ltd(thrower, 1.5); } catch (e) { caught++; }
  try { leq(thrower, 1); } catch (e) { caught++; }
}
console.log(caught, side, acc);
