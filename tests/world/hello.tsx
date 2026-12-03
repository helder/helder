import css from './app.module.css'
import {UiWindow} from 'helder/app'
import {signal} from 'helder/view'
const count = signal(0)
UiWindow.run(<div className={css.body}><h1>Hello world 123</h1></div>)
