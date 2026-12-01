// helder's runtime modules (helder/<package>/*.mjs in each of its roots) as helder.run's
// POST /api/runtime takes them: {files: [{path: "helder/<package>/<name>.mjs", sha256}]}
// (run.yml registers them before publishing the examples: helder.run runs
// only runtime files it knows)
import { createHash } from 'node:crypto'
import { readdirSync, readFileSync, statSync } from 'node:fs'
import { roots } from '../../tools/helder/cli/roots.mjs'
const files = []
for (const root of roots('.')) for (const pkg of statSync(`${root}/helder`, { throwIfNoEntry: false })?.isDirectory() ? readdirSync(`${root}/helder`) : []) {
  const dir = `${root}/helder/${pkg}`
  if (!statSync(dir).isDirectory()) continue
  for (const f of readdirSync(dir).filter((f) => f.endsWith('.mjs')))
    files.push({ path: `helder/${pkg}/${f}`, sha256: createHash('sha256').update(readFileSync(`${dir}/${f}`)).digest('hex') })
}
process.stdout.write(JSON.stringify({ files }))
