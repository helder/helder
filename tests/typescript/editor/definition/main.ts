// Go to definition into Haxe (definition.mjs): helder's App and its
// member, and the program's own module, each landing on its .hx; a CSS
// module's class on its rule
import {App} from "helder/app"
import {Board} from "./game/Board.hx"
import styles from "./styles.module.css"

App.run(() => {}, () => {})
console.log(new Board().cells)
console.log(styles.card)
