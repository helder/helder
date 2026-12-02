// helder's content mapper for tsgo (package.json's typescript.contentMapper):
// helder's compiler, built when it is not, serving `--content-mapper` on
// this process's stdio (helder.tools.tsc.Mapper).
import {spawnSync, spawn} from 'node:child_process'
import {fileURLToPath} from 'node:url'

const build = fileURLToPath(new URL('../compiler/build.mjs', import.meta.url))
const built = spawnSync(process.execPath, [build, '--quiet'], {encoding: 'utf8', stdio: ['ignore', 'pipe', 'inherit']})
if (built.status !== 0) process.exit(1)
const mapper = spawn(built.stdout.trim(), ['--content-mapper'], {stdio: 'inherit'})
mapper.on('exit', code => process.exit(code ?? 1))
