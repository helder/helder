// a program's own Haxe module, imported (helder.tools.tsc.check.HaxeModules; an
// editor's, helder's content mapper)
import {Score, double} from './game/Score.hx'

const s = new Score().add(double(2)).add(1)
// @ts-expect-error: a string is no number
if (s.points < 0) s.add('x')
console.log(s.points, double(21))
