// The top layer: a modal dialog (:modal, Escape cancels it, its returnValue),
// popovers (popovertarget, light dismiss by a press outside, the auto stack).
import {Page} from "helder/engine";

const page = new Page(400, 300);
document.body.innerHTML = `
	<dialog id="d"><form><button id="ok">OK</button></form></dialog>
	<button id="open" popovertarget="menu">Menu</button>
	<div id="menu" popover><div id="sub-host">item</div></div>
	<div id="tip" popover="manual">tip</div>
	<p id="outside">outside</p>`;
const d = document.getElementById("d") as HTMLDialogElement;
const menu = document.getElementById("menu")!;
const log = (s: string) => console.log(s);
d.addEventListener("cancel", () => log("cancel"));
d.addEventListener("close", () => log("close " + d.returnValue));
menu.addEventListener("toggle", e => log("toggle " + (e as ToggleEvent).newState));

d.showModal();
page.update();
console.log(d.open, d.matches(":modal"), getComputedStyle(d).position);
document.dispatchEvent(new KeyboardEvent("keydown", { key: "Escape", bubbles: true }));
console.log(d.open, d.matches(":modal"));
d.show();
d.close("done");

document.getElementById("open")!.click();
console.log(menu.matches(":popover-open"));
document.getElementById("tip")!.showPopover();
// (light dismiss: a press and its release outside)
for (const type of ["pointerdown", "pointerup"]) document.getElementById("outside")!.dispatchEvent(new PointerEvent(type, { bubbles: true }));
console.log(menu.matches(":popover-open"), document.getElementById("tip")!.matches(":popover-open"));
setTimeout(() => console.log("after"), 0);
