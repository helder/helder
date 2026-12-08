// eval and Function: source compiled and run when the program runs
// (helder.js.eval), over the program's own objects and built-ins.
function same(got: unknown, want: unknown, what: string) {
  if (got !== want) throw new Error(`${what}: ${String(got)}, not ${String(want)}`)
}

same(eval('1 + 2'), 3, 'eval')
same((0, eval)('var x = 20; function twice(n) { return n * 2 } twice(x) + 2'), 42, 'a program')

const add = new Function('a', 'b', 'return a + b')
same(add(3, 4), 7, 'new Function')
same(Function('return this')(), globalThis, 'the global object')

// compiled values go in, interpreted functions come out
class Point {
  constructor(public x: number, public y: number) {}
  norm() { return Math.hypot(this.x, this.y) }
}
const norm = new Function('p', 'return p.norm() + p.x') as (p: Point) => number
same(norm(new Point(3, 4)), 8, 'a compiled object')
const counter = eval('(function () { let n = 0; return () => ++n })()') as () => number
counter()
same(counter(), 2, 'a closure')
same([1, 2, 3].map(eval('x => x * x') as (x: number) => number).join(), '1,4,9', 'a callback of a built-in')

// errors cross both ways
let caught = ''
try { eval('null.x') } catch (e) { caught = e instanceof TypeError ? 'TypeError' : 'other' }
same(caught, 'TypeError', 'a runtime error')
try { eval('1 +') } catch (e) { caught = e instanceof SyntaxError ? 'SyntaxError' : 'other' }
same(caught, 'SyntaxError', 'a syntax error')
const thrower = () => { throw new RangeError('compiled') }
same((new Function('f', 'try { f() } catch (e) { return e.message }') as (f: () => void) => string)(thrower), 'compiled', 'caught inside')

same(eval('JSON.stringify([...new Set([1, 1, 2])].map(String))'), '["1","2"]', 'built-ins by name')
console.log('eval: ok')
