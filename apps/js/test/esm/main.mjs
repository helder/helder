// static imports, a default, top-level await
import f, {x} from './dep.mjs'
console.log(x + f())
console.log(await Promise.resolve('tla'), import.meta.url.endsWith('main.mjs'))
const {x: y} = await import('./dep.mjs')
console.log('dynamic', y)
