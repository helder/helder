// Generated loop kernels: small numeric programs of random shape, for
// evaluating specialization policies on code nobody tuned for. Deterministic
// by seed. Seeds below 1000 are the development set; 1000 and up are held out.
//
//   node apps/jit2/gen/kernels.mjs <seed>   prints one program

export function kernel(seed) {
  let s = seed * 2654435761 % 4294967296 || 1
  const rnd = n => {
    s ^= s << 13; s >>>= 0; s ^= s >>> 17; s ^= s << 5; s >>>= 0
    return s % n
  }
  const pick = a => a[rnd(a.length)]
  const nl = 2 + rnd(4)
  const locals = Array.from({length: nl}, (_, i) => 'v' + i)
  const inits = locals.map(() => pick(['0', '1', '7', '0.5', '-3', '1e9', '2147483000', '(n & 255)']))
  const cnt = 'i'
  function expr(d) {
    if (d === 0 || rnd(3) === 0) return pick([...locals, ...locals, cnt, String(rnd(100)), pick(['0.25', '3.5', '65535'])])
    const a = expr(d - 1), b = expr(d - 1)
    switch (rnd(14)) {
      case 0: case 1: return `(${a} + ${b})`
      case 2: return `(${a} - ${b})`
      case 3: return `(${a} * ${b})`
      case 4: return `((${a} + ${b}) | 0)`
      case 5: return `(${a} ^ ${b})`
      case 6: return `(${a} & ${b})`
      case 7: return `(${a} >>> ${1 + rnd(8)})`
      case 8: return `(${a} >> ${rnd(8)})`
      case 9: return `(${a} << ${rnd(4)})`
      case 10: return `(${a} < ${b} ? ${a} : ${b})`
      case 11: return `Math.floor(${a} / ${1 + rnd(9)})`
      case 12: return `(${a} % ${1 + rnd(50)})`
      default: return `((${a} * ${1 + rnd(5)}) | 0)`
    }
  }
  // a statement updating a local: kept bounded (|0, %, Math.floor) so values
  // neither overflow to Infinity nor depend on precision differences
  function stmt(d) {
    const v = pick(locals)
    switch (rnd(7)) {
      case 0: return `if ((${cnt} & ${1 + rnd(7)}) === 0) ${v} = ${expr(d)} | 0; else ${v} = (${expr(d)}) % 1000003;`
      case 1: return `${v} = (${expr(d)}) | 0;`
      case 2: return `${v} = (${v} + ${expr(d)}) % 1000003;`
      case 3: return `if (${v} > ${rnd(1000)}) ${v} = ${v} - ${rnd(500)}; else ${v} = ${v} + 0.5;`
      case 4: return `${v} = ${v} + ${cnt};`
      case 5: return `${v} = acc(${v}, ${expr(d)});`
      default: return `${v} = (${expr(d)}) % 65521;`
    }
  }
  const body = Array.from({length: 1 + rnd(4)}, () => '    ' + stmt(2)).join('\n')
  const nested = rnd(3) === 0
  const strs = rnd(6) === 0
  const arr = rnd(3) === 0
  const lines = []
  lines.push(`function acc(a, b) { return (a + (b | 0)) % 1000003; }`)
  lines.push(`function run(n) {`)
  locals.forEach((v, i) => lines.push(`  var ${v} = ${inits[i]};`))
  if (arr) lines.push(`  var a = []; for (var k = 0; k < 64; k++) a.push(k * 3);`)
  if (strs) lines.push(`  var t = "";`)
  lines.push(nested
    ? `  for (var j = 0; j < (n >> 6); j++) for (var ${cnt} = 0; ${cnt} < 64; ${cnt}++) {`
    : `  for (var ${cnt} = 0; ${cnt} < n; ${cnt}++) {`)
  lines.push(body)
  if (arr) lines.push(`    ${locals[0]} = (${locals[0]} + a[${cnt} & 63]) | 0; a[(${cnt} * 7) & 63] = ${locals[nl - 1]} | 0;`)
  if (strs) lines.push(`    if ((${cnt} & 1023) === 0) t = t + (${locals[0]} & 7);`)
  lines.push(`  }`)
  lines.push(`  return [${locals.map(v => `Math.floor(${v})`).join(', ')}${strs ? ', t.length' : ''}].join(" ");`)
  lines.push(`}`)
  lines.push(`console.log(run(${pick([1000000, 2000000, 3000000])}));`)
  return lines.join('\n') + '\n'
}

if (import.meta.url === `file://${process.argv[1]}`) process.stdout.write(kernel(+process.argv[2] || 1))
