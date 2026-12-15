function assert(cond, msg) {
  if (!cond) throw new Error("FAIL: " + msg);
}
function assertThrows(fn, msg) {
  var threw = false;
  try { fn(); } catch (e) { threw = true; }
  if (!threw) throw new Error("FAIL (expected throw): " + msg);
}

// 1. new Function(...) and Function(...)
var add = new Function("a", "b", "return a + b;");
assert(add(17, 25) === 42, "new Function(a, b, body)");
var mul = Function("x, y", "return x * y;");
assert(mul(6, 7) === 42, "Function('x, y', body)");
var empty = new Function();
assert(empty() === undefined, "new Function()");

// 2. Private class fields, static private fields, #x in obj
class BankAccount {
  #balance = 0;
  static #count = 0;
  constructor(init) {
    this.#balance = init;
    BankAccount.#count++;
  }
  deposit(n) { this.#balance += n; return this.#balance; }
  get balance() { return this.#balance; }
  static isAccount(x) { return #balance in x; }
  static totalAccounts() { return BankAccount.#count; }
}

var acc = new BankAccount(100);
assert(acc.balance === 100, "private field init");
assert(acc.deposit(50) === 150 && acc.balance === 150, "private field update");
assert(BankAccount.isAccount(acc) === true && BankAccount.isAccount({}) === false, "#balance in obj");
assert(BankAccount.totalAccounts() === 1, "static private field");
assert(Object.keys(acc).length === 0, "private field not in Object.keys");
assert(Object.getOwnPropertySymbols(acc).length === 0, "private field not in getOwnPropertySymbols");
assertThrows(function() { acc.deposit.call({}, 10); }, "private field access on non-instance throws");

console.log("PASS fn_private");
