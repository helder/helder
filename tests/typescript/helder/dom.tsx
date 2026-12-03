// TSX's HTML in the window's document: handlers given lib.dom's events (the
// element their currentTarget), the DOM's API on what they make.
import {signal, flush, render} from "helder/view";
import {Clock} from "helder/engine";

const count = signal(0);
render(
	<div id="app">
		<button onClick={e => count(count() + e.detail)} onPointerDown={e => console.log("down", e.pointerType, e.currentTarget.tagName)}>
			{count}
		</button>
	</div>,
	document.body
);
const button = document.querySelector("button")!;
button.dispatchEvent(new PointerEvent("pointerdown", { pointerType: "pen" }));
button.dispatchEvent(new MouseEvent("click", { detail: 2 }));
flush();
console.log(document.body.innerHTML, Clock.now >= 0);
