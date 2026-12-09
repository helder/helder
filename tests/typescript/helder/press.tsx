// Press feedback: a CSS module's :active transform and colour eased on
// helder's motion clock (its transitions the cascade's: a module with one
// opens the world), the transitions that end together in their order, their
// events at the next tick.
import {render} from "helder/view";
import {Page, Clock} from "helder/engine";
import s from "./press.module.css";

const page = new Page(400, 300);
render(<button class={s.button} onTransitionEnd={e => console.log("end", e.propertyName)}>press</button>, document.body);
page.update();
const button = document.querySelector("button")!;
const box = button.getBoundingClientRect();
Clock.tick(0);
page.pointerDown(box.x + 10, box.y + 10, 0);
page.update();
for (const t of [0.05, 0.1, 0.3]) {
	Clock.tick(t);
	page.update();
	const style = getComputedStyle(button);
	console.log(t, style.backgroundColor, style.transform, style.boxShadow);
}
Clock.tick(0.35);
page.update();
