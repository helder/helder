// CSS transitions on helder's motion clock: a style changed eases from the
// value it had, ticked by hand (Clock.tick), transitionend at its end.
import {Page, Clock} from "helder/engine";

const page = new Page(400, 300);
const box = document.createElement("div");
box.setAttribute("style", "width: 100px; height: 20px; opacity: 0; transition: opacity 1s linear");
const text = document.createElement("span");
text.textContent = "text";
box.append(text);
document.body.append(box);
page.update();
box.addEventListener("transitionrun", e => console.log(e.type, e.propertyName));
box.addEventListener("transitionend", e => console.log(e.type, e.propertyName, e.elapsedTime));
box.setAttribute("style", "width: 100px; height: 20px; opacity: 1; color: rgb(0, 0, 255); transition: opacity 1s linear, color 1s linear");
Clock.tick(0);
page.update();
for (const t of [0.25, 0.5, 1.1]) {
	Clock.tick(t);
	page.update();
	console.log(t, getComputedStyle(box).opacity, getComputedStyle(text).color);
}
