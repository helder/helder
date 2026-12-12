// Generated object kernels: what gen/kernels.mjs (numeric loops over locals)
// does not reach. Each program is 2 to 4 parts of random shape drawn from:
// constructors and allocation, method calls over receivers of one or more
// shapes, arrays of doubles, strings, closures, fields updated in place and
// classes. Deterministic by seed; the same convention: seeds below 1000 are
// the development set, 1000 and up are held out. A generator of its own, so
// kernels.mjs's seeds give the programs they always did.
//
//   node apps/jit2/gen/okernels.mjs <seed> [part]   prints one program
//   (part: only that kind, one of PARTS, for looking at one shape)

export const PARTS = ['ctor', 'method', 'dblarr', 'str', 'closure', 'field', 'cls']

export function kernel(seed, onlyPart = null) {
  let s = (seed * 2246822519 + 374761393) % 4294967296 || 1
  const rnd = n => {
    s ^= s << 13; s >>>= 0; s ^= s >>> 17; s ^= s << 5; s >>>= 0
    return s % n
  }
  const pick = a => a[rnd(a.length)]
  const shuffle = a => {
    a = a.slice()
    for (let i = a.length - 1; i > 0; i--) { const j = rnd(i + 1); [a[i], a[j]] = [a[j], a[i]] }
    return a
  }
  const FIELDS = ['x', 'y', 'z', 'w', 'u', 'v']
  const intInit = () => pick(['i', '(i & 255)', '1', String(rnd(100)), '(i ^ 5)'])
  const dblInit = () => pick(['i * 0.5', '0.25', '(i & 15) + 0.5', '1.5'])
  const lines = []
  let uid = 0

  // a constructor function with its fields in an order of its own, ints and
  // doubles mixed; returns its name and fields
  function ctorFn(methods) {
    const name = 'C' + uid++
    const fields = shuffle(FIELDS).slice(0, 2 + rnd(3))
    const kinds = fields.map(() => rnd(3) === 0 ? 'd' : 'i')
    lines.push(`function ${name}(${fields.join(', ')}) { ${fields.map(f => `this.${f} = ${f};`).join(' ')} }`)
    for (const m of methods) {
      const a = pick(fields), b = pick(fields)
      const body = pick([`return this.${a};`, `return this.${a} + this.${b};`, `return (this.${a} + k) | 0;`, `return this.${a} * 2 + k;`, `this.${a} = this.${a} + 1; return this.${b};`])
      lines.push(`${name}.prototype.${m} = function (k) { ${body} };`)
    }
    return {name, fields, kinds, make: () => `new ${name}(${kinds.map(k => k === 'd' ? dblInit() : intInit()).join(', ')})`}
  }

  const parts = {
    // objects made in the loop; some kept in a ring, so that they survive
    ctor() {
      const c = ctorFn([]), f = 'k' + uid++, keep = rnd(2) === 0
      const reads = c.fields.slice(0, 1 + rnd(c.fields.length)).map(x => `o.${x}`).join(' + ')
      lines.push(`function ${f}(n) {`, `  var s = 0${keep ? ', ring = []' : ''};`,
        ...(keep ? [`  for (var j = 0; j < 16; j++) ring.push(null);`] : []),
        `  for (var i = 0; i < n; i++) {`, `    var o = ${c.make()};`,
        ...(keep ? [`    if ((i & ${pick([1, 3, 7])}) === 0) ring[(i >> 3) & 15] = o;`] : []),
        `    s = (s + ${reads}) % 1000003;`, `  }`,
        keep ? `  for (var j = 0; j < 16; j++) if (ring[j] !== null) s = (s + ring[j].${c.fields[0]}) % 1000003;` : ``,
        `  return Math.floor(s);`, `}`)
      return `${f}(${pick([200000, 300000, 500000])})`
    },
    // one method name on 1 to 4 constructors; receivers in a pattern
    method() {
      const m = 'm' + uid++, nc = pick([1, 1, 2, 3, 4]), f = 'k' + uid++
      const cs = Array.from({length: nc}, () => ctorFn([m]))
      const recv = Array.from({length: 4}, (_, i) => cs[pick([i % nc, rnd(nc)])])
      lines.push(`function ${f}(n) {`, `  var objs = [${recv.map((c, i) => c.make().replaceAll('i', String(i + 1))).join(', ')}], s = 0;`,
        `  for (var i = 0; i < n; i++) s = (s + objs[i & 3].${m}(i)) % 1000003;`, `  return Math.floor(s);`, `}`)
      return `${f}(${pick([300000, 500000, 1000000])})`
    },
    // an array of doubles read and written in place, its length the bound
    dblarr() {
      const f = 'k' + uid++, len = pick([16, 64, 256, 1000]), c = pick(['1.5', '0.75', '1.0001', '2'])
      const upd = pick([`a[i] = a[i] * ${c} + 0.5; if (a[i] > 1000000) a[i] = a[i] - 1000000;`,
        `var t = a[i] + a[(i + 1) % a.length] * 0.5; a[i] = t > 65536 ? t - 65536 : t;`,
        `s = s + a[i] * ${c}; if (s > 1000000) s = s - 1000000;`,
        `if (a[i] < s) s = s - a[i]; else s = s + a[i] * 0.5;`])
      lines.push(`function ${f}(n) {`, `  var a = [], s = 0;`, `  for (var k = 0; k < ${len}; k++) a.push(k * ${pick(['0.5', '1.25', '3'])} + ${pick(['0.25', '0.5', '1'])});`,
        `  for (var r = 0; r < n; r++) for (var i = 0; i < a.length; i++) { ${upd} }`,
        `  for (var k = 0; k < a.length; k++) s = (s + a[k]) % 1000003;`, `  return Math.floor(s);`, `}`)
      return `${f}(${Math.max(1, Math.floor(pick([300000, 500000]) / len))})`
    },
    // strings: characters' codes, lengths, concatenation and comparison
    str() {
      const f = 'k' + uid++, words = ['alpha', 'beta', 'gamma', 'delta', 'omega', 'the quick brown fox', 'jumps over', 'lazy dog 0123456789']
      const text = Array.from({length: 2 + rnd(4)}, () => pick(words)).join(' ')
      const kind = rnd(3)
      lines.push(`function ${f}(n) {`, `  var t = ${JSON.stringify(text)}, h = ${rnd(100)}, u = "";`)
      if (kind === 0) lines.push(`  for (var r = 0; r < n; r++) for (var i = 0; i < t.length; i++) h = (h * 31 + t.charCodeAt(i)) | 0;`)
      else if (kind === 1) lines.push(`  for (var r = 0; r < n; r++) {`, `    var c = t.charCodeAt(r % t.length);`, `    if (c === 32) h = (h + t.length) | 0; else h = (h ^ (c << (r & 7))) | 0;`, `  }`)
      else lines.push(`  for (var r = 0; r < n; r++) {`, `    if ((r & 255) === 0) u = "";`, `    u = u + t.charAt(r % t.length);`, `    if (u === ${JSON.stringify(text.slice(0, 3))}) h = (h + 7) | 0;`, `    h = (h + u.length) | 0;`, `  }`)
      lines.push(`  return h + u.length;`, `}`)
      return `${f}(${kind === 0 ? Math.floor(pick([300000, 500000]) / text.length) : pick([100000, 200000])})`
    },
    // closures: a captured constant, a captured counter, a function passed in
    closure() {
      const f = 'k' + uid++, mk = 'mk' + uid++, kind = rnd(3)
      if (kind === 0) lines.push(`function ${mk}(k) { return function (x) { return (x * ${pick([3, 5, 7])} + k) | 0; }; }`,
        `function ${f}(n) { var g = ${mk}(${rnd(100)}), s = 1; for (var i = 0; i < n; i++) s = g(s ^ i); return s; }`)
      else if (kind === 1) lines.push(`function ${mk}(step) { var c = 0; return function () { c = (c + step) % 1000003; return c; }; }`,
        `function ${f}(n) { var g = ${mk}(${pick(['3', '0.5', '65537'])}), s = 0; for (var i = 0; i < n; i++) s = (s + g()) % 1000003; return Math.floor(s); }`)
      else lines.push(`function ${mk}(g, a, b) { return g(a, b); }`,
        `function ${f}(n) {`, `  var add = function (a, b) { return (a + b) | 0; }, mix = function (a, b) { return (a ^ (b << 1)) | 0; }, s = 0;`,
        `  for (var i = 0; i < n; i++) s = ${mk}(${pick(['add', '(i & 1) === 0 ? add : mix', '(i & 15) === 0 ? mix : add'])}, s, i);`, `  return s;`, `}`)
      return `${f}(${pick([300000, 500000, 1000000])})`
    },
    // one object's fields read and written in the loop, ints and doubles
    field() {
      const f = 'k' + uid++, fs = shuffle(FIELDS).slice(0, 3)
      const [a, b, c] = fs
      const upd = Array.from({length: 1 + rnd(3)}, () => pick([`o.${a} = (o.${a} + o.${b}) % 1000003;`, `o.${b} = (o.${b} ^ i) | 0;`, `o.${c} = o.${c} * 0.5 + i;`,
        `o.${a} = o.${a} + 0.5; if (o.${a} > 4096) o.${a} = 0;`, `if (o.${b} > o.${c}) o.${c} = o.${c} + 1; else o.${b} = o.${b} + 2;`])).join(' ')
      lines.push(`function ${f}(n) {`, `  var o = {${fs.map(x => `${x}: ${pick(['0', '1', '0.5', '7'])}`).join(', ')}};`,
        `  for (var i = 0; i < n; i++) { ${upd} }`, `  return Math.floor(o.${a} + o.${b} + o.${c});`, `}`)
      return `${f}(${pick([300000, 500000, 1000000])})`
    },
    // classes: a constructor, a method, sometimes a derived class calling super's
    cls() {
      const f = 'k' + uid++, A = 'A' + uid++, B = 'B' + uid++, derived = rnd(2) === 0
      lines.push(`class ${A} {`, `  constructor(a, b) { this.a = a; this.b = b; }`, `  get1(k) { return (this.a + k) | 0; }`, `  sum() { return this.a + this.b; }`, `}`)
      if (derived) lines.push(`class ${B} extends ${A} {`, `  constructor(a, b, c) { super(a, b); this.c = c; }`, `  get1(k) { return (super.get1(k) ^ this.c) | 0; }`, `}`)
      const mk = i => derived && i % 2 ? `new ${B}(i, ${pick(['1', '0.5'])}, ${rnd(50)})` : `new ${A}(i, ${pick(['2', '1.5'])})`
      const fresh = rnd(2) === 0
      lines.push(`function ${f}(n) {`, `  var s = 0, p = ${mk(0).replaceAll('i,', '3,')}, q = ${mk(1).replaceAll('i,', '4,')};`,
        `  for (var i = 0; i < n; i++) {`, fresh ? `    var o = ${mk(rnd(2))};` : `    var o = (i & 1) === 0 ? p : q;`,
        `    s = (s + o.get1(i) + o.sum()) % 1000003;`, `  }`, `  return Math.floor(s);`, `}`)
      return `${f}(${pick([200000, 300000, 500000])})`
    }
  }

  const count = 2 + rnd(3)
  const chosen = onlyPart ? [onlyPart] : Array.from({length: count}, () => pick(PARTS))
  const calls = chosen.map(p => parts[p]())
  lines.push(`console.log([${calls.join(', ')}].join(" "));`)
  return lines.filter(l => l !== ``).join('\n') + '\n'
}

if (import.meta.url === `file://${process.argv[1]}`) process.stdout.write(kernel(+process.argv[2] || 1, process.argv[3] || null))
