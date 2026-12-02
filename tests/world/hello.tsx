import css from './app.module.css'
import {signal, UiWindow} from 'helder/app'
const count = signal(0)
UiWindow.run(<div className={css.body}><h1>Hello world 123</h1></div>)
