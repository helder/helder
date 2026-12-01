// The rendering's update for a script: animation frames on helder's clock (a
// frame each 1/60 s of its own time with no window), a page's layout read by
// getBoundingClientRect and the observers, matchMedia.
import {Page} from "helder/engine";

const page = new Page(400, 300);
const box = document.createElement("div");
box.setAttribute("style", "width: 120px; height: 40px; margin-top: 10px");
document.body.append(box);
page.update();
console.log(document === page.document, JSON.stringify(box.getBoundingClientRect()));
console.log(matchMedia("(max-width: 500px)").matches, matchMedia("(prefers-color-scheme: dark)").matches, innerWidth, innerHeight);
new ResizeObserver(entries => console.log("resize", entries[0].contentRect.width, entries[0].contentRect.height)).observe(box);
new IntersectionObserver(entries => console.log("intersecting", entries[0].isIntersecting, entries[0].intersectionRatio)).observe(box);
let frames = 0;
function frame(t: number) {
	if (++frames < 3) requestAnimationFrame(frame);
	else {
		console.log("frames", frames, Math.round(t));
		// (a layout of the window's: observed after it, no frame asked for)
		box.setAttribute("style", "width: 200px; height: 40px; margin-top: 10px");
		page.update();
	}
}
requestAnimationFrame(frame);
